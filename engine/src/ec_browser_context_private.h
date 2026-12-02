#ifndef ENGINE_CORE_EC_BROWSER_CONTEXT_PRIVATE_H_
#define ENGINE_CORE_EC_BROWSER_CONTEXT_PRIVATE_H_

#import "engine_core/EngineCore.h"

class BrowserWindowInterface;
class Profile;

namespace download {
class DownloadItem;
}

namespace net {
class CanonicalCookie;
}

NS_ASSUME_NONNULL_BEGIN

@interface ECDownload ()
- (instancetype)initWithItem:(download::DownloadItem*)item;
@end

@interface ECCookie ()
- (instancetype)initWithCanonicalCookie:(const net::CanonicalCookie&)cookie;
@end

// Whether the cookie's domain is one of the registrable domains or under one.
bool CookieIsUnderDomains(const net::CanonicalCookie& cookie,
                          NSArray<NSString*>* domains);

@interface ECBrowserContext ()
// The open context of the profile; for an incognito profile without one, the
// incognito context of its original profile's.
+ (nullable ECBrowserContext*)contextForProfile:(Profile*)profile;
@property(readonly) Profile* profile;
// The window holding the pages in no shell window, nil once closed.
@property(readonly, nullable) ECWindow* hiddenWindow;
// The context's windows, closed with it. A window Chrome opened is kept until
// it closes.
- (void)addWindow:(ECWindow*)window;
- (void)removeWindow:(ECWindow*)window;
// Makes the ECWindow of a browser Chrome opened and tells the window delegate.
- (void)adoptChromeOpenedBrowser:(BrowserWindowInterface*)browser;
// Moves a page Chrome put in the hidden window to a new window, which the
// window delegate is told of as Chrome-opened.
- (void)openWindowForTab:(nullable ECWebContents*)tab;
// Destroys every context's browsers, keeping their pages alive without a tab
// until the shell closes them, as Chrome starts quitting; an incognito
// context's pages close first.
+ (void)releaseBrowsersForQuit;
// The open web contents, closed with the context.
@property(readonly) NSHashTable<ECWebContents*>* webContents;
// The open autocompletes, closed with the context.
@property(readonly) NSHashTable<ECAutocomplete*>* autocompletes;
@end

@interface ECAutocomplete ()
- (void)close;
@end

// Reports the context's extension changes to its extensionsDelegate.
void ObserveExtensions(ECBrowserContext* context);

// Has extension installs ask the shell and chrome.tabs read its windows.
void SetUpExtensions();

NS_ASSUME_NONNULL_END

#endif  // ENGINE_CORE_EC_BROWSER_CONTEXT_PRIVATE_H_
