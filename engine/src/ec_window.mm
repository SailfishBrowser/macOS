#import "engine_core/ec_web_contents_private.h"

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "base/auto_reset.h"
#include "base/functional/bind.h"
#include "base/strings/string_number_conversions.h"
#include "base/task/sequenced_task_runner.h"
#include "chrome/browser/extensions/browser_extension_window_controller.h"
#include "chrome/browser/extensions/chrome_extension_function_details.h"
#include "chrome/browser/extensions/extension_tab_util.h"
#include "chrome/browser/extensions/window_controller.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/tab_list/tab_removed_reason.h"
#include "chrome/browser/ui/browser_manager_service.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/browser_window/public/create_browser_window.h"
#include "chrome/browser/ui/tabs/tab_enums.h"
#include "chrome/browser/ui/tabs/tab_model.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "chrome/browser/ui/tabs/tab_strip_model_observer.h"
#include "chrome/browser/ui/unload_controller.h"
#include "chrome/common/extensions/api/tabs.h"
#include "chrome/common/extensions/api/windows.h"
#include "chrome/common/webui_url_constants.h"
#include "components/tabs/public/tab_interface.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/web_contents.h"
#import "engine_core/ec_browser_context_private.h"
#import "engine_core/ec_browser_window.h"
#include "extensions/browser/api/constants.h"
#include "extensions/browser/extension_function.h"
#include "extensions/browser/extension_function_registry.h"
#include "extensions/common/constants.h"
#include "extensions/common/error_utils.h"
#include "net/base/apple/url_conversions.h"

namespace {

using extensions::ExtensionTabUtil;
using extensions::WindowController;
namespace tabs_api = extensions::api::tabs;

// How many EngineCore tab strips are telling their observers of a change.
// A strip CHECKs that it is not changed then, so the bridge's own changes
// wait for a later task.
int g_notifying = 0;

// Set while the bridge changes a strip itself, so its observers report only
// what Chrome changes.
bool g_bridge_changing = false;

class StripObserver : public TabStripModelObserver {
 public:
  explicit StripObserver(ECWindow* owner) : owner_(owner) {}

  void OnTabStripModelChanged(
      TabStripModel* tab_strip_model,
      const TabStripModelChange& change,
      const TabStripSelectionChange& selection) override {
    base::AutoReset<int> notifying(&g_notifying, g_notifying + 1);
    if (g_bridge_changing) {
      return;
    }
    [owner_ stripDidChange:change selection:selection];
  }

 private:
  __weak ECWindow* owner_;
};

ECWindow* WindowOf(BrowserWindowInterface* browser) {
  EngineBrowserWindow* window =
      browser ? EngineBrowserWindow::From(browser) : nullptr;
  return window && !window->hidden() ? window->owner() : nil;
}

ECWindow* WindowWithId(ExtensionFunction* function,
                       int window_id,
                       std::string* error) {
  extensions::ChromeExtensionFunctionDetails details(function);
  if (window_id == extension_misc::kCurrentWindowId) {
    WindowController* controller = details.GetCurrentWindowController();
    ECWindow* window =
        controller ? WindowOf(controller->GetBrowserWindowInterface()) : nil;
    if (!window) {
      *error = ExtensionTabUtil::kNoCurrentWindowError;
    }
    return window;
  }
  WindowController* controller =
      ExtensionTabUtil::GetControllerFromWindowID(details, window_id, error);
  ECWindow* window =
      controller ? WindowOf(controller->GetBrowserWindowInterface()) : nil;
  if (controller && !window) {
    *error = extensions::ErrorUtils::FormatErrorMessage(
        ExtensionTabUtil::kWindowNotFoundError,
        base::NumberToString(window_id));
  }
  return window;
}

content::WebContents* TabWithId(ExtensionFunction* function,
                                int tab_id,
                                std::string* error) {
  content::WebContents* contents = nullptr;
  if (!ExtensionTabUtil::GetTabById(tab_id, function->browser_context(),
                                    function->include_incognito_information(),
                                    &contents)) {
    *error = extensions::ErrorUtils::FormatErrorMessage(
        extensions::kTabNotFoundError, base::NumberToString(tab_id));
  }
  return contents;
}

base::DictValue TabValue(ExtensionFunction* function,
                         content::WebContents* contents) {
  return ExtensionTabUtil::CreateTabObject(
             contents,
             ExtensionTabUtil::GetScrubTabBehavior(
                 function->extension(), function->source_context_type(),
                 contents),
             function->extension())
      .ToValue();
}

constexpr char kNoTabOpenedError[] = "The window opened no tab.";
constexpr char kNotSupportedError[] = "Not supported in this browser.";

// Opens the tab through the window's delegate, which the shell adds to its
// window.
class EngineTabsCreateFunction : public ExtensionFunction {
 public:
  DECLARE_EXTENSION_FUNCTION("tabs.create", TABS_CREATE)

 private:
  ~EngineTabsCreateFunction() override = default;

  ResponseAction Run() override {
    std::optional<tabs_api::Create::Params> params =
        tabs_api::Create::Params::Create(args());
    EXTENSION_FUNCTION_VALIDATE(params);
    const tabs_api::Create::Params::CreateProperties& properties =
        params->create_properties;
    std::string error;
    ECWindow* window = WindowWithId(
        this, properties.window_id.value_or(extension_misc::kCurrentWindowId),
        &error);
    if (!window) {
      return RespondNow(Error(std::move(error)));
    }
    GURL url(chrome::kChromeUINewTabURL);
    if (properties.url) {
      base::expected<GURL, std::string> prepared =
          ExtensionTabUtil::PrepareURLForNavigation(
              *properties.url, extension(), browser_context());
      if (!prepared.has_value()) {
        return RespondNow(Error(prepared.error()));
      }
      url = *prepared;
    }
    ECWebContents* tab = [window.delegate
                window:window
        openTabWithURL:net::NSURLWithGURL(url)
                active:properties.active.value_or(
                           properties.selected.value_or(true))];
    if (!tab.contents) {
      return RespondNow(Error(kNoTabOpenedError));
    }
    return RespondNow(WithArguments(TabValue(this, tab.contents)));
  }
};

// Navigates the tab, and has the shell select it, by default the current
// window's active one.
class EngineTabsUpdateFunction : public ExtensionFunction {
 public:
  DECLARE_EXTENSION_FUNCTION("tabs.update", TABS_UPDATE)

 private:
  ~EngineTabsUpdateFunction() override = default;

  ResponseAction Run() override {
    std::optional<tabs_api::Update::Params> params =
        tabs_api::Update::Params::Create(args());
    EXTENSION_FUNCTION_VALIDATE(params);
    std::string error = ExtensionTabUtil::kNoCurrentWindowError;
    content::WebContents* contents = nullptr;
    if (params->tab_id) {
      contents = TabWithId(this, *params->tab_id, &error);
    } else if (ECWindow* window = WindowWithId(
                   this, extension_misc::kCurrentWindowId, &error)) {
      contents = window.activeTab.contents;
    }
    if (!contents) {
      return RespondNow(Error(std::move(error)));
    }
    const tabs_api::Update::Params::UpdateProperties& properties =
        params->update_properties;
    if (properties.url) {
      base::expected<GURL, std::string> url =
          ExtensionTabUtil::PrepareURLForNavigation(
              *properties.url, extension(), browser_context());
      if (!url.has_value()) {
        return RespondNow(Error(url.error()));
      }
      contents->GetController().LoadURL(*url, content::Referrer(),
                                        ui::PAGE_TRANSITION_FROM_API,
                                        std::string());
    }
    ECWebContents* tab = [ECWebContents fromContents:contents];
    if (properties.active.value_or(false) ||
        properties.highlighted.value_or(false)) {
      [tab.window.delegate window:tab.window activateTab:tab];
    }
    return RespondNow(WithArguments(TabValue(this, contents)));
  }
};

// Has the shell close each tab.
class EngineTabsRemoveFunction : public ExtensionFunction {
 public:
  DECLARE_EXTENSION_FUNCTION("tabs.remove", TABS_REMOVE)

 private:
  ~EngineTabsRemoveFunction() override = default;

  ResponseAction Run() override {
    std::optional<tabs_api::Remove::Params> params =
        tabs_api::Remove::Params::Create(args());
    EXTENSION_FUNCTION_VALIDATE(params);
    std::vector<int> tab_ids = params->tab_ids.as_integer
                                   ? std::vector{*params->tab_ids.as_integer}
                                   : *params->tab_ids.as_integers;
    for (int tab_id : tab_ids) {
      std::string error;
      content::WebContents* contents = TabWithId(this, tab_id, &error);
      if (!contents) {
        return RespondNow(Error(std::move(error)));
      }
      ECWebContents* tab = [ECWebContents fromContents:contents];
      [tab.window.delegate window:tab.window closeTab:tab];
    }
    return RespondNow(NoArguments());
  }
};

// Calls Chrome would carry out on the shell's windows themselves, which the
// shell arranges: they answer that they are not supported.
template <const char* kName, extensions::functions::HistogramValue kHistogram>
class UnsupportedFunction : public ExtensionFunction {
 public:
  static constexpr extensions::functions::HistogramValue static_histogram_value() {
    return kHistogram;
  }
  static constexpr const char* static_function_name() { return kName; }

 private:
  ~UnsupportedFunction() override = default;

  ResponseAction Run() override {
    return RespondNow(Error(kNotSupportedError));
  }
};

constexpr char kTabsMove[] = "tabs.move";
constexpr char kTabsGroup[] = "tabs.group";
constexpr char kTabsUngroup[] = "tabs.ungroup";
constexpr char kTabsHighlight[] = "tabs.highlight";
constexpr char kTabsDuplicate[] = "tabs.duplicate";
constexpr char kTabsDiscard[] = "tabs.discard";
constexpr char kWindowsCreate[] = "windows.create";
constexpr char kWindowsUpdate[] = "windows.update";
constexpr char kWindowsRemove[] = "windows.remove";

}  // namespace

bool StripIsNotifying() {
  return g_notifying > 0;
}

namespace {

// Moves a closing window's tabs to its context's hidden window (`hidden`, null
// for the hidden window itself or once the context closed), keeps them or
// deletes them, then destroys the browser, running no unload handler.
void CloseBrowser(base::WeakPtr<BrowserWindowInterface> browser,
                  base::WeakPtr<BrowserWindowInterface> hidden,
                  bool keeping_pages) {
  if (!browser) {
    return;
  }
  TabStripModel* strip = browser->GetTabStripModel();
  {
    base::AutoReset<bool> changing(&g_bridge_changing, true);
    while (!strip->empty()) {
      if (hidden) {
        TabStripModel* to = hidden->GetTabStripModel();
        to->InsertDetachedTabAt(to->count(),
                                strip->DetachTabAtForInsertion(0),
                                AddTabTypes::ADD_NONE);
      } else if (keeping_pages) {
        content::WebContents* contents = strip->GetWebContentsAt(0);
        [[ECWebContents fromContents:contents]
            keepContents:strip->DetachWebContentsAtForInsertion(0)];
      } else {
        [[ECWebContents fromContents:strip->GetWebContentsAt(0)]
            tabWillBeDeleted];
        strip->DetachAndDeleteWebContentsAt(0);
      }
    }
  }
  UnloadController* unload = UnloadController::From(browser.get());
  unload->set_force_skip_warning_user_on_close(true);
  unload->OnWindowClosing();
  BrowserManagerService::SynchronouslyDestroyBrowser(browser.get());
}

}  // namespace

void RegisterWindowFunctions() {
  ExtensionFunctionRegistry& registry = ExtensionFunctionRegistry::GetInstance();
  registry.RegisterFunction<EngineTabsCreateFunction>();
  registry.RegisterFunction<EngineTabsUpdateFunction>();
  registry.RegisterFunction<EngineTabsRemoveFunction>();
  registry.RegisterFunction<
      UnsupportedFunction<kTabsMove, extensions::functions::TABS_MOVE>>();
  registry.RegisterFunction<
      UnsupportedFunction<kTabsGroup, extensions::functions::TABS_GROUP>>();
  registry.RegisterFunction<
      UnsupportedFunction<kTabsUngroup, extensions::functions::TABS_UNGROUP>>();
  registry.RegisterFunction<UnsupportedFunction<
      kTabsHighlight, extensions::functions::TABS_HIGHLIGHT>>();
  registry.RegisterFunction<UnsupportedFunction<
      kTabsDuplicate, extensions::functions::TABS_DUPLICATE>>();
  registry.RegisterFunction<
      UnsupportedFunction<kTabsDiscard, extensions::functions::TABS_DISCARD>>();
  registry.RegisterFunction<UnsupportedFunction<
      kWindowsCreate, extensions::functions::WINDOWS_CREATE>>();
  registry.RegisterFunction<UnsupportedFunction<
      kWindowsUpdate, extensions::functions::WINDOWS_UPDATE>>();
  registry.RegisterFunction<UnsupportedFunction<
      kWindowsRemove, extensions::functions::WINDOWS_REMOVE>>();
}

@implementation ECWindow {
  __weak ECBrowserContext* _context;
  base::WeakPtr<BrowserWindowInterface> _browser;
  std::unique_ptr<StripObserver> _observer;
  NSArray<ECWebContents*>* _tabs;
  BOOL _hidden;
  BOOL _chromeOpened;
  BOOL _closing;
  // A sync of the strip, or of its active tab, waits for a later task.
  BOOL _syncPosted;
  BOOL _activationPosted;
}

@synthesize delegate = _delegate;
@synthesize activeTab = _activeTab;
@synthesize focused = _focused;

// Every browser of the context's profile is made with the same params, saved
// by nothing (patches/0027 keeps the session services off as well).
- (instancetype)initWithContext:(ECBrowserContext*)context
                         hidden:(BOOL)hidden
            visibleToExtensions:(BOOL)visibleToExtensions {
  Profile* profile = context.profile;
  if (GetBrowserWindowCreationStatusForProfile(*profile) !=
      BrowserWindowInterface::CreationStatus::kOk) {
    return nil;
  }
  if ((self = [super init])) {
    _context = context;
    _hidden = hidden;
    _tabs = @[];
    BrowserWindowCreateParams params(BrowserWindowInterface::TYPE_NORMAL,
                                     *profile, /*from_user_gesture=*/false);
    params.omit_from_session_restore = true;
    params.should_trigger_session_restore = false;
    BrowserWindowInterface* browser;
    {
      EngineBrowserWindow::ScopedOwner owner(self, hidden, visibleToExtensions);
      browser = CreateBrowserWindow(std::move(params));
    }
    [self observe:browser];
    [context addWindow:self];
  }
  return self;
}

- (instancetype)initWithBrowserContext:(ECBrowserContext*)context {
  return [self initWithContext:context hidden:NO visibleToExtensions:YES];
}

- (instancetype)initWithBrowserContext:(ECBrowserContext*)context
                   visibleToExtensions:(BOOL)visibleToExtensions {
  return [self initWithContext:context
                        hidden:NO
           visibleToExtensions:visibleToExtensions];
}

- (instancetype)initHiddenWithBrowserContext:(ECBrowserContext*)context {
  return [self initWithContext:context hidden:YES visibleToExtensions:NO];
}

- (instancetype)initWithBrowser:(BrowserWindowInterface*)browser
                        context:(ECBrowserContext*)context {
  if ((self = [super init])) {
    _context = context;
    _chromeOpened = YES;
    _tabs = @[];
    EngineBrowserWindow::From(browser)->set_owner(self);
    [self observe:browser];
    [context addWindow:self];
  }
  return self;
}

- (void)observe:(BrowserWindowInterface*)browser {
  _browser = browser->GetWeakPtr();
  _observer = std::make_unique<StripObserver>(self);
  browser->GetTabStripModel()->AddObserver(_observer.get());
}

// The shell may let go of a window without closing it.
- (void)dealloc {
  [self close];
}

- (BrowserWindowInterface*)browser {
  return _closing ? nullptr : _browser.get();
}

- (BOOL)isHidden {
  return _hidden;
}

- (BOOL)isChromeOpened {
  return _chromeOpened;
}

- (WindowController*)controller {
  BrowserWindowInterface* browser = self.browser;
  return browser ? extensions::BrowserExtensionWindowController::From(browser)
                 : nullptr;
}

// The NSWindow that shows the active tab, nil while the window is not on
// screen.
- (NSWindow*)nativeWindow {
  return _activeTab.view.window;
}

- (NSArray<ECWebContents*>*)tabs {
  return _tabs;
}

// A closed web contents is left out.
- (void)setTabs:(NSArray<ECWebContents*>*)tabs {
  _tabs = [tabs filteredArrayUsingPredicate:
                    [NSPredicate predicateWithBlock:^BOOL(ECWebContents* tab,
                                                          NSDictionary*) {
                      return tab.contents != nullptr;
                    }]];
  [self sync];
}

- (void)setActiveTab:(ECWebContents*)tab {
  _activeTab = tab;
  [self sync];
}

- (void)setFocused:(BOOL)focused {
  _focused = focused;
  if (BrowserWindowInterface* browser = self.browser) {
    EngineBrowserWindow::From(browser)->SetFocused(focused);
  }
}

// Makes the strip hold the shell's tabs in its order with its active tab,
// now or, while a strip tells its observers of a change, on a later task.
- (void)sync {
  if (!StripIsNotifying()) {
    [self applyTabs];
    return;
  }
  if (_syncPosted) {
    return;
  }
  _syncPosted = YES;
  __weak ECWindow* weakSelf = self;
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(^{
        [weakSelf applyPostedSync];
      }));
}

- (void)applyPostedSync {
  _syncPosted = NO;
  [self applyTabs];
}

// A tab from another window moves here with its tab features, as a tab
// dragged between Chrome's windows does; a tab the shell dropped moves to the
// context's hidden window.
- (void)applyTabs {
  BrowserWindowInterface* browser = self.browser;
  if (!browser) {
    return;
  }
  base::AutoReset<bool> changing(&g_bridge_changing, true);
  TabStripModel* strip = browser->GetTabStripModel();
  int index = 0;
  for (ECWebContents* tab in _tabs) {
    content::WebContents* contents = tab.contents;
    tabs::TabInterface* tabInterface =
        contents ? tabs::TabInterface::MaybeGetFromContents(contents) : nullptr;
    if (!tabInterface) {
      continue;
    }
    TabStripModel* from =
        tabInterface->GetBrowserWindowInterface()->GetTabStripModel();
    if (from != strip) {
      strip->InsertDetachedTabAt(
          index,
          from->DetachTabAtForInsertion(from->GetIndexOfWebContents(contents)),
          AddTabTypes::ADD_NONE);
    } else if (int at = strip->GetIndexOfWebContents(contents); at != index) {
      strip->MoveWebContentsAt(at, index, /*select_after_move=*/false);
    }
    ++index;
  }
  BrowserWindowInterface* hidden = _context.hiddenWindow.browser;
  while (hidden && strip->count() > index) {
    TabStripModel* to = hidden->GetTabStripModel();
    to->InsertDetachedTabAt(to->count(),
                            strip->DetachTabAtForInsertion(strip->count() - 1),
                            AddTabTypes::ADD_NONE);
  }
  [self applyActiveTab];
}

- (void)applyActiveTab {
  BrowserWindowInterface* browser = self.browser;
  content::WebContents* contents = _activeTab.contents;
  if (!browser || !contents) {
    return;
  }
  base::AutoReset<bool> changing(&g_bridge_changing, true);
  TabStripModel* strip = browser->GetTabStripModel();
  int index = strip->GetIndexOfWebContents(contents);
  if (index != TabStripModel::kNoTab && index != strip->active_index()) {
    strip->ActivateTabAt(index);
  }
}

// Chrome selected another tab (one it opened, the opener of a closed tab, a
// page that asked to be shown). The shell's choice is restored once the
// change is done, unless the shell chose that tab meanwhile.
- (void)restoreActiveTabLater {
  if (_activationPosted || _hidden) {
    return;
  }
  _activationPosted = YES;
  __weak ECWindow* weakSelf = self;
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(^{
        [weakSelf applyPostedActivation];
      }));
}

- (void)applyPostedActivation {
  _activationPosted = NO;
  [self applyActiveTab];
}

// A change Chrome made: a page it placed here (window.open(), a link Chrome
// opened itself, a settings page), a tab it deleted (window.close(), a tab
// that only downloaded), or its own choice of active tab.
- (void)stripDidChange:(const TabStripModelChange&)change
             selection:(const TabStripSelectionChange&)selection {
  switch (change.type()) {
    case TabStripModelChange::kInserted:
      for (const TabStripModelChange::ContentsWithIndex& inserted :
           change.GetInsert()->contents) {
        [self chromeInsertedContents:inserted.contents atIndex:inserted.index];
      }
      break;
    case TabStripModelChange::kRemoved:
      for (const TabStripModelChange::RemovedTab& removed :
           change.GetRemove()->contents) {
        if (TabRemoveReasonUtils::WillDeleteTab(removed.remove_reason)) {
          [[ECWebContents fromContents:removed.contents] tabWillBeDeleted];
        }
      }
      break;
    case TabStripModelChange::kReplaced:
      [[ECWebContents fromContents:change.GetReplace()->old_contents]
          tabWillBeDeleted];
      break;
    case TabStripModelChange::kMoved:
    case TabStripModelChange::kSelectionOnly:
      break;
  }
  if (selection.active_tab_changed()) {
    [self restoreActiveTabLater];
  }
}

// The page is wrapped (window.open() pages already are, before they
// navigate) and the shell takes it in, at once so that its scripts are in
// place before the page commits. A page Chrome put in the hidden window gets
// a window of its own, which the shell is told of as a window Chrome opened.
- (void)chromeInsertedContents:(content::WebContents*)contents
                       atIndex:(int)index {
  ECWebContents* tab = [ECWebContents fromContents:contents]
                           ?: [ECWebContents wrapContents:contents
                                                   opener:nil
                                                  context:_context];
  [tab attachToTab];
  if (_hidden) {
    __weak ECBrowserContext* context = _context;
    __weak ECWebContents* weakTab = tab;
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(^{
          [context openWindowForTab:weakTab];
        }));
    return;
  }
  BrowserWindowInterface* browser = self.browser;
  [_delegate window:self
          didAddTab:tab
            atIndex:index
             active:browser->GetTabStripModel()->active_index() == index];
}

// Activate(): Chrome activated the tab of a page that asked to be shown.
- (void)requestActivationOfActiveTab {
  BrowserWindowInterface* browser = self.browser;
  ECWebContents* tab = [ECWebContents
      fromContents:browser->GetTabStripModel()->GetActiveWebContents()];
  if ([tab.delegate
          respondsToSelector:@selector(webContentsDidRequestActivation:)]) {
    [tab.delegate webContentsDidRequestActivation:tab];
  }
  [self restoreActiveTabLater];
}

// Close(): Chrome closing the browser itself (quitting, closing a profile's
// browsers) closes the window. Otherwise its strip emptied, which Chrome
// treats as the start of a close; a window Chrome opened then closes, and any
// other keeps its browser for its next tab.
- (void)browserDidAskToClose:(BOOL)chromeClosing {
  BrowserWindowInterface* browser = self.browser;
  if (!browser) {
    return;
  }
  if (chromeClosing) {
    [self close];
    return;
  }
  UnloadController* unload = UnloadController::From(browser);
  if (unload->is_attempting_to_close_browser() &&
      !unload->is_delete_scheduled()) {
    unload->CancelWindowClose();
  }
  if (_chromeOpened && browser->GetTabStripModel()->empty()) {
    [self close];
  }
}

// Destroys the browser as Chrome's windows do once their widget is gone, with
// its remaining tabs first moved to the hidden window (deleted, for the hidden
// window itself), so that no page runs unload handlers or is recorded as
// recently closed.
- (void)close {
  [self closeKeepingPages:NO];
}

// The window stops being the shell's at once; its tabs move and its browser
// goes now or, while a strip tells its observers of a change (the shell may
// close a window from inside its own strip's notification), on a later task.
- (void)closeKeepingPages:(BOOL)keepingPages {
  BrowserWindowInterface* browser = self.browser;
  _closing = YES;
  [_context removeWindow:self];
  if (!browser) {
    return;
  }
  browser->GetTabStripModel()->RemoveObserver(_observer.get());
  _observer.reset();
  EngineBrowserWindow::From(browser)->set_closing();
  BrowserWindowInterface* hidden =
      _hidden ? nullptr : _context.hiddenWindow.browser;
  base::OnceClosure close = base::BindOnce(
      &CloseBrowser, browser->GetWeakPtr(),
      hidden ? hidden->GetWeakPtr() : base::WeakPtr<BrowserWindowInterface>(),
      keepingPages);
  if (!StripIsNotifying()) {
    std::move(close).Run();
    return;
  }
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(FROM_HERE,
                                                           std::move(close));
}

// Deletes the tab now, or on a later task while a strip tells its observers
// of a change.
+ (void)deleteContents:(content::WebContents*)contents {
  base::WeakPtr<content::WebContents> weak = contents->GetWeakPtr();
  auto remove = [](base::WeakPtr<content::WebContents> contents) {
    if (!contents) {
      return;
    }
    tabs::TabInterface* tab =
        tabs::TabInterface::MaybeGetFromContents(contents.get());
    if (!tab) {
      return;
    }
    base::AutoReset<bool> changing(&g_bridge_changing, true);
    TabStripModel* strip = tab->GetBrowserWindowInterface()->GetTabStripModel();
    strip->DetachAndDeleteWebContentsAt(
        strip->GetIndexOfWebContents(contents.get()));
  };
  if (!StripIsNotifying()) {
    remove(weak);
    return;
  }
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(remove, weak));
}

// Appends a page the bridge made to the hidden window, in the background,
// which gives it its tab features.
- (void)appendContents:(std::unique_ptr<content::WebContents>)contents {
  base::AutoReset<bool> changing(&g_bridge_changing, true);
  TabStripModel* strip = self.browser->GetTabStripModel();
  strip->AppendTab(std::make_unique<tabs::TabModel>(std::move(contents), strip),
                   /*foreground=*/false);
}

@end
