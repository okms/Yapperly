#if os(macOS)
  import AppKit
  import QuartzCore
  import UniformTypeIdentifiers
  import YapperCore

  /// Lean borderless resizable window avoiding macOS 27's SwiftUI/DesignLibrary `NSThemeFrame`
  /// while preserving key/main status, Cmd+W/Cmd+M, window drag, shadow, and AX close button.
  @MainActor
  final class MacStudioWindow: NSWindow {
    weak var customCloseButton: NSView?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func performClose(_ sender: Any?) {
      close()
    }

    override func performMiniaturize(_ sender: Any?) {
      miniaturize(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      if flags == .command, let ch = event.charactersIgnoringModifiers?.lowercased() {
        if ch == "w" {
          close()
          return true
        }
        if ch == "m" {
          miniaturize(nil)
          return true
        }
      }
      return super.performKeyEquivalent(with: event)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
      if item.action == #selector(performClose(_:))
        || item.action == #selector(performMiniaturize(_:))
      {
        return true
      }
      return super.validateUserInterfaceItem(item)
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
      if menuItem.action == #selector(performClose(_:))
        || menuItem.action == #selector(performMiniaturize(_:))
      {
        return true
      }
      return super.validateMenuItem(menuItem)
    }

    override func accessibilityCloseButton() -> Any? {
      customCloseButton
    }
  }

  /// Main Yapperly Mac window controller (`510×680`, min `440×560`, `.sRGB`).
  /// Releases its entire view hierarchy on close and triggers deferred `MacMemory.relievePressure()`.
  @MainActor
  final class MacStudioWindowController: NSWindowController, NSWindowDelegate {
    private let recorder: Recorder
    private var stateToken: UUID?
    private var waveformToken: UUID?
    private var onClose: (() -> Void)?

    private var showingSetupMode: Bool?
    private var welcomeView: MacWelcomeView?
    private var studioView: MacStudioContentView?

    private var activePreferences: MacPreferencesSheetController?
    private var activeExtras: MacExtrasSheetController?
    private var activeInputs: MacInputsSheetController?
    private var activeHistory: MacHistorySheetController?
    private var activeWriting: MacWritingSheetController?
    private var activeModalCount = 0 {
      didSet { recorder.modal = activeModalCount > 0 }
    }

    init(recorder: Recorder, onClose: @escaping () -> Void) {
      self.recorder = recorder
      self.onClose = onClose
      let window = MacStudioWindow(
        contentRect: NSRect(x: 0, y: 0, width: 510, height: 680),
        styleMask: [.borderless, .resizable],
        backing: .buffered,
        defer: false)
      window.title = "Yapperly"
      window.minSize = NSSize(width: 440, height: 560)
      window.colorSpace = .sRGB
      window.displaysWhenScreenProfileChanges = false
      window.isOpaque = false
      window.backgroundColor = MacTheme.clear
      window.hasShadow = true
      window.isMovableByWindowBackground = true
      window.isReleasedWhenClosed = false
      window.center()
      super.init(window: window)
      window.delegate = self

      stateToken = recorder.addStateObserver { [weak self] in self?.handleStateChange() }
      waveformToken = recorder.addWaveformObserver { [weak self] in
        self?.studioView?.refreshWaveform()
      }
      handleStateChange()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func windowDidBecomeKey(_ notification: Notification) {
      studioView?.refreshWindowKeyState()
    }

    func windowDidResignKey(_ notification: Notification) {
      studioView?.refreshWindowKeyState()
    }

    func windowWillClose(_ notification: Notification) {
      if let stateToken { recorder.removeStateObserver(stateToken) }
      if let waveformToken { recorder.removeWaveformObserver(waveformToken) }
      stateToken = nil
      waveformToken = nil
      studioView?.teardown()
      welcomeView = nil
      studioView = nil
      activePreferences = nil
      activeExtras = nil
      activeInputs = nil
      activeHistory = nil
      activeWriting = nil
      activeModalCount = 0
      recorder.modal = false
      recorder.showingExtras = false
      if let win = window as? MacStudioWindow {
        win.customCloseButton = nil
      }
      window?.orderOut(nil)
      window?.contentView = nil
      window?.delegate = nil
      window = nil
      CATransaction.flush()
      MacAssets.clearImageCache()
      let closeHandler = onClose
      onClose = nil
      closeHandler?()
      MacMemory.relievePressure()
      DispatchQueue.main.async {
        CATransaction.flush()
        MacMemory.relievePressure()
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
        MacMemory.relievePressure()
      }
    }

    func refreshActiveSheets() {
      activeExtras?.refresh()
    }

    private func handleStateChange() {
      let setup = recorder.showingSetup
      if showingSetupMode != setup {
        showingSetupMode = setup
        if setup {
          studioView?.teardown()
          studioView = nil
          let welcome = MacWelcomeView(recorder: recorder)
          welcomeView = welcome
          window?.contentView = welcome
        } else {
          welcomeView = nil
          let frame = window?.contentRect(forFrameRect: window?.frame ?? NSRect(x: 0, y: 0, width: 510, height: 680))
            ?? NSRect(x: 0, y: 0, width: 510, height: 680)
          let studio = MacStudioContentView(frame: NSRect(origin: .zero, size: frame.size), recorder: recorder, host: self)
          studioView = studio
          window?.contentView = studio
          if let win = window as? MacStudioWindow {
            win.customCloseButton = studio.closeButtonView
          }
        }
      } else {
        studioView?.refresh()
      }

      if recorder.showingExtras && activeExtras == nil && !setup {
        presentExtras()
      }
    }

    func performWindowClose() {
      window?.close()
    }

    func performWindowMinimize() {
      window?.miniaturize(nil)
    }

    func performWindowZoom() {
      window?.zoom(nil)
    }

    func presentSettings() {
      guard let win = window, !recorder.busy, !recorder.showingSetup, !recorder.showingExtras,
        activePreferences == nil
      else { return }
      let sheet = MacPreferencesSheetController(recorder: recorder)
      activePreferences = sheet
      activeModalCount += 1
      sheet.present(on: win) { [weak self] in
        guard let self else { return }
        self.activePreferences = nil
        self.activeModalCount = max(0, self.activeModalCount - 1)
        self.studioView?.refresh()
      }
    }

    func presentExtras() {
      guard let win = window, activeExtras == nil else { return }
      recorder.showingExtras = true
      let sheet = MacExtrasSheetController(recorder: recorder)
      activeExtras = sheet
      sheet.present(on: win) { [weak self] in
        guard let self else { return }
        self.activeExtras = nil
        self.recorder.showingExtras = false
        self.studioView?.refresh()
      }
    }

    func presentInputs() {
      guard let win = window, activeInputs == nil else { return }
      let sheet = MacInputsSheetController()
      activeInputs = sheet
      activeModalCount += 1
      sheet.present(on: win) { [weak self] in
        guard let self else { return }
        self.activeInputs = nil
        self.activeModalCount = max(0, self.activeModalCount - 1)
      }
    }

    func presentHistory() {
      guard let win = window, activeHistory == nil else { return }
      let sheet = MacHistorySheetController(recorder: recorder)
      activeHistory = sheet
      activeModalCount += 1
      sheet.present(on: win) { [weak self] in
        guard let self else { return }
        self.activeHistory = nil
        self.activeModalCount = max(0, self.activeModalCount - 1)
      }
    }

    func presentWriting() {
      guard let win = window, activeWriting == nil else { return }
      let sheet = MacWritingSheetController(recorder: recorder)
      activeWriting = sheet
      activeModalCount += 1
      sheet.present(on: win) { [weak self] in
        guard let self else { return }
        self.activeWriting = nil
        self.activeModalCount = max(0, self.activeModalCount - 1)
      }
    }

    func presentMeeting() {
      MacMeetingSession.shared.toggle()
    }

    func presentNearby() {
      guard let win = window else { return }
      do {
        let plugin = try MacExtrasLoader.load()
        activeModalCount += 1
        let rec = recorder
        plugin.presentNearbySheet(
          on: win,
          currentStyleJSON: {
            MainActor.assumeIsolated { try? JSONEncoder().encode(rec.style) }
          },
          isBusy: {
            MainActor.assumeIsolated { rec.busy }
          },
          receivedAudioDisclosure: {
            MainActor.assumeIsolated {
              let options = rec.style.configured(rec.options)
              let compatibleHost = URL(string: options.base)?.host
              let provider =
                options.route == .compatible
                ? (compatibleHost ?? "your configured compatible provider") : options.route.provider
              let speech =
                options.route.isLocal
                ? "After you accept, \(options.localRecognizerName) transcribes the audio on this device."
                : "After you accept, the audio goes to \(provider) for transcription."
              let editor =
                options.editor == .google
                ? "Google" : (compatibleHost ?? "your configured compatible provider")
              let cleanup =
                options.polish
                ? " Cleanup sends the transcript and instructions to \(editor)."
                : " Cleanup is off."
              return speech + cleanup
            }
          },
          onAcceptStyleJSON: { data in
            MainActor.assumeIsolated {
              do {
                let style = try JSONDecoder().decode(StudioStyle.self, from: data)
                try rec.saveStyle(style.keepingSharingChoice(of: rec.style))
                return nil
              } catch {
                return error.localizedDescription
              }
            }
          },
          onAcceptPCM: { pcm in
            Task { @MainActor in rec.importPCM(pcm) }
          },
          onDismiss: { [weak self] in
            Task { @MainActor in
              guard let self else { return }
              self.activeModalCount = max(0, self.activeModalCount - 1)
            }
          })
      } catch {
        recorder.notice = error.localizedDescription
      }
    }

    func presentTranscribeFile() {
      guard let win = window else { return }
      activeModalCount += 1
      let panel = NSOpenPanel()
      panel.canChooseFiles = true
      panel.canChooseDirectories = false
      panel.allowsMultipleSelection = false
      panel.allowedContentTypes = [.audio, .movie]
      panel.beginSheetModal(for: win) { [weak self] response in
        guard let self else { return }
        guard response == .OK, let file = panel.url else {
          self.activeModalCount = max(0, self.activeModalCount - 1)
          return
        }
        let alert = NSAlert()
        alert.messageText = "Transcribe this file?"
        let route = self.recorder.options.route
        let uploadDetail =
          route.isLocal
          ? "On-device transcription." : "The selected provider will receive the audio."
        let cleanupDetail =
          self.recorder.options.polish ? " Cleanup sends text to your text provider." : ""
        alert.informativeText = "\(file.lastPathComponent) · \(uploadDetail)\(cleanupDetail)"
        alert.addButton(withTitle: "Transcribe with \(route.provider)")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: win) { [weak self] confirm in
          guard let self else { return }
          self.activeModalCount = max(0, self.activeModalCount - 1)
          if confirm == .alertFirstButtonReturn {
            self.recorder.importFile(file)
          }
        }
      }
    }
  }

  // MARK: - Studio Main View (Zero NSStackView / Zero CoreAutoLayout / Zero NSButton / Zero ColorSync LUTs)

  @MainActor
  private final class MacStudioContentView: NSView, NSTextViewDelegate {
    private let recorder: Recorder
    private weak var host: MacStudioWindowController?

    override var isFlipped: Bool { true }

    // Chrome & static layers (no NSView/CABackingStore/NSTextFieldCell overhead!)
    private var trafficLights: MacTrafficLightsView!
    var closeButtonView: NSView? { trafficLights?.closeProxy }
    private let birdLayer = CALayer()
    private let deckLayer = CALayer()
    private let statusDotLayer = CALayer()
    private let cardLayer = CALayer()
    private let sepLayer = CALayer()

    // Header
    private let versionLayer = MacStudioContentView.makeTextLayer(
      BuildIdentity.label, font: .monospacedSystemFont(ofSize: 10, weight: .regular),
      color: NSColor.secondaryLabelColor.cgColor)
    private let titleLayer = MacStudioContentView.makeTextLayer(
      "Yapperly", font: .systemFont(ofSize: 24, weight: .bold), color: MacTheme.labelColor(dark: false).cgColor)
    private var toolsButton: MacClickButton!
    private var settingsButton: MacClickButton!

    // Blue Deck
    private let statusLayer = MacStudioContentView.makeTextLayer(
      "Ready", font: .systemFont(ofSize: 15, weight: .semibold), color: MacTheme.whiteCG)
    private let timerLayer = MacStudioContentView.makeTextLayer(
      "00:00", font: .monospacedDigitSystemFont(ofSize: 13, weight: .regular),
      color: MacTheme.whiteCG, alignment: .right)
    private let guidanceLayer = MacStudioContentView.makeTextLayer(
      "", font: .systemFont(ofSize: 13), color: MacTheme.whiteCG, wrapped: true)
    private var waveform: MacWaveformView?
    private var cancelButton: MacClickButton?
    private var translateFinishButton: MacClickButton?
    private var primaryButton: MacClickButton!
    private var primarySpinner: MacSpinnerView?
    private let primaryIconLayer = CALayer()
    private let primaryTitleLayer = MacStudioContentView.makeTextLayer(
      "Start dictation", font: .systemFont(ofSize: 14, weight: .semibold), color: MacTheme.songCG)
    private var lastPrimaryIconKind: PrimaryIconKind?
    private enum PrimaryIconKind: Equatable { case mic, stop, key, gear }

    // Lazy banners (zero allocation at launch)
    private var failedCaption: NSTextField?
    private var retryButton: MacClickButton?
    private var discardButton: MacClickButton?
    private var noticeLayer: CALayer?
    private var noticeLabel: NSTextField?
    private var noticeDismissButton: MacClickButton?

    // Transcript card (with LAZY NSTextView!)
    private let transcriptTitleLayer = MacStudioContentView.makeTextLayer(
      "Transcript", font: .systemFont(ofSize: 15, weight: .semibold), color: MacTheme.labelColor(dark: false).cgColor)
    private var restoreButton: MacClickButton?
    private var translationSwapButton: MacClickButton?
    private var translateTranscriptButton: MacClickButton?
    private var clearButton: MacClickButton!
    private var copyButton: MacClickButton!
    private var placeholderButton: MacClickButton?
    private var transcriptScroll: NSScrollView?
    private var transcriptTextView: NSTextView?
    private var updatingTextView = false
    private var draftLabel: NSTextField?
    private let routeFooterLayer = MacStudioContentView.makeTextLayer(
      "", font: .systemFont(ofSize: 11), color: MacTheme.secondaryLabelColor(dark: false).cgColor)
    private var cleanupFooterLayer: CATextLayer?
    private var translationFooterLayer: CATextLayer?
    private let wordCountLayer = MacStudioContentView.makeTextLayer(
      "0 words", font: .systemFont(ofSize: 11),
      color: MacTheme.secondaryLabelColor(dark: false).cgColor, alignment: .right)

    private static let titleFont = NSFont.systemFont(ofSize: 24, weight: .bold)
    private static let statusFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
    private static let timerFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    private static let guidanceFont = NSFont.systemFont(ofSize: 13)
    private static let primaryFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
    private static let sectionFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
    private static let footerFont = NSFont.systemFont(ofSize: 11)

    private static func makeTextLayer(
      _ text: String,
      font: NSFont,
      color: CGColor,
      wrapped: Bool = false,
      alignment: CATextLayerAlignmentMode = .left
    ) -> CATextLayer {
      let tl = CATextLayer()
      tl.string = text
      tl.font = font
      tl.fontSize = font.pointSize
      tl.foregroundColor = color
      tl.isWrapped = wrapped
      tl.alignmentMode = alignment
      tl.truncationMode = wrapped ? .none : .end
      tl.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
      return tl
    }

    private static func measureText(_ text: String, font: NSFont, maxWidth: CGFloat? = nil) -> CGSize {
      if let maxWidth {
        return MacTextMeasure.wrapped(text, font: font, maxWidth: maxWidth)
      }
      return MacTextMeasure.singleLine(text, font: font)
    }

    // Bottom shortcut button
    private var shortcutButton: MacClickButton!
    private var copied = false
    private var copiedResetTask: Task<Void, Never>?

    init(frame: NSRect, recorder: Recorder, host: MacStudioWindowController) {
      self.recorder = recorder
      self.host = host
      super.init(frame: frame)
      autoresizingMask = [.width, .height]
      wantsLayer = true
      layer?.cornerRadius = 16
      layer?.masksToBounds = true
      layer?.borderWidth = 1
      buildUI()
      applyAppearanceColors()
      refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func teardown() {
      copiedResetTask?.cancel()
      copiedResetTask = nil
      primarySpinner?.stopAnimating()
      transcriptTextView?.delegate = nil
      transcriptTextView = nil
      transcriptScroll = nil
      birdLayer.contents = nil
      deckLayer.contents = nil
      primaryIconLayer.contents = nil
      subviews.forEach { $0.removeFromSuperview() }
      layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    func refreshWindowKeyState() {
      trafficLights.refreshKeyState()
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyAppearanceColors()
    }

    private func applyAppearanceColors() {
      let dark = MacTheme.isDark(effectiveAppearance)
      let primary = MacTheme.labelColor(dark: dark)
      let secondary = MacTheme.secondaryLabelColor(dark: dark)
      let primaryCG = primary.cgColor
      let secondaryCG = secondary.cgColor

      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer?.backgroundColor = MacTheme.canvasCG(dark: dark)
      layer?.borderColor = MacTheme.windowBorderCG(dark: dark)
      cardLayer.backgroundColor = MacTheme.cardCG(dark: dark)
      sepLayer.backgroundColor = MacTheme.separatorCG(dark: dark)
      titleLayer.foregroundColor = primaryCG
      versionLayer.foregroundColor = secondaryCG
      transcriptTitleLayer.foregroundColor = primaryCG
      routeFooterLayer.foregroundColor = secondaryCG
      cleanupFooterLayer?.foregroundColor = secondaryCG
      translationFooterLayer?.foregroundColor = secondaryCG
      wordCountLayer.foregroundColor = secondaryCG
      CATransaction.commit()

      noticeLabel?.textColor = primary
      failedCaption?.textColor = secondary
      draftLabel?.textColor = secondary
      transcriptTextView?.textColor = primary
    }

    private func buildUI() {
      guard let rootLayer = layer else { return }

      // Background chrome layers
      birdLayer.cornerRadius = 11
      birdLayer.masksToBounds = true
      birdLayer.contentsGravity = .resizeAspectFill
      birdLayer.backgroundColor = MacTheme.songCG
      rootLayer.addSublayer(birdLayer)
      // Decode Songbird.png right after the first window frame so ImageIO/disk I/O stays off mainWindowOnscreen.
      DispatchQueue.main.async { [weak self] in
        guard let self, let cg = MacAssets.songbirdCG(pointSize: 38) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.birdLayer.contents = cg
        CATransaction.commit()
      }

      deckLayer.cornerRadius = 25
      deckLayer.masksToBounds = true
      deckLayer.contentsGravity = .resize
      deckLayer.contents = MacAssets.gradientCG(colors: [MacTheme.songCG, MacTheme.songDeepCG])
      rootLayer.addSublayer(deckLayer)

      statusDotLayer.cornerRadius = 4
      rootLayer.addSublayer(statusDotLayer)

      cardLayer.cornerRadius = 20
      cardLayer.masksToBounds = true
      rootLayer.addSublayer(cardLayer)

      rootLayer.addSublayer(sepLayer)

      // Pure CATextLayers (zero NSTextFieldCell / AppKit text machinery at launch)
      rootLayer.addSublayer(titleLayer)
      rootLayer.addSublayer(versionLayer)
      rootLayer.addSublayer(statusLayer)
      rootLayer.addSublayer(timerLayer)
      rootLayer.addSublayer(guidanceLayer)
      rootLayer.addSublayer(transcriptTitleLayer)
      rootLayer.addSublayer(routeFooterLayer)
      rootLayer.addSublayer(wordCountLayer)

      // Traffic lights
      trafficLights = MacTrafficLightsView(
        onClose: { [weak self] in self?.host?.performWindowClose() },
        onMinimize: { [weak self] in self?.host?.performWindowMinimize() },
        onZoom: { [weak self] in self?.host?.performWindowZoom() })
      addSubview(trafficLights)

      // Header buttons
      toolsButton = MacClickButton(
        fill: { dark, active in
          active ? MacTheme.pillFillCG(dark: dark, active: true) : MacTheme.clearCG
        },
        cornerRadius: 18,
        iconPointSize: 20,
        iconResolver: { dark in
          let c =
            dark
            ? CGColor(srgbRed: 0.90, green: 0.90, blue: 0.92, alpha: 1)
            : CGColor(srgbRed: 0.16, green: 0.16, blue: 0.18, alpha: 1)
          return MacAssets.glyphEllipsisCG(size: 20, color: c)
        },
        onClick: { [weak self] in self?.showToolsMenu() })
      toolsButton.toolTip = "Dictation tools"
      toolsButton.accessibilityText = "Dictation tools"
      addSubview(toolsButton)

      settingsButton = MacClickButton(
        fill: { dark, active in MacTheme.pillFillCG(dark: dark, active: active) },
        cornerRadius: 19,
        iconPointSize: 18,
        iconResolver: { dark in
          let c =
            dark
            ? CGColor(srgbRed: 0.90, green: 0.90, blue: 0.92, alpha: 1)
            : CGColor(srgbRed: 0.16, green: 0.16, blue: 0.18, alpha: 1)
          return MacAssets.glyphSlidersCG(size: 18, color: c)
        },
        onClick: { [weak self] in self?.openSettings() })
      settingsButton.toolTip = "Settings"
      settingsButton.accessibilityText = "Settings"
      addSubview(settingsButton)

      // Primary CTA button
      primaryButton = MacClickButton(
        fill: { _, active in
          active
            ? CGColor(srgbRed: 0.94, green: 0.95, blue: 0.99, alpha: 1)
            : MacTheme.whiteCG
        },
        cornerRadius: 23,
        onClick: { [weak self] in self?.primaryTapped() })
      primaryButton.accessibilityText = "Start dictation"
      primaryIconLayer.contentsGravity = .resizeAspect
      primaryButton.layer?.addSublayer(primaryIconLayer)
      primaryButton.layer?.addSublayer(primaryTitleLayer)
      addSubview(primaryButton)

      // Transcript card buttons
      clearButton = makeInlinePill("Clear") { [weak self] in self?.confirmClear() }
      clearButton.toolTip = "Clear"
      addSubview(clearButton)

      copyButton = makeInlinePill("Copy") { [weak self] in self?.copyTranscript() }
      addSubview(copyButton)

      // Lazy editor placeholder (zero NSTextView/TextKit at launch)
      let ph = MacClickButton(
        title: "Your words will appear here.",
        font: .systemFont(ofSize: 13),
        textColor: { dark, _ in MacTheme.secondaryLabelColor(dark: dark) },
        fill: { _, _ in MacTheme.clearCG },
        horizontalPadding: 2,
        verticalPadding: 4,
        alignment: .left,
        onClick: { [weak self] in self?.activateEditor() })
      ph.accessibilityText = "Transcript editor"
      addSubview(ph)
      placeholderButton = ph

      // Bottom shortcut button
      shortcutButton = MacClickButton(
        title: "",
        font: .systemFont(ofSize: 13),
        textColor: { dark, _ in MacTheme.secondaryLabelColor(dark: dark) },
        fill: { dark, active in
          active ? MacTheme.pillFillCG(dark: dark, active: false) : MacTheme.clearCG
        },
        cornerRadius: 8,
        horizontalPadding: 10,
        verticalPadding: 4,
        onClick: { [weak self] in self?.openExtras() })
      addSubview(shortcutButton)
    }

    private func makeInlinePill(_ title: String, action: @escaping () -> Void) -> MacClickButton {
      MacClickButton(
        title: title,
        font: .systemFont(ofSize: 11.5, weight: .medium),
        textColor: { dark, enabled in
          enabled ? MacTheme.labelColor(dark: dark) : MacTheme.disabledLabelColor(dark: dark)
        },
        fill: { dark, active in MacTheme.pillFillCG(dark: dark, active: active) },
        cornerRadius: 6,
        horizontalPadding: 9,
        verticalPadding: 3,
        onClick: action)
    }

    override func layout() {
      super.layout()
      let w = bounds.width
      let h = bounds.height
      guard w > 0, h > 0 else { return }

      CATransaction.begin()
      CATransaction.setDisableActions(true)

      let pad: CGFloat = 20
      let contentW = max(100, w - pad * 2)

      // Traffic lights
      trafficLights.frame = CGRect(x: 14, y: 12, width: 52, height: 12)

      // 1. Header (y = 34, height = 38)
      var y: CGFloat = 34
      birdLayer.frame = CGRect(x: pad, y: y, width: 38, height: 38)
      let titleSz = Self.measureText("Yapperly", font: Self.titleFont)
      titleLayer.frame = CGRect(
        x: pad + 48,
        y: y + round((38 - titleSz.height) / 2),
        width: min(220, contentW - 140),
        height: titleSz.height)
      settingsButton.frame = CGRect(x: w - pad - 38, y: y, width: 38, height: 38)
      toolsButton.frame = CGRect(x: settingsButton.frame.minX - 10 - 36, y: y + 1, width: 36, height: 36)
      let versionX = titleLayer.frame.minX + titleSz.width + 10
      versionLayer.frame = CGRect(
        x: versionX, y: y + 13, width: max(0, toolsButton.frame.minX - versionX - 6), height: 14)
      y += 38 + 16

      // 2. Blue Deck
      let deckTop = y
      let deckPad: CGFloat = 20
      let deckInnerW = contentW - deckPad * 2
      var dy = deckTop + deckPad

      let statusText = (statusLayer.string as? String) ?? ""
      let timerText = (timerLayer.string as? String) ?? ""
      let statusSz = Self.measureText(statusText, font: Self.statusFont)
      let timerSz = Self.measureText(timerText, font: Self.timerFont)
      let statusRowH = max(statusSz.height, timerSz.height, 18)
      statusDotLayer.frame = CGRect(
        x: pad + deckPad, y: dy + round((statusRowH - 8) / 2), width: 8, height: 8)
      statusLayer.frame = CGRect(
        x: pad + deckPad + 16, y: dy + round((statusRowH - statusSz.height) / 2),
        width: max(80, deckInnerW - 80), height: statusSz.height)
      timerLayer.frame = CGRect(
        x: pad + contentW - deckPad - 60, y: dy + round((statusRowH - timerSz.height) / 2),
        width: 60, height: timerSz.height)
      dy += statusRowH + 14

      if !guidanceLayer.isHidden {
        let gText = (guidanceLayer.string as? String) ?? ""
        let gSize = Self.measureText(gText, font: Self.guidanceFont, maxWidth: deckInnerW)
        guidanceLayer.frame = CGRect(x: pad + deckPad, y: dy, width: deckInnerW, height: gSize.height)
        dy += gSize.height + 16
      } else if let wf = waveform, !wf.isHidden {
        wf.frame = CGRect(x: pad + deckPad, y: dy, width: deckInnerW, height: 50)
        dy += 50 + 16
      }

      // Action row (height 46)
      let showCancel = cancelButton.map { !$0.isHidden } ?? false
      let showTranslateFinish = translateFinishButton.map { !$0.isHidden } ?? false
      var primaryX = pad + deckPad
      var primaryW = deckInnerW
      if showCancel, let cb = cancelButton {
        cb.frame = CGRect(x: primaryX, y: dy + 3.5, width: 39, height: 39)
        primaryX += 39 + 12
        primaryW -= 39 + 12
      }
      var translateW: CGFloat = 0
      if showTranslateFinish, let tb = translateFinishButton {
        translateW = max(72, ceil(tb.measuredSize().width))
        primaryW -= translateW + 10
      }
      primaryButton.frame = CGRect(x: primaryX, y: dy, width: max(80, primaryW), height: 46)
      if showTranslateFinish, let tb = translateFinishButton {
        tb.frame = CGRect(
          x: primaryButton.frame.maxX + 10, y: dy, width: translateW, height: 46)
      }
      let primaryText = (primaryTitleLayer.string as? String) ?? ""
      let primarySz = Self.measureText(primaryText, font: Self.primaryFont)
      let iconW: CGFloat = 15
      let spacing: CGFloat = 8
      let totalInnerW = iconW + spacing + primarySz.width
      let innerStartX = round((primaryButton.bounds.width - totalInnerW) / 2)
      let iconFrame = CGRect(
        x: innerStartX, y: round((46 - iconW) / 2), width: iconW, height: iconW)
      primaryIconLayer.frame = iconFrame
      primarySpinner?.frame = CGRect(x: innerStartX, y: round((46 - 14) / 2), width: 14, height: 14)
      primaryTitleLayer.frame = CGRect(
        x: innerStartX + iconW + spacing,
        y: round((46 - primarySz.height) / 2),
        width: primarySz.width,
        height: primarySz.height)

      dy += 46 + deckPad
      deckLayer.frame = CGRect(x: pad, y: deckTop, width: contentW, height: dy - deckTop)
      y = dy + 16

      // 3. Optional Failed banner
      if let fc = failedCaption, !fc.isHidden, let rb = retryButton, let db = discardButton {
        let cSize = fc.sizeThatFits(NSSize(width: contentW, height: 80))
        fc.frame = CGRect(x: pad, y: y, width: contentW, height: ceil(cSize.height))
        y += ceil(cSize.height) + 6
        let rSz = rb.measuredSize()
        let dSz = db.measuredSize()
        rb.frame = CGRect(x: pad, y: y, width: rSz.width, height: rSz.height)
        db.frame = CGRect(x: pad + rSz.width + 8, y: y, width: dSz.width, height: dSz.height)
        y += max(rSz.height, dSz.height) + 14
      }

      // 4. Optional Notice banner
      if let nl = noticeLayer, !nl.isHidden, let lbl = noticeLabel, let dBtn = noticeDismissButton {
        let textW = contentW - 24 - 28
        let lSize = lbl.sizeThatFits(NSSize(width: textW, height: 120))
        let cardH = max(36, ceil(lSize.height) + 20)
        nl.frame = CGRect(x: pad, y: y, width: contentW, height: cardH)
        lbl.frame = CGRect(x: pad + 12, y: y + round((cardH - ceil(lSize.height)) / 2), width: textW, height: ceil(lSize.height))
        dBtn.frame = CGRect(x: pad + contentW - 12 - 20, y: y + round((cardH - 20) / 2), width: 20, height: 20)
        y += cardH + 14
      }

      // 5. Bottom shortcut button (pinned to bottom - 18)
      let scSize = shortcutButton.measuredSize()
      let shortcutY = h - 18 - scSize.height
      shortcutButton.frame = CGRect(
        x: round((w - scSize.width) / 2),
        y: shortcutY,
        width: scSize.width,
        height: scSize.height)

      // 6. Transcript Card fills remaining vertical space
      let cardTop = y
      let cardH = max(160, shortcutY - 14 - cardTop)
      cardLayer.frame = CGRect(x: pad, y: cardTop, width: contentW, height: cardH)

      let cPad: CGFloat = 16
      let cInnerW = contentW - cPad * 2
      let chY = cardTop + 14
      let tTitleSz = Self.measureText("Transcript", font: Self.sectionFont)
      transcriptTitleLayer.frame = CGRect(
        x: pad + cPad, y: chY, width: tTitleSz.width, height: tTitleSz.height)

      let copySz = copyButton.measuredSize()
      let clearSz = clearButton.measuredSize()
      let pillY = chY + round((tTitleSz.height - copySz.height) / 2)
      var rightX = pad + contentW - cPad
      copyButton.frame = CGRect(x: rightX - copySz.width, y: pillY, width: copySz.width, height: copySz.height)
      rightX -= copySz.width + 6
      clearButton.frame = CGRect(x: rightX - clearSz.width, y: pillY, width: clearSz.width, height: clearSz.height)
      rightX -= clearSz.width + 6
      if let tb = translateTranscriptButton, !tb.isHidden {
        let tSz = tb.measuredSize()
        tb.frame = CGRect(x: rightX - tSz.width, y: pillY, width: tSz.width, height: tSz.height)
        rightX -= tSz.width + 6
      }
      if let sb = translationSwapButton, !sb.isHidden {
        let sSz = sb.measuredSize()
        sb.frame = CGRect(x: rightX - sSz.width, y: pillY, width: sSz.width, height: sSz.height)
        rightX -= sSz.width + 6
      }
      if let rb = restoreButton, !rb.isHidden {
        let rSz = rb.measuredSize()
        rb.frame = CGRect(x: rightX - rSz.width, y: pillY, width: rSz.width, height: rSz.height)
      }

      // Footer at bottom of card
      let routeText = (routeFooterLayer.string as? String) ?? ""
      let wordText = (wordCountLayer.string as? String) ?? ""
      let routeSz = Self.measureText(routeText, font: Self.footerFont)
      let wordSz = Self.measureText(wordText, font: Self.footerFont)
      let footerH = max(routeSz.height, wordSz.height, 14)
      let footerY = cardTop + cardH - 12 - footerH
      routeFooterLayer.frame = CGRect(
        x: pad + cPad, y: footerY, width: routeSz.width, height: footerH)
      var footerRightX = routeFooterLayer.frame.maxX
      if let cfl = cleanupFooterLayer, !cfl.isHidden {
        let cfSz = Self.measureText("✦ Cleanup", font: Self.footerFont)
        cfl.frame = CGRect(
          x: footerRightX + 6, y: footerY, width: cfSz.width, height: footerH)
        footerRightX = cfl.frame.maxX
      }
      if let tfl = translationFooterLayer, !tfl.isHidden {
        let tfText = (tfl.string as? String) ?? ""
        let tfSz = Self.measureText(tfText, font: Self.footerFont)
        tfl.frame = CGRect(
          x: footerRightX + 6, y: footerY, width: tfSz.width, height: footerH)
      }
      wordCountLayer.frame = CGRect(
        x: pad + contentW - cPad - max(60, wordSz.width), y: footerY,
        width: max(60, wordSz.width), height: footerH)

      let sepY = footerY - 10
      sepLayer.frame = CGRect(x: pad + cPad, y: sepY, width: cInnerW, height: 1)

      // Optional draft above separator
      var editorBottom = sepY - 8
      if let dl = draftLabel, !dl.isHidden {
        let dSize = dl.sizeThatFits(NSSize(width: cInnerW, height: 60))
        let dh = min(54, ceil(dSize.height))
        dl.frame = CGRect(x: pad + cPad, y: editorBottom - dh, width: cInnerW, height: dh)
        editorBottom -= dh + 8
      }

      let editorTop = chY + tTitleSz.height + 10
      let editorH = max(40, editorBottom - editorTop)
      let editorRect = CGRect(x: pad + cPad, y: editorTop, width: cInnerW, height: editorH)
      if let ph = placeholderButton {
        ph.frame = CGRect(x: editorRect.minX, y: editorRect.minY, width: editorRect.width, height: 24)
      }
      if let scroll = transcriptScroll {
        scroll.frame = editorRect
      }

      CATransaction.commit()
    }

    private func ensureTextViewLoaded(focus: Bool = false) {
      if transcriptTextView == nil {
        placeholderButton?.removeFromSuperview()
        placeholderButton = nil
        let (scroll, tv) = makeLeanTextView(font: .systemFont(ofSize: 13))
        scroll.translatesAutoresizingMaskIntoConstraints = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        tv.drawsBackground = false
        tv.textColor = MacTheme.labelColor(dark: MacTheme.isDark(effectiveAppearance))
        tv.textContainerInset = NSSize(width: 0, height: 4)
        tv.delegate = self
        addSubview(scroll)
        transcriptScroll = scroll
        transcriptTextView = tv
        needsLayout = true
        layoutSubtreeIfNeeded()
      }
      if focus, let tv = transcriptTextView {
        window?.makeFirstResponder(tv)
      }
    }

    private func activateEditor() {
      guard !recorder.busy else { return }
      ensureTextViewLoaded(focus: true)
    }

    func textDidChange(_ notification: Notification) {
      guard !updatingTextView, let tv = transcriptTextView else { return }
      recorder.text = tv.string
    }

    func refreshWaveform() {
      if recorder.flow.phase == .recording {
        ensureWaveform().history = recorder.microphoneHistory
      } else {
        waveform?.history = MicrophoneHistory()
      }
    }

    private func ensureWaveform() -> MacWaveformView {
      if let waveform { return waveform }
      let wf = MacWaveformView()
      addSubview(wf)
      waveform = wf
      return wf
    }

    private func ensureCancelButton() -> MacClickButton {
      if let cancelButton { return cancelButton }
      let cb = MacClickButton(
        fill: { _, active in MacTheme.whiteAlphaCG(active ? 0.28 : 0.18) },
        cornerRadius: 19.5,
        cgIcon: MacAssets.glyphXCG(size: 14, color: MacTheme.whiteCG),
        iconPointSize: 14,
        onClick: { [weak self] in self?.cancelTapped() })
      cb.toolTip = "Cancel"
      cb.accessibilityText = "Cancel"
      addSubview(cb)
      cancelButton = cb
      return cb
    }

    private func ensureSpinner() -> MacSpinnerView {
      if let primarySpinner { return primarySpinner }
      let sp = MacSpinnerView(color: MacTheme.songCG)
      primaryButton.addSubview(sp)
      primarySpinner = sp
      return sp
    }

    private func ensureRestoreButton() -> MacClickButton {
      if let restoreButton { return restoreButton }
      let rb = makeInlinePill("Restore") { [weak self] in self?.restoreOriginal() }
      rb.toolTip = "Restore original"
      addSubview(rb)
      restoreButton = rb
      return rb
    }

    private func ensureTranslateFinishButton() -> MacClickButton {
      if let translateFinishButton { return translateFinishButton }
      let tb = MacClickButton(
        title: "→ EN",
        font: .systemFont(ofSize: 13.5, weight: .semibold),
        textColor: { _, _ in MacTheme.white },
        fill: { _, active in MacTheme.whiteAlphaCG(active ? 0.30 : 0.20) },
        cornerRadius: 23,
        horizontalPadding: 14,
        verticalPadding: 0,
        onClick: { [weak self] in self?.translateFinishTapped() })
      addSubview(tb)
      translateFinishButton = tb
      return tb
    }

    private func ensureTranslationSwapButton() -> MacClickButton {
      if let translationSwapButton { return translationSwapButton }
      let sb = makeInlinePill("Original") { [weak self] in self?.swapTranslationTapped() }
      sb.toolTip = "Swap translation and original"
      addSubview(sb)
      translationSwapButton = sb
      return sb
    }

    private func ensureTranslateTranscriptButton() -> MacClickButton {
      if let translateTranscriptButton { return translateTranscriptButton }
      let tb = makeInlinePill("Translate ▾") { [weak self] in self?.showTranslateMenu() }
      tb.toolTip = "Translate transcript"
      addSubview(tb)
      translateTranscriptButton = tb
      return tb
    }

    private func ensureCleanupFooterLayer() -> CATextLayer {
      if let cleanupFooterLayer { return cleanupFooterLayer }
      let tl = Self.makeTextLayer(
        "✦ Cleanup", font: Self.footerFont,
        color: MacTheme.secondaryLabelColor(dark: MacTheme.isDark(effectiveAppearance)).cgColor)
      layer?.addSublayer(tl)
      cleanupFooterLayer = tl
      return tl
    }

    private func ensureTranslationFooterLayer() -> CATextLayer {
      if let translationFooterLayer { return translationFooterLayer }
      let tl = Self.makeTextLayer(
        "", font: Self.footerFont,
        color: MacTheme.secondaryLabelColor(dark: MacTheme.isDark(effectiveAppearance)).cgColor)
      layer?.addSublayer(tl)
      translationFooterLayer = tl
      return tl
    }

    private func studioTranslationTarget() -> TranslationTarget? {
      recorder.options.macTranslationTarget { account in
        Vault.cachedContains(account) ?? Vault.contains(account)
      }
    }

    private func ensureDraftLabel() -> NSTextField {
      if let draftLabel { return draftLabel }
      let base = NSFont.systemFont(ofSize: 13)
      let italic =
        NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(.italic), size: 13) ?? base
      let lbl = makeMacLabel(
        "", font: italic,
        color: MacTheme.secondaryLabelColor(dark: MacTheme.isDark(effectiveAppearance)),
        wrapping: true, useAutoLayout: false)
      lbl.maximumNumberOfLines = 3
      addSubview(lbl)
      draftLabel = lbl
      return lbl
    }

    private func ensureFailedBanner() {
      guard failedCaption == nil else { return }
      let caption = makeMacLabel(
        "Failed audio stays in memory for five minutes. Retry uses the original settings and may incur charges.",
        font: .systemFont(ofSize: 11),
        color: MacTheme.secondaryLabelColor(dark: MacTheme.isDark(effectiveAppearance)),
        wrapping: true, useAutoLayout: false)
      let retry = MacClickButton(
        title: "Retry",
        font: .systemFont(ofSize: 12, weight: .medium),
        textColor: { dark, _ in MacTheme.labelColor(dark: dark) },
        fill: { dark, active in MacTheme.pillFillCG(dark: dark, active: active) },
        cornerRadius: 6,
        horizontalPadding: 10,
        verticalPadding: 4,
        onClick: { [weak self] in self?.retryTapped() })
      let discard = MacClickButton(
        title: "Discard",
        font: .systemFont(ofSize: 12),
        textColor: { dark, _ in MacTheme.secondaryLabelColor(dark: dark) },
        fill: { dark, active in MacTheme.pillFillCG(dark: dark, active: active) },
        cornerRadius: 6,
        horizontalPadding: 10,
        verticalPadding: 4,
        onClick: { [weak self] in self?.discardFailed() })
      addSubview(caption)
      addSubview(retry)
      addSubview(discard)
      failedCaption = caption
      retryButton = retry
      discardButton = discard
    }

    private func ensureNoticeBanner() {
      guard noticeLayer == nil else { return }
      let nl = CALayer()
      nl.cornerRadius = 14
      nl.backgroundColor = MacTheme.noticeFillCG
      layer?.addSublayer(nl)
      let lbl = makeMacLabel(
        "", font: .systemFont(ofSize: 13),
        color: MacTheme.labelColor(dark: MacTheme.isDark(effectiveAppearance)),
        wrapping: true, useAutoLayout: false)
      let btn = MacClickButton(
        fill: { _, _ in MacTheme.clearCG },
        cornerRadius: 10,
        iconPointSize: 12,
        iconResolver: { dark in
          let c =
            dark
            ? CGColor(srgbRed: 0.85, green: 0.85, blue: 0.88, alpha: 1)
            : CGColor(srgbRed: 0.25, green: 0.25, blue: 0.28, alpha: 1)
          return MacAssets.glyphXCG(size: 12, color: c)
        },
        onClick: { [weak self] in self?.dismissNotice() })
      btn.toolTip = "Dismiss"
      btn.accessibilityText = "Dismiss notice"
      addSubview(lbl)
      addSubview(btn)
      noticeLayer = nl
      noticeLabel = lbl
      noticeDismissButton = btn
    }

    func refresh() {
      let phase = recorder.flow.phase
      toolsButton.isEnabled = !recorder.busy
      settingsButton.isEnabled = !recorder.busy

      CATransaction.begin()
      CATransaction.setDisableActions(true)
      statusDotLayer.backgroundColor =
        phase == .recording ? MacTheme.orangeCG : MacTheme.whiteAlphaCG(0.72)
      CATransaction.commit()

      let statusText: String =
        switch phase {
        case .idle:
          switch recorder.consent.next {
          case .provider: "Setup needed"
          case .request: "First dictation"
          case .settings: "Microphone off"
          case .restricted: "Access restricted"
          case .record: "Ready"
          }
        case .preparing: "Connecting…"
        case .recording: "Listening"
        case .finishing: "Finishing…"
        case .translating: "Translating…"
        case .delivering: "Inserting…"
        }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      statusLayer.string = statusText
      timerLayer.string = String(
        format: "%02d:%02d", recorder.seconds / 60, recorder.seconds % 60)

      let guidanceText: String =
        switch recorder.consent.next {
        case .provider: "Add a provider key to record. You can still type and copy text below."
        case .settings: "Allow microphone access in Settings, then return here to start."
        case .restricted:
          "Device restrictions prevent recording. You can still edit and copy text."
        case .request: "Allow microphone access to dictate. " + recorder.options.disclosure
        case .record: recorder.options.disclosure
        }
      guidanceLayer.string = guidanceText
      guidanceLayer.isHidden = phase != .idle
      CATransaction.commit()

      if phase != .idle {
        let wf = ensureWaveform()
        wf.isHidden = false
        wf.history = phase == .recording ? recorder.microphoneHistory : MicrophoneHistory()
      } else {
        waveform?.isHidden = true
      }

      if recorder.flow.canCancel {
        ensureCancelButton().isHidden = false
      } else {
        cancelButton?.isHidden = true
      }

      if phase == .recording, let target = studioTranslationTarget() {
        let tb = ensureTranslateFinishButton()
        tb.isHidden = false
        tb.title = target.compactLabel
        tb.toolTip = "Finish and translate to \(target.name)"
        tb.accessibilityText = "Finish and translate to \(target.name)"
      } else {
        translateFinishButton?.isHidden = true
      }

      let actionText: String =
        if phase != .idle {
          phase == .recording ? "Finish" : statusText
        } else {
          switch recorder.consent.next {
          case .provider: "Set up dictation"
          case .settings: "Open microphone settings"
          case .restricted: "Microphone restricted"
          default: "Start dictation"
          }
        }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      primaryTitleLayer.string = actionText
      CATransaction.commit()
      primaryButton.accessibilityText = actionText

      let isWaiting =
        phase == .preparing || phase == .finishing || phase == .translating || phase == .delivering
      if isWaiting {
        let sp = ensureSpinner()
        sp.isHidden = false
        sp.startAnimating()
        primaryIconLayer.isHidden = true
      } else {
        primarySpinner?.stopAnimating()
        primarySpinner?.isHidden = true
        primaryIconLayer.isHidden = false
        let desiredKind: PrimaryIconKind =
          if phase == .recording {
            .stop
          } else {
            switch recorder.consent.next {
            case .provider: .key
            case .settings: .gear
            default: .mic
            }
          }
        if lastPrimaryIconKind != desiredKind {
          lastPrimaryIconKind = desiredKind
          CATransaction.begin()
          CATransaction.setDisableActions(true)
          switch desiredKind {
          case .stop: primaryIconLayer.contents = MacAssets.glyphStopSquareCG(size: 13, color: MacTheme.songCG)
          case .key: primaryIconLayer.contents = MacAssets.glyphKeyCG(size: 15, color: MacTheme.songCG)
          case .gear: primaryIconLayer.contents = MacAssets.glyphGearCG(size: 15, color: MacTheme.songCG)
          case .mic: primaryIconLayer.contents = MacAssets.glyphMicCG(size: 15, color: MacTheme.songCG)
          }
          CATransaction.commit()
        }
      }
      primaryButton.isEnabled =
        !isWaiting && !(phase == .idle && recorder.consent.next == .restricted)

      // Lazy Failed banner
      if let take = recorder.failed, !recorder.busy {
        ensureFailedBanner()
        failedCaption?.isHidden = false
        retryButton?.isHidden = false
        discardButton?.isHidden = false
        retryButton?.title = "Retry with \(take.options.route.provider)"
      } else {
        failedCaption?.isHidden = true
        retryButton?.isHidden = true
        discardButton?.isHidden = true
      }

      // Lazy Notice banner
      if !recorder.notice.isEmpty {
        ensureNoticeBanner()
        noticeLayer?.isHidden = false
        noticeLabel?.isHidden = false
        noticeDismissButton?.isHidden = false
        noticeLabel?.stringValue = recorder.notice
      } else {
        noticeLayer?.isHidden = true
        noticeLabel?.isHidden = true
        noticeDismissButton?.isHidden = true
      }

      // Transcript card
      let interactive =
        !recorder.busy && !recorder.translatingTranscript && !recorder.showingSetup
        && !recorder.showingExtras
      if let pair = recorder.translation {
        let sb = ensureTranslationSwapButton()
        sb.isHidden = false
        sb.title = pair.toggleTitle
        sb.accessibilityText = "Switch to \(pair.toggleTitle)"
        sb.isEnabled = interactive
        restoreButton?.isHidden = true
      } else {
        translationSwapButton?.isHidden = true
        let showRestore = !recorder.original.isEmpty && recorder.original != recorder.text
        if showRestore {
          let rb = ensureRestoreButton()
          rb.isHidden = false
          rb.isEnabled = interactive
        } else {
          restoreButton?.isHidden = true
        }
      }
      let canTranslateTranscript =
        recorder.options.translate && !recorder.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      if canTranslateTranscript || recorder.translatingTranscript {
        let tb = ensureTranslateTranscriptButton()
        tb.isHidden = false
        tb.title = recorder.translatingTranscript ? "Translating…" : "Translate ▾"
        tb.isEnabled = interactive
      } else {
        translateTranscriptButton?.isHidden = true
      }
      clearButton.isEnabled = interactive && !recorder.text.isEmpty
      copyButton.isEnabled = interactive && !recorder.text.isEmpty
      copyButton.title = copied ? "✓ Copied" : "Copy"

      if !recorder.text.isEmpty {
        ensureTextViewLoaded(focus: false)
      }
      if let tv = transcriptTextView {
        if tv.string != recorder.text {
          updatingTextView = true
          tv.string = recorder.text
          updatingTextView = false
        }
        tv.isEditable = !recorder.busy && !recorder.translatingTranscript
      }

      if !recorder.draft.isEmpty {
        let dl = ensureDraftLabel()
        dl.stringValue = recorder.draft
        dl.isHidden = false
      } else {
        draftLabel?.isHidden = true
      }

      CATransaction.begin()
      CATransaction.setDisableActions(true)
      routeFooterLayer.string = recorder.options.route.label
      if recorder.options.polish {
        ensureCleanupFooterLayer().isHidden = false
      } else {
        cleanupFooterLayer?.isHidden = true
      }
      if recorder.options.translate {
        let tfl = ensureTranslationFooterLayer()
        tfl.string = "→ " + recorder.options.translationTarget.name
        tfl.isHidden = false
      } else {
        translationFooterLayer?.isHidden = true
      }
      let words = recorder.text.split(whereSeparator: \.isWhitespace).count
      wordCountLayer.string = "\(words) words"
      CATransaction.commit()

      let keyName =
        (DictationKey(rawValue: UserDefaults.standard.string(forKey: "dictationKey") ?? "")
          ?? .command).rawValue
      let modeName =
        (DictationMode(rawValue: UserDefaults.standard.string(forKey: "dictationMode") ?? "")
          ?? .both).rawValue
      shortcutButton.title = "\(keyName)   ·   \(modeName)"
      shortcutButton.isEnabled = !recorder.busy

      needsLayout = true
    }

    // MARK: Actions

    private func showToolsMenu() {
      let menu = NSMenu()
      menu.addItem(
        withTitle: "Writing presets and dictionary", action: #selector(openWriting), keyEquivalent: ""
      ).target = self
      menu.addItem(withTitle: "Microphones", action: #selector(openInputs), keyEquivalent: "").target =
        self
      menu.addItem(withTitle: "Nearby devices", action: #selector(openNearby), keyEquivalent: "")
        .target = self
      menu.addItem(withTitle: "History", action: #selector(openHistory), keyEquivalent: "").target =
        self
      let meetingItem = NSMenuItem(
        title: MacMeetingSession.shared.menuTitle, action: #selector(openMeeting),
        keyEquivalent: "")
      meetingItem.target = self
      meetingItem.isEnabled =
        recorder.consent.next != .provider && MacMeetingSession.shared.menuEnabled
      menu.addItem(meetingItem)
      menu.addItem(
        withTitle: "Transcribe file", action: #selector(openTranscribeFile), keyEquivalent: ""
      ).target = self
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: toolsButton.bounds.height), in: toolsButton)
    }

    @objc private func openWriting() { host?.presentWriting() }
    @objc private func openInputs() { host?.presentInputs() }
    @objc private func openNearby() { host?.presentNearby() }
    @objc private func openHistory() { host?.presentHistory() }
    @objc private func openMeeting() { host?.presentMeeting() }
    @objc private func openTranscribeFile() { host?.presentTranscribeFile() }
    private func openSettings() { host?.presentSettings() }
    private func openExtras() { host?.presentExtras() }

    private func primaryTapped() {
      if recorder.flow.phase == .idle {
        recorder.start()
      } else {
        recorder.stop()
      }
    }

    private func translateFinishTapped() {
      recorder.stop(translate: true)
    }

    private func swapTranslationTapped() {
      recorder.toggleTranslation()
    }

    private func showTranslateMenu() {
      guard let anchor = translateTranscriptButton else { return }
      let menu = NSMenu()
      for (idx, target) in TranslationTarget.allCases.enumerated() {
        let item = NSMenuItem(
          title: "Translate to \(target.name)",
          action: #selector(translateTranscriptMenuItem(_:)), keyEquivalent: "")
        item.target = self
        item.tag = idx
        item.state = target == recorder.options.translationTarget ? .on : .off
        menu.addItem(item)
      }
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height), in: anchor)
    }

    @objc private func translateTranscriptMenuItem(_ sender: NSMenuItem) {
      let targets = TranslationTarget.allCases
      guard sender.tag >= 0, sender.tag < targets.count else { return }
      let target = targets[sender.tag]
      Task { @MainActor [weak self] in
        await self?.recorder.translateTranscript(to: target)
      }
    }

    private func cancelTapped() { recorder.cancel() }
    private func retryTapped() { recorder.retry() }
    private func discardFailed() {
      recorder.failed = nil
      MacMemory.relievePressure()
    }
    private func dismissNotice() { recorder.notice = "" }
    private func restoreOriginal() { recorder.text = recorder.original }

    private func confirmClear() {
      guard let win = window else { return }
      let alert = NSAlert()
      alert.messageText = "Clear this transcript?"
      alert.addButton(withTitle: "Clear")
      alert.addButton(withTitle: "Cancel")
      alert.beginSheetModal(for: win) { [weak self] response in
        guard response == .alertFirstButtonReturn else { return }
        self?.recorder.text = ""
        self?.recorder.original = ""
      }
    }

    private func copyTranscript() {
      let ok = copyText(recorder.text)
      copied = ok
      guard ok else {
        recorder.notice = "Couldn’t copy to the clipboard. Select the text and try again."
        return
      }
      refresh()
      copiedResetTask?.cancel()
      copiedResetTask = Task { [weak self] in
        try? await Task.sleep(for: .seconds(1.3))
        guard !Task.isCancelled, let self else { return }
        self.copied = false
        self.refresh()
      }
    }
  }
#endif
