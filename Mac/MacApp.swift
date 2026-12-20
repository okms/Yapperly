#if os(macOS)
  import AppKit
  import Carbon
  import QuartzCore
  import UniformTypeIdentifiers
  import YapperCore

  /// Custom `NSButtonCell` for the menu bar status item that draws our crisp vector icon directly
  /// in the status bar window's native color space, avoiding `NSStatusBarButtonCell`'s ColorSync
  /// LUTs and `DesignLibrary` initialization.
  @MainActor
  private final class LeanStatusButtonCell: NSButtonCell {
    var dotState: MacMenuBarDotState = .none

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
      guard let ctx = NSGraphicsContext.current?.cgContext else { return }
      let cs = controlView.window?.colorSpace?.cgColorSpace ?? MacTheme.srgbSpace
      let dark = MacTheme.isDark(controlView.effectiveAppearance)
      if isHighlighted {
        let hi: [CGFloat] = dark ? [1, 1, 1, 0.22] : [0, 0, 0, 0.14]
        if let bg = CGColor(colorSpace: cs, components: hi) {
          ctx.setFillColor(bg)
          let r = cellFrame.insetBy(dx: 2, dy: 2)
          ctx.addPath(CGPath(roundedRect: r, cornerWidth: 4, cornerHeight: 4, transform: nil))
          ctx.fillPath()
        }
      }
      let comps: [CGFloat] = dark ? [1, 1, 1, 0.92] : [0, 0, 0, 0.88]
      guard let fg = CGColor(colorSpace: cs, components: comps) else { return }
      let dot = MacAssets.menuBarDotColor(for: dotState, dark: dark, colorSpace: cs)
      let kind: MacAssets.StatusIconKind = dot == nil ? .idle : .active
      MacAssets.drawStatusIcon(
        kind, in: ctx, rect: cellFrame, fillColor: fg, activeDotColor: dot,
        flipped: controlView.isFlipped)
    }
  }

  @main
  enum YapperlyMacEntry {
    @MainActor
    static func main() {
      // Suppress AppKit auto-injected menu items (Dictation, Emoji, WritingTools) before NSApp init.
      UserDefaults.standard.register(defaults: [
        "NSDisabledDictationMenuItem": true,
        "NSDisabledCharacterPaletteMenuItem": true,
        "NSDisabledWritingToolsMenuItem": true,
      ])
      NSWindow.allowsAutomaticWindowTabbing = false

      let cliBackground = ProcessInfo.processInfo.arguments.contains("--background")
      let mightBeLoginItem = UserDefaults.standard.bool(forKey: "launchAtLoginEnabled")
      let app = NSApplication.shared
      // Start in .accessory policy to bypass synchronous Dock/WritingTools/GenerativeModels
      // launch registration before first frame; interactive launch promotes to .regular once onscreen.
      app.setActivationPolicy(.accessory)
      let delegate = MacAppDelegate(startInBackground: cliBackground)
      app.delegate = delegate
      if !cliBackground && !mightBeLoginItem {
        // Warm display metrics and put the Studio window onscreen before app.run() finishLaunching overhead.
        _ = NSScreen.main
        delegate.presentInitialStudioWindow()
      }
      withExtendedLifetime(delegate) {
        app.run()
      }
    }
  }

  @MainActor
  final class MacAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let recorder = Recorder.shared
    private var studioController: MacStudioWindowController?
    private var meetingsController: MacMeetingsSheetController?
    private var statusItem: NSStatusItem?
    private var statusCell: LeanStatusButtonCell?
    private var statusMenu = NSMenu()
    private let updates = MacUpdates()
    private var menuChoices: [Options] = []
    private var stateToken: UUID?
    private var heldSession: UUID?
    private var didInitialActivate = false
    private var mainMenuInstalled = false
    private var backgroundLaunch: Bool
    private var initialWindowPresented = false
    private var previousPhase: Flow.Phase = .idle
    private var lastCompletedTakeCount = 0
    private var recentlyCompleted = false
    private var completionDotTask: Task<Void, Never>?

    init(startInBackground: Bool) {
      self.backgroundLaunch = startInBackground
      super.init()
    }

    func presentInitialStudioWindow() {
      guard !initialWindowPresented else { return }
      initialWindowPresented = true
      showStudioWindow(activate: false, promotePolicy: false, fastOrder: true)
    }

    private static func wasLaunchedAsLoginItem() -> Bool {
      guard let event = NSAppleEventManager.shared().currentAppleEvent,
        event.eventID == kAEOpenApplication,
        let prop = event.paramDescriptor(forKeyword: keyAEPropData)
      else { return false }
      return prop.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
      if !backgroundLaunch && Self.wasLaunchedAsLoginItem() {
        backgroundLaunch = true
      }
      if !backgroundLaunch && !initialWindowPresented {
        _ = NSScreen.main
        presentInitialStudioWindow()
      }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
      updates.start()
      CapturePanel.onOpenStudio = { [weak self] in self?.showStudioWindow() }
      CapturePanel.onOpenSettings = { [weak self] in self?.openSettingsFromMenu() }
      CapturePanel.onStartDictation = { [weak self] in self?.toggleFromShortcut() }
      if backgroundLaunch {
        installStatusItem()
        registerDictationShortcut()
        stateToken = recorder.addStateObserver { [weak self] in self?.updateStatusItem() }
        updateStatusItem()
      } else {
        if !initialWindowPresented {
          presentInitialStudioWindow()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(30)) { [weak self] in
          guard let self else { return }
          if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
          }
          self.installMainMenuIfNeeded()
          NSApp.activate(ignoringOtherApps: true)
          self.studioController?.window?.makeKeyAndOrderFront(nil)
          self.installStatusItem()
          self.registerDictationShortcut()
          self.stateToken = self.recorder.addStateObserver { [weak self] in
            self?.updateStatusItem()
          }
          self.updateStatusItem()
        }
      }
      // Return transient launch-time malloc pages once startup settles.
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
        MacMemory.relievePressure()
        MacAccess.preloadSounds()
        AccessibilityHealthMonitor.recordCurrentTrust()
        if let self {
          if self.recorder.options.voiceIsolation {
            VoiceIsolatorPool.shared.prewarm()
          }
          CapturePanel.syncPersistentMini(self.recorder)
        }
        let meeting = MacMeetingSession.shared
        meeting.onChange = { [weak self] in self?.updateStatusItem() }
        meeting.showSetup = { [weak self] in self?.showStudioWindow() }
        // Offers a recording that was interrupted by a crash or a restart.
        meeting.launch()
      }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
      showStudioWindow()
      return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
      for url in urls {
        guard let link = MacDeepLink(url: url) else { continue }
        switch link {
        case .keyboard:
          if !recorder.busy && !recorder.showingSetup {
            showStudioWindow()
            recorder.showingExtras = true
          }
        case .settings:
          openSettingsFromMenu()
        case .recordStart:
          if !recorder.busy { toggleFromShortcut() }
        case .recordStop:
          if recorder.flow.phase == .recording { recorder.stop() }
        case .recordToggle:
          toggleFromShortcut()
        case .recordCancel:
          if recorder.flow.canCancel { recorder.cancel() }
        }
      }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
      if !didInitialActivate {
        // Skip synchronous Keychain / AVCaptureDevice IPC during initial launch activation.
        didInitialActivate = true
        return
      }
      AccessibilityHealthMonitor.recordCurrentTrust()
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

    func applicationWillTerminate(_ notification: Notification) {
      MacMediaDucker.shared.restoreIfDucked()
    }

    // MARK: - Main Menu

    private func installMainMenuIfNeeded() {
      guard !mainMenuInstalled else { return }
      mainMenuInstalled = true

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
      let closeItem = NSMenuItem(
        title: "Close", action: #selector(closeActiveWindow(_:)), keyEquivalent: "w")
      closeItem.target = self
      windowMenu.addItem(closeItem)
      let minItem = NSMenuItem(
        title: "Minimize", action: #selector(minimizeActiveWindow(_:)), keyEquivalent: "m")
      minItem.target = self
      windowMenu.addItem(minItem)
      windowItem.submenu = windowMenu
      main.addItem(windowItem)

      NSApp.mainMenu = main
      NSApp.windowsMenu = windowMenu
    }

    // MARK: - Status Item & Lazy Menu

    private func installStatusItem() {
      guard statusItem == nil else { return }
      let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
      statusMenu.delegate = self
      statusMenu.autoenablesItems = false
      let cell = LeanStatusButtonCell()
      statusCell = cell
      if let button = item.button {
        button.cell = cell
        button.target = self
        button.action = #selector(statusButtonClicked)
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
      }
      statusItem = item
    }

    @objc private func statusButtonClicked() {
      guard let item = statusItem, let button = item.button else { return }
      if let current = NSApp.currentEvent,
        MacAccess.clickMenuBarToRecord,
        current.type == .leftMouseDown,
        !current.modifierFlags.contains(.option),
        !current.modifierFlags.contains(.control)
      {
        toggleFromShortcut()
        return
      }
      statusCell?.isHighlighted = true
      button.needsDisplay = true
      statusMenu.popUp(
        positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
      statusCell?.isHighlighted = false
      button.needsDisplay = true
    }

    private func updateStatusItem() {
      MacAccess.translationChordEnabled = recorder.options.translate
      let phase = recorder.flow.phase
      if recorder.completedTakeCount != lastCompletedTakeCount {
        lastCompletedTakeCount = recorder.completedTakeCount
        recentlyCompleted = true
        completionDotTask?.cancel()
        completionDotTask = Task { @MainActor [weak self] in
          do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
          guard let self else { return }
          self.recentlyCompleted = false
          self.updateStatusItem()
        }
      } else if phase != .idle, recentlyCompleted {
        recentlyCompleted = false
        completionDotTask?.cancel()
        completionDotTask = nil
      }
      if previousPhase != .idle && phase == .idle {
        CapturePanel.syncPersistentMini(recorder)
      }
      previousPhase = phase

      guard let button = statusItem?.button else { return }
      let recordingMeeting = MacMeetingSession.shared.isRecording
      statusCell?.dotState = MacMenuBarDotState.from(
        phase: phase, meetingRecording: recordingMeeting, recentlyCompleted: recentlyCompleted)
      button.toolTip = recorder.options.menuTitle
      button.setAccessibilityLabel(
        recorder.busy ? "Yapperly active" : recordingMeeting ? "Yapperly recording a meeting" : "Yapperly")
      button.setAccessibilityValue(recorder.options.menuTitle)
      button.needsDisplay = true
    }

    private var canConfigure: Bool {
      !recorder.busy && !recorder.modal && !recorder.showingSetup && !recorder.showingExtras
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
      menu.removeAllItems()
      menuChoices.removeAll()

      let translationTarget = recorder.options.macTranslationTarget(hasKey: Vault.contains)

      // Phase action
      switch recorder.flow.phase {
      case .idle:
        let item = NSMenuItem(
          title: "Dictate at cursor", action: #selector(toggleFromMenu), keyEquivalent: "")
        item.target = self
        item.isEnabled = !recorder.modal
        menu.addItem(item)
        if let translationTarget {
          let translateItem = NSMenuItem(
            title: "Dictate & translate to \(translationTarget.name)",
            action: #selector(dictateAndTranslateFromMenu), keyEquivalent: "")
          translateItem.target = self
          translateItem.isEnabled = !recorder.modal
          menu.addItem(translateItem)
        }
      case .preparing:
        let item = NSMenuItem(title: "Connecting…", action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
      case .recording:
        let item = NSMenuItem(
          title: "Finish dictation", action: #selector(toggleFromMenu), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        if let translationTarget {
          let translateItem = NSMenuItem(
            title: "Finish & translate to \(translationTarget.name)",
            action: #selector(finishAndTranslateFromMenu), keyEquivalent: "")
          translateItem.target = self
          menu.addItem(translateItem)
        }
      case .finishing:
        let item = NSMenuItem(title: "Finishing…", action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
      case .translating:
        let item = NSMenuItem(title: "Translating…", action: nil, keyEquivalent: "")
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
      let meeting = MacMeetingSession.shared
      let meetingItem = NSMenuItem(
        title: meeting.menuTitle, action: #selector(toggleMeetingFromMenu), keyEquivalent: "")
      meetingItem.target = self
      meetingItem.isEnabled = meeting.menuEnabled
      menu.addItem(meetingItem)
      if meeting.unfinished != nil {
        let item = NSMenuItem(
          title: "Transcribe unfinished meeting", action: #selector(transcribeMeetingFromMenu),
          keyEquivalent: "")
        item.target = self
        menu.addItem(item)
      }
      if meeting.hasTranscripts {
        let searchMeetings = NSMenuItem(
          title: "Search & summarize meetings…", action: #selector(showMeetingsWorkspace),
          keyEquivalent: "")
        searchMeetings.target = self
        menu.addItem(searchMeetings)
        let item = NSMenuItem(
          title: "Meeting transcripts", action: #selector(showMeetingTranscripts),
          keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        let editSpeakers = NSMenuItem(
          title: "Edit transcript speakers…", action: #selector(editMeetingSpeakers),
          keyEquivalent: "")
        editSpeakers.target = self
        menu.addItem(editSpeakers)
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

      if recorder.options.translate {
        menu.addItem(.separator())
        let targetItem = NSMenuItem(
          title: "Translate to · \(recorder.options.translationTarget.name)", action: nil,
          keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for (idx, target) in TranslationTarget.allCases.enumerated() {
          let choice = NSMenuItem(
            title: target.name, action: #selector(selectTranslationTarget(_:)), keyEquivalent: "")
          choice.target = self
          choice.tag = idx
          choice.state = target == recorder.options.translationTarget ? .on : .off
          choice.isEnabled = canConfigure
          submenu.addItem(choice)
        }
        targetItem.submenu = submenu
        menu.addItem(targetItem)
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
      updates.addItem(to: menu)

      menu.addItem(.separator())
      let quitItem = NSMenuItem(
        title: "Quit Yapperly", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
      menu.addItem(quitItem)
      menu.addItem(.separator())
      let versionItem = NSMenuItem(title: BuildIdentity.label, action: nil, keyEquivalent: "")
      versionItem.isEnabled = false
      menu.addItem(versionItem)
    }

    // MARK: - Studio Window Lifecycle

    func showStudioWindow(activate: Bool = true, promotePolicy: Bool = true, fastOrder: Bool = false) {
      let promoted = promotePolicy && NSApp.activationPolicy() != .regular
      if promoted {
        NSApp.setActivationPolicy(.regular)
      }
      if activate {
        installMainMenuIfNeeded()
      }
      if studioController == nil {
        studioController = MacStudioWindowController(recorder: recorder) { [weak self] in
          self?.studioController = nil
          self?.returnToMenuBarAccessory()
        }
      }
      if fastOrder {
        if let win = studioController?.window {
          win.layoutIfNeeded()
          win.orderFrontRegardless()
          CATransaction.flush()
        }
      } else {
        studioController?.showWindow(nil)
        studioController?.window?.makeKeyAndOrderFront(nil)
        if activate {
          NSApp.activate(ignoringOtherApps: true)
        }
        if promoted && activate {
          DispatchQueue.main.async { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            self?.studioController?.window?.makeKeyAndOrderFront(nil)
          }
        }
      }
    }

    private func returnToMenuBarAccessory() {
      DispatchQueue.main.async { [weak self] in
        guard let self, self.studioController == nil else { return }
        if NSApp.activationPolicy() != .accessory {
          NSApp.setActivationPolicy(.accessory)
        }
      }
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
      MacAccess.translationChordEnabled = recorder.options.translate
      let savedTranslationKey = UserDefaults.standard.string(forKey: "translationKey")
        .flatMap(DictationKey.init(rawValue:))
      if !MacAccess.registerTranslation(
        savedTranslationKey, mode: savedMode,
        action: { [weak self] in self?.translateShortcut($0) })
      {
        recorder.notice = "Translation shortcut unavailable. Choose another in Settings."
      }
    }

    private func shortcut(_ action: DictationGesture.Action) {
      if recorder.shortcutTesting {
        if action == .toggle || action == .begin { recorder.shortcutDetected = true }
        return
      }
      switch action {
      case .send:
        guard recorder.flow.phase == .recording || recorder.flow.phase == .preparing
        else { return }
        if recorder.flow.phase == .preparing {
          recorder.cancel()
        } else {
          recorder.stop(sendAfter: true)
        }
      case .translate:
        guard recorder.flow.phase == .recording || recorder.flow.phase == .preparing
        else { return }
        if recorder.flow.phase == .preparing {
          recorder.cancel()
        } else {
          recorder.stop(translate: true)
        }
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

    private func translateShortcut(_ action: DictationGesture.Action) {
      if recorder.shortcutTesting {
        if action == .toggle || action == .begin { recorder.shortcutDetected = true }
        return
      }
      switch action {
      case .toggle:
        if recorder.flow.phase == .preparing {
          recorder.cancel()
        } else {
          toggleFromShortcut(translate: true)
        }
      case .begin:
        guard !recorder.busy else { return }
        toggleFromShortcut(translate: true)
        heldSession = recorder.flow.id
      case .end, .cancel:
        defer { heldSession = nil }
        guard let heldSession, heldSession == recorder.flow.id else { return }
        if action == .cancel || recorder.flow.phase == .preparing {
          recorder.cancel()
        } else {
          recorder.stop(translate: true)
        }
      default: break
      }
    }

    private func toggleFromShortcut(translate: Bool = false) {
      if recorder.flow.phase == .recording {
        recorder.stop(translate: translate)
        return
      }
      guard !recorder.busy && !recorder.modal else { return }
      recorder.refreshAccess(fast: true)
      let route = recorder.consent.shortcutRoute
      if recorder.showingSetup || recorder.showingExtras || route == .setup {
        if route == .setup { recorder.showingSetup = true }
        showStudioWindow()
        return
      }
      // Access was just refreshed above; skip duplicate refresh inside start().
      recorder.start(atCursor: true, translate: translate, refresh: false)
    }

    // MARK: - Menu Actions

    @objc private func toggleFromMenu() { toggleFromShortcut() }
    @objc private func dictateAndTranslateFromMenu() { toggleFromShortcut(translate: true) }
    @objc private func finishAndTranslateFromMenu() {
      guard recorder.flow.phase == .recording else { return }
      recorder.stop(translate: true)
    }
    @objc private func selectTranslationTarget(_ sender: NSMenuItem) {
      let targets = TranslationTarget.allCases
      guard canConfigure, sender.tag >= 0, sender.tag < targets.count else { return }
      let target = targets[sender.tag]
      guard target != recorder.options.translationTarget else { return }
      do {
        let updated = try recorder.options.selectingMacTranslationTarget(
          target, phase: recorder.flow.phase)
        try recorder.save(updated)
        recorder.notice = ""
      } catch {
        recorder.notice = error.localizedDescription
        showStudioWindow()
      }
    }
    @objc private func cancelFromMenu() { recorder.cancel() }
    @objc private func showStudioFromMenu() { showStudioWindow() }
    @objc private func toggleMeetingFromMenu() { MacMeetingSession.shared.toggle() }
    @objc private func transcribeMeetingFromMenu() {
      MacMeetingSession.shared.transcribeUnfinished()
    }
    @objc private func showMeetingsWorkspace() {
      if meetingsController == nil {
        meetingsController = MacMeetingsSheetController()
      }
      meetingsController?.showStandalone()
    }
    @objc private func showMeetingTranscripts() {
      NSWorkspace.shared.open(MacMeetingSession.shared.transcriptsFolder)
    }
    @objc private func editMeetingSpeakers() {
      let panel = NSOpenPanel()
      panel.title = "Choose a meeting transcript"
      panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText, .plainText]
      panel.directoryURL = MacMeetingSession.shared.transcriptsFolder
      panel.allowsMultipleSelection = false
      guard panel.runModal() == .OK, let file = panel.url else { return }
      MacMeetingSession.shared.editSpeakers(file)
    }

    @objc private func closeActiveWindow(_ sender: Any?) {
      if let key = NSApp.keyWindow {
        key.performClose(sender)
      } else {
        studioController?.window?.close()
      }
    }

    @objc private func minimizeActiveWindow(_ sender: Any?) {
      if let key = NSApp.keyWindow {
        key.performMiniaturize(sender)
      } else {
        studioController?.window?.miniaturize(sender)
      }
    }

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
