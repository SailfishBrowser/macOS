# EngineCore

`EngineCore.framework` is Chromium's browser process, built from our fork of
Chromium `159.0.8154.34` (`CHROMIUM_VERSION`), with a small Objective-C bridge
(`src/EngineCore.h`) that the Swift shell calls.

## The cut: a `//chrome` embedder with its own browser windows

We build Chrome's own framework target (`//chrome:chrome_framework`), renamed to
`EngineCore`, with the bridge (`//engine_core`) linked in. The browser process
runs Chrome's full startup (`ChromeMain`, `ChromeMainDelegate`,
`ChromeBrowserMainParts`, `ProfileManager`, prefs, the extension system) and is
started with `--no-startup-window`, so Chrome opens no window of its own.

Each shell window (`ECWindow`: a space, a Little Sailfish window, a window
Chrome opens for a page) owns a Chrome `Browser` whose `BrowserWindow` is
EngineCore's `EngineBrowserWindow` (`src/ec_browser_window.mm`), made through
an embedder factory (patches/0021). It has no Views: its geometry is the
`NSWindow` showing its active tab, and every method that would show Chrome UI
does nothing. Each page is a `tabs::TabModel` in its browser's tab strip, so
Chrome's `TabFeatures` and `BrowserWindowFeatures` run as in Chrome. A page in
no shell window is a tab of its context's hidden `Browser`, which is never
shown and which extensions never see (patches/0030). DevTools windows stay
Chrome's.

```
ECBrowserContext ── hidden ECWindow ── Browser (pages in no shell window)
ECWindow ── Browser (TYPE_NORMAL, or a Chrome-opened TYPE_POPUP)
              ├ BrowserWindow = EngineBrowserWindow (AppKit only)
              ├ BrowserWindowFeatures (Chrome's) + EngineWindowFeatures
              ├ BrowserWebContentsDelegate = every tab's WebContentsDelegate
              └ TabStripModel ── TabModel ── WebContents ── ECWebContents
```

Chrome's UI is kept off by three mechanisms: the window has no Views, so
every Views-only feature is skipped by Chrome's own checks; the window's
methods that would show Chrome UI do nothing and it gives tabs no web-modal
dialog host; and features with a switch are switched off (`ec_engine.mm`).
Every browser is created with `omit_from_session_restore`, and Chrome's
session and tab restore services are off (patches/0027): the shell keeps its
own sessions.

The alternative was a `content/`-based embedder in the style of `content_shell`
plus `//extensions` (as in `extensions/shell`). That means writing our own
`ContentMainDelegate`, `ContentBrowserClient`, `BrowserMainParts`,
`BrowserContext`, `ExtensionsBrowserClient` and renderer clients, and it still
leaves out what lives in `//chrome`: Chrome Web Store installs
(`WebstoreInstaller`, `CrxInstaller`), most `chrome.*` extension APIs, history,
password manager, omnibox autocomplete and downloads UI services. Phase 5 needs
those, so the `//chrome` cut is both less code now (a few hundred lines plus
small patches) and the only one that keeps Chrome extensions in reach.

The cost: Chrome's UI code is still linked (its Views are never
instantiated), so the framework is the size of Chrome's. Removing it from the link would need deep
patching of `//chrome/browser` and is not worth it.

Upstream changes (`patches/`):
1. Rename `Chromium Framework.framework` to `EngineCore.framework` (GN name,
   `kFrameworkName`, the helper and app loader paths, and the install names
   of `libaperitif.dylib` and the web app shortcut copier).
2. Link `//engine_core` into the framework and publish `Headers/` and
   `Modules/` so Swift can `import EngineCore`.
4. Return no permission prompt for a web contents without a browser window
   (Chrome's Views bubble crashes without one). EngineCore's tabs replace the
   prompt factory, so this covers only pages in no browser.
5. Make the default extension install dialog replaceable, so installs ask
   the shell instead of showing Chrome's Views dialog.
7. Let the bridge add navigation throttles after Chrome's, for links to
   other sites (see Page UI).
8. Start the macOS notification service when a page first shows a
   notification, not at launch, so macOS asks for notification permission
   then. Chrome's `NotificationDispatcherMojo` constructor forces the service
   on at startup (crbug.com/40149365): a hook on the Mac caught
   `MacNotificationProviderImpl::BindNotificationService` at launch in the app
   and in "Chromium Helper (Alerts)", and usernoted asked for permission at
   that first connection, once for every new bundle id.
9. Keep the key for saved passwords and cookies in a keychain item named
   for this app, not the shared "Chromium Safe Storage", so differently
   signed builds stop asking for it at every launch; the key of an existing
   Chromium item is carried over once.
10. Cancel a passkey (WebAuthn) request that reaches a dialog step without a
    web-modal dialog host, so the page gets NotAllowedError instead of
    crashing the browser.
11. Present macOS's passkey sheet on the tab's own window, which has no
    views widget.
12. Replace the "Open <app>?" external protocol dialog with a callback that
    asks the embedder (see Page UI).
13. Run EngineCore's main-world scripts and message objects in every frame,
    through `components/js_injection` (see Main-world scripts).
15. Hand a local save card offer to the embedder through a callback in place
    of Chrome's save card bubble (see Page UI).
16. Offer no "Save card for faster checkout" entry without a web-modal
    dialog host, since its dialog needs one.
18. Register "Save security codes" off by default.
19. Hide user-installed fonts from pages with `--hide-user-installed-fonts`
    (see User-installed fonts).
20. Hand a passkey request that has no dialog host to macOS's passkey sheet
    when iCloud Keychain is available.
21. Let the embedder create browser windows: `CreateBrowserWindow` asks an
    embedder factory first, which makes every window but DevTools an
    `EngineBrowserWindow`.
22. Let the embedder add browser window features: one embedder object per
    window, EngineCore's `SidePanelUI` for a window with no side panel.
23. Give toasts only to windows that can show them (a Views or WebUI
    window).
24. Let the browser window handle a tab's context menu (the shell's menu).
25. Tell the browser window about a hovered link.
26. Let the embedder present a tab's JavaScript dialogs (a
    `TabModalDialogManagerDelegate` factory in `TabFeatures`), ask a tab's
    leave-page questions per tab and keep a hidden tab's dialog.
27. Let the embedder turn off the session and tab restore services.
28. Let the browser window answer repost and hung-page prompts, whose
    Chrome dialogs are web-modal.
29. Let the browser window open a tab's links that want a new tab or window
    (the shell's new windows), and prepare a page a script opens before it
    navigates.
30. Let a browser window stay out of extension APIs (the hidden window).
31. Let the embedder ask for HTTP credentials (a `LoginHandler` factory).
32. Show no Views dialog or bubble in a window without a dialog host:
    Payment Request, device choosers and Bluetooth pairing, the safety tip
    and suspicious-site bubbles, File System Access prompts, the password
    account chooser and leak warning, the client certificate selector,
    FedCM, digital credentials and web app install dialogs each end their
    request as they do when they cannot show.

Patches 3 (tab helpers, removed from Chrome in 158), 6 (upstream in 159), 14
and 17 (Chrome's own code works through the window's `Browser`) are gone.

## Tabs

Every `ECWebContents` is a tab, so Chrome's `TabFeatures` attach its tab
helpers: session and favicon drivers, autofill and password manager clients,
extension tab helpers (content scripts, `webNavigation`), find, permissions,
translate, history, site engagement and the rest. A new web contents is a
background tab of its context's hidden window until the shell puts it in an
`ECWindow` (`tabs`), which moves the tab between strips as a drag between
Chrome's windows does, and a tab the shell leaves out moves back to the hidden
window. An incognito web contents gets no `HistoryTabHelper`, so it records
nothing. Memory pressure discards no tab (each is not auto-discardable), as a
discard would replace the web contents the shell shows.

The strip follows the shell: its order and active tab are the shell's. A tab
strip may not change while it tells its observers of a change, so a call the
shell makes from a delegate callback inside one (`tabs`, `activeTab`, `close`)
is applied on a later task. When Chrome selects another tab itself (one it
opened, the opener of a closed tab), the shell's choice is restored on a later
task unless the shell chose that tab meanwhile.

The helpers' Views UI finds no Views in EngineCore's windows and shows
nothing. The bridge hands the page UI below to the shell instead; the
password save and translate bubbles still do not appear.

## Page UI

Chrome keeps the logic and the bridge replaces only the presentation. The
`ECWebContentsDelegate` methods are optional; without one the request is
denied or cancelled (permissions stay pending, Chrome's context menu shows).

- Permissions: the `PermissionRequestManager` tab helper queues, groups and
  decides requests; the bridge swaps its prompt factory
  (`set_view_factory_for_testing`, its only seam) for one that asks the
  shell. Allow and deny persist as content settings, as Chrome's bubble does.
- JavaScript dialogs: a tab's `TabModalDialogManager` asks the bridge's
  delegate (patches/0026), which asks the shell for every alert, confirm,
  prompt and leave-page question, a background tab's too. Each tab asks its
  own leave-page questions, so one left unanswered holds back no other tab,
  and a dialog stays open while its tab is hidden (a tab or space switch)
  until the user answers it. Chrome withdraws a dialog when its page
  navigates, and the shell hears of it through
  `webContentsDidDismissJavaScriptDialog:`. Answers reach Chrome on a later
  task, so the shell may answer at once. The dialogs of pages outside tabs
  are Chrome's app-modal dialogs, whose view factory the bridge replaces: a
  wrapped web contents asks the shell, any other gets Chrome's own dialog.
- HTTP sign-in: a Basic or Digest challenge from a server or proxy asks the
  shell for a name and password (patches/0031,
  `webContents:requestsCredentialForHost:completionHandler:`); a nil name
  cancels and the page shows the server's response. Chrome withdraws the
  request when the page goes away or another tab answers the same
  challenge, through `webContentsDidDismissCredentialRequest:`.
- Chrome's other dialogs and bubbles: the browser window gives its tabs no
  host for Chrome's web-modal dialogs, so each page-reachable feature that
  would show one ends its request as it does when it cannot show
  (patches/0032): `PaymentRequest.show()` rejects, a WebUSB, WebHID, Web
  Serial or Web Bluetooth device request finds no device, a File System
  Access permission is not granted, a saved-password `credentials.get()`
  resolves with none, a client certificate request continues without one,
  and FedCM, digital credential and web app install requests fail. The
  lookalike-site safety tip and the password leak warning are not shown.
- File chooser: Chrome's `FileSelectHelper` shows macOS's open panel as a
  sheet on the page's window.
- Lifecycle: `initWithBrowserContext:` returns nil once the context is
  closed or quitting has begun. `close` detaches the bridge's observers and
  deletes the tab (`DetachAndDeleteWebContentsAt`), running no unload
  handlers and writing
  no recently closed entry; a web contents released without `close` closes
  in `dealloc`, the accessors of a closed one return nil, empty or NO, and
  its view stays, detached. A page Chrome made (window.open()) is kept by its
  web contents until it closes.
- Closing: Chrome closes a tab itself on `window.close()`, an extension's
  request through Chrome, and a download from a new tab that has committed
  nothing (a tab that only downloaded; the context closes such a tab when it
  is its window's only one, which Chrome's `DownloadUIController` leaves).
  Unload handlers run as in Chrome, and the shell hears of the close
  afterwards through `webContentsDidClose:`.
- Find in page: `FindTabHelper` runs the find session and the bridge reports
  its results. `findString:` is the find field's path: a changed string
  starts a new search from the current match, an unchanged one keeps the
  active match (`FindTabHelper` would find the next) and an empty one
  clears the search; `findString:forward:` moves between matches.
  `scrollSelectionIntoView` reveals the selection from an isolated world in
  the focused frame, as Blink has no browser-side call for it.
- Context menu: the browser window passes a right click to the shell
  (patches/0024), which builds its own menu from an `ECContextMenu`, the
  click's link, image, selection and edit state. Its commands are Chrome's
  context menu commands on the frame clicked: save link or image (Chrome's
  download prompt), copy image, inspect (`DevToolsWindow`, in its own
  window), look up, writing direction and copy link to highlight (Blink's
  text fragment generator). Page commands are on `ECWebContents`: save page,
  print (the system dialog; a page's `window.print()` opens it too, as
  print preview is off with `--disable-print-preview`), translate
  (`TranslateManager`, as the menu item does), undo, redo and paste and
  match style. Opening a link in a new tab is the shell's own new tab.
- New windows: a link with a target or a modified click asks the shell with
  Chrome's disposition (foreground or background tab, window for a ⇧-click,
  popup) through the browser window (patches/0029), so the shell's own tab
  carries the throttles and scripts from its first navigation. A script's
  `window.open()` page keeps its opener: Chrome makes it, the bridge wraps it
  before it navigates with the opener's delegate, scripts and message
  objects, and Chrome places it as a tab of the same window or in a popup
  window of its own (`browserContext:didOpenWindow:popup:`). The shell takes
  it in through `window:didAddTab:atIndex:active:`. Chrome's popup blocker
  drops popups opened without a user gesture. With
  `opensLinksToOtherSitesInNewWindow`, a
  throttle (patches/0007) cancels a link click to another registrable
  domain and asks for a new window instead, so the shell can open such links
  in Peek from a pinned tab. `webContents:requestsNewWindowWithURL:disposition:modifierFlags:`
  adds the modifier keys of the last click or key press in the page when it
  was within the past second (from `DidGetUserInteraction`), 0 otherwise.
- Navigation: `backEntries` and `forwardEntries` list the entries around
  the current one (the pending one during a history navigation, as
  Chrome's `BackForwardMenuModel`), nearest first, each with its index for
  `goToEntry:` (`GoToIndex`) and its offset for display; `loadProgress` and
  `webContents:didChangeLoadProgress:` are `WebContents::GetLoadProgress`.
- Element full screen: Chrome's `FullscreenController` decides, and the
  browser window is its `ExclusiveAccessContext`: the window is full screen
  from `EnterFullscreen` to `ExitFullscreen`, and tells the controller the
  transition ended once the call returns, when the shell hears of the enter,
  with the requesting frame's origin, or of the exit, and fills the screen
  with the view meanwhile. Esc leaves through Chrome's
  `ExclusiveAccessManager`, and no exit bubble shows. Pointer lock and
  keyboard lock are granted by Chrome's controllers, with no bubble.
  `exitFullscreenResizingView:`
  is `WebContents::ExitFullscreen`: a shown page leaves with the resize the
  shell makes as it restores its layout, as Chrome's windows do, so it lays
  out once; a hidden one is told at once. Content also exits on a
  navigation, and drops
  full screen for security (`ForSecurityDropFullscreen`) through
  `GetFullscreenState`. Without the delegate method requests are refused
  (the window offers no tab for exclusive access).
- Shortcuts: a key press goes to the page first and to `NSApp.mainMenu` if
  the page leaves it (the browser window's `HandleKeyboardEvent`), unless
  the delegate reserves it (`webContents:reservesKeyEquivalent:`, the
  window's `PreHandleKeyboardEvent`), in
  which case the menu performs it before the renderer sees it, as Chrome's
  tab and window shortcuts, so a busy page cannot hold it.
- Zoom: `zoomPercent` and `webContentsDidChangeZoom:` read Chrome's
  `ZoomController`, so a tab's zoom follows the site's as in Chrome.
- Session restore: `sessionState` serializes the navigation entries with
  `ContentSerializedNavigationBuilder` and `SerializedNavigationEntry`
  pickles, as Chrome's session service does; `restoreSessionState:` feeds
  them to `NavigationController::Restore` on a fresh web contents, which
  loads on `loadIfNeeded`.
- Developer tools: `reloadBypassingCache`, and `showConsole` and
  `inspectElement`, which open Chrome's `DevToolsWindow` as ⌥⌘J and ⇧⌘C do.
- Site info: the security level (`chrome_security_state`), the permissions
  the user allowed or blocked for the site (content settings, which the
  shell can change), a snapshot of the visible page, audio state and mute,
  the selected text and the hovered link (patches/0025). Page state reaches
  `webContentsDidUpdate:` from the web contents' observers (title, URL,
  loading, history, sound, security state, a crashed renderer) and from the
  favicon driver.
- Prompts Chrome shows web-modal: a reload that would resend a form is
  cancelled, a page that stops responding shows nothing (patches/0028), and
  `getDisplayMedia()` is refused (`prefs::kScreenCaptureAllowed` off), as
  content's defaults did. Camera and microphone requests reach the shell's
  permission prompt.
- Picture in Picture: Chrome's automatic Picture in Picture is off, both its
  browser-initiated features and, through each context's default content
  setting (Block), a site's own `enterpictureinpicture` request, since Chrome
  would show its prompt in that window. The shell's mini player still puts a
  video in Picture in Picture through `MediaSession`.
- Downloads: Chrome's `DownloadManager` and its delegate choose the path
  (`~/Downloads`) and the context reports every download to its
  `downloadDelegate`. Chrome's download bubble sets incognito profiles to
  ask where to save; the bridge turns that back off.
- Extension installs: the Chrome Web Store's `webstorePrivate` flow runs
  as in Chrome. Its install dialog asks the web contents' delegate with the
  extension's name, icon and permission warnings (patches/0005), and
  Chrome's post-install UI is off (`ExtensionInstallUI`'s only switch).
- Opening other apps: a link to another app's URL scheme (an OAuth sign-in
  handing back to a desktop app) asks the shell with the app's name and the
  site that asked, and launches it once allowed (patches/0012). Chrome's
  "Open app?" dialog is web-modal and our tabs have no host for one, so it
  crashed. Without the delegate method the app is not opened.
- Cards: a submitted form holding a new card makes Chrome offer to keep it
  on this Mac, and the bridge hands the offer to the shell with the card's
  network and last four digits (patches/0015), in place of Chrome's save
  card bubble, which the browser window's `EngineAutofillBubbleHandler`
  never shows. The shell answers
  Save, Decline or Ignore, which Chrome receives as accepted, declined or
  nothing at all. Offers Chrome would show only as an icon and offers from a
  page that is not secure are dropped unanswered. The dropdown's "Save card
  for faster checkout" entry, whose dialog crashed without a tab, is not
  offered (patches/0016), "Manage Payment Methods..." opens the Payments
  settings page, which Chrome places in a window and the shell adopts as a
  tab (`window:didAddTab:`), and security codes are kept
  only once the user turns on "Save security codes" (patches/0018).
- Built-in extensions: `loadBuiltInExtensionAtPath:` registers an unpacked
  extension with the profile's `ComponentLoader` (`AddOrReplace`, the one
  entry that skips the component allowlist), so it loads for the session, in
  incognito too, and is spared by `ManifestV2Handler`, which disables every
  Manifest V2 extension but component ones. The shell bundles uBlock Origin
  this way. Its manifest needs a "key", which gives a stable ID.

The engine starts Chrome with `--disable-field-trial-config`. Non-official
builds otherwise enable the experiments in
`testing/variations/fieldtrial_testing_config.json`, including
OmniboxEverywhere, which adds a menu bar status item.
That config also migrated existing profiles' search engines
(PrepopulatedEnginesMigration), which cannot be undone, so the engine keeps
that migration enabled; Chrome fails on such a profile without it. Chrome
honors only the last `--enable-features`, so add features to that switch.

## Autocomplete

`ECAutocomplete` runs Chrome's omnibox `AutocompleteController` with
`ChromeAutocompleteProviderClient` and the providers of Chrome's desktop
omnibox (`AutocompleteClassifier::DefaultOmniboxProviders()`): the input as
a URL or search, history, bookmarks, shortcuts, search suggestions and the
rest. It reports each update of the ranked matches with the match's text,
description, destination URL, a coarse type and whether it may be the
default, leaving out matches without a valid destination. The shell loads
the destination URL with `loadURL:` (a typed visit, which history ranks) and
calls `didSelectMatch:`, which adds the text to the shortcuts database as
Chrome's omnibox does; incognito keeps none. There are no open-tab matches: Chrome finds those in its tab strips (`TabMatcherDesktop`).
An autocomplete closes with its context.

A match also carries its inline completion (the default match's rest of the
URL, e.g. "ipedia.org" for "wik") and its `associated_keyword`, Chrome's Tab
to search hint, with the engine's name. Only engines Chrome may use as
keywords get one: the prepopulated ones (Bing, DuckDuckGo, ...), those the
user activated and the site searches Chrome found on visited
pages (Wikipedia, from its OpenSearch description or a search there).
Chrome keeps those inactive until the user activates them; a regular
context activates them as Chrome adds them, for the session only, so they
stay replaceable: activating them for good would stop a page's OpenSearch
description from replacing the engine Chrome made from its search form.
`startWithText:keyword:` is Chrome's keyword mode:
it queries "<keyword> <text>" with the input in keyword mode, so the matches
search that site. `faviconForPageURL:` gets a page's 16 pt favicon from
`FaviconService`, as Chrome's omnibox does for its matches.

## History import

Chrome 159 has no importer for other Chromium browsers or Safari's
History.db on the Mac (`chrome/utility/importer` keeps Firefox and Windows
browsers; `user_data_importer` reads Safari's export archive). The shell
reads the other browser's database (SQLite3 in Swift, testable without the
engine) and `importHistory:` writes the pages through `HistoryService`'s
`AddPagesWithDetails`, as Chrome's importers do, with the source Chrome
gives imports from another browser (`SOURCE_OS_MIGRATION_IMPORTED`). Each
page keeps its title and visit and typed counts and gets one visit at its
last visit time; history drops pages older than 90 days, so the bridge
skips and does not count them.

## Search engine

Every regular context makes Google its default search engine once its
`TemplateURLService` has loaded: the profile's own entry from Chrome's
prepopulated engines, or one added from the built-in data if its region's
list leaves Google out. This also replaces DuckDuckGo, which earlier builds
made the default. Google's search and suggest URLs need no API keys.
Incognito contexts use their profile's engines.

## Secure connections

`httpsOnlyModeEnabled` reads and writes the profile's
`prefs::kHttpsOnlyModeEnabled`, Chrome's "Always use secure connections"
(strict HTTPS-First Mode), which an incognito context reads from its profile.

## Extensions

Chrome's extension system runs unchanged: installs, updates, content
scripts, service workers, `webNavigation` and the rest. The bridge adds:

- Management on `ECBrowserContext`: `extensions` (an incognito context
  lists those allowed in incognito), enable, disable and uninstall through
  `ExtensionRegistrar`, and change reports to `extensionsDelegate`.
- Toolbar actions: `actionForExtension:inWebContents:` reads the
  `ExtensionAction` for the tab, with its icon from
  `ExtensionActionIconFactory` (converted on every call, as the default
  icon is blank until its images load); `ExtensionActionDispatcher` and the
  factory report changes. `runActionForExtension:inWebContents:` runs it through the tab's
  `ExtensionActionRunner` as a toolbar click does (granting activeTab). A
  popup is an `ExtensionViewHost` of type popup, as Chrome's, with the
  bridge as its `ExtensionView`: it enables auto-resize and reports sizes,
  and `window.close()` closes it. The shell shows its view in a popover.
  Side panel actions do nothing.
- Windows and tabs. Each `ECWindow` is a Chrome browser, so `chrome.tabs`
  and `chrome.windows` read its tab strip, whose order and active tab are the
  shell's, through Chrome's own functions, and `TabsEventRouter` and
  `WindowsEventRouter` send their events (`tabs.onCreated`, `onUpdated`,
  `onActivated`, `onMoved`, `onAttached`, `onDetached`, `onRemoved`,
  `windows.onCreated`, `onRemoved`, `onFocusChanged`) as the shell changes
  them. The context's hidden window is never seen (patches/0030): a tab
  moving into it is detached, and one moving out of it attached. Nor is a
  window made with `initWithBrowserContext:visibleToExtensions:NO`, which
  is never an extension's current window either. The
  functions that would change the shell's windows are replaced
  (`ExtensionFunctionRegistry` keeps the last registration): `tabs.create`,
  `update` (URL, active) and `remove` ask the window's delegate, and
  `tabs.move`, `group`, `ungroup`, `highlight`, `duplicate` and `discard`,
  and `windows.create`, `update` and `remove` answer that they are not
  supported. `captureVisibleTab` takes the window's active tab. Not
  supported either: pinning, groups and `chrome.sessions` (the session
  services are off).

## WebKit tabs

The shell can show some pages in a `WKWebView` instead of Chromium. These
calls let it move a user's navigation between the engines and share the
profile's data with WebKit pages. None needs an upstream patch, and none
changes what an existing call does.

- Handoff: a second throttle beside the other-site one (patches/0007),
  registered after it so Peek keeps priority, asks the delegate's
  `webContents:shouldHandOffNavigation:` in `WillStartRequest` and returns
  `CANCEL_AND_IGNORE` on YES. It attaches only when the delegate implements
  the method, to a primary main frame, cross-document http or https
  navigation the user started: one without a reload type, history step or
  restore type that is browser-initiated or carries a user gesture. It does
  not override `WillRedirectRequest`, so redirects stay. The request carries
  the URL, the method, a POST's bytes from `GetPostData()` (file and data
  pipe elements dropped) with its `Content-Type`, and `GetReferrer()` as
  `Referer`.
- `loadRequest:` loads through `LoadURLParams` as a browser-initiated
  `PAGE_TRANSITION_LINK`, with the `Referer` header as the referrer and, for
  a POST, the body as `post_data` with `LOAD_TYPE_HTTP_POST` and its
  `Content-Type` in `extra_headers`, as Chrome's own POST loads pass it.
- `webContents:didCommitNavigationIsHistory:` is sent from
  `DidFinishNavigation` for a committed primary main frame, cross-document
  navigation, with `NavigationHandle::IsHistory()`.
- `ECEngine.registrableDomainForHost:` is
  `registry_controlled_domains::GetDomainAndRegistry` with private
  registries, or the host when it has none.
- Cookies use the default storage partition's
  `network::mojom::CookieManager`. `cookiesForDomains:` filters
  `GetAllCookies` to unpartitioned, unexpired cookies at or under the
  domains. `deleteCookies:` deletes the stored cookies with each name,
  domain and path through `DeleteCanonicalCookie`, which deletes only a
  cookie whose value is unchanged, so it passes the stored cookie rather
  than the shell's. While `observedCookieDomains` is non-empty, an
  `AddGlobalChangeListener` listener, bound again if the network service
  restarts, reports changes under those domains to `cookieDelegate`: the
  three insert causes as set, the removal causes as removed, and neither the
  `OVERWRITE` half of an overwrite nor a partitioned cookie.
- Logins: `loginsForURL:` reads `PasswordStoreInterface::GetLogins` with
  the `PasswordFormDigest` of an HTML form at the URL's origin and keeps the
  exact signon-realm matches, most recently used first, then the
  `MatchType::kPSL` matches with `exactMatch` NO; blocklisted and federated
  entries are dropped. `addLoginForURL:username:password:` reads the same
  logins and calls `UpdateLogin` with the new password for a login of that
  realm and username, or `AddLogin` with a form-submission login for the
  page's URL without query, fragment or credentials.
- History: `addVisitToURL:title:` calls `HistoryService::AddPage` with
  `SOURCE_BROWSED` and then `SetPageTitle`, and
  `setFavicon:iconURL:forPageURL:` writes the image's PNG bytes with
  `FaviconService::MergeFavicon` as `kFavicon` at its pixel size, which
  replaces the bitmap of that size and keeps the others. An incognito
  context does neither.
- Site settings: `permissionsForOrigin:` and
  `setPermission:allowed:forOrigin:` share the content-settings code of
  `sitePermissions` and `setSitePermission:allowed:`, for an origin instead
  of the page's URL. `zoomPercentForHost:` and `setZoomPercent:forHost:`
  read and write the profile's `HostZoomMap` level for the host, converted
  as `ZoomController::GetZoomPercent` converts it; the default percentage
  clears the host's level.
- `webContentsDidPresentFirstFrame:` lets the shell keep the page it
  replaces on screen until a Chromium page has drawn. It is sent from
  `DidFirstVisuallyNonEmptyPaint`, which Blink reports from the presentation
  feedback of the primary page's first frame with content, and, when
  `OnVisibilityChanged` turns `VISIBLE` after that paint, once a one-pixel
  `CopyFromSurface` has completed. Showing the view gives it a new
  compositor and a new surface id; the copy request marks the page's surface
  damaged and is taken only when the display draws that id or a newer one,
  so it completes on the first frame that draws the page.

## Main-world scripts

`addDocumentStartScript:` runs a script in the main world of every frame
before the page's own scripts, and `addMessageObjectNamed:` adds an object
whose `postMessage(string)` reaches the delegate's
`webContents:didReceiveMessage:fromObject:origin:mainFrame:`. Both use
`components/js_injection`, as Android WebView does, and apply from the next
navigation on.

- Browser side: each `ECWebContents` makes one
  `js_injection::JsCommunicationHost` on first use and destroys it before
  its web contents. Scripts go to `AddPersistentJavaScript` at
  `kDocumentStart` and objects to `AddWebMessageHostFactory`, both in world
  `ISOLATED_WORLD_ID_GLOBAL` for the origin rule `*`. The host reaches each
  frame through its remote associated interfaces and hands the renderer the
  message remotes itself, so no binder is registered.
- Renderer side (patches/0013): `ChromeContentRendererClient` makes a
  `js_injection::JsCommunication` in `RenderFrameCreated` and runs its
  document-start scripts first in `RunScriptsAtDocumentStart`, before the
  extension scripts, which run only if the frame outlived ours. Every
  Chromium renderer frame carries the observer, but without a host it holds
  no scripts or objects.
- Messages: a frame's host is made on its first message, with the frame's
  origin and whether it is the main frame. js_injection names opaque and
  local origins `null`, which reaches the delegate as a nil origin. String
  messages are posted to the main queue and dropped if the web contents
  closed meanwhile; other payloads are dropped.

## User-installed fonts

With the renderer switch `--hide-user-installed-fonts` (patches/0019),
Blink's Mac font cache refuses a font that CoreText marks with its private
`kCTFontUserInstalledAttribute`, the attribute WebKit reads to hide such
fonts in Safari, so pages see only the fonts macOS ships and cannot list the
user's own by measuring text. Chrome copies the switch from the browser's
command line to each renderer; the host app passes it at launch while
fingerprinting protection is on. The rest of that protection is the host
app's main-world script (see Main-world scripts), since Chromium 159 has no
fingerprinting protection left to turn on.

## How the host app hands control to Chromium

- On macOS the browser process owns the main thread, which is Chromium's UI
  thread. Its `NSApplication` must be `BrowserCrApplication`
  (`chrome/browser/chrome_browser_application_mac.h`), a subclass of
  `CrApplication` that implements `CrAppProtocol` and `CrAppControlProtocol`
  (`base/message_loop/message_pump_apple.h`, `base/mac/scoped_sending_event.h`).
  `ChromeMainDelegate::PreBrowserMain` creates it and `CHECK`s that nothing
  created `NSApp` earlier.
- So the host's `main` must not use `NSApplicationMain`, `@main` / SwiftUI
  `App`, or touch `NSApp`. It calls
  `ECEngine.start(withArguments: CommandLine.arguments)`, which runs
  `ChromeMain` and never returns. Chromium runs the event loop through
  `MessagePumpNSApplication`, which calls `[NSApp run]`.
- Chrome's `AppController` is the `NSApp` delegate and Chrome's main menu is
  installed. The shell observes notifications instead of being the app
  delegate, and may replace `NSApp.mainMenu` once launching has finished.
  The engine keeps Chrome's bookmark and history menu bridges unbound (they
  `CHECK` for Chrome's menu items) and sends the shortcuts a page leaves
  unhandled, and those the delegate reserves, to `NSApp.mainMenu`; the web
  view otherwise takes every ⌘ key.
- Chrome opens no browser window of its own. On
  `NSApplicationWillFinishLaunchingNotification` the engine changes the
  delegate's class to `ECAppController`, an `AppController` subclass
  (`src/ec_engine.mm`; no upstream patch). It posts
  `ECEngineOpenURLsNotification` for URLs from other apps or Handoff and
  `ECEngineReopenNotification` for Dock icon clicks, and shows
  `ECEngine.dockMenu` (nil by default) instead of Chrome's Dock menu. URLs opened at launch arrive before
  `NSApplicationDidFinishLaunchingNotification`, so register first and queue
  them until a context has loaded. A second launch with the same user data
  dir is silent because of `--no-startup-window`.
- The engine is ready when `NSApplicationDidFinishLaunchingNotification` is
  posted (after `ProfileManager` and the rest of browser startup). Register
  for it before calling `start`, then create contexts and web contents.
- Every bridge call happens on the main thread. Delegate callbacks arrive on it.
- Quitting closes no page through Chrome: as Chrome starts closing its
  browsers, the engine destroys its own, keeping their pages alive without
  a tab until the shell closes them on `NSApplicationWillTerminateNotification`
  (after saving their `sessionState`), so no unload handler runs. Incognito
  pages close first, so their profile outlives them. ⌘Q quits at once:
  Chrome's hold-to-quit panel is off (`browser.confirm_to_quit`), and the
  shell asks before quitting itself.

## Host app requirements

- Embed the framework at
  `Contents/Frameworks/EngineCore.framework/Versions/159.0.8154.34/` (the
  versioned layout Chrome resolves paths against). Helpers, resources and
  libraries stay inside the framework.
- `Info.plist`: a `CFBundleIdentifier`, `CFBundleDevelopmentRegion` `en`, and
  `LSEnvironment` `MallocNanoZone=0` (PartitionAlloc). See `host/Info.plist`.
- Pass `--user-data-dir=<dir>`. `ECBrowserContext.load(withPath:completion:)`
  takes a profile directory inside it (for example `<dir>/Default`). It is
  asynchronous because Chrome forbids blocking file IO on the UI thread, which
  synchronous profile creation needs.
- `offTheRecordContext` is the profile's primary incognito profile, the one
  Chrome's incognito windows and extensions' incognito mode use.
  `ECBrowserContext.close()` closes the context's web contents first.

`host/main.swift` is the minimal host used to verify the framework. It
replaces the main menu (⌘R reloads, ⌘Q quits), opens Wikipedia in the
profile and GitHub in its incognito context, each in a window titled with the
page's title and favicon, and opens URLs from other apps and Dock reopens in
new windows. A third window opens example.com and drives the page UI:
it runs script as `javascript:` URLs (as bookmarklets do) and right-clicks
with posted events, answers every request itself (allow, accept, copy the
selection, stay on the page) and prints what the delegates
saw, while the page logs what it got. With `--snapshot=<dir>` it writes each
window to `<dir>/regular.png` and `<dir>/incognito.png` once its page and
favicon have loaded and the third to `<dir>/content-ui.png` after the run,
then closes the windows and contexts and quits. The incognito window
downloads too, which must not ask where to save.

With `--extensions` (and its own user data dir) the host keeps one shell
window as an `ECWindow` and installs Dark Reader and OneTab by pressing Add
to Chrome on their Web Store pages, allowing the install prompts. It
checks Dark Reader's content script on example.com (the page reports it
in its title), opens Dark Reader's popup in a window sized to it, runs
OneTab's action (which queries the window's tabs, opens its own tab and
closes the others), then disables and enables Dark Reader and uninstalls
OneTab. It writes `darkreader.png`, `popup.png` and `onetab.png`.

With `--autocomplete` (and its own user data dir) the host visits
www.wikipedia.org, searches "Rust" there, visits example.com and
rust-lang.org without a window, prints the matches for "wik" (Wikipedia
from history first, inline "ipedia.org", with the "Wikipedia (en)" keyword
hint), "bing.com" (with the Bing keyword hint), "rust" in Bing's and in
Wikipedia's keyword mode (Bing and Wikipedia searches) and "rust language"
(the Google search and its suggestions),
opening the first one of each as the shell would and saving its favicon,
when history has one, to `<dir>/favicon-<text>.png` (`--snapshot=<dir>`, else `/tmp`), then quits.

## Verifying on a remote Mac

When a remote Mac's GUI session sits behind a locked screen, macOS reports every window
as occluded (Chrome then never paints, including the new renderer view after a
cross-site navigation), the login keychain prompts for the
shared `Chromium Safe Storage` item, and `screencapture` from SSH lacks Screen
Recording permission. The app cannot become active either, so a left click
only tries to activate it; the host right-clicks instead. Run the host with
test-only switches and let it capture its own window:

```
defaults write dev.harunkkhan.EngineHost ApplePersistenceIgnoreState -bool YES
open -n out/Engine/EngineHost.app --stdout /tmp/enginehost/out.log \
  --args --snapshot=/tmp/enginehost \
  --use-mock-keychain --disable-backgrounding-occluded-windows
```

## Scripts

Run from the laptop against a remote Mac build host (set `ENGINE_HOST`, e.g.
`user@host`): a Mac with ~150 GB free disk and the Chromium toolchain.

- `scripts/sync.sh`: rsync `engine/` to `~/engine`, copy `src/` to
  `~/chromium/src/engine_core`, apply `patches/` (skips applied ones).
- `scripts/build.sh`: in tmux session `engine`, `gn gen out/Engine` and
  `autoninja -C out/Engine chrome_framework`, then assemble
  `out/Engine/EngineHost.app`. Log: `~/chromium/engine-build.log`, ends with
  `ENGINE_BUILD_DONE`.
- `scripts/fetch.sh`: rsync `EngineCore.framework` and `EngineHost.app` to
  `engine/out/` (gitignored).
- `scripts/package-engine.sh`: on the build Mac, zip `EngineCore.framework`
  as `EngineCore-<version>-arm64.zip` and print its SHA-256. The zip is the
  asset of release `engine-<version>-<revision>` on github.com/SailfishBrowser/macOS,
  where `ENGINE_REVISION` counts rebuilds of one Chromium version, and
  the checksum goes in `ENGINE_SHA256`; `macOS/scripts/fetch-engine.sh`
  downloads and checks it (or, with `ENGINE_HOST` set, copies the build
  host's framework).
