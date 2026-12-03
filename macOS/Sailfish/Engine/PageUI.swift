import AppKit
@preconcurrency import EngineCore

extension Engine {
  // Chrome's permission keys: the site controls title, the prompt wording and an icon.
  static let permissions: [String: (title: String, ask: String, symbol: String)] = [
    "ambient_login": ("Automatic Sign-In", "Sign you in automatically", "person.badge.key.fill"),
    "ar_session": ("Augmented Reality", "Create a 3D map of your surroundings", "arkit"),
    "camera_pan_tilt_zoom": ("Camera Movement", "Move your camera", "video.fill"),
    "camera_stream": ("Camera", "Use your camera", "video.fill"),
    "captured_surface_control": ("Shared Tab Control", "Scroll and zoom shared tabs", "rectangle.on.rectangle"),
    "clipboard": ("Clipboard", "See text and images you copy", "doc.on.clipboard.fill"),
    "disk_quota": ("Storage", "Store more data on this device", "internaldrive.fill"),
    "file_system": ("File Editing", "Edit files on this device", "folder.fill"),
    "geolocation": ("Location", "Access your location", "location.fill"),
    "hand_tracking": ("Hand Tracking", "Track your hands", "hand.raised.fill"),
    "identity_provider": ("Identity Services", "Sign you in with an identity service", "person.crop.circle.fill"),
    "idle_detection": ("Idle Detection", "Know when you're using this device", "moon.fill"),
    "keyboard_lock": ("Keyboard", "Use your keyboard", "keyboard.fill"),
    "local_fonts": ("Fonts", "Use your computer's fonts", "textformat"),
    "local_network": ("Local Network", "Connect to devices on your local network", "network"),
    "loopback_network": ("Apps on This Device", "Connect to apps on this device", "laptopcomputer"),
    "mic_stream": ("Microphone", "Use your microphone", "mic.fill"),
    "midi_sysex": ("MIDI Devices", "Control and reprogram your MIDI devices", "pianokeys"),
    "multiple_downloads": ("Automatic Downloads", "Download multiple files", "arrow.down.circle.fill"),
    "nfc_device": ("NFC Devices", "Use NFC devices", "wave.3.right"),
    "notifications": ("Notifications", "Show notifications", "bell.fill"),
    "pointer_lock": ("Mouse Pointer", "Use your mouse pointer", "cursorarrow"),
    "protected_media_identifier": ("Protected Content", "Play protected content", "play.rectangle.fill"),
    "register_protocol_handler": ("Protocol Handlers", "Open links of a type", "link"),
    "sensors": ("Motion Sensors", "Use your motion sensors", "gyroscope"),
    "smart_card": ("Smart Cards", "Use your smart cards", "creditcard.fill"),
    "storage_access": ("Third-Party Cookies", "Use cookies and site data", "externaldrive.fill"),
    "top_level_storage_access": ("Third-Party Cookies", "Use cookies and site data", "externaldrive.fill"),
    "vr_session": ("Virtual Reality", "Use your virtual reality devices", "visionpro"),
    "web_app_installation": ("Web App Installation", "Install web apps", "app.badge.fill"),
    "web_printing": ("Printing", "Print", "printer.fill"),
    "window_management": ("Window Management", "Manage windows on all your displays", "macwindow.on.rectangle"),
  ]

  func webContents(
    _ contents: ECWebContents, requestsPermissions permissions: [String], forOrigin origin: URL,
    completionHandler: @escaping (Bool) -> Void
  ) {
    if defers(contents, {
      self.webContents(contents, requestsPermissions: permissions, forOrigin: origin, completionHandler: completionHandler)
    }) { return }
    guard let tab = tab(of: contents) else { return completionHandler(false) }
    permissionRequests[tab] = PermissionRequest(
      message: Self.permissionMessage(permissions, origin), isLocation: permissions == ["geolocation"]
    ) { [weak self] allowed in
      self?.permissionRequests[tab] = nil
      completionHandler(allowed)
    }
  }

  // Asks "Allow http://… to access your location?".
  static func permissionMessage(_ permissions: [String], _ origin: URL) -> String {
    let asks = permissions.map { name in
      let text = Self.permissions[name]?.ask ?? name
      return text.prefix(1).lowercased() + text.dropFirst()
    }
    let site = origin.absoluteString.hasSuffix("/") ? String(origin.absoluteString.dropLast()) : origin.absoluteString
    return "Allow \(site) to \(ListFormatter.localizedString(byJoining: asks))?"
  }

  // Shown as a dialog centered over the dimmed page.
  @objc(webContents:runJavaScriptDialog:message:defaultText:completionHandler:)
  func webContents(
    _ contents: ECWebContents, runJavaScriptDialog type: ECJavaScriptDialogType, message: String,
    defaultText: String, completionHandler: @escaping (Bool, String) -> Void
  ) {
    if defers(contents, {
      self.webContents(
        contents, runJavaScriptDialog: type, message: message, defaultText: defaultText,
        completionHandler: completionHandler)
    }) { return }
    guard let tab = tab(of: contents) else { return completionHandler(false, "") }
    let host = contents.url?.host().map { host in contents.url?.port.map { "\(host):\($0)" } ?? host }
    dialogs[tab] = PageDialog(
      type: type, title: type == .beforeUnload ? "Leave this page?" : "\(host ?? "This page") says",
      message: type == .beforeUnload ? "Changes you made may not be saved." : message, defaultText: defaultText
    ) { [weak self] accepted, text in
      self?.dialogs[tab] = nil
      completionHandler(accepted, text)
    }
  }

  // The engine withdrew the dialog (its page navigated or was hidden); its answer no longer counts.
  func webContentsDidDismissJavaScriptDialog(_ contents: ECWebContents) {
    guard let tab = tab(of: contents) else { return }
    dialogs[tab] = nil
  }

  // A Chromium page's HTTP Basic or Digest challenge, in the sheet a WebKit page's uses, asked once its page is shown
  // if it is still the tab's request then.
  @objc(webContents:requestsCredentialForHost:completionHandler:)
  func webContents(
    _ contents: ECWebContents, requestsCredentialForHost host: String,
    completionHandler: @escaping (String?, String?) -> Void
  ) {
    guard let tab = tab(of: contents) else { return completionHandler(nil, nil) }
    let request = UUID()
    credentialRequests[tab] = request
    askCredential(request, of: contents, tab: tab, host: host, completionHandler)
  }

  private func askCredential(
    _ request: UUID, of contents: ECWebContents, tab: UUID, host: String,
    _ completionHandler: @escaping (String?, String?) -> Void
  ) {
    if defers(contents, { self.askCredential(request, of: contents, tab: tab, host: host, completionHandler) }) {
      return
    }
    guard self.tab(of: contents) == tab, credentialRequests[tab] == request else { return }
    askCredential(for: tab, host: host) { completionHandler($0?.user, $0?.password) }
  }

  // The engine withdrew the challenge (the page went away, or another tab answered it): a request still waiting for
  // its page is dropped, and its sheet, waiting or shown, goes away.
  func webContentsDidDismissCredentialRequest(_ contents: ECWebContents) {
    guard let tab = tab(of: contents) else { return }
    credentialRequests[tab] = nil
    guard let sheet = credentialSheets.removeValue(forKey: tab) else { return }
    sheet.sheetParent?.endSheet(sheet, returnCode: .abort)
  }

  // A name and password for `host`, nil when cancelled.
  func askCredential(
    for tab: UUID, host: String, completion: @escaping ((user: String, password: String)?) -> Void
  ) {
    let name = NSTextField(frame: NSRect(x: 0, y: 30, width: 240, height: 22))
    name.placeholderString = "Name"
    let password = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
    password.placeholderString = "Password"
    let fields = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 52))
    fields.addSubview(name)
    fields.addSubview(password)
    let alert = NSAlert()
    alert.messageText = "Log in to \(host)"
    alert.accessoryView = fields
    alert.addButton(withTitle: "Log In")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = name
    credentialSheets[tab] = alert.window
    present(alert.window, for: tab, { [weak self] window, done in
      // A sheet that waited for its tab is shown only while it is still the tab's.
      guard self?.credentialSheets[tab] === alert.window else { return done(.abort) }
      alert.beginSheetModal(for: window, completionHandler: done)
    }) { [weak self] response in
      if self?.credentialSheets[tab] === alert.window {
        self?.credentialSheets[tab] = nil
      }
      completion(response == .alertFirstButtonReturn ? (name.stringValue, password.stringValue) : nil)
    }
  }

  // Shows `sheet` on the tab's window once the tab is on screen; a closed tab is answered with `.abort`.
  func present(
    _ sheet: NSWindow, for tab: UUID,
    _ begin: @escaping (NSWindow, @escaping (NSApplication.ModalResponse) -> Void) -> Void,
    completion: @escaping (NSApplication.ModalResponse) -> Void
  ) {
    guard let id = shownRecord(tab)?.id, let page = self.page(tab) else { return completion(.abort) }
    guard let window = page.view.window else {
      pendingSheets[id, default: []].append { [weak self] in
        self?.present(sheet, for: tab, begin, completion: completion)
      }
      return
    }
    sheets[tab, default: []].append(sheet)
    begin(window) { [weak self] response in
      self?.sheets[tab]?.removeAll { $0 === sheet }
      completion(response)
    }
  }

  func webContents(_ contents: ECWebContents, didFindMatches matches: Int, activeMatch: Int) {
    guard let tab = shownTab(of: contents) else { return }
    Self.continuation.yield(.found(tab: tab, matches: matches, activeMatch: activeMatch))
  }

  func webContentsDidChangeZoom(_ contents: ECWebContents) {
    guard let tab = shownTab(of: contents) else { return }
    Self.continuation.yield(.zoomChanged(tab: tab, percent: contents.zoomPercent))
  }

  @objc(webContents:requestsInstallOfExtensionNamed:icon:permissions:completionHandler:)
  func webContents(
    _ contents: ECWebContents, requestsInstallOfExtensionNamed name: String, icon: NSImage?, permissions: [String],
    completionHandler: @escaping (Bool) -> Void
  ) {
    if defers(contents, {
      self.webContents(
        contents, requestsInstallOfExtensionNamed: name, icon: icon, permissions: permissions,
        completionHandler: completionHandler)
    }) { return }
    guard let tab = tab(of: contents) else { return completionHandler(false) }
    let alert = NSAlert()
    alert.messageText = "Add “\(name)”?"
    alert.informativeText =
      permissions.isEmpty
      ? "It requires no special permissions." : "It can:\n" + permissions.map { "• " + $0 }.joined(separator: "\n")
    alert.icon = icon
    alert.addButton(withTitle: "Add Extension")
    alert.addButton(withTitle: "Cancel")
    present(alert.window, for: tab, { alert.beginSheetModal(for: $0, completionHandler: $1) }) {
      completionHandler($0 == .alertFirstButtonReturn)
    }
  }

  // A link to another app (an OAuth sign-in handing back to a desktop app), asked as Chrome asks, with Cancel as the default.
  @objc(webContents:requestsOpeningURL:inApplicationNamed:fromOrigin:completionHandler:)
  func webContents(
    _ contents: ECWebContents, requestsOpeningURL url: URL, inApplicationNamed appName: String, fromOrigin origin: URL?,
    completionHandler: @escaping (Bool) -> Void
  ) {
    askToOpen(contents, app: appName, from: origin, completion: completionHandler)
  }

  // Either engine's page.
  func askToOpen(_ page: AnyObject, app appName: String, from origin: URL?, completion: @escaping (Bool) -> Void) {
    if defers(page, { self.askToOpen(page, app: appName, from: origin, completion: completion) }) { return }
    guard let tab = owners[ObjectIdentifier(page)]?.tab else { return completion(false) }
    let alert = NSAlert()
    alert.messageText = "Open “\(appName)”?"
    alert.informativeText = "\(origin?.host() ?? "A website") wants to open this application."
    alert.addButton(withTitle: "Open \(appName)").keyEquivalent = ""
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
    present(alert.window, for: tab, { alert.beginSheetModal(for: $0, completionHandler: $1) }) {
      completion($0 == .alertFirstButtonReturn)
    }
  }

  func webContents(_ contents: ECWebContents, didUpdateTargetURL url: URL?) {
    guard let tab = shownTab(of: contents) else { return }
    // Written only on change, so repeated events do not invalidate the views reading it.
    guard hoveredLinks[tab] != url else { return }
    hoveredLinks[tab] = url
    if let url {
      warmWebKit(tab, for: url)
    }
  }

  func webContents(_ contents: ECWebContents, didChangeSelection selectionText: String) {
    guard let tab = shownTab(of: contents) else { return }
    let selection = selectionText.isEmpty ? nil : selectionText
    if selections[tab] != selection { selections[tab] = selection }
  }

  // Chrome closed the page (window.close(), a tab that only downloaded); its tab goes.
  func webContentsDidClose(_ contents: ECWebContents) {
    closeRequested(by: contents)
  }

  // The menu's commands on the app's own chrome, which the main menu performs before a page of either engine sees them,
  // as Chrome does with its tab and window shortcuts: a busy page cannot hold them, and no page can claim them.
  static let reservedActions: Set<Selector> = [
    #selector(NSApplication.terminate(_:)), #selector(NSWindow.performClose(_:)), #selector(Shell.closeTab(_:)),
    #selector(WindowController.newTab(_:)), #selector(Shell.newWindow(_:)), #selector(Shell.newIncognitoWindow(_:)),
    #selector(Shell.newLittleSailfish(_:)), #selector(Shell.reopenClosedTab(_:)),
    #selector(WindowController.openLocation(_:)), #selector(WindowController.toggleSidebarDocking(_:)),
    #selector(WindowController.nextTab(_:)), #selector(WindowController.previousTab(_:)),
    #selector(WindowController.cycleTabForward(_:)), #selector(WindowController.cycleTabBackward(_:)),
    #selector(WindowController.selectSidebarItem(_:)), #selector(WindowController.nextSpace(_:)),
    #selector(WindowController.previousSpace(_:)), #selector(WindowController.selectSpace(_:)),
  ]

  // The engine also offers modifier-only presses (flagsChanged), which have no characters to match.
  func webContents(_ contents: ECWebContents, reservesKeyEquivalent event: NSEvent) -> Bool {
    guard event.type == .keyDown, let menu = NSApp.mainMenu, let action = MenuShortcuts.item(for: event, in: menu)?.action
    else { return false }
    return Self.reservedActions.contains(action)
  }

  func webContents(_ contents: ECWebContents, showContextMenu menu: ECContextMenu) {
    guard let tab = tab(of: contents) else { return }
    showPageMenu(menu, for: tab, page: contents)
  }

  func showPageMenu(_ menu: any PageMenuTarget, for tab: UUID, page: any TabPage) {
    guard let window = page.view.window else { return }
    let items = NSMenu()
    items.items = pageMenuItems(menu, for: tab, page: page)
    // A context menu event, so AppKit adds Services and Writing Tools for the page's view.
    let event = NSEvent.mouseEvent(
      with: .rightMouseDown, location: window.mouseLocationOutsideOfEventStream, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
      eventNumber: 0, clickCount: 1, pressure: 1)!
    let view = window.firstResponder as? NSView
    NSMenu.popUpContextMenu(items, with: event, for: view?.isDescendant(of: page.view) == true ? view! : page.view)
  }

  // The page, link, image, selection and text field menus (Chromium's, without Cast).
  func pageMenuItems(_ menu: any PageMenuTarget, for tab: UUID, page: any TabPage) -> [NSMenuItem] {
    let open: (URL) -> Void = { Self.continuation.yield(.newWindowRequested(tab: tab, url: $0, background: false)) }
    let openWindow = { (url: URL, incognito: Bool) -> Void in
      Self.continuation.yield(.windowRequested(tab: tab, url: url, incognito: incognito))
    }
    let copy = { (string: String) in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(string, forType: .string)
    }
    let selection = menu.selectionText
    let quoted = "“\(Self.truncated(selection))”"
    let flags = menu.editFlags
    var sections: [[NSMenuItem]] = []
    var developer: [NSMenuItem] = []
    if !selection.isEmpty, menu.linkURL == nil {
      sections.append([ActionMenuItem("Look Up \(quoted)") { menu.lookUp() }])
    }
    if let link = menu.linkURL {
      let isLittleSailfish = littleSailfishTabs.contains(tab)
      var opens = [ActionMenuItem("Open Link in New Tab") { open(link) }]
      // A Little Sailfish's menu is a shorter one: no background tab and no split view.
      if !isLittleSailfish {
        opens.append(ActionMenuItem("Open in Background Tab") {
          Self.continuation.yield(.newWindowRequested(tab: tab, url: link, background: true))
        })
      }
      opens.append(ActionMenuItem("Open Link in New Window") { openWindow(link, false) })
      if !isLittleSailfish {
        opens.append(ActionMenuItem("Open Link in Split View") {
          Self.continuation.yield(.splitRequested(tab: tab, url: link))
        })
      }
      // Incognito pages open no Little Sailfish.
      if !incognitoTabs.contains(tab) {
        opens.append(ActionMenuItem("Open Link in Little Sailfish") {
          Self.continuation.yield(.littleSailfishRequested(tab: tab, url: link))
        })
      }
      opens.append(ActionMenuItem("Open Link in Incognito Window") { openWindow(link, true) })
      sections += [
        opens,
        [
          ActionMenuItem("Save Link As…") { menu.saveLink() },
          ActionMenuItem("Copy Link Address") { copy(link.absoluteString) },
          ActionMenuItem("Copy Link as Markdown") {
            copy("[\(menu.linkText.isEmpty ? link.absoluteString : menu.linkText)](\(link.absoluteString))")
          },
        ],
      ]
    }
    if let image = menu.imageURL {
      var lens = URLComponents(string: "https://lens.google.com/uploadbyurl")!
      lens.queryItems = [URLQueryItem(name: "url", value: image.absoluteString)]
      sections.append([
        ActionMenuItem("Open Image in New Tab") { open(image) },
        ActionMenuItem("Save Image As…") { menu.saveImage() },
        ActionMenuItem("Copy Image") { menu.copyImage() },
        ActionMenuItem("Copy Image Address") { copy(image.absoluteString) },
        ActionMenuItem("Search Google for Image") { open(lens.url!) },
      ])
    }
    let search = ActionMenuItem("Search Google for \(quoted)") { open(CommandBarFeature.searchURL(selection)) }
    if menu.isEditable {
      let direction = NSMenuItem(title: "Writing Direction", action: nil, keyEquivalent: "")
      direction.submenu = NSMenu()
      direction.submenu?.items = [
        ActionMenuItem("Default", isEnabled: false) {},
        ActionMenuItem("Left to Right", isOn: menu.writingDirection == .leftToRight) {
          menu.setWritingDirection(.leftToRight)
        },
        ActionMenuItem("Right to Left", isOn: menu.writingDirection == .rightToLeft) {
          menu.setWritingDirection(.rightToLeft)
        },
      ]
      sections += [
        selection.isEmpty ? [] : [search],
        [ActionMenuItem("Emoji & Symbols") { NSApp.orderFrontCharacterPalette(nil) }],
        [ActionMenuItem("Import Passwords") { open(URL(string: "chrome://password-manager/settings")!) }],
        [
          ActionMenuItem("Undo", isEnabled: flags.contains(.canUndo)) { page.perform(.undo) },
          ActionMenuItem("Redo", isEnabled: flags.contains(.canRedo)) { page.perform(.redo) },
        ],
        [
          ActionMenuItem("Cut", isEnabled: flags.contains(.canCut)) { page.perform(.cut) },
          ActionMenuItem("Copy", isEnabled: flags.contains(.canCopy)) { page.perform(.copy) },
          ActionMenuItem("Paste", isEnabled: flags.contains(.canPaste)) { page.perform(.paste) },
          ActionMenuItem("Paste and Match Style", isEnabled: flags.contains(.canPaste)) {
            page.perform(.pasteAndMatchStyle)
          },
          ActionMenuItem("Select All", isEnabled: flags.contains(.canSelectAll)) { page.perform(.selectAll) },
        ],
        [ActionMenuItem("Language Settings") { open(URL(string: "chrome://settings/languages")!) }, direction],
      ]
    } else if !selection.isEmpty {
      // The search goes first on plain text and after the copy items on a link.
      let copies = [
        ActionMenuItem("Copy") { page.perform(.copy) },
        ActionMenuItem("Copy Link to Highlight") {
          page.linkToHighlight { url in
            guard let url else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
          }
        },
      ]
      sections.append((menu.linkURL == nil ? [search] + copies : copies + [search]) + [ActionMenuItem("Print…") { page.printPage() }])
    } else if menu.linkURL == nil, menu.imageURL == nil, let url = page.url {
      // Back and Forward follow the tab's reported page, as the sidebar's buttons do.
      sections += [
        [
          ActionMenuItem("Back", isEnabled: lastPages[tab]?.canGoBack == true) { Task { await self.goBack(tab) } },
          ActionMenuItem("Forward", isEnabled: lastPages[tab]?.canGoForward == true) { Task { await self.goForward(tab) } },
          ActionMenuItem("Reload") { Task { await self.reload(tab) } },
        ],
        [
          ActionMenuItem("Save As…") { page.savePage() },
          ActionMenuItem("Print…") { page.printPage() },
        ] + (page.translationLanguage.map { [ActionMenuItem("Translate to \($0)") { page.translate() }] } ?? [])
          + (otherEngine(tab).map { engine in
            [ActionMenuItem("Open Page in \(engine.name)") { Task { await self.reopen(tab, in: engine) } }]
          } ?? []),
      ]
      // View Page Source is grouped with Inspect.
      developer.append(ActionMenuItem("View Page Source") { open(URL(string: "view-source:" + url.absoluteString)!) })
    }
    sections.append(developer + (page.hasDeveloperTools ? [ActionMenuItem("Inspect") { menu.inspect() }] : []))
    if !selection.isEmpty {
      let speech = NSMenuItem(title: "Speech", action: nil, keyEquivalent: "")
      speech.submenu = NSMenu()
      speech.submenu?.items = [
        NSMenuItem(title: "Start Speaking", action: #selector(NSTextView.startSpeaking(_:)), keyEquivalent: ""),
        NSMenuItem(title: "Stop Speaking", action: #selector(NSTextView.stopSpeaking(_:)), keyEquivalent: ""),
      ]
      sections.append([speech])
    }
    return Array(sections.filter { !$0.isEmpty }.flatMap { [.separator()] + $0 }.dropFirst())
  }

  // Chrome's selection text in menu items: 50 characters, cut at a word.
  private static func truncated(_ text: String) -> String {
    guard text.count > 50 else { return text }
    let prefix = text.prefix(50)
    return (prefix.lastIndex(of: " ").map { prefix[..<$0] } ?? prefix) + "…"
  }
}

final class ActionMenuItem: NSMenuItem {
  private let handler: () -> Void

  init(_ title: String, isEnabled: Bool = true, isOn: Bool = false, _ handler: @escaping () -> Void) {
    self.handler = handler
    super.init(title: title, action: isEnabled ? #selector(run) : nil, keyEquivalent: "")
    target = self
    state = isOn ? .on : .off
  }

  required init(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  @objc private func run() {
    handler()
  }
}

struct PageDialog: Identifiable {
  let id = UUID()
  let type: ECJavaScriptDialogType
  let title: String
  let message: String
  let defaultText: String
  let answer: (Bool, String) -> Void
}

struct PermissionRequest: Identifiable {
  let id = UUID()
  let message: String
  let isLocation: Bool
  let answer: (Bool) -> Void
}
