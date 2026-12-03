#import "engine_core/ec_browser_context_private.h"

#include <memory>

#include "base/apple/foundation_util.h"
#include "base/callback_list.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/memory/raw_ptr.h"
#include "base/scoped_observation.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/download/download_prefs.h"
#include "chrome/browser/profiles/delete_profile_helper.h"
#include "chrome/browser/profiles/keep_alive/profile_keep_alive_types.h"
#include "chrome/browser/profiles/keep_alive/scoped_profile_keep_alive.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/browser/profiles/profile_metrics.h"
#include "chrome/browser/search_engines/template_url_service_factory.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/browser_window/public/create_browser_window.h"
#include "chrome/browser/ui/browser_window/public/profile_browser_collection.h"
#include "chrome/browser/ui/tabs/tab_enums.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "components/tabs/public/tab_interface.h"
#include "chrome/common/pref_names.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/download/content/public/all_download_item_notifier.h"
#include "components/download/public/common/download_item.h"
#include "components/prefs/pref_service.h"
#include "components/search_engines/default_search_manager.h"
#include "components/search_engines/template_url.h"
#include "components/search_engines/template_url_data_util.h"
#include "components/search_engines/template_url_prepopulate_data.h"
#include "components/search_engines/template_url_service.h"
#include "components/search_engines/template_url_service_observer.h"
#include "content/public/browser/download_item_utils.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/storage_partition.h"
#include "content/public/browser/web_contents.h"
#import "engine_core/ec_browser_window.h"
#import "engine_core/ec_web_contents_private.h"
#include "mojo/public/cpp/bindings/receiver.h"
#include "net/base/apple/url_conversions.h"
#include "net/cookies/canonical_cookie.h"
#include "net/cookies/cookie_change_dispatcher.h"
#include "services/network/public/mojom/cookie_manager.mojom.h"

@implementation ECDownload

@synthesize identifier = _identifier;
@synthesize URL = _URL;
@synthesize fileURL = _fileURL;
@synthesize receivedBytes = _receivedBytes;
@synthesize totalBytes = _totalBytes;
@synthesize state = _state;
@synthesize startTime = _startTime;

- (instancetype)initWithItem:(download::DownloadItem*)item {
  if ((self = [super init])) {
    _identifier = item->GetId();
    _URL = net::NSURLWithGURL(item->GetURL());
    if (!item->GetTargetFilePath().empty()) {
      _fileURL = base::apple::FilePathToNSURL(item->GetTargetFilePath());
    }
    _receivedBytes = item->GetReceivedBytes();
    _totalBytes = item->GetTotalBytes();
    _state = static_cast<ECDownloadState>(item->GetState());
    _startTime = item->GetStartTime().ToNSDate();
  }
  return self;
}

@end

namespace {

class DownloadObserver : public download::AllDownloadItemNotifier::Observer {
 public:
  explicit DownloadObserver(ECBrowserContext* owner)
      : owner_(owner), notifier_(owner.profile->GetDownloadManager(), this) {}

  // Closes a new tab that only downloaded when it is its window's only tab
  // (a Little Sailfish window, a popup), which Chrome's DownloadUIController
  // leaves open; it closes such a tab beside others itself.
  void OnDownloadCreated(content::DownloadManager* manager,
                         download::DownloadItem* item) override {
    content::WebContents* contents =
        content::DownloadItemUtils::GetWebContents(item);
    tabs::TabInterface* tab =
        contents ? tabs::TabInterface::MaybeGetFromContents(contents) : nullptr;
    if (tab && [ECWebContents fromContents:contents] &&
        tab->GetBrowserWindowInterface()->GetTabStripModel()->count() == 1 &&
        contents->GetController().IsInitialNavigation() &&
        !item->IsSavePackageDownload()) {
      contents->Close();
    }
    OnDownloadUpdated(manager, item);
  }

  void OnDownloadUpdated(content::DownloadManager* manager,
                         download::DownloadItem* item) override {
    [owner_.downloadDelegate browserContext:owner_
                          downloadDidUpdate:[[ECDownload alloc]
                                                initWithItem:item]];
  }

 private:
  __weak ECBrowserContext* owner_;
  download::AllDownloadItemNotifier notifier_;
};

// Reports changes to cookies under the context's observedCookieDomains, as
// chrome.cookies.onChanged hears them.
class CookieObserver : public network::mojom::CookieChangeListener {
 public:
  explicit CookieObserver(ECBrowserContext* owner) : owner_(owner) { Listen(); }

  void OnCookieChange(const net::CookieChangeInfo& change) override {
    if (change.cookie.IsPartitioned() ||
        change.cause == net::CookieChangeCause::OVERWRITE ||
        !CookieIsUnderDomains(change.cookie, owner_.observedCookieDomains)) {
      return;
    }
    [owner_.cookieDelegate
        browserContext:owner_
       cookieDidChange:[[ECCookie alloc] initWithCanonicalCookie:change.cookie]
               removed:net::CookieChangeCauseIsDeletion(change.cause)];
  }

 private:
  // Listens again when the network service restarts.
  void Listen() {
    receiver_.reset();
    owner_.profile->GetDefaultStoragePartition()
        ->GetCookieManagerForBrowserProcess()
        ->AddGlobalChangeListener(receiver_.BindNewPipeAndPassRemote());
    receiver_.set_disconnect_handler(
        base::BindOnce(&CookieObserver::Listen, base::Unretained(this)));
  }

  __weak ECBrowserContext* owner_;
  mojo::Receiver<network::mojom::CookieChangeListener> receiver_{this};
};

// Makes Google, from Chrome's prepopulated engines, the default search of a
// profile that still has its region's default, so a default chosen later in
// settings stays. The profile lists Google unless its region's engines leave
// it out.
void UseGoogle(TemplateURLService* service) {
  if (service->default_search_provider_source() !=
      DefaultSearchManager::FROM_FALLBACK) {
    return;
  }
  constexpr char16_t kKeyword[] = u"google.com";
  TemplateURL* engine = service->GetTemplateURLForKeyword(kKeyword);
  if (!engine) {
    engine = service->Add(
        std::make_unique<TemplateURL>(*TemplateURLDataFromPrepopulatedEngine(
            *TemplateURLPrepopulateData::GetPrepopulatedEngineFromBuiltInData(
                kKeyword, {}, {}))));
  }
  service->SetUserSelectedDefaultSearchProvider(engine);
}

// Lets the site searches Chrome finds on visited pages (Wikipedia) be used
// as keywords. Chrome keeps them inactive until the user
// activates them in its settings, which also stops a page's OpenSearch
// description from replacing the one Chrome made from its search form. This
// activates them for the session only, so they stay replaceable.
class SiteSearchActivator : public TemplateURLServiceObserver {
 public:
  explicit SiteSearchActivator(TemplateURLService* service)
      : service_(service) {
    observation_.Observe(service);
    if (service->loaded()) {
      OnTemplateURLServiceChanged();
    }
  }

  void OnTemplateURLServiceChanged() override {
    for (TemplateURL* engine : service_->GetTemplateURLs()) {
      if (engine->safe_for_autoreplace() && engine->prepopulate_id() == 0 &&
          engine->type() == TemplateURL::NORMAL &&
          engine->is_active() == TemplateURLData::ActiveStatus::kUnspecified) {
        engine->set_is_active(TemplateURLData::ActiveStatus::kTrue);
      }
    }
  }

  void OnTemplateURLServiceShuttingDown() override { observation_.Reset(); }

 private:
  raw_ptr<TemplateURLService> service_;
  base::ScopedObservation<TemplateURLService, TemplateURLServiceObserver>
      observation_{this};
};

}  // namespace

// The open contexts, for the windows Chrome opens in their profiles.
NSHashTable<ECBrowserContext*>* Contexts() {
  static NSHashTable<ECBrowserContext*>* contexts =
      [NSHashTable weakObjectsHashTable];
  return contexts;
}

@implementation ECBrowserContext {
  std::unique_ptr<ScopedProfileKeepAlive> _keepAlive;
  ECWindow* _hiddenWindow;
  // Every window of the context, and the windows Chrome opened, which the
  // context keeps until they close.
  NSHashTable<ECWindow*>* _windows;
  NSMutableSet<ECWindow*>* _chromeOpenedWindows;
  std::unique_ptr<DownloadObserver> _downloadObserver;
  ECBrowserContext* _offTheRecordContext;
  base::CallbackListSubscription _searchEnginesLoaded;
  std::unique_ptr<SiteSearchActivator> _siteSearchActivator;
  std::unique_ptr<CookieObserver> _cookieObserver;
}

@synthesize profile = _profile;
@synthesize webContents = _webContents;
@synthesize autocompletes = _autocompletes;
@synthesize downloadDelegate = _downloadDelegate;
@synthesize extensionsDelegate = _extensionsDelegate;
@synthesize cookieDelegate = _cookieDelegate;
@synthesize windowDelegate = _windowDelegate;
@synthesize hiddenWindow = _hiddenWindow;
@synthesize observedCookieDomains = _observedCookieDomains;

+ (void)loadWithPath:(NSString*)path
          completion:(void (^)(ECBrowserContext*))completion {
  g_browser_process->profile_manager()->CreateProfileAsync(
      base::apple::NSStringToFilePath(path),
      base::BindOnce(^(Profile* profile) {
        completion(profile ? [[ECBrowserContext alloc] initWithProfile:profile]
                           : nil);
      }));
}

+ (void)deleteProfileAtPath:(NSString*)path {
  g_browser_process->profile_manager()
      ->GetDeleteProfileHelper()
      .MaybeScheduleProfileForDeletion(
          base::apple::NSStringToFilePath(path), base::DoNothing(),
          ProfileMetrics::DELETE_PROFILE_SETTINGS);
}

+ (ECBrowserContext*)contextForProfile:(Profile*)profile {
  for (ECBrowserContext* context in Contexts()) {
    if (context.profile == profile) {
      return context;
    }
  }
  if (!profile->IsOffTheRecord()) {
    return nil;
  }
  return [ECBrowserContext contextForProfile:profile->GetOriginalProfile()]
      .offTheRecordContext;
}

- (instancetype)initWithProfile:(Profile*)profile {
  if ((self = [super init])) {
    _profile = profile;
    _observedCookieDomains = @[];
    _webContents = [NSHashTable weakObjectsHashTable];
    _autocompletes = [NSHashTable weakObjectsHashTable];
    _windows = [NSHashTable weakObjectsHashTable];
    _chromeOpenedWindows = [NSMutableSet set];
    [Contexts() addObject:self];
    // Chrome destroys its profiles when it quits.
    [NSNotificationCenter.defaultCenter
        addObserver:self
           selector:@selector(closeAll)
               name:NSApplicationWillTerminateNotification
             object:nil];
    // An off-the-record profile keeps its original profile alive and uses
    // its search engines.
    if (!profile->IsOffTheRecord()) {
      _keepAlive = std::make_unique<ScopedProfileKeepAlive>(
          profile, ProfileKeepAliveOrigin::kBrowserWindow);
      TemplateURLService* service =
          TemplateURLServiceFactory::GetForProfile(profile);
      _siteSearchActivator = std::make_unique<SiteSearchActivator>(service);
      if (service->loaded()) {
        UseGoogle(service);
      } else {
        _searchEnginesLoaded = service->RegisterOnLoadedCallback(
            base::BindOnce(&UseGoogle, base::Unretained(service)));
        service->Load();
      }
    }
    _downloadObserver = std::make_unique<DownloadObserver>(self);
    // getDisplayMedia() would show Chrome's screen picker, so screen capture
    // is refused, as before the pages were in browsers.
    profile->GetPrefs()->SetBoolean(prefs::kScreenCaptureAllowed, false);
    // Chrome would put a page that asks for it in picture in picture when
    // its tab is hidden, with Chrome's own prompt in that window, so Chrome's
    // automatic picture in picture is blocked; the shell's mini player puts
    // a video in picture in picture itself when its tab is left.
    HostContentSettingsMapFactory::GetForProfile(profile)
        ->SetDefaultContentSetting(ContentSettingsType::AUTO_PICTURE_IN_PICTURE,
                                   CONTENT_SETTING_BLOCK);
    // Creating the download manager made Chrome's download bubble set an
    // incognito profile to ask where to save each download.
    if (profile->IsOffTheRecord()) {
      profile->GetPrefs()->SetBoolean(prefs::kPromptForDownload, false);
    }
    ObserveExtensions(self);
    // The pages in no shell window are tabs of a browser that is never shown.
    // Its browser also keeps an incognito profile until the context closes.
    _hiddenWindow = [[ECWindow alloc] initHiddenWithBrowserContext:self];
  }
  return self;
}

- (void)addWindow:(ECWindow*)window {
  [_windows addObject:window];
  if (window.chromeOpened) {
    [_chromeOpenedWindows addObject:window];
  }
}

- (void)removeWindow:(ECWindow*)window {
  [_windows removeObject:window];
  [_chromeOpenedWindows removeObject:window];
}

- (void)adoptChromeOpenedBrowser:(BrowserWindowInterface*)browser {
  ECWindow* window = [[ECWindow alloc] initWithBrowser:browser context:self];
  [_windowDelegate browserContext:self
                    didOpenWindow:window
                            popup:browser->GetType() !=
                                  BrowserWindowInterface::TYPE_NORMAL];
}

- (void)openWindowForTab:(ECWebContents*)tab {
  BrowserWindowInterface* hidden = _hiddenWindow.browser;
  content::WebContents* contents = tab.contents;
  if (!hidden || !contents ||
      hidden->GetTabStripModel()->GetIndexOfWebContents(contents) ==
          TabStripModel::kNoTab ||
      GetBrowserWindowCreationStatusForProfile(*_profile) !=
          BrowserWindowInterface::CreationStatus::kOk) {
    return;
  }
  BrowserWindowCreateParams params(BrowserWindowInterface::TYPE_NORMAL,
                                   *_profile, /*from_user_gesture=*/false);
  params.omit_from_session_restore = true;
  params.should_trigger_session_restore = false;
  BrowserWindowInterface* browser = CreateBrowserWindow(std::move(params));
  TabStripModel* from = hidden->GetTabStripModel();
  browser->GetTabStripModel()->InsertDetachedTabAt(
      0, from->DetachTabAtForInsertion(from->GetIndexOfWebContents(contents)),
      AddTabTypes::ADD_ACTIVE);
}

- (NSURL*)downloadDirectory {
  return base::apple::FilePathToNSURL(
      DownloadPrefs::FromBrowserContext(_profile)->DownloadPath());
}

- (void)setDownloadDirectory:(NSURL*)url {
  DownloadPrefs::FromBrowserContext(_profile)->SetDownloadPath(
      base::apple::NSURLToFilePath(url));
}

- (NSArray<NSString*>*)observedCookieDomains {
  return _observedCookieDomains;
}

- (void)setObservedCookieDomains:(NSArray<NSString*>*)domains {
  _observedCookieDomains = [domains copy];
  if (!domains.count) {
    _cookieObserver.reset();
  } else if (!_cookieObserver) {
    _cookieObserver = std::make_unique<CookieObserver>(self);
  }
}

- (BOOL)searchSuggestEnabled {
  return _profile->GetPrefs()->GetBoolean(prefs::kSearchSuggestEnabled);
}

- (void)setSearchSuggestEnabled:(BOOL)enabled {
  _profile->GetPrefs()->SetBoolean(prefs::kSearchSuggestEnabled, enabled);
}

- (BOOL)httpsOnlyModeEnabled {
  return _profile->GetPrefs()->GetBoolean(prefs::kHttpsOnlyModeEnabled);
}

- (void)setHttpsOnlyModeEnabled:(BOOL)enabled {
  _profile->GetPrefs()->SetBoolean(prefs::kHttpsOnlyModeEnabled, enabled);
}

- (ECBrowserContext*)offTheRecordContext {
  if (!_offTheRecordContext.profile) {
    _offTheRecordContext = [[ECBrowserContext alloc]
        initWithProfile:_profile->GetPrimaryOTRProfile(
                            /*create_if_needed=*/true)];
  }
  return _offTheRecordContext;
}

// Closes the pages, then every browser of the profile: the windows', Chrome's
// own (DevTools) and last the hidden one. Deleting an incognito profile's last
// browser destroys the profile (BrowserManagerService).
- (void)closeAll {
  [_webContents.allObjects makeObjectsPerformSelector:@selector(close)];
  [_autocompletes.allObjects makeObjectsPerformSelector:@selector(close)];
  for (ECWindow* window in _windows.allObjects) {
    if (window != _hiddenWindow) {
      [window close];
    }
  }
  if (!_profile) {
    return;
  }
  ProfileBrowserCollection::GetForProfile(_profile)->ForEach(
      [](BrowserWindowInterface* browser) {
        if (!EngineBrowserWindow::From(browser)) {
          browser->GetWindow()->Close();
        }
        return true;
      });
  [_hiddenWindow close];
  _hiddenWindow = nil;
}

+ (void)releaseBrowsersForQuit {
  for (ECBrowserContext* context in Contexts().allObjects) {
    // The shell keeps no incognito page, and an incognito profile goes with
    // its last browser, so the context closes, its pages before its browsers.
    if (context->_profile && context->_profile->IsOffTheRecord()) {
      [context close];
      continue;
    }
    for (ECWindow* window in context->_windows.allObjects) {
      if (window != context->_hiddenWindow) {
        [window close];
      }
    }
    [context->_hiddenWindow closeKeepingPages:YES];
    context->_hiddenWindow = nil;
  }
}

- (void)close {
  [self closeAll];
  _downloadObserver.reset();
  _siteSearchActivator.reset();
  _cookieObserver.reset();
  _keepAlive.reset();
  _profile = nullptr;
}

@end
