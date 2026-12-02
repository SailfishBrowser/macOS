#ifndef ENGINE_CORE_EC_WEB_CONTENTS_PRIVATE_H_
#define ENGINE_CORE_EC_WEB_CONTENTS_PRIVATE_H_

#import "engine_core/EngineCore.h"

#include <memory>

class BrowserWindowInterface;
class GURL;
class TabStripModelChange;
struct TabStripSelectionChange;

namespace content {
class RenderFrameHost;
class WebContents;
struct ContextMenuParams;
struct OpenURLParams;
}  // namespace content

namespace extensions {
class WindowController;
}

namespace input {
struct NativeWebKeyboardEvent;
}

NS_ASSUME_NONNULL_BEGIN

@interface ECWebContents ()
// The ECWebContents of `contents`, nil if the bridge has not wrapped it.
+ (nullable ECWebContents*)fromContents:(content::WebContents*)contents;
// Wraps a web contents Chrome made: a page a script opens (window.open()),
// before it navigates, with the opener's delegate, scripts and message
// objects, or a page Chrome placed in a window itself.
+ (ECWebContents*)wrapContents:(content::WebContents*)contents
                        opener:(nullable ECWebContents*)opener
                       context:(ECBrowserContext*)context;
// Gives the shell the main menu's key equivalent of a key press the page did
// not handle.
+ (BOOL)performUnhandledKeyEvent:(const input::NativeWebKeyboardEvent&)event;
// Null once closed.
@property(readonly, nullable) content::WebContents* contents;
// The shell window whose browser holds the tab, nil in the hidden window.
@property(readonly, nullable) ECWindow* window;
// Sets up what needs the tab's features (the permission prompt, zoom and
// find observers), once the web contents is a tab.
- (void)attachToTab;
// Chrome is deleting the tab: the web contents is closed and the delegate is
// told on a later task.
- (void)tabWillBeDeleted;
// The web contents is being destroyed without having been deleted as a tab.
- (void)contentsWillBeDestroyed;
// Keeps the web contents of a tab whose browser is going, when quitting,
// until the shell closes it.
- (void)keepContents:(std::unique_ptr<content::WebContents>)contents;
// What the tab's browser window passes on.
- (BOOL)reservesKeyEvent:(const input::NativeWebKeyboardEvent&)event;
- (BOOL)showContextMenuForFrame:(content::RenderFrameHost&)frame
                         params:(const content::ContextMenuParams&)params;
- (void)updateTargetURL:(const GURL&)url;
// Asks the delegate to open a link that wants a new tab or window. NO leaves
// it to Chrome.
- (BOOL)openURL:(const content::OpenURLParams&)params;
- (void)didCreateContents:(content::WebContents*)contents;
@property(readonly) BOOL takesFullscreen;
- (void)didEnterFullscreenForOrigin:(nullable NSURL*)origin;
- (void)didExitFullscreen;
@end

@interface ECWindow ()
- (nullable instancetype)initHiddenWithBrowserContext:
    (ECBrowserContext*)context;
// A window Chrome opened for a page.
- (instancetype)initWithBrowser:(BrowserWindowInterface*)browser
                        context:(ECBrowserContext*)context;
// Null once closed.
@property(readonly, nullable) BrowserWindowInterface* browser;
@property(readonly, getter=isHidden) BOOL hidden;
@property(readonly, getter=isChromeOpened) BOOL chromeOpened;
// Chrome's extension controller of the browser, null once closed.
@property(readonly, nullable) extensions::WindowController* controller;
// The NSWindow showing the active tab, nil while the window is not on screen.
@property(readonly, nullable) NSWindow* nativeWindow;
- (void)stripDidChange:(const TabStripModelChange&)change
             selection:(const TabStripSelectionChange&)selection;
- (void)requestActivationOfActiveTab;
- (void)browserDidAskToClose:(BOOL)chromeClosing;
- (void)appendContents:(std::unique_ptr<content::WebContents>)contents;
// As close; the hidden window's pages, with `keepingPages`, stay alive
// without a tab instead of being deleted.
- (void)closeKeepingPages:(BOOL)keepingPages;
+ (void)deleteContents:(content::WebContents*)contents;
@end

// Whether an EngineCore tab strip is telling its observers of a change, when
// no strip may change.
bool StripIsNotifying();

// Replaces Chrome's chrome.tabs and chrome.windows functions that would change
// the shell's windows with ones that ask the shell, or that answer they are
// not supported.
void RegisterWindowFunctions();

// Has a tab's JavaScript dialogs and leave-page confirmations ask its
// delegate. Call it once browser startup has finished.
void SetUpJavaScriptDialogs();

// Has a page's HTTP authentication challenges ask its delegate. Call it once
// browser startup has finished.
void SetUpLoginPrompts();

NS_ASSUME_NONNULL_END

#endif  // ENGINE_CORE_EC_WEB_CONTENTS_PRIVATE_H_
