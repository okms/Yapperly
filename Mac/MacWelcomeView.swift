#if os(macOS)
  import AppKit
  import YapperCore

  /// Pure AppKit onboarding screen matching `App/Welcome.swift`.
  @MainActor
  final class MacWelcomeView: NSView, NSTextFieldDelegate {
    private let recorder: Recorder
    private var draft: ProviderDraft
    private var stored = false
    private var expanded = false
    private var errorText: String?

    private var activeLanguageSheet: MacLanguageSheetController?
    private var activeModelSheet: MacModelBrowserSheetController?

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
    private let savedCheckLabel = makeMacLabel("✓", font: .systemFont(ofSize: 14, weight: .bold), color: .systemGreen)
    private let localInfoLabel = makeMacLabel(
      "No API key is needed. Speech Recognition permission is requested when you start. Audio stays on this device.",
      font: .systemFont(ofSize: 13), color: .labelColor, wrapping: true)
    private let errorLabel = makeMacLabel("", font: .systemFont(ofSize: 13), color: .systemRed, wrapping: true)
    private let googleLinkButton = NSButton(title: "Get a Gemini key ↗", target: nil, action: nil)
    private let disclosureLabel = makeMacLabel("", font: .systemFont(ofSize: 13), color: .secondaryLabelColor, wrapping: true)
    private let keyDisclosureLabel = makeMacLabel(
      "Your key is saved in Keychain and sent only to your provider. Usage may cost money.",
      font: .systemFont(ofSize: 13), color: .secondaryLabelColor, wrapping: true)
    private let micCaptionLabel = makeMacLabel("", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)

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
        root.topAnchor.constraint(equalTo: doc.topAnchor, constant: 28),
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
        banner.heightAnchor.constraint(greaterThanOrEqualToConstant: 94),
        bannerRow.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 20),
        bannerRow.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -20),
        bannerRow.topAnchor.constraint(equalTo: banner.topAnchor, constant: 13),
        bannerRow.bottomAnchor.constraint(equalTo: banner.bottomAnchor, constant: -13),
      ])

      let bird = NSImageView(image: MacAssets.songbird(pointSize: 68))
      bird.imageScaling = .scaleProportionallyUpOrDown
      bird.wantsLayer = true
      bird.layer?.cornerRadius = 19
      bird.layer?.masksToBounds = true
      bird.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        bird.widthAnchor.constraint(equalToConstant: 68),
        bird.heightAnchor.constraint(equalToConstant: 68),
      ])

      let brandLabel = makeMacLabel(
        "Yapperly", font: .systemFont(ofSize: 22, weight: .bold), color: .white)
      let bannerSpacer = NSView()
      bannerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

      let laterButton = NSButton(title: "Later", target: self, action: #selector(laterTapped))
      laterButton.isBordered = false
      laterButton.font = .systemFont(ofSize: 13, weight: .medium)
      laterButton.contentTintColor = .white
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

      // Title
      root.addArrangedSubview(
        makeMacLabel("Set up dictation", font: .systemFont(ofSize: 24, weight: .bold)))

      // Card
      let card = MacCardView(
        fillColor: MacTheme.welcomeCard, cornerRadius: 20,
        borderColor: NSColor.secondaryLabelColor.withAlphaComponent(0.15))
      card.translatesAutoresizingMaskIntoConstraints = false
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
        cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
      ])

      // Provider row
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

      // Languages row
      languageButton.bezelStyle = .rounded
      languageButton.target = self
      languageButton.action = #selector(openLanguages)
      cardStack.addArrangedSubview(languageButton)

      // Custom base URL field
      baseField.placeholderString = "HTTPS base URL including /v1"
      baseField.delegate = self
      baseField.translatesAutoresizingMaskIntoConstraints = false
      cardStack.addArrangedSubview(baseField)
      baseField.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

      // Expandable model section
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

      // API Key row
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
      googleLinkButton.contentTintColor = MacTheme.song
      googleLinkButton.attributedTitle = NSAttributedString(
        string: "Get a Gemini key ↗",
        attributes: [
          .foregroundColor: NSColor.linkColor,
          .font: NSFont.systemFont(ofSize: 13, weight: .medium),
        ])
      googleLinkButton.target = self
      googleLinkButton.action = #selector(openGeminiKeyHelp)
      cardStack.addArrangedSubview(googleLinkButton)

      root.addArrangedSubview(card)
      card.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      // Disclosures
      root.addArrangedSubview(disclosureLabel)
      root.addArrangedSubview(keyDisclosureLabel)

      // Save button
      let saveButton = NSButton(
        title: "Save and continue  →", target: self, action: #selector(saveTapped))
      saveButton.isBordered = false
      saveButton.attributedTitle = NSAttributedString(
        string: "Save and continue  →",
        attributes: [
          .foregroundColor: NSColor.white,
          .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
        ])
      saveButton.wantsLayer = true
      saveButton.layer?.backgroundColor = MacTheme.song.cgColor
      saveButton.layer?.cornerRadius = 24
      saveButton.translatesAutoresizingMaskIntoConstraints = false
      saveButton.setAccessibilityIdentifier("setupSave")
      root.addArrangedSubview(saveButton)
      NSLayoutConstraint.activate([
        saveButton.heightAnchor.constraint(equalToConstant: 48),
        saveButton.widthAnchor.constraint(equalTo: root.widthAnchor),
      ])

      micCaptionLabel.alignment = .center
      root.addArrangedSubview(micCaptionLabel)
      micCaptionLabel.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    }

    private func refresh() {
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
      localInfoLabel.isHidden = !local
      keyField.placeholderString =
        stored ? "Saved in Keychain" : "\(draft.route.provider) API key"
      savedCheckLabel.isHidden = !(stored && draft.secret.isEmpty)

      errorLabel.stringValue = errorText ?? ""
      errorLabel.isHidden = errorText == nil

      googleLinkButton.isHidden = !usesGoogle
      disclosureLabel.stringValue = draft.options.disclosure
      keyDisclosureLabel.isHidden = local
      micCaptionLabel.stringValue =
        local
          ? "We’ll ask for microphone and Speech Recognition access when you start."
          : "We’ll ask for microphone access when you start dictating."
    }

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
      recorder.exitSetup()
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
        recorder.exitSetup()
      } catch {
        expanded = true
        errorText = error.localizedDescription
        refresh()
      }
    }
  }
#endif
