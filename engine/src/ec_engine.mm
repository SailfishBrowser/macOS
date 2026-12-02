#import "engine_core/EngineCore.h"

#import <objc/runtime.h>

#include <cstdlib>
#include <string>
#include <vector>

#include "base/callback_list.h"
#include "base/functional/bind.h"
#include "base/no_destructor.h"
#include "base/strings/string_util.h"
#include "base/strings/sys_string_conversions.h"
#import "chrome/browser/app_controller_mac.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/lifetime/application_lifetime_desktop.h"
#include "chrome/browser/sessions/session_service_factory.h"
#include "chrome/browser/sessions/tab_restore_service_factory.h"
#include "chrome/common/pref_names.h"
#include "components/prefs/pref_service.h"
#import "engine_core/ec_browser_context_private.h"
#import "engine_core/ec_web_contents_private.h"
#import "engine_core/ec_window_features.h"
#include "net/base/registry_controlled_domains/registry_controlled_domain.h"

extern "C" int ChromeMain(int argc, const char** argv);

NSNotificationName const ECEngineOpenURLsNotification =
    @"ECEngineOpenURLsNotification";
NSNotificationName const ECEngineReopenNotification =
    @"ECEngineReopenNotification";

NSMenu* g_dock_menu;

// Chrome's app delegate, with the events that would open a Chrome browser
// window posted to the shell instead.
@interface ECAppController : AppController
@end

@implementation ECAppController

- (BOOL)applicationShouldHandleReopen:(NSApplication*)app
                    hasVisibleWindows:(BOOL)hasVisibleWindows {
  [NSNotificationCenter.defaultCenter
      postNotificationName:ECEngineReopenNotification
                    object:nil];
  return YES;
}

- (void)application:(NSApplication*)app openURLs:(NSArray<NSURL*>*)urls {
  [NSNotificationCenter.defaultCenter
      postNotificationName:ECEngineOpenURLsNotification
                    object:urls];
}

- (BOOL)application:(NSApplication*)app
    continueUserActivity:(NSUserActivity*)activity
      restorationHandler:
          (void (^)(NSArray<id<NSUserActivityRestoring>>*))restorationHandler {
  if (!activity.webpageURL) {
    return NO;
  }
  [self application:app openURLs:@[ activity.webpageURL ]];
  return YES;
}

- (NSMenu*)applicationDockMenu:(NSApplication*)app {
  return g_dock_menu;
}

// Binds the bookmark and history menus of Chrome's main menu, which the shell
// may replace, to the last used profile.
- (void)setLastProfile:(Profile*)profile {
}

@end

@implementation ECEngine

+ (NSMenu*)dockMenu {
  return g_dock_menu;
}

+ (void)setDockMenu:(NSMenu*)menu {
  g_dock_menu = menu;
}

+ (NSString*)registrableDomainForHost:(NSString*)host {
  std::string domain = net::registry_controlled_domains::GetDomainAndRegistry(
      base::SysNSStringToUTF8(host),
      net::registry_controlled_domains::INCLUDE_PRIVATE_REGISTRIES);
  return domain.empty() ? host : base::SysUTF8ToNSString(domain);
}

+ (void)startWithArguments:(NSArray<NSString*>*)args {
  // AppController is NSApp's delegate by now and AppKit has not yet delivered
  // any open or reopen events.
  [NSNotificationCenter.defaultCenter
      addObserverForName:NSApplicationWillFinishLaunchingNotification
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification*) {
                object_setClass(NSApp.delegate, ECAppController.class);
              }];
  [NSNotificationCenter.defaultCenter
      addObserverForName:NSApplicationDidFinishLaunchingNotification
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification*) {
                SetUpExtensions();
                SetUpJavaScriptDialogs();
                SetUpLoginPrompts();
                // Every shell window is a browser, so ⌘Q would show Chrome's
                // hold-to-quit panel; the shell asks before quitting itself.
                g_browser_process->local_state()->SetBoolean(
                    prefs::kConfirmToQuitEnabled, false);
                ObserveChromeOpenedWindows();
                // Quitting closes no page's browser through Chrome, which
                // would run their unload handlers; the pages stay until the
                // shell has saved them (NSApplicationWillTerminate).
                static base::NoDestructor<base::CallbackListSubscription>
                    quitting(chrome::AddClosingAllBrowsersCallback(
                        base::BindRepeating([](bool closing) {
                          if (closing) {
                            [ECBrowserContext releaseBrowsersForQuit];
                          }
                        })));
              }];
  // EngineCore's windows are Chrome browsers with EngineCore's own window,
  // which the shell saves and restores itself.
  SetUpBrowserWindows();
  SessionServiceFactory::DisableForEmbedder();
  TabRestoreServiceFactory::DisableForEmbedder();
  // Chrome honors only the last of each feature switch, so the shell's
  // features join the engine's.
  std::vector<std::string> disabled_features = {
      // Chrome's toasts, which have no window to show in (patches/0023).
      "LinkCopiedToast", "ImageCopiedToast", "VideoFrameCopiedToast",
      "LinkToHighlightCopiedToast", "ReadingListToast", "TranslateToast",
      "NonMilestoneUpdateToast",
      // The shell's mini player enters Picture in Picture on leaving a tab.
      "BrowserInitiatedAutomaticPictureInPicture",
      "AutoPictureInPictureOnWindowOccluded"};
  // Document Picture-in-Picture opens a Chrome window of its own.
  std::vector<std::string> disabled_blink_features = {
      "DocumentPictureInPictureAPI"};
  std::vector<std::string> strings;
  for (NSString* arg in args) {
    std::string string = arg.UTF8String;
    if (string.starts_with("--disable-features=")) {
      disabled_features.push_back(string.substr(19));
    } else if (string.starts_with("--disable-blink-features=")) {
      disabled_blink_features.push_back(string.substr(25));
    } else {
      strings.push_back(string);
    }
  }
  strings.push_back("--disable-features=" +
                    base::JoinString(disabled_features, ","));
  strings.push_back("--disable-blink-features=" +
                    base::JoinString(disabled_blink_features, ","));
  strings.push_back("--no-startup-window");
  // A page's window.print() would open print preview, a web-modal dialog
  // EngineCore's windows cannot host, so it opens the macOS print panel.
  strings.push_back("--disable-print-preview");
  strings.push_back("--no-first-run");
  strings.push_back("--no-default-browser-check");
  // Non-official builds turn on the experiments in
  // testing/variations/fieldtrial_testing_config.json, among them
  // OmniboxEverywhere and its menu bar status item.
  strings.push_back("--disable-field-trial-config");
  // Profiles that ran with that config have migrated their search engines,
  // which cannot be undone, and Chrome expects the migration to stay on.
  strings.push_back(
      "--enable-features=PrepopulatedEnginesMigration,"
      "ApplySearchEngineTypeMigration");
  std::vector<const char*> argv;
  for (const std::string& s : strings) {
    argv.push_back(s.c_str());
  }
  exit(ChromeMain(static_cast<int>(argv.size()), argv.data()));
}

@end
