#if os(macOS)
  import AppKit
  import YapperCore

  @main
  enum YapperlyMacEntry {
    @MainActor
    static func main() {
      NSWindow.allowsAutomaticWindowTabbing = false
      let app = NSApplication.shared
      app.setActivationPolicy(.regular)
      let delegate = MacAppDelegate()
      app.delegate = delegate
      withExtendedLifetime(delegate) {
        app.run()
      }
    }
  }

  @MainActor
  final class MacAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let recorder = Recorder.shared
    private var studioController: MacStudioWindowController?
    private var statusItem: NSStatusItem?
    private var statusMenu = NSMenu()
    private var menuChoices: [Options] = []
    private var stateToken: UUID?
    private var heldSession: UUID?
    private var didInitialActivate = false

    func applicationDidFinishLaunching(_ notification: Notification) {
      installMainMenu()
      installStatusItem()
      registerDictationShortcut()
      stateToken = recorder.addStateObserver { [weak self] in self?.updateStatusItem() }
      updateStatusItem()
      showStudioWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
      showStudioWindow()
      return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
      for url in urls {
        if url.scheme == "yapperly", url.host == "keyboard", !recorder.busy, !recorder.showingSetup {
          showStudioWindow()
          recorder.showingExtras = true
        }
      }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
      if !didInitialActivate {
        // Skip synchronous Keychain / AVCaptureDevice IPC during initial launch activation.
        didInitialActivate = true
        return
      }
      AccessGuide.resetMicrophoneCache()
      recorder.refreshAccess()
      if let take = recorder.failed, !take.permits(take.options) {
        recorder.failed = nil
        MacMemory.relievePressure()
      }
      studioController?.refreshActiveSheets()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
      false
    }

    // MARK: - Main Menu

    private func installMainMenu() {
      let main = NSMenu()

      let appItem = NSMenuItem()
      let appMenu = NSMenu()
      appMenu.addItem(
        withTitle: "About Yapperly", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
        keyEquivalent: "")
      appMenu.addItem(.separator())
      let settingsItem = NSMenuItem(
        title: "Settings…", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
      settingsItem.target = self
      appMenu.addItem(settingsItem)
      appMenu.addItem(.separator())
      appMenu.addItem(withTitle: "Hide Yapperly", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
      let hideOthers = appMenu.addItem(
        withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)),
        keyEquivalent: "h")
      hideOthers.keyEquivalentModifierMask = [.command, .option]
      appMenu.addItem(
        withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)),
        keyEquivalent: "")
      appMenu.addItem(.separator())
      appMenu.addItem(
        withTitle: "Quit Yapperly", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
      appItem.submenu = appMenu
      main.addItem(appItem)

      let editItem = NSMenuItem()
      let editMenu = NSMenu(title: "Edit")
      editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
      editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
      editMenu.addItem(.separator())
      editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
      editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
      editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
      editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
      editItem.submenu = editMenu
      main.addItem(editItem)

      let windowItem = NSMenuItem()
      let windowMenu = NSMenu(title: "Window")
      windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
      windowMenu.addItem(
        withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
      windowItem.submenu = windowMenu
      main.addItem(windowItem)

      NSApp.mainMenu = main
    }

    // MARK: - Status Item & Lazy Menu

    private func installStatusItem() {
      let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
      statusMenu.delegate = self
      statusMenu.autoenablesItems = false
      item.menu = statusMenu
      statusItem = item
    }

    private func updateStatusItem() {
      guard let button = statusItem?.button else { return }
      let kind: MacAssets.StatusIconKind =
        recorder.busy
        ? .active
        : (recorder.options.route.isLive ? .waveform : .mic)
      button.image = MacAssets.statusIcon(kind)
      button.toolTip = recorder.options.menuTitle
      button.setAccessibilityLabel(recorder.busy ? "Yapperly active" : "Yapperly")
      button.setAccessibilityValue(recorder.options.menuTitle)
    }

    private var canConfigure: Bool {
      !recorder.busy && !recorder.modal && !recorder.showingSetup && !recorder.showingExtras
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
      menu.removeAllItems()
      menuChoices.removeAll()

      // Phase action
      switch recorder.flow.phase {
      case .idle:
        let item = NSMenuItem(
          title: "Dictate at cursor", action: #selector(toggleFromMenu), keyEquivalent: "")
        item.target = self
        item.isEnabled = !recorder.modal
        menu.addItem(item)
      case .preparing:
        let item = NSMenuItem(title: "Connecting…", action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
      case .recording:
        let item = NSMenuItem(
          title: "Finish dictation", action: #selector(toggleFromMenu), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
      case .finishing:
        let item = NSMenuItem(title: "Finishing…", action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
      case .delivering:
        let item = NSMenuItem(title: "Inserting…", action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
      }

      if recorder.flow.canCancel {
        let cancelItem = NSMenuItem(
          title: "Cancel recording", action: #selector(cancelFromMenu), keyEquivalent: "")
        cancelItem.target = self
        menu.addItem(cancelItem)
      }

      if !recorder.notice.isEmpty {
        let noticeItem = NSMenuItem(title: recorder.notice, action: nil, keyEquivalent: "")
        noticeItem.isEnabled = false
        menu.addItem(noticeItem)
      }

      menu.addItem(.separator())
      menu.addItem(.sectionHeader(title: "Speech model"))

      if canConfigure {
        let choices = recorder.options.macDictationChoices(hasKey: Vault.contains)
        menuChoices = choices
        if !choices.contains(where: { $0.route == recorder.options.route }) {
          let missing = NSMenuItem(
            title: recorder.options.menuTitle + " · Setup needed", action: nil, keyEquivalent: "")
          missing.isEnabled = false
          menu.addItem(missing)
        }
        for (idx, choice) in choices.enumerated() {
          let item = NSMenuItem(
            title: choice.menuTitle, action: #selector(selectSpeechModel(_:)), keyEquivalent: "")
          item.target = self
          item.tag = idx
          item.state = choice.route == recorder.options.route ? .on : .off
          menu.addItem(item)
        }
      } else {
        let current = NSMenuItem(
          title: recorder.options.menuTitle, action: nil, keyEquivalent: "")
        current.state = .on
        current.isEnabled = false
        menu.addItem(current)
      }

      menu.addItem(.separator())
      let showItem = NSMenuItem(
        title: "Show Yapperly", action: #selector(showStudioFromMenu), keyEquivalent: "")
      showItem.target = self
      menu.addItem(showItem)

      let settingsItem = NSMenuItem(
        title: "Settings…", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
      settingsItem.target = self
      settingsItem.isEnabled = canConfigure
      menu.addItem(settingsItem)

      menu.addItem(.separator())
      let quitItem = NSMenuItem(
        title: "Quit Yapperly", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
      menu.addItem(quitItem)
    }

    // MARK: - Studio Window Lifecycle

    func showStudioWindow() {
      if studioController == nil {
        studioController = MacStudioWindowController(recorder: recorder) { [weak self] in
          self?.studioController = nil
        }
      }
      studioController?.showWindow(nil)
      studioController?.window?.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Dictation Shortcut

    private func registerDictationShortcut() {
      let savedMode =
        DictationMode(rawValue: UserDefaults.standard.string(forKey: "dictationMode") ?? "")
        ?? .both
      if UserDefaults.standard.object(forKey: "dictationKey") == nil && !AXIsProcessTrusted() {
        if MacAccess.register(.space, mode: savedMode, action: { [weak self] in self?.shortcut($0) })
        {
          UserDefaults.standard.set(DictationKey.space.rawValue, forKey: "dictationKey")
        } else {
          recorder.notice = "Shortcut unavailable. Choose another in Settings."
        }
      } else {
        let savedKey =
          DictationKey(rawValue: UserDefaults.standard.string(forKey: "dictationKey") ?? "")
          ?? .command
        if !MacAccess.register(
          savedKey, mode: savedMode, action: { [weak self] in self?.shortcut($0) })
        {
          recorder.notice = "Shortcut unavailable. Choose another in Settings."
        }
      }
    }

    private func shortcut(_ action: DictationGesture.Action) {
      if recorder.shortcutTesting {
        if action == .toggle || action == .begin { recorder.shortcutDetected = true }
        return
      }
      switch action {
      case .toggle:
        if recorder.flow.phase == .preparing { recorder.cancel() } else { toggleFromShortcut() }
      case .begin:
        guard !recorder.busy else { return }
        toggleFromShortcut()
        heldSession = recorder.flow.id
      case .end, .cancel:
        defer { heldSession = nil }
        guard let heldSession, heldSession == recorder.flow.id else { return }
        if action == .cancel || recorder.flow.phase == .preparing {
          recorder.cancel()
        } else {
          recorder.stop()
        }
      default: break
      }
    }

    private func toggleFromShortcut() {
      if recorder.flow.phase == .recording {
        recorder.stop()
        return
      }
      guard !recorder.busy && !recorder.modal else { return }
      recorder.refreshAccess()
      if recorder.showingSetup || recorder.showingExtras || recorder.consent.next != .record {
        if recorder.consent.next == .provider { recorder.showingSetup = true }
        showStudioWindow()
        return
      }
      // Access was just refreshed above; skip duplicate refresh inside start().
      recorder.start(atCursor: true, refresh: false)
    }

    // MARK: - Menu Actions

    @objc private func toggleFromMenu() { toggleFromShortcut() }
    @objc private func cancelFromMenu() { recorder.cancel() }
    @objc private func showStudioFromMenu() { showStudioWindow() }

    @objc private func openSettingsFromMenu() {
      guard canConfigure else { return }
      showStudioWindow()
      studioController?.presentSettings()
    }

    @objc private func selectSpeechModel(_ sender: NSMenuItem) {
      guard canConfigure, sender.tag >= 0, sender.tag < menuChoices.count else { return }
      let choice = menuChoices[sender.tag]
      guard choice.route != recorder.options.route else { return }
      do {
        let selected = try recorder.options.selectingMacDictation(
          choice, phase: recorder.flow.phase, hasKey: Vault.contains)
        try recorder.save(selected)
        recorder.notice = ""
      } catch {
        recorder.notice = error.localizedDescription
        showStudioWindow()
      }
    }
  }
#endif
