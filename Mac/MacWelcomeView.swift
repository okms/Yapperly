#if os(macOS)
  import AppKit
  import YapperCore

  /// Pure AppKit multi-step onboarding flow:
  /// 1. Provider & API key (or On-device)
  /// 2. Permissions (Microphone + Accessibility with floating Drag Helper)
  /// 3. Live Microphone Test, Visual Keycap Shortcut Rehearsal, and Practice Box
  @MainActor
  final class MacWelcomeView: NSView, NSTextFieldDelegate {
    private enum Step: Int {
      case provider = 0
      case permissions = 1
      case rehearsal = 2
    }

    private let recorder: Recorder
    private var draft: ProviderDraft
    private var step: Step = .provider
    private var stored = false
    private var expanded = false
    private var errorText: String?

    private var activeLanguageSheet: MacLanguageSheetController?
    private var activeModelSheet: MacModelBrowserSheetController?
    private var permissionPollTask: Task<Void, Never>?
    private var stateToken: UUID?

    // Local-only mic test (zero network traffic)
    private let testMic = Microphone()
    private var micTestTask: Task<Void, Never>?
    private var micTestRunning = false
    private var micTestHistory = MicrophoneHistory()

    // Header / step controls
    private let stepBadgeLabel = makeMacLabel(
      "Step 1 of 3", font: .systemFont(ofSize: 11.5, weight: .semibold),
      color: .secondaryLabelColor)
    private let titleLabel = makeMacLabel(
      "Set up dictation", font: .systemFont(ofSize: 24, weight: .bold))

    // Step 1: Provider container
    private let providerStepStack = NSStackView()
    private let providerPopup = NSPopUpButton()
    private let contextBadgeLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
    private let languageButton = NSButton(title: "", target: nil, action: nil)
    private let baseField = NSTextField()
    private let modelToggleButton = NSButton(title: "", target: nil, action: nil)
    private let modelDetailBox = NSStackView()
    private let modelField = NSTextField()
    private let browseButton = NSButton(title: "Browse models", target: nil, action: nil)
    private let keyRow = NSStackView()
    private let keyField = NSSecureTextField()
    private let savedCheckLabel = makeMacLabel(
      "✓", font: .systemFont(ofSize: 14, weight: .bold), color: .systemGreen)
    private let localInfoLabel = makeMacLabel(
      "",
      font: .systemFont(ofSize: 13), color: .labelColor, wrapping: true)
    private let errorLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 13), color: .systemRed, wrapping: true)
    private let googleLinkButton = NSButton(title: "Get a Gemini key ↗", target: nil, action: nil)
    private let disclosureLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 13), color: .secondaryLabelColor, wrapping: true)
    private let keyDisclosureLabel = makeMacLabel(
      "Your key is saved in Keychain and sent only to your provider. Usage may cost money.",
      font: .systemFont(ofSize: 13), color: .secondaryLabelColor, wrapping: true)
    private let micCaptionLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)

    // Step 2: Permissions container
    private let permissionsStepStack = NSStackView()
    private let micPermStatusLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 12.5, weight: .semibold), color: .secondaryLabelColor)
    private let micPermButton = NSButton(title: "Allow Microphone", target: nil, action: nil)
    private let axPermStatusLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 12.5, weight: .semibold), color: .secondaryLabelColor)
    private let axDragHelperButton = NSButton(title: "Show Drag Helper", target: nil, action: nil)
    private let axSettingsButton = NSButton(title: "Open Settings", target: nil, action: nil)

    // Step 3: Rehearsal container
    private let rehearsalStepStack = NSStackView()
    private let micTestButton = NSButton(title: "Test Microphone", target: nil, action: nil)
    private let micTestWaveform = MacWaveformView()
    private let micTestStatusLabel = makeMacLabel(
      "Speak a few words to verify your microphone (stays on this Mac).",
      font: .systemFont(ofSize: 12), color: .secondaryLabelColor, wrapping: true)
    private let shortcutKeycapLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 13, weight: .semibold), color: .labelColor)
    private let shortcutRehearsalStatusLabel = makeMacLabel(
      "Press your dictation shortcut once to verify it works.",
      font: .systemFont(ofSize: 12), color: .secondaryLabelColor, wrapping: true)
    private let nextStepHintLabel = makeMacLabel(
      "After setup, switch to any text field (such as Notes or Mail) and press your shortcut to start dictating.",
      font: .systemFont(ofSize: 11.5), color: .secondaryLabelColor, wrapping: true)

    init(recorder: Recorder) {
      self.recorder = recorder
      self.draft = ProviderDraft(recorder.options)
      super.init(frame: .zero)
      wantsLayer = true
      updateCanvasBackground()
      // Use non-secret UserDefaults hint on initial load; never hit login.keychain-db at launch.
      if let account = try? draft.options.account {
        stored = Vault.cachedContains(account) ?? false
      }
      buildUI()
      stateToken = recorder.addStateObserver { [weak self] in self?.refreshRehearsalState() }
      refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow == nil {
        cleanupTransientState()
      }
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateCanvasBackground()
    }

    private func updateCanvasBackground() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = MacTheme.canvas.cgColor
        micTestWaveform.barColor = MacTheme.hudWaveformCG(
          dark: MacTheme.isDark(effectiveAppearance))
      }
    }

    private func cleanupTransientState() {
      permissionPollTask?.cancel()
      permissionPollTask = nil
      stopMicTest()
      AccessibilityDragHelperPanel.dismiss()
      recorder.shortcutTesting = false
      if let stateToken {
        recorder.removeStateObserver(stateToken)
        self.stateToken = nil
      }
    }

    // MARK: UI Construction

    private func buildUI() {
      let scroll = NSScrollView()
      scroll.hasVerticalScroller = true
      scroll.drawsBackground = false
      scroll.translatesAutoresizingMaskIntoConstraints = false
      addSubview(scroll)
      NSLayoutConstraint.activate([
        scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        scroll.topAnchor.constraint(equalTo: topAnchor),
        scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])

      let doc = NSView()
      doc.translatesAutoresizingMaskIntoConstraints = false
      scroll.documentView = doc

      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = 16
      root.translatesAutoresizingMaskIntoConstraints = false
      doc.addSubview(root)
      NSLayoutConstraint.activate([
        doc.widthAnchor.constraint(equalTo: scroll.widthAnchor),
        root.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 20),
        root.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -20),
        root.topAnchor.constraint(equalTo: doc.topAnchor, constant: 24),
        root.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -24),
      ])

      // Banner
      let banner = MacGradientView(
        cornerRadius: 25, colors: [MacTheme.song, MacTheme.songWelcomeDeep])
      banner.translatesAutoresizingMaskIntoConstraints = false
      let bannerRow = NSStackView()
      bannerRow.orientation = .horizontal
      bannerRow.alignment = .centerY
      bannerRow.spacing = 12
      bannerRow.translatesAutoresizingMaskIntoConstraints = false
      banner.addSubview(bannerRow)
      NSLayoutConstraint.activate([
        banner.heightAnchor.constraint(greaterThanOrEqualToConstant: 88),
        bannerRow.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 20),
        bannerRow.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -20),
        bannerRow.topAnchor.constraint(equalTo: banner.topAnchor, constant: 12),
        bannerRow.bottomAnchor.constraint(equalTo: banner.bottomAnchor, constant: -12),
      ])

      let bird = NSImageView(image: MacAssets.songbird(pointSize: 64))
      bird.imageScaling = .scaleProportionallyUpOrDown
      bird.wantsLayer = true
      bird.layer?.cornerRadius = 18
      bird.layer?.masksToBounds = true
      bird.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        bird.widthAnchor.constraint(equalToConstant: 64),
        bird.heightAnchor.constraint(equalToConstant: 64),
      ])

      let brandLabel = makeMacLabel(
        "Yapperly", font: .systemFont(ofSize: 22, weight: .bold), color: .white)
      let bannerSpacer = NSView()
      bannerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

      let laterButton = NSButton(title: "Later", target: self, action: #selector(laterTapped))
      laterButton.isBordered = false
      laterButton.attributedTitle = NSAttributedString(
        string: "Later",
        attributes: [
          .foregroundColor: NSColor.white,
          .font: NSFont.systemFont(ofSize: 13, weight: .medium),
        ])
      laterButton.wantsLayer = true
      laterButton.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.17).cgColor
      laterButton.layer?.cornerRadius = 18
      laterButton.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        laterButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 70),
        laterButton.heightAnchor.constraint(equalToConstant: 36),
      ])

      bannerRow.addArrangedSubview(bird)
      bannerRow.addArrangedSubview(brandLabel)
      bannerRow.addArrangedSubview(bannerSpacer)
      bannerRow.addArrangedSubview(laterButton)

      root.addArrangedSubview(banner)
      banner.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      root.addArrangedSubview(stepBadgeLabel)
      root.addArrangedSubview(titleLabel)

      buildProviderStep()
      buildPermissionsStep()
      buildRehearsalStep()

      root.addArrangedSubview(providerStepStack)
      root.addArrangedSubview(permissionsStepStack)
      root.addArrangedSubview(rehearsalStepStack)
      providerStepStack.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
      permissionsStepStack.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
      rehearsalStepStack.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    }

    private func makePrimaryButton(_ title: String, action: Selector) -> NSButton {
      let button = NSButton(title: title, target: self, action: action)
      button.isBordered = false
      button.attributedTitle = NSAttributedString(
        string: title,
        attributes: [
          .foregroundColor: NSColor.white,
          .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
        ])
      button.wantsLayer = true
      button.layer?.backgroundColor = MacTheme.song.cgColor
      button.layer?.cornerRadius = 22
      button.translatesAutoresizingMaskIntoConstraints = false
      button.heightAnchor.constraint(equalToConstant: 44).isActive = true
      return button
    }

    private func makeCard() -> (MacCardView, NSStackView) {
      let card = MacCardView(
        fillColor: MacTheme.welcomeCard, cornerRadius: 18,
        borderColor: NSColor.secondaryLabelColor.withAlphaComponent(0.15))
      card.translatesAutoresizingMaskIntoConstraints = false
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 10
      stack.translatesAutoresizingMaskIntoConstraints = false
      card.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
        stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
        stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
        stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
      ])
      return (card, stack)
    }

    private func buildProviderStep() {
      providerStepStack.orientation = .vertical
      providerStepStack.alignment = .leading
      providerStepStack.spacing = 14
      providerStepStack.translatesAutoresizingMaskIntoConstraints = false

      let (card, cardStack) = makeCard()

      let providerRow = NSStackView()
      providerRow.orientation = .horizontal
      providerRow.alignment = .centerY
      providerRow.addArrangedSubview(
        makeMacLabel("Provider", font: .systemFont(ofSize: 14, weight: .semibold)))
      let pSpacer = NSView()
      pSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      providerRow.addArrangedSubview(pSpacer)
      for route in Route.allCases { providerPopup.addItem(withTitle: route.label) }
      providerPopup.target = self
      providerPopup.action = #selector(providerChanged)
      providerRow.addArrangedSubview(providerPopup)
      cardStack.addArrangedSubview(providerRow)
      providerRow.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true
      cardStack.addArrangedSubview(contextBadgeLabel)

      languageButton.bezelStyle = .rounded
      languageButton.target = self
      languageButton.action = #selector(openLanguages)
      cardStack.addArrangedSubview(languageButton)

      baseField.placeholderString = "HTTPS base URL including /v1"
      baseField.delegate = self
      baseField.translatesAutoresizingMaskIntoConstraints = false
      cardStack.addArrangedSubview(baseField)
      baseField.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

      modelToggleButton.isBordered = false
      modelToggleButton.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
      modelToggleButton.target = self
      modelToggleButton.action = #selector(toggleModelSection)
      cardStack.addArrangedSubview(modelToggleButton)

      modelDetailBox.orientation = .vertical
      modelDetailBox.alignment = .leading
      modelDetailBox.spacing = 8
      modelDetailBox.translatesAutoresizingMaskIntoConstraints = false
      modelField.placeholderString = "Speech model"
      modelField.delegate = self
      modelField.translatesAutoresizingMaskIntoConstraints = false
      browseButton.target = self
      browseButton.action = #selector(browseModels)
      modelDetailBox.addArrangedSubview(modelField)
      modelDetailBox.addArrangedSubview(browseButton)
      cardStack.addArrangedSubview(modelDetailBox)
      modelDetailBox.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true
      modelField.widthAnchor.constraint(equalTo: modelDetailBox.widthAnchor).isActive = true

      let divider = NSBox()
      divider.boxType = .separator
      cardStack.addArrangedSubview(divider)
      divider.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

      keyRow.orientation = .horizontal
      keyRow.alignment = .centerY
      keyRow.spacing = 8
      keyRow.translatesAutoresizingMaskIntoConstraints = false
      keyField.delegate = self
      keyField.target = self
      keyField.action = #selector(saveTapped)
      keyField.translatesAutoresizingMaskIntoConstraints = false
      keyField.setAccessibilityIdentifier("setupKey")
      keyRow.addArrangedSubview(keyField)
      keyRow.addArrangedSubview(savedCheckLabel)
      cardStack.addArrangedSubview(keyRow)
      keyRow.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

      cardStack.addArrangedSubview(localInfoLabel)
      cardStack.addArrangedSubview(errorLabel)

      googleLinkButton.isBordered = false
      googleLinkButton.attributedTitle = NSAttributedString(
        string: "Get a Gemini key ↗",
        attributes: [
          .foregroundColor: NSColor.linkColor,
          .font: NSFont.systemFont(ofSize: 13, weight: .medium),
        ])
      googleLinkButton.target = self
      googleLinkButton.action = #selector(openGeminiKeyHelp)
      cardStack.addArrangedSubview(googleLinkButton)

      providerStepStack.addArrangedSubview(card)
      card.widthAnchor.constraint(equalTo: providerStepStack.widthAnchor).isActive = true
      providerStepStack.addArrangedSubview(disclosureLabel)
      providerStepStack.addArrangedSubview(keyDisclosureLabel)

      let saveButton = makePrimaryButton("Save and continue  →", action: #selector(saveTapped))
      saveButton.setAccessibilityIdentifier("setupSave")
      providerStepStack.addArrangedSubview(saveButton)
      saveButton.widthAnchor.constraint(equalTo: providerStepStack.widthAnchor).isActive = true

      micCaptionLabel.alignment = .center
      providerStepStack.addArrangedSubview(micCaptionLabel)
      micCaptionLabel.widthAnchor.constraint(equalTo: providerStepStack.widthAnchor).isActive = true
    }

    private func buildPermissionsStep() {
      permissionsStepStack.orientation = .vertical
      permissionsStepStack.alignment = .leading
      permissionsStepStack.spacing = 14
      permissionsStepStack.translatesAutoresizingMaskIntoConstraints = false

      // Microphone card
      let (micCard, micStack) = makeCard()
      let micHeader = NSStackView()
      micHeader.orientation = .horizontal
      micHeader.alignment = .centerY
      micHeader.addArrangedSubview(
        makeMacLabel("Microphone", font: .systemFont(ofSize: 14, weight: .semibold)))
      let mSpacer = NSView()
      mSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      micHeader.addArrangedSubview(mSpacer)
      micHeader.addArrangedSubview(micPermStatusLabel)
      micStack.addArrangedSubview(micHeader)
      micHeader.widthAnchor.constraint(equalTo: micStack.widthAnchor).isActive = true
      micStack.addArrangedSubview(
        makeMacLabel(
          "Needed to capture your voice when you start dictating.",
          font: .systemFont(ofSize: 12.5), color: .secondaryLabelColor, wrapping: true))
      micPermButton.bezelStyle = .rounded
      micPermButton.target = self
      micPermButton.action = #selector(requestMicTapped)
      micStack.addArrangedSubview(micPermButton)
      permissionsStepStack.addArrangedSubview(micCard)
      micCard.widthAnchor.constraint(equalTo: permissionsStepStack.widthAnchor).isActive = true

      // Accessibility card
      let (axCard, axStack) = makeCard()
      let axHeader = NSStackView()
      axHeader.orientation = .horizontal
      axHeader.alignment = .centerY
      axHeader.addArrangedSubview(
        makeMacLabel("Accessibility", font: .systemFont(ofSize: 14, weight: .semibold)))
      let aSpacer = NSView()
      aSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      axHeader.addArrangedSubview(aSpacer)
      axHeader.addArrangedSubview(axPermStatusLabel)
      axStack.addArrangedSubview(axHeader)
      axHeader.widthAnchor.constraint(equalTo: axStack.widthAnchor).isActive = true
      axStack.addArrangedSubview(
        makeMacLabel(
          "Enables Right Command shortcut and direct cursor insertion in other apps. Use the Drag Helper to drop Yapperly straight into the Accessibility list, or skip to use clipboard delivery.",
          font: .systemFont(ofSize: 12.5), color: .secondaryLabelColor, wrapping: true))
      let axButtons = NSStackView()
      axButtons.orientation = .horizontal
      axButtons.spacing = 8
      axDragHelperButton.bezelStyle = .rounded
      axDragHelperButton.target = self
      axDragHelperButton.action = #selector(openDragHelperTapped)
      axSettingsButton.bezelStyle = .rounded
      axSettingsButton.target = self
      axSettingsButton.action = #selector(openAxSettingsTapped)
      axButtons.addArrangedSubview(axDragHelperButton)
      axButtons.addArrangedSubview(axSettingsButton)
      axStack.addArrangedSubview(axButtons)
      permissionsStepStack.addArrangedSubview(axCard)
      axCard.widthAnchor.constraint(equalTo: permissionsStepStack.widthAnchor).isActive = true

      let navRow = NSStackView()
      navRow.orientation = .horizontal
      navRow.spacing = 10
      let backBtn = NSButton(title: "← Back", target: self, action: #selector(backToProvider))
      backBtn.bezelStyle = .rounded
      let nextBtn = makePrimaryButton("Continue to rehearsal  →", action: #selector(goToRehearsal))
      navRow.addArrangedSubview(backBtn)
      navRow.addArrangedSubview(nextBtn)
      permissionsStepStack.addArrangedSubview(navRow)
      navRow.widthAnchor.constraint(equalTo: permissionsStepStack.widthAnchor).isActive = true
    }

    private func buildRehearsalStep() {
      rehearsalStepStack.orientation = .vertical
      rehearsalStepStack.alignment = .leading
      rehearsalStepStack.spacing = 14
      rehearsalStepStack.translatesAutoresizingMaskIntoConstraints = false

      // Mic test card
      let (micCard, micStack) = makeCard()
      let micRow = NSStackView()
      micRow.orientation = .horizontal
      micRow.alignment = .centerY
      micRow.addArrangedSubview(
        makeMacLabel("Live microphone test", font: .systemFont(ofSize: 14, weight: .semibold)))
      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      micRow.addArrangedSubview(spacer)
      micTestButton.bezelStyle = .rounded
      micTestButton.target = self
      micTestButton.action = #selector(toggleMicTest)
      micRow.addArrangedSubview(micTestButton)
      micStack.addArrangedSubview(micRow)
      micRow.widthAnchor.constraint(equalTo: micStack.widthAnchor).isActive = true

      micTestWaveform.translatesAutoresizingMaskIntoConstraints = false
      micTestWaveform.heightAnchor.constraint(equalToConstant: 28).isActive = true
      micStack.addArrangedSubview(micTestWaveform)
      micTestWaveform.widthAnchor.constraint(equalTo: micStack.widthAnchor).isActive = true
      micStack.addArrangedSubview(micTestStatusLabel)
      rehearsalStepStack.addArrangedSubview(micCard)
      micCard.widthAnchor.constraint(equalTo: rehearsalStepStack.widthAnchor).isActive = true

      // Shortcut rehearsal & practice box card
      let (practiceCard, pStack) = makeCard()
      let keyRow = NSStackView()
      keyRow.orientation = .horizontal
      keyRow.alignment = .centerY
      keyRow.spacing = 8
      keyRow.addArrangedSubview(
        makeMacLabel("Shortcut rehearsal", font: .systemFont(ofSize: 14, weight: .semibold)))
      let capBox = NSView()
      capBox.wantsLayer = true
      capBox.layer?.cornerRadius = 6
      capBox.layer?.borderWidth = 1
      capBox.layer?.borderColor = NSColor.separatorColor.cgColor
      capBox.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
      capBox.translatesAutoresizingMaskIntoConstraints = false
      shortcutKeycapLabel.translatesAutoresizingMaskIntoConstraints = false
      capBox.addSubview(shortcutKeycapLabel)
      NSLayoutConstraint.activate([
        shortcutKeycapLabel.leadingAnchor.constraint(equalTo: capBox.leadingAnchor, constant: 8),
        shortcutKeycapLabel.trailingAnchor.constraint(equalTo: capBox.trailingAnchor, constant: -8),
        shortcutKeycapLabel.topAnchor.constraint(equalTo: capBox.topAnchor, constant: 3),
        shortcutKeycapLabel.bottomAnchor.constraint(equalTo: capBox.bottomAnchor, constant: -3),
      ])
      keyRow.addArrangedSubview(capBox)
      pStack.addArrangedSubview(keyRow)
      pStack.addArrangedSubview(shortcutRehearsalStatusLabel)
      pStack.addArrangedSubview(nextStepHintLabel)

      rehearsalStepStack.addArrangedSubview(practiceCard)
      practiceCard.widthAnchor.constraint(equalTo: rehearsalStepStack.widthAnchor).isActive = true

      let navRow = NSStackView()
      navRow.orientation = .horizontal
      navRow.spacing = 10
      let backBtn = NSButton(title: "← Back", target: self, action: #selector(backToPermissions))
      backBtn.bezelStyle = .rounded
      let finishBtn = makePrimaryButton("Finish setup", action: #selector(finishSetupTapped))
      navRow.addArrangedSubview(backBtn)
      navRow.addArrangedSubview(finishBtn)
      rehearsalStepStack.addArrangedSubview(navRow)
      navRow.widthAnchor.constraint(equalTo: rehearsalStepStack.widthAnchor).isActive = true
    }

    // MARK: Refresh

    private func refresh() {
      providerStepStack.isHidden = step != .provider
      permissionsStepStack.isHidden = step != .permissions
      rehearsalStepStack.isHidden = step != .rehearsal

      switch step {
      case .provider:
        stepBadgeLabel.stringValue = "Step 1 of 3"
        titleLabel.stringValue = "Set up dictation"
        permissionPollTask?.cancel()
        permissionPollTask = nil
        recorder.shortcutTesting = false
        stopMicTest()
      case .permissions:
        stepBadgeLabel.stringValue = "Step 2 of 3"
        titleLabel.stringValue = "Grant permissions"
        recorder.shortcutTesting = false
        stopMicTest()
        refreshPermissions()
        startPermissionPolling()
      case .rehearsal:
        stepBadgeLabel.stringValue = "Step 3 of 3"
        titleLabel.stringValue = "Test microphone & shortcut"
        permissionPollTask?.cancel()
        permissionPollTask = nil
        recorder.shortcutDetected = false
        recorder.shortcutTesting = true
        shortcutKeycapLabel.stringValue = MacAccess.activeKeycapLabel
        refreshRehearsalState()
      }

      let local = draft.route.isLocal
      let usesGoogle = draft.route == .live || draft.route == .batch
      if let idx = Route.allCases.firstIndex(of: draft.route) {
        providerPopup.selectItem(at: idx)
      }
      let contextSupport = draft.route.cursorContextSupport
      contextBadgeLabel.stringValue = contextSupport.badge
      contextBadgeLabel.toolTip = contextSupport.summary
      let langTitle = local ? "Language" : "Languages"
      languageButton.title =
        "\(langTitle): \(MacLanguageHelper.summary(draft.languageChoices, onDevice: local))"

      baseField.isHidden = draft.route != .compatible
      if baseField.stringValue != draft.base { baseField.stringValue = draft.base }

      modelToggleButton.isHidden = local
      let arrow = expanded ? "▾ " : "▸ "
      modelToggleButton.title =
        arrow + (draft.model.isEmpty ? "Choose a speech model" : draft.model)
      modelDetailBox.isHidden = local || !expanded
      if modelField.stringValue != draft.model { modelField.stringValue = draft.model }

      keyRow.isHidden = local
      localInfoLabel.stringValue = draft.options.localSetupNote
      localInfoLabel.isHidden = !local
      keyField.placeholderString =
        stored ? "Saved in Keychain" : "\(draft.route.provider) API key"
      savedCheckLabel.isHidden = !(stored && draft.secret.isEmpty)

      errorLabel.stringValue = errorText ?? ""
      errorLabel.isHidden = errorText == nil

      googleLinkButton.isHidden = !usesGoogle
      disclosureLabel.stringValue = draft.options.disclosure
      keyDisclosureLabel.isHidden = local
      micCaptionLabel.stringValue = draft.options.accessPromptNote
    }

    private func refreshPermissions() {
      AccessGuide.resetMicrophoneCache()
      let mic = AccessGuide.microphone
      switch mic {
      case .allowed:
        micPermStatusLabel.stringValue = "Allowed ✓"
        micPermStatusLabel.textColor = .systemGreen
        micPermButton.isHidden = true
      case .denied:
        micPermStatusLabel.stringValue = "Denied"
        micPermStatusLabel.textColor = .systemOrange
        micPermButton.title = "Open Microphone Settings"
        micPermButton.isHidden = false
      case .restricted:
        micPermStatusLabel.stringValue = "Restricted"
        micPermStatusLabel.textColor = .systemRed
        micPermButton.isHidden = true
      case .unknown:
        micPermStatusLabel.stringValue = "Not requested"
        micPermStatusLabel.textColor = .secondaryLabelColor
        micPermButton.title = "Allow Microphone"
        micPermButton.isHidden = false
      }

      let trusted = AXIsProcessTrusted()
      if trusted {
        AccessibilityHealthMonitor.recordCurrentTrust()
        axPermStatusLabel.stringValue = "Allowed ✓"
        axPermStatusLabel.textColor = .systemGreen
      } else {
        axPermStatusLabel.stringValue = "Optional"
        axPermStatusLabel.textColor = .secondaryLabelColor
      }
      axDragHelperButton.isHidden = trusted
      axSettingsButton.isHidden = trusted
    }

    private func startPermissionPolling() {
      permissionPollTask?.cancel()
      permissionPollTask = Task { @MainActor [weak self] in
        while !Task.isCancelled {
          guard let self, self.step == .permissions else { return }
          self.refreshPermissions()
          do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
        }
      }
    }

    private func refreshRehearsalState() {
      guard step == .rehearsal else { return }
      if recorder.shortcutDetected {
        shortcutRehearsalStatusLabel.stringValue =
          "Shortcut detected ✓ Click Finish setup, then press \(MacAccess.activeKeycapLabel) in any app to dictate."
        shortcutRehearsalStatusLabel.textColor = .systemGreen
      } else {
        shortcutRehearsalStatusLabel.stringValue =
          "Press \(MacAccess.activeKeycapLabel) once to verify it works."
        shortcutRehearsalStatusLabel.textColor = .secondaryLabelColor
      }
    }

    // MARK: Local Microphone Test

    @objc private func toggleMicTest() {
      if micTestRunning {
        stopMicTest()
      } else {
        startMicTest()
      }
    }

    private func startMicTest() {
      stopMicTest()
      micTestRunning = true
      micTestHistory.reset()
      micTestWaveform.resetSmoothing()
      micTestButton.title = "Stop test"
      micTestStatusLabel.stringValue = "Listening locally… speak a few words."
      micTestStatusLabel.textColor = .secondaryLabelColor
      micTestTask = Task { @MainActor [weak self] in
        guard let self else { return }
        let prior = AccessGuide.microphone
        let access = prior == .allowed ? .allowed : await AccessGuide.requestMicrophone()
        guard !Task.isCancelled else { return }
        guard access == .allowed else {
          self.micTestStatusLabel.stringValue =
            "Microphone permission is required. Open System Settings to allow it."
          self.micTestStatusLabel.textColor = .systemOrange
          self.stopMicTest(keepStatus: true)
          return
        }
        do {
          let stream = try await self.testMic.startAsync(voiceIsolation: false) { [weak self] rms in
            Task { @MainActor [weak self] in
              guard let self, self.micTestRunning else { return }
              self.micTestHistory.append(rms: rms)
              self.micTestWaveform.history = self.micTestHistory
              if self.micTestHistory.hasObservedSignal {
                self.micTestStatusLabel.stringValue = "Audio signal detected ✓"
                self.micTestStatusLabel.textColor = .systemGreen
              }
            }
          }
          for try await _ in stream {
            if Task.isCancelled { break }
          }
          if !Task.isCancelled && self.micTestRunning {
            self.stopMicTest(keepStatus: self.micTestHistory.hasObservedSignal)
          }
        } catch {
          if !Task.isCancelled {
            self.micTestStatusLabel.stringValue = error.localizedDescription
            self.micTestStatusLabel.textColor = .systemRed
            self.stopMicTest(keepStatus: true)
          }
        }
      }
    }

    private func stopMicTest(keepStatus: Bool = false) {
      micTestRunning = false
      micTestTask?.cancel()
      micTestTask = nil
      testMic.stop()
      micTestButton.title = "Test Microphone"
      if !keepStatus {
        micTestHistory.reset()
        micTestWaveform.resetSmoothing()
        micTestStatusLabel.stringValue =
          "Speak a few words to verify your microphone (stays on this Mac)."
        micTestStatusLabel.textColor = .secondaryLabelColor
      }
    }

    // MARK: Actions

    private func checkKeychain() {
      stored = (try? draft.options.account).map(Vault.contains) ?? false
    }

    func controlTextDidChange(_ obj: Notification) {
      guard let field = obj.object as? NSTextField else { return }
      errorText = nil
      if field === baseField {
        draft.base = field.stringValue
        checkKeychain()
      } else if field === modelField {
        draft.model = field.stringValue
      } else if field === keyField {
        draft.secret = field.stringValue
      }
      refresh()
    }

    @objc private func providerChanged() {
      let idx = providerPopup.indexOfSelectedItem
      guard idx >= 0, idx < Route.allCases.count else { return }
      draft.route = Route.allCases[idx]
      keyField.stringValue = draft.secret
      errorText = nil
      if !draft.route.isLocal { checkKeychain() }
      refresh()
    }

    @objc private func openLanguages() {
      guard let win = window else { return }
      let sheet = MacLanguageSheetController(
        selection: draft.languageChoices, onDevice: draft.route.isLocal
      ) { [weak self] chosen in
        self?.draft.languageChoices = chosen
        self?.activeLanguageSheet = nil
        self?.refresh()
      }
      activeLanguageSheet = sheet
      sheet.present(on: win)
    }

    @objc private func toggleModelSection() {
      expanded.toggle()
      refresh()
    }

    @objc private func browseModels() {
      guard let win = window else { return }
      let snapshot = draft
      let sheet = MacModelBrowserSheetController(
        options: snapshot.options,
        currentModel: snapshot.model,
        keyProvider: {
          try snapshot.secret.isEmpty ? Vault.read(snapshot.options.account) : snapshot.credential()
        },
        onSelect: { [weak self] model in
          self?.draft.model = model
          self?.activeModelSheet = nil
          self?.refresh()
        })
      activeModelSheet = sheet
      sheet.present(on: win)
    }

    @objc private func openGeminiKeyHelp() {
      if let url = URL(string: "https://aistudio.google.com/apikey") {
        NSWorkspace.shared.open(url)
      }
    }

    @objc private func laterTapped() {
      cleanupTransientState()
      AccessibilityDragHelperPanel.dismiss()
      recorder.exitSetup()
      CapturePanel.syncPersistentMini(recorder)
    }

    @objc private func saveTapped() {
      if !draft.route.isLocal && draft.secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        checkKeychain()
      }
      let hasCredential =
        !draft.secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || stored
      guard hasCredential || draft.route.isLocal else {
        errorText = "Enter your API key to continue."
        refresh()
        window?.makeFirstResponder(keyField)
        return
      }
      do {
        let settings = try draft.options.forStorage()
        if !draft.route.isLocal && (!draft.secret.isEmpty || !stored) {
          try Vault.save(draft.credential(), for: settings.account)
        }
        recorder.notice = ""
        try recorder.save(settings)
        step = .permissions
        refresh()
      } catch {
        expanded = true
        errorText = error.localizedDescription
        refresh()
      }
    }

    @objc private func requestMicTapped() {
      if AccessGuide.microphone == .denied {
        AccessGuide.openMicrophoneSettings()
        return
      }
      Task { @MainActor [weak self] in
        _ = await AccessGuide.requestMicrophone()
        self?.recorder.refreshAccess()
        self?.refreshPermissions()
      }
    }

    @objc private func openDragHelperTapped() {
      AccessibilityDragHelperPanel.show()
    }

    @objc private func openAxSettingsTapped() {
      if let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
      {
        NSWorkspace.shared.open(url)
      }
    }

    @objc private func backToProvider() {
      step = .provider
      refresh()
    }

    @objc private func goToRehearsal() {
      AccessibilityDragHelperPanel.dismiss()
      step = .rehearsal
      refresh()
    }

    @objc private func backToPermissions() {
      step = .permissions
      refresh()
    }

    @objc private func finishSetupTapped() {
      cleanupTransientState()
      AccessibilityDragHelperPanel.dismiss()
      recorder.exitSetup()
      CapturePanel.syncPersistentMini(recorder)
    }
  }
#endif
