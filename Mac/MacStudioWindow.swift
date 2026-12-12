#if os(macOS)
  import AppKit
  import UniformTypeIdentifiers
  import YapperCore

  /// Main Yapperly Mac window controller (`510×680`, min `440×560`, `.sRGB`).
  /// Releases its entire view hierarchy on close and calls `MacMemory.relievePressure()`.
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
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 510, height: 680),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered,
        defer: false)
      window.title = "Yapperly"
      window.titleVisibility = .hidden
      window.titlebarAppearsTransparent = true
      window.minSize = NSSize(width: 440, height: 560)
      window.colorSpace = .sRGB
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

    func windowWillClose(_ notification: Notification) {
      if let stateToken { recorder.removeStateObserver(stateToken) }
      if let waveformToken { recorder.removeWaveformObserver(waveformToken) }
      stateToken = nil
      waveformToken = nil
      welcomeView = nil
      studioView = nil
      activePreferences = nil
      activeExtras = nil
      activeInputs = nil
      activeHistory = nil
      activeWriting = nil
      window?.contentView = nil
      MacAssets.clearImageCache()
      let closeHandler = onClose
      onClose = nil
      closeHandler?()
      MacMemory.relievePressure()
    }

    func refreshActiveSheets() {
      activeExtras?.refresh()
    }

    private func handleStateChange() {
      let setup = recorder.showingSetup
      if showingSetupMode != setup {
        showingSetupMode = setup
        if setup {
          studioView = nil
          let welcome = MacWelcomeView(recorder: recorder)
          welcomeView = welcome
          window?.contentView = welcome
        } else {
          welcomeView = nil
          let studio = MacStudioContentView(recorder: recorder, host: self)
          studioView = studio
          window?.contentView = studio
        }
      } else {
        studioView?.refresh()
      }

      if recorder.showingExtras && activeExtras == nil && !setup {
        presentExtras()
      }
    }

    func presentSettings() {
      guard let win = window, !recorder.busy, !recorder.showingSetup, !recorder.showingExtras,
        activePreferences == nil
      else { return }
      activeModalCount += 1
      let sheet = MacPreferencesSheetController(recorder: recorder)
      activePreferences = sheet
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
      activeModalCount += 1
      let sheet = MacInputsSheetController()
      activeInputs = sheet
      sheet.present(on: win) { [weak self] in
        guard let self else { return }
        self.activeInputs = nil
        self.activeModalCount = max(0, self.activeModalCount - 1)
      }
    }

    func presentHistory() {
      guard let win = window, activeHistory == nil else { return }
      activeModalCount += 1
      let sheet = MacHistorySheetController(recorder: recorder)
      activeHistory = sheet
      sheet.present(on: win) { [weak self] in
        guard let self else { return }
        self.activeHistory = nil
        self.activeModalCount = max(0, self.activeModalCount - 1)
      }
    }

    func presentWriting() {
      guard let win = window, activeWriting == nil else { return }
      activeModalCount += 1
      let sheet = MacWritingSheetController(recorder: recorder)
      activeWriting = sheet
      sheet.present(on: win) { [weak self] in
        guard let self else { return }
        self.activeWriting = nil
        self.activeModalCount = max(0, self.activeModalCount - 1)
      }
    }

    func presentMeeting() {
      guard let win = window, recorder.consent.next != .provider else { return }
      do {
        let plugin = try MacExtrasLoader.load()
        activeModalCount += 1
        plugin.presentMeetingSheet(
          on: win,
          providerName: recorder.options.route.provider,
          polishEnabled: recorder.options.polish,
          requestMicrophone: { completion in
            Task { @MainActor in
              let access = await AccessGuide.requestMicrophone()
              completion(access == .allowed)
            }
          },
          onImportPCM: { [weak self] pcm in
            Task { @MainActor in self?.recorder.importPCM(pcm) }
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
                ? "After you accept, Apple Speech transcribes the audio on this device."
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
                try rec.saveStyle(style)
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

  // MARK: - Studio Main View

  @MainActor
  private final class MacStudioContentView: NSView, NSTextViewDelegate {
    private let recorder: Recorder
    private weak var host: MacStudioWindowController?

    // Header
    private let toolsButton = NSButton()
    private let settingsButton = NSButton()

    // Blue Deck
    private let statusDot = NSView()
    private let statusLabel = makeMacLabel(
      "Ready", font: .systemFont(ofSize: 15, weight: .semibold), color: .white)
    private let timerLabel = makeMacLabel(
      "00:00", font: .monospacedDigitSystemFont(ofSize: 13, weight: .regular), color: .white)
    private let guidanceLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 13), color: .white, wrapping: true)
    private let waveform = MacWaveformView()
    private let cancelButton = NSButton()
    private let primaryButton = NSButton()
    private let primarySpinner = NSProgressIndicator()
    private let primaryIcon = NSImageView()
    private let primaryTitle = makeMacLabel(
      "Start dictation", font: .systemFont(ofSize: 14, weight: .semibold), color: MacTheme.song)

    // Failed take retry banner
    private let failedBox = NSStackView()
    private let retryButton = NSButton(title: "Retry", target: nil, action: nil)

    // Notice banner
    private let noticeCard = MacCardView(fillColor: MacTheme.noticeFill, cornerRadius: 14)
    private let noticeLabel = makeMacLabel("", font: .systemFont(ofSize: 13), wrapping: true)

    // Transcript card (with LAZY NSTextView!)
    private let restoreButton = NSButton(title: "Restore", target: nil, action: nil)
    private let clearButton = NSButton(title: "Clear", target: nil, action: nil)
    private let copyButton = NSButton(title: "Copy", target: nil, action: nil)
    private let editorHost = NSView()
    private var placeholderButton: NSButton?
    private var transcriptScroll: NSScrollView?
    private var transcriptTextView: NSTextView?
    private var updatingTextView = false
    private let draftLabel = makeMacLabel(
      "",
      font: NSFontManager.shared.convert(.systemFont(ofSize: 13), toHaveTrait: .italicFontMask),
      color: .secondaryLabelColor, wrapping: true)
    private let routeFooterLabel = makeMacLabel("", font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    private let cleanupFooterLabel = makeMacLabel("✦ Cleanup", font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    private let wordCountLabel = makeMacLabel("0 words", font: .systemFont(ofSize: 11), color: .secondaryLabelColor)

    // Bottom shortcut button
    private let shortcutButton = NSButton(title: "", target: nil, action: nil)
    private var copied = false
    private var copiedResetTask: Task<Void, Never>?

    init(recorder: Recorder, host: MacStudioWindowController) {
      self.recorder = recorder
      self.host = host
      super.init(frame: .zero)
      wantsLayer = true
      updateCanvasBackground()
      buildUI()
      refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateCanvasBackground()
    }

    private func updateCanvasBackground() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = MacTheme.canvas.cgColor
      }
    }

    private func buildUI() {
      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = 16
      root.translatesAutoresizingMaskIntoConstraints = false
      addSubview(root)
      NSLayoutConstraint.activate([
        root.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
        root.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
        root.topAnchor.constraint(equalTo: topAnchor, constant: 32),
        root.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
      ])

      // 1. Header
      let header = NSStackView()
      header.orientation = .horizontal
      header.alignment = .centerY
      header.spacing = 10
      header.translatesAutoresizingMaskIntoConstraints = false

      let bird = NSImageView(image: MacAssets.songbird(pointSize: 38))
      bird.imageScaling = .scaleProportionallyUpOrDown
      bird.wantsLayer = true
      bird.layer?.cornerRadius = 11
      bird.layer?.masksToBounds = true
      bird.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        bird.widthAnchor.constraint(equalToConstant: 38),
        bird.heightAnchor.constraint(equalToConstant: 38),
      ])

      let title = makeMacLabel("Yapperly", font: .systemFont(ofSize: 24, weight: .bold))
      let headerSpacer = NSView()
      headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

      toolsButton.isBordered = false
      toolsButton.title = ""
      toolsButton.image = MacAssets.glyphEllipsis(size: 20)
      toolsButton.toolTip = "Dictation tools"
      toolsButton.setAccessibilityLabel("Dictation tools")
      toolsButton.target = self
      toolsButton.action = #selector(showToolsMenu)
      toolsButton.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        toolsButton.widthAnchor.constraint(equalToConstant: 36),
        toolsButton.heightAnchor.constraint(equalToConstant: 36),
      ])

      settingsButton.isBordered = false
      settingsButton.title = ""
      settingsButton.image = MacAssets.glyphSliders(size: 18)
      settingsButton.toolTip = "Settings"
      settingsButton.setAccessibilityLabel("Settings")
      settingsButton.wantsLayer = true
      settingsButton.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
      settingsButton.layer?.cornerRadius = 19
      settingsButton.target = self
      settingsButton.action = #selector(openSettings)
      settingsButton.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        settingsButton.widthAnchor.constraint(equalToConstant: 38),
        settingsButton.heightAnchor.constraint(equalToConstant: 38),
      ])

      header.addArrangedSubview(bird)
      header.addArrangedSubview(title)
      header.addArrangedSubview(headerSpacer)
      header.addArrangedSubview(toolsButton)
      header.addArrangedSubview(settingsButton)
      root.addArrangedSubview(header)
      header.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      // 2. Blue Gradient Deck
      let deck = MacGradientView(cornerRadius: 25, colors: [MacTheme.song, MacTheme.songDeep])
      deck.translatesAutoresizingMaskIntoConstraints = false
      let deckStack = NSStackView()
      deckStack.orientation = .vertical
      deckStack.alignment = .leading
      deckStack.spacing = 16
      deckStack.translatesAutoresizingMaskIntoConstraints = false
      deck.addSubview(deckStack)
      NSLayoutConstraint.activate([
        deckStack.leadingAnchor.constraint(equalTo: deck.leadingAnchor, constant: 20),
        deckStack.trailingAnchor.constraint(equalTo: deck.trailingAnchor, constant: -20),
        deckStack.topAnchor.constraint(equalTo: deck.topAnchor, constant: 20),
        deckStack.bottomAnchor.constraint(equalTo: deck.bottomAnchor, constant: -20),
      ])

      let statusRow = NSStackView()
      statusRow.orientation = .horizontal
      statusRow.alignment = .centerY
      statusRow.spacing = 8
      statusDot.wantsLayer = true
      statusDot.layer?.cornerRadius = 4
      statusDot.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        statusDot.widthAnchor.constraint(equalToConstant: 8),
        statusDot.heightAnchor.constraint(equalToConstant: 8),
      ])
      let statusSpacer = NSView()
      statusSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      statusRow.addArrangedSubview(statusDot)
      statusRow.addArrangedSubview(statusLabel)
      statusRow.addArrangedSubview(statusSpacer)
      statusRow.addArrangedSubview(timerLabel)
      deckStack.addArrangedSubview(statusRow)
      statusRow.widthAnchor.constraint(equalTo: deckStack.widthAnchor).isActive = true

      deckStack.addArrangedSubview(guidanceLabel)
      guidanceLabel.widthAnchor.constraint(equalTo: deckStack.widthAnchor).isActive = true

      waveform.translatesAutoresizingMaskIntoConstraints = false
      deckStack.addArrangedSubview(waveform)
      NSLayoutConstraint.activate([
        waveform.heightAnchor.constraint(equalToConstant: 50),
        waveform.widthAnchor.constraint(equalTo: deckStack.widthAnchor),
      ])

      let actionRow = NSStackView()
      actionRow.orientation = .horizontal
      actionRow.alignment = .centerY
      actionRow.spacing = 12
      actionRow.translatesAutoresizingMaskIntoConstraints = false

      cancelButton.isBordered = false
      cancelButton.title = ""
      cancelButton.image = MacAssets.glyphX(size: 14, color: .white)
      cancelButton.toolTip = "Cancel"
      cancelButton.setAccessibilityLabel("Cancel")
      cancelButton.wantsLayer = true
      cancelButton.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
      cancelButton.layer?.cornerRadius = 19.5
      cancelButton.target = self
      cancelButton.action = #selector(cancelTapped)
      cancelButton.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        cancelButton.widthAnchor.constraint(equalToConstant: 39),
        cancelButton.heightAnchor.constraint(equalToConstant: 39),
      ])

      primaryButton.isBordered = false
      primaryButton.title = ""
      primaryButton.wantsLayer = true
      primaryButton.layer?.backgroundColor = NSColor.white.cgColor
      primaryButton.layer?.cornerRadius = 23
      primaryButton.target = self
      primaryButton.action = #selector(primaryTapped)
      primaryButton.translatesAutoresizingMaskIntoConstraints = false

      primarySpinner.style = .spinning
      primarySpinner.controlSize = .small
      primarySpinner.isDisplayedWhenStopped = false
      primarySpinner.translatesAutoresizingMaskIntoConstraints = false

      primaryIcon.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        primaryIcon.widthAnchor.constraint(equalToConstant: 15),
        primaryIcon.heightAnchor.constraint(equalToConstant: 15),
      ])

      let primaryInner = NSStackView(views: [primarySpinner, primaryIcon, primaryTitle])
      primaryInner.orientation = .horizontal
      primaryInner.alignment = .centerY
      primaryInner.spacing = 8
      primaryInner.translatesAutoresizingMaskIntoConstraints = false
      primaryButton.addSubview(primaryInner)
      NSLayoutConstraint.activate([
        primaryButton.heightAnchor.constraint(equalToConstant: 46),
        primaryInner.centerXAnchor.constraint(equalTo: primaryButton.centerXAnchor),
        primaryInner.centerYAnchor.constraint(equalTo: primaryButton.centerYAnchor),
      ])

      actionRow.addArrangedSubview(cancelButton)
      actionRow.addArrangedSubview(primaryButton)
      deckStack.addArrangedSubview(actionRow)
      actionRow.widthAnchor.constraint(equalTo: deckStack.widthAnchor).isActive = true

      root.addArrangedSubview(deck)
      deck.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      // 3. Failed Take Retry Banner
      failedBox.orientation = .vertical
      failedBox.alignment = .leading
      failedBox.spacing = 6
      failedBox.translatesAutoresizingMaskIntoConstraints = false
      failedBox.addArrangedSubview(
        makeMacLabel(
          "Failed audio stays in memory for five minutes. Retry uses the original settings and may incur charges.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))
      retryButton.target = self
      retryButton.action = #selector(retryTapped)
      let discardBtn = NSButton(title: "Discard", target: self, action: #selector(discardFailed))
      let failedButtons = NSStackView(views: [retryButton, discardBtn])
      failedButtons.orientation = .horizontal
      failedButtons.spacing = 8
      failedBox.addArrangedSubview(failedButtons)
      root.addArrangedSubview(failedBox)
      failedBox.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      // 4. Notice Banner
      noticeCard.translatesAutoresizingMaskIntoConstraints = false
      let noticeRow = NSStackView()
      noticeRow.orientation = .horizontal
      noticeRow.alignment = .centerY
      noticeRow.spacing = 8
      noticeRow.translatesAutoresizingMaskIntoConstraints = false
      let dismissBtn = NSButton()
      dismissBtn.isBordered = false
      dismissBtn.title = ""
      dismissBtn.image = MacAssets.glyphX(size: 12)
      dismissBtn.toolTip = "Dismiss"
      dismissBtn.target = self
      dismissBtn.action = #selector(dismissNotice)
      dismissBtn.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        dismissBtn.widthAnchor.constraint(equalToConstant: 20),
        dismissBtn.heightAnchor.constraint(equalToConstant: 20),
      ])
      noticeRow.addArrangedSubview(noticeLabel)
      noticeRow.addArrangedSubview(dismissBtn)
      noticeCard.addSubview(noticeRow)
      NSLayoutConstraint.activate([
        noticeRow.leadingAnchor.constraint(equalTo: noticeCard.leadingAnchor, constant: 12),
        noticeRow.trailingAnchor.constraint(equalTo: noticeCard.trailingAnchor, constant: -12),
        noticeRow.topAnchor.constraint(equalTo: noticeCard.topAnchor, constant: 10),
        noticeRow.bottomAnchor.constraint(equalTo: noticeCard.bottomAnchor, constant: -10),
      ])
      root.addArrangedSubview(noticeCard)
      noticeCard.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      // 5. Transcript Card (with LAZY NSTextView)
      let card = MacCardView(fillColor: MacTheme.card, cornerRadius: 20)
      card.translatesAutoresizingMaskIntoConstraints = false
      card.setContentHuggingPriority(.defaultLow, for: .vertical)

      let cardStack = NSStackView()
      cardStack.orientation = .vertical
      cardStack.alignment = .leading
      cardStack.spacing = 10
      cardStack.translatesAutoresizingMaskIntoConstraints = false
      card.addSubview(cardStack)
      NSLayoutConstraint.activate([
        cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
        cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
        cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
        cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
      ])

      let cardHeader = NSStackView()
      cardHeader.orientation = .horizontal
      cardHeader.alignment = .centerY
      cardHeader.spacing = 8
      cardHeader.addArrangedSubview(
        makeMacLabel("Transcript", font: .systemFont(ofSize: 15, weight: .semibold)))
      let chSpacer = NSView()
      chSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      cardHeader.addArrangedSubview(chSpacer)

      restoreButton.bezelStyle = .inline
      restoreButton.controlSize = .small
      restoreButton.toolTip = "Restore original"
      restoreButton.target = self
      restoreButton.action = #selector(restoreOriginal)
      clearButton.bezelStyle = .inline
      clearButton.controlSize = .small
      clearButton.toolTip = "Clear"
      clearButton.target = self
      clearButton.action = #selector(confirmClear)
      copyButton.bezelStyle = .inline
      copyButton.controlSize = .small
      copyButton.target = self
      copyButton.action = #selector(copyTranscript)

      cardHeader.addArrangedSubview(restoreButton)
      cardHeader.addArrangedSubview(clearButton)
      cardHeader.addArrangedSubview(copyButton)
      cardStack.addArrangedSubview(cardHeader)
      cardHeader.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

      // Lazy editor host: starts with lightweight clickable placeholder (ZERO TextKit/NSTextView at launch!)
      editorHost.translatesAutoresizingMaskIntoConstraints = false
      editorHost.setContentHuggingPriority(.defaultLow, for: .vertical)
      installLazyPlaceholder()
      cardStack.addArrangedSubview(editorHost)
      NSLayoutConstraint.activate([
        editorHost.widthAnchor.constraint(equalTo: cardStack.widthAnchor),
        editorHost.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
      ])

      draftLabel.maximumNumberOfLines = 3
      cardStack.addArrangedSubview(draftLabel)
      draftLabel.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

      let sep = NSBox()
      sep.boxType = .separator
      cardStack.addArrangedSubview(sep)
      sep.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

      let footer = NSStackView()
      footer.orientation = .horizontal
      footer.alignment = .centerY
      footer.spacing = 6
      let fSpacer = NSView()
      fSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      footer.addArrangedSubview(routeFooterLabel)
      footer.addArrangedSubview(cleanupFooterLabel)
      footer.addArrangedSubview(fSpacer)
      footer.addArrangedSubview(wordCountLabel)
      cardStack.addArrangedSubview(footer)
      footer.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

      root.addArrangedSubview(card)
      card.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      // 6. Bottom Shortcut Button
      shortcutButton.isBordered = false
      shortcutButton.font = .systemFont(ofSize: 13)
      shortcutButton.contentTintColor = .secondaryLabelColor
      shortcutButton.target = self
      shortcutButton.action = #selector(openExtras)
      let shortcutRow = NSStackView(views: [NSView(), shortcutButton, NSView()])
      shortcutRow.orientation = .horizontal
      shortcutRow.translatesAutoresizingMaskIntoConstraints = false
      root.addArrangedSubview(shortcutRow)
      shortcutRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    }

    private func installLazyPlaceholder() {
      let btn = NSButton(title: "", target: self, action: #selector(activateEditor))
      btn.isBordered = false
      btn.alignment = .left
      btn.attributedTitle = NSAttributedString(
        string: "Your words will appear here.",
        attributes: [
          .foregroundColor: NSColor.secondaryLabelColor,
          .font: NSFont.systemFont(ofSize: 13),
        ])
      btn.translatesAutoresizingMaskIntoConstraints = false
      editorHost.addSubview(btn)
      NSLayoutConstraint.activate([
        btn.leadingAnchor.constraint(equalTo: editorHost.leadingAnchor, constant: 2),
        btn.trailingAnchor.constraint(equalTo: editorHost.trailingAnchor),
        btn.topAnchor.constraint(equalTo: editorHost.topAnchor, constant: 4),
      ])
      placeholderButton = btn
    }

    private func ensureTextViewLoaded(focus: Bool = false) {
      if transcriptTextView == nil {
        placeholderButton?.removeFromSuperview()
        placeholderButton = nil
        let (scroll, tv) = makeLeanTextView(font: .systemFont(ofSize: 13))
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 0, height: 4)
        tv.delegate = self
        editorHost.addSubview(scroll)
        NSLayoutConstraint.activate([
          scroll.leadingAnchor.constraint(equalTo: editorHost.leadingAnchor),
          scroll.trailingAnchor.constraint(equalTo: editorHost.trailingAnchor),
          scroll.topAnchor.constraint(equalTo: editorHost.topAnchor),
          scroll.bottomAnchor.constraint(equalTo: editorHost.bottomAnchor),
        ])
        transcriptScroll = scroll
        transcriptTextView = tv
      }
      if focus, let tv = transcriptTextView {
        window?.makeFirstResponder(tv)
      }
    }

    @objc private func activateEditor() {
      guard !recorder.busy else { return }
      ensureTextViewLoaded(focus: true)
    }

    func textDidChange(_ notification: Notification) {
      guard !updatingTextView, let tv = transcriptTextView else { return }
      recorder.text = tv.string
    }

    func refreshWaveform() {
      if recorder.flow.phase == .recording {
        waveform.history = recorder.microphoneHistory
      } else {
        waveform.history = MicrophoneHistory()
      }
    }

    func refresh() {
      let phase = recorder.flow.phase
      toolsButton.isEnabled = !recorder.busy
      settingsButton.isEnabled = !recorder.busy

      statusDot.layer?.backgroundColor =
        (phase == .recording ? MacTheme.orange : NSColor.white.withAlphaComponent(0.72)).cgColor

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
        case .delivering: "Inserting…"
        }
      statusLabel.stringValue = statusText
      timerLabel.stringValue = String(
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
      guidanceLabel.stringValue = guidanceText
      guidanceLabel.isHidden = phase != .idle
      waveform.isHidden = phase == .idle
      if phase == .recording {
        waveform.history = recorder.microphoneHistory
      } else if phase != .idle {
        waveform.history = MicrophoneHistory()
      }

      cancelButton.isHidden = !recorder.flow.canCancel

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
      primaryTitle.stringValue = actionText

      let isWaiting = phase == .preparing || phase == .finishing || phase == .delivering
      primarySpinner.isHidden = !isWaiting
      if isWaiting { primarySpinner.startAnimation(nil) } else { primarySpinner.stopAnimation(nil) }
      primaryIcon.isHidden = isWaiting
      if !isWaiting {
        if phase == .recording {
          primaryIcon.image = MacAssets.glyphStopSquare(size: 13, color: MacTheme.song)
        } else {
          switch recorder.consent.next {
          case .provider: primaryIcon.image = MacAssets.glyphKey(size: 15, color: MacTheme.song)
          case .settings: primaryIcon.image = MacAssets.glyphGear(size: 15, color: MacTheme.song)
          default: primaryIcon.image = MacAssets.glyphMic(size: 15, color: MacTheme.song)
          }
        }
      }
      primaryButton.isEnabled =
        !isWaiting && !(phase == .idle && recorder.consent.next == .restricted)

      // Failed take banner
      if let take = recorder.failed, !recorder.busy {
        failedBox.isHidden = false
        retryButton.title = "Retry with \(take.options.route.provider)"
      } else {
        failedBox.isHidden = true
      }

      // Notice banner
      noticeCard.isHidden = recorder.notice.isEmpty
      noticeLabel.stringValue = recorder.notice

      // Transcript card
      restoreButton.isHidden = recorder.original.isEmpty || recorder.original == recorder.text
      restoreButton.isEnabled = !recorder.busy && !recorder.showingSetup && !recorder.showingExtras
      clearButton.isEnabled = !recorder.busy && !recorder.text.isEmpty
      copyButton.isEnabled = !recorder.busy && !recorder.text.isEmpty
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
        tv.isEditable = !recorder.busy
      }

      draftLabel.stringValue = recorder.draft
      draftLabel.isHidden = recorder.draft.isEmpty

      routeFooterLabel.stringValue = recorder.options.route.label
      cleanupFooterLabel.isHidden = !recorder.options.polish
      let words = recorder.text.split(whereSeparator: \.isWhitespace).count
      wordCountLabel.stringValue = "\(words) words"

      let keyName =
        (DictationKey(rawValue: UserDefaults.standard.string(forKey: "dictationKey") ?? "")
          ?? .command).rawValue
      let modeName =
        (DictationMode(rawValue: UserDefaults.standard.string(forKey: "dictationMode") ?? "")
          ?? .both).rawValue
      shortcutButton.title = "\(keyName)   ·   \(modeName)"
      shortcutButton.isEnabled = !recorder.busy
    }

    // MARK: Actions

    @objc private func showToolsMenu() {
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
        title: "Record meeting", action: #selector(openMeeting), keyEquivalent: "")
      meetingItem.target = self
      meetingItem.isEnabled = recorder.consent.next != .provider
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
    @objc private func openSettings() { host?.presentSettings() }
    @objc private func openExtras() { host?.presentExtras() }

    @objc private func primaryTapped() {
      if recorder.flow.phase == .idle {
        recorder.start()
      } else {
        recorder.stop()
      }
    }

    @objc private func cancelTapped() { recorder.cancel() }
    @objc private func retryTapped() { recorder.retry() }
    @objc private func discardFailed() {
      recorder.failed = nil
      MacMemory.relievePressure()
    }
    @objc private func dismissNotice() { recorder.notice = "" }
    @objc private func restoreOriginal() { recorder.text = recorder.original }

    @objc private func confirmClear() {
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

    @objc private func copyTranscript() {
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
