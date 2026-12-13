#if os(macOS)
  import AppKit
  import YapperCore

  /// Pure AppKit Settings sheet matching `App/Preferences.swift` with transactional save & rollback.
  @MainActor
  final class MacPreferencesSheetController: NSWindowController, NSTextFieldDelegate {
    private let recorder: Recorder
    private var options: Options
    private var keys: [String: String] = [:]
    private var stored: Set<String> = []
    private var shortcutKey: DictationKey
    private var shortcutMode: DictationMode
    private var pasteFallback: Bool
    private var playSoundEffects: Bool
    private var launchAtLogin: Bool
    private var message = ""
    private var failed = false
    private var checking = false

    private weak var hostWindow: NSWindow?
    private var onDismiss: (() -> Void)?
    private var activeLanguageSheet: MacLanguageSheetController?
    private var activeModelSheet: MacModelBrowserSheetController?

    // Shortcut controls
    private let keyPopup = NSPopUpButton()
    private let modeControl = NSSegmentedControl(
      labels: DictationMode.allCases.map(\.rawValue), trackingMode: .selectOne, target: nil,
      action: nil)
    private let tapHintLabel = makeMacLabel(
      "Tap once to start. Tap again to finish.", font: .systemFont(ofSize: 11),
      color: .secondaryLabelColor)
    private let holdHintLabel = makeMacLabel(
      "Hold until Listening, speak, then release to finish.", font: .systemFont(ofSize: 11),
      color: .secondaryLabelColor)
    private let modifierHintLabel = makeMacLabel(
      "For a single modifier in other apps, allow Accessibility under Access below. Or choose ⌃⌥Space to use the clipboard without permission.",
      font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
    private let pasteCheck = NSButton(
      checkboxWithTitle: "Allow automatic paste", target: nil, action: nil)
    private let soundCheck = NSButton(
      checkboxWithTitle: "Play recording sounds", target: nil, action: nil)
    private let launchCheck = NSButton(
      checkboxWithTitle: "Launch at login", target: nil, action: nil)

    // Voice controls
    private let providerPopup = NSPopUpButton()
    private let languageButton = NSButton(title: "", target: nil, action: nil)
    private let localVoiceNote = makeMacLabel(
      "On-device speech keeps audio on this device. Availability depends on the selected language and installed speech assets.",
      font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
    private let modelRow = NSStackView()
    private let modelField = NSTextField()
    private let browseButton = NSButton(title: "Browse models", target: nil, action: nil)
    private let disclosureLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)

    // Keys controls
    private let baseContainer = NSStackView()
    private let baseField = NSTextField()
    private let keysStack = NSStackView()
    private var keyFieldsByAccount: [String: NSSecureTextField] = [:]

    // Text cleanup controls
    private let polishCheck = NSButton(
      checkboxWithTitle: "Clean up after dictation", target: nil, action: nil)
    private let polishContainer = NSStackView()
    private let editorPopup = NSPopUpButton()
    private let textModelField = NSTextField()
    private let userPromptScroll: NSScrollView
    private let userPromptView: NSTextView
    private let instructionScroll: NSScrollView
    private let instructionView: NSTextView
    private let cleanupDisclosureLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)

    // Context controls
    private let cursorContextCheck = NSButton(
      checkboxWithTitle: "Include bounded text around cursor", target: nil, action: nil)
    private let appContextCheck = NSButton(
      checkboxWithTitle: "Include active app name", target: nil, action: nil)
    private let vocabContextCheck = NSButton(
      checkboxWithTitle: "Include dictionary terms in cleanup", target: nil, action: nil)
    private let speechHintContainer = NSStackView()
    private let speechHintCheck = NSButton(
      checkboxWithTitle: "Send brief cursor hint to speech model", target: nil, action: nil)
    private let speechHintNote = makeMacLabel(
      "", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)

    // Connection test controls
    private let testButton = NSButton(title: "Test connection", target: nil, action: nil)
    private let testHintLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
    private let testSpinner = NSProgressIndicator()
    private let messageLabel = makeMacLabel("", font: .systemFont(ofSize: 12), wrapping: true)

    // Access controls
    private let micLabel = makeMacLabel("", font: .systemFont(ofSize: 12), color: .secondaryLabelColor, wrapping: true)
    private let micBtn = NSButton(title: "Settings", target: nil, action: nil)
    private let speechAccessRow = NSStackView()
    private let speechLabel = makeMacLabel("", font: .systemFont(ofSize: 12), color: .secondaryLabelColor, wrapping: true)
    private let speechBtn = NSButton(title: "Allow", target: nil, action: nil)
    private let axLabel = makeMacLabel("", font: .systemFont(ofSize: 12), color: .secondaryLabelColor, wrapping: true)
    private let axReqBtn = NSButton(title: "Request access", target: nil, action: nil)
    private let axSettingsBtn = NSButton(title: "Settings", target: nil, action: nil)

    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)

    init(recorder: Recorder) {
      self.recorder = recorder
      self.options = recorder.options
      self.shortcutKey =
        DictationKey(rawValue: UserDefaults.standard.string(forKey: "dictationKey") ?? "")
        ?? .command
      self.shortcutMode =
        DictationMode(rawValue: UserDefaults.standard.string(forKey: "dictationMode") ?? "")
        ?? .both
      self.pasteFallback = MacAccess.pasteFallback
      self.playSoundEffects =
        UserDefaults.standard.object(forKey: "playSoundEffects") as? Bool ?? true
      self.launchAtLogin = MacAccess.launchAtLogin
      (userPromptScroll, userPromptView) = makeLeanTextView(font: .systemFont(ofSize: 12))
      (instructionScroll, instructionView) = makeLeanTextView(font: .systemFont(ofSize: 12))

      let sheet = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 530, height: 640),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: false)
      sheet.colorSpace = .sRGB
      sheet.title = "Settings"
      sheet.isReleasedWhenClosed = false
      super.init(window: sheet)
      buildUI()
      refreshKeychainPresence()
      refreshUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present(on parent: NSWindow, onDismiss: @escaping () -> Void) {
      guard let sheet = window else { return }
      hostWindow = parent
      self.onDismiss = onDismiss
      parent.beginSheet(sheet) { [weak self] _ in
        self?.recorder.refreshAccess()
        self?.onDismiss?()
        self?.onDismiss = nil
        MacMemory.relievePressure()
      }
    }

    private var usesOther: Bool {
      options.route == .compatible || (options.polish && options.editor == .compatible)
    }

    private var accounts: [String] {
      var list: [String] = []
      if !options.route.isLocal, let speech = try? options.account { list.append(speech) }
      if options.polish, let editor = try? options.editorAccount, !list.contains(editor) {
        list.append(editor)
      }
      return list
    }

    private func accountDisplayName(_ account: String) -> String {
      switch account {
      case "google": "Google"
      case "deepgram": "Deepgram"
      case "xai": "xAI"
      case "https://api.openai.com/v1": "OpenAI"
      default: account
      }
    }

    private func buildUI() {
      guard let content = window?.contentView else { return }
      let scroll = NSScrollView()
      scroll.hasVerticalScroller = true
      scroll.drawsBackground = false
      scroll.translatesAutoresizingMaskIntoConstraints = false

      let doc = NSView()
      doc.translatesAutoresizingMaskIntoConstraints = false
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 12
      stack.translatesAutoresizingMaskIntoConstraints = false
      doc.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 20),
        stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -20),
        stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 18),
        stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -18),
        doc.widthAnchor.constraint(equalToConstant: 510),
      ])
      scroll.documentView = doc

      // Section: Dictation shortcut
      stack.addArrangedSubview(sectionHeader("Dictation shortcut"))
      for key in DictationKey.allCases { keyPopup.addItem(withTitle: key.rawValue) }
      keyPopup.target = self
      keyPopup.action = #selector(shortcutChanged)
      stack.addArrangedSubview(labeledRow("Key", control: keyPopup, widthAnchor: stack.widthAnchor))

      modeControl.target = self
      modeControl.action = #selector(shortcutChanged)
      stack.addArrangedSubview(
        labeledRow("Activation", control: modeControl, widthAnchor: stack.widthAnchor))
      stack.addArrangedSubview(tapHintLabel)
      stack.addArrangedSubview(holdHintLabel)
      stack.addArrangedSubview(modifierHintLabel)

      pasteCheck.target = self
      pasteCheck.action = #selector(checkboxChanged)
      stack.addArrangedSubview(pasteCheck)
      stack.addArrangedSubview(
        makeMacLabel(
          "Uses ⌘V in the original text field for Electron apps such as T3 Code, or when other apps reject direct insertion. After a confirmed paste, Yapperly restores the previous clipboard when it can read it and you haven’t copied something else.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      soundCheck.target = self
      soundCheck.action = #selector(checkboxChanged)
      stack.addArrangedSubview(soundCheck)

      launchCheck.target = self
      launchCheck.action = #selector(checkboxChanged)
      stack.addArrangedSubview(launchCheck)

      stack.addArrangedSubview(separator(widthAnchor: stack.widthAnchor))

      // Section: Voice
      stack.addArrangedSubview(sectionHeader("Voice"))
      for route in Route.allCases { providerPopup.addItem(withTitle: route.label) }
      providerPopup.target = self
      providerPopup.action = #selector(providerChanged)
      stack.addArrangedSubview(
        labeledRow("Provider", control: providerPopup, widthAnchor: stack.widthAnchor))

      languageButton.bezelStyle = .rounded
      languageButton.target = self
      languageButton.action = #selector(openLanguages)
      stack.addArrangedSubview(languageButton)
      stack.addArrangedSubview(localVoiceNote)

      modelRow.orientation = .horizontal
      modelRow.alignment = .centerY
      modelRow.spacing = 8
      modelRow.translatesAutoresizingMaskIntoConstraints = false
      modelField.placeholderString = "Speech model"
      modelField.delegate = self
      modelField.translatesAutoresizingMaskIntoConstraints = false
      browseButton.target = self
      browseButton.action = #selector(browseModels)
      modelRow.addArrangedSubview(makeMacLabel("Speech model"))
      modelRow.addArrangedSubview(modelField)
      modelRow.addArrangedSubview(browseButton)
      stack.addArrangedSubview(modelRow)
      modelRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      stack.addArrangedSubview(disclosureLabel)

      stack.addArrangedSubview(separator(widthAnchor: stack.widthAnchor))

      // Section: Keys
      stack.addArrangedSubview(sectionHeader("Keys on this device"))
      baseContainer.orientation = .vertical
      baseContainer.alignment = .leading
      baseContainer.spacing = 4
      baseContainer.translatesAutoresizingMaskIntoConstraints = false
      baseField.placeholderString = "API base (include /v1)"
      baseField.delegate = self
      baseField.translatesAutoresizingMaskIntoConstraints = false
      baseContainer.addArrangedSubview(baseField)
      baseContainer.addArrangedSubview(
        makeMacLabel(
          "Use only a trusted HTTPS endpoint. Custom requests send your endpoint key to this address.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))
      stack.addArrangedSubview(baseContainer)
      baseContainer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      baseField.widthAnchor.constraint(equalTo: baseContainer.widthAnchor).isActive = true

      keysStack.orientation = .vertical
      keysStack.alignment = .leading
      keysStack.spacing = 8
      keysStack.translatesAutoresizingMaskIntoConstraints = false
      stack.addArrangedSubview(keysStack)
      keysStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      stack.addArrangedSubview(separator(widthAnchor: stack.widthAnchor))

      // Section: Text
      stack.addArrangedSubview(sectionHeader("Text"))
      polishCheck.target = self
      polishCheck.action = #selector(polishChanged)
      stack.addArrangedSubview(polishCheck)

      polishContainer.orientation = .vertical
      polishContainer.alignment = .leading
      polishContainer.spacing = 8
      polishContainer.translatesAutoresizingMaskIntoConstraints = false
      editorPopup.addItems(withTitles: ["Google Gemini", "OpenAI compatible"])
      editorPopup.target = self
      editorPopup.action = #selector(editorChanged)
      polishContainer.addArrangedSubview(
        labeledRow("Text provider", control: editorPopup, widthAnchor: polishContainer.widthAnchor))

      textModelField.placeholderString = "Text model"
      textModelField.delegate = self
      textModelField.translatesAutoresizingMaskIntoConstraints = false
      polishContainer.addArrangedSubview(
        labeledRow("Text model", control: textModelField, widthAnchor: polishContainer.widthAnchor))

      polishContainer.addArrangedSubview(makeMacLabel("Custom prompt ({{user_prompt}})"))
      userPromptView.string = options.userPrompt
      polishContainer.addArrangedSubview(userPromptScroll)
      NSLayoutConstraint.activate([
        userPromptScroll.heightAnchor.constraint(equalToConstant: 56),
        userPromptScroll.widthAnchor.constraint(equalTo: polishContainer.widthAnchor),
      ])
      polishContainer.addArrangedSubview(
        makeMacLabel(
          "Optional style or formatting preferences injected into {{user_prompt}}.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      polishContainer.addArrangedSubview(makeMacLabel("Cleanup prompt template"))
      instructionView.string = options.instruction
      polishContainer.addArrangedSubview(instructionScroll)
      NSLayoutConstraint.activate([
        instructionScroll.heightAnchor.constraint(equalToConstant: 96),
        instructionScroll.widthAnchor.constraint(equalTo: polishContainer.widthAnchor),
      ])

      let allTokens = PromptToken.allCases
      let firstTokenRow = NSStackView()
      firstTokenRow.orientation = .horizontal
      firstTokenRow.spacing = 6
      let secondTokenRow = NSStackView()
      secondTokenRow.orientation = .horizontal
      secondTokenRow.spacing = 6
      for (idx, token) in allTokens.enumerated() {
        let btn = NSButton(
          title: "+ \(token.placeholder)", target: self, action: #selector(insertPromptToken(_:)))
        btn.tag = idx
        btn.controlSize = .small
        btn.bezelStyle = .rounded
        btn.toolTip = token.summary
        if idx < 3 {
          firstTokenRow.addArrangedSubview(btn)
        } else {
          secondTokenRow.addArrangedSubview(btn)
        }
      }
      polishContainer.addArrangedSubview(firstTokenRow)
      polishContainer.addArrangedSubview(secondTokenRow)
      polishContainer.addArrangedSubview(
        makeMacLabel(
          "Optional sections like {{#context_before}}...{{/context_before}} are omitted when empty. Dictated speech and surrounding text are treated as untrusted quoted data.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      let resetBtn = NSButton(
        title: "Reset template", target: self, action: #selector(resetInstructions))
      polishContainer.addArrangedSubview(resetBtn)
      polishContainer.addArrangedSubview(cleanupDisclosureLabel)
      stack.addArrangedSubview(polishContainer)
      polishContainer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      stack.addArrangedSubview(separator(widthAnchor: stack.widthAnchor))

      // Section: Context
      stack.addArrangedSubview(sectionHeader("Context (opt-in)"))
      cursorContextCheck.target = self
      cursorContextCheck.action = #selector(contextOptionChanged)
      stack.addArrangedSubview(cursorContextCheck)
      stack.addArrangedSubview(
        makeMacLabel(
          "Reads up to 400 characters before and 200 characters after the cursor via Accessibility. Never reads secure fields, clipboard contents, or full documents.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      appContextCheck.target = self
      appContextCheck.action = #selector(contextOptionChanged)
      stack.addArrangedSubview(appContextCheck)
      stack.addArrangedSubview(
        makeMacLabel(
          "Shares the frontmost app name and bundle ID with your cleanup provider via {{app_name}} and {{app_bundle_id}}.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      vocabContextCheck.target = self
      vocabContextCheck.action = #selector(contextOptionChanged)
      stack.addArrangedSubview(vocabContextCheck)
      stack.addArrangedSubview(
        makeMacLabel(
          "Shares your saved dictionary terms with your cleanup provider via {{vocabulary}}.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      speechHintContainer.orientation = .vertical
      speechHintContainer.alignment = .leading
      speechHintContainer.spacing = 4
      speechHintContainer.translatesAutoresizingMaskIntoConstraints = false
      speechHintCheck.target = self
      speechHintCheck.action = #selector(contextOptionChanged)
      speechHintContainer.addArrangedSubview(speechHintCheck)
      speechHintContainer.addArrangedSubview(speechHintNote)
      stack.addArrangedSubview(speechHintContainer)
      speechHintContainer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      stack.addArrangedSubview(separator(widthAnchor: stack.widthAnchor))

      // Section: Connection Test
      let testRow = NSStackView()
      testRow.orientation = .horizontal
      testRow.alignment = .centerY
      testRow.spacing = 8
      testButton.target = self
      testButton.action = #selector(testConnection)
      testSpinner.style = .spinning
      testSpinner.controlSize = .small
      testSpinner.isDisplayedWhenStopped = false
      testRow.addArrangedSubview(testButton)
      testRow.addArrangedSubview(testSpinner)
      stack.addArrangedSubview(testRow)
      stack.addArrangedSubview(testHintLabel)
      stack.addArrangedSubview(messageLabel)

      stack.addArrangedSubview(separator(widthAnchor: stack.widthAnchor))

      // Section: Access
      stack.addArrangedSubview(sectionHeader("Access"))
      micBtn.controlSize = .small
      micBtn.target = self
      micBtn.action = #selector(openMicSettings)
      let micRow = NSStackView(views: [makeMacLabel("Microphone", font: .systemFont(ofSize: 12, weight: .medium)), micLabel, NSView(), micBtn])
      micRow.orientation = .horizontal
      micRow.spacing = 8
      stack.addArrangedSubview(micRow)
      micRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      speechBtn.controlSize = .small
      speechBtn.target = self
      speechBtn.action = #selector(requestSpeech)
      speechAccessRow.orientation = .horizontal
      speechAccessRow.spacing = 8
      speechAccessRow.addArrangedSubview(
        makeMacLabel("Speech Recognition", font: .systemFont(ofSize: 12, weight: .medium)))
      speechAccessRow.addArrangedSubview(speechLabel)
      speechAccessRow.addArrangedSubview(NSView())
      speechAccessRow.addArrangedSubview(speechBtn)
      stack.addArrangedSubview(speechAccessRow)
      speechAccessRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      axReqBtn.controlSize = .small
      axReqBtn.target = self
      axReqBtn.action = #selector(requestAccessibility)
      axSettingsBtn.controlSize = .small
      axSettingsBtn.target = self
      axSettingsBtn.action = #selector(openAxSettings)
      let axRow = NSStackView(views: [
        makeMacLabel("Accessibility", font: .systemFont(ofSize: 12, weight: .medium)), axLabel,
        NSView(), axReqBtn, axSettingsBtn,
      ])
      axRow.orientation = .horizontal
      axRow.spacing = 8
      stack.addArrangedSubview(axRow)
      axRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      // Footer
      cancelButton.target = self
      cancelButton.action = #selector(cancelTapped)
      cancelButton.keyEquivalent = "\u{1b}"
      saveButton.target = self
      saveButton.action = #selector(saveTapped)
      saveButton.keyEquivalent = "\r"
      let footer = NSStackView(views: [cancelButton, NSView(), saveButton])
      footer.orientation = .horizontal
      footer.translatesAutoresizingMaskIntoConstraints = false

      content.addSubview(scroll)
      content.addSubview(footer)
      NSLayoutConstraint.activate([
        scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        scroll.topAnchor.constraint(equalTo: content.topAnchor),
        scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -10),
        footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
        footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
        footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
      ])
    }

    private func sectionHeader(_ title: String) -> NSTextField {
      makeMacLabel(title, font: .systemFont(ofSize: 14, weight: .semibold))
    }

    private func separator(widthAnchor: NSLayoutDimension) -> NSBox {
      let box = NSBox()
      box.boxType = .separator
      box.translatesAutoresizingMaskIntoConstraints = false
      box.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      return box
    }

    private func labeledRow(
      _ label: String, control: NSView, widthAnchor: NSLayoutDimension
    ) -> NSStackView {
      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = 10
      row.translatesAutoresizingMaskIntoConstraints = false
      row.addArrangedSubview(makeMacLabel(label))
      let sp = NSView()
      sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
      row.addArrangedSubview(sp)
      row.addArrangedSubview(control)
      row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      return row
    }

    private func refreshKeychainPresence() {
      let list = accounts
      keys = keys.filter { list.contains($0.key) }
      stored = Set(list.filter { Vault.contains($0) })
      rebuildKeyFields()
    }

    private func rebuildKeyFields() {
      keyFieldsByAccount.removeAll()
      for view in keysStack.arrangedSubviews {
        keysStack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }
      for (idx, account) in accounts.enumerated() {
        let provider = accountDisplayName(account)
        let saved = stored.contains(account)
        let field = NSSecureTextField()
        field.placeholderString = saved ? "Replace saved \(provider) key" : "\(provider) API key"
        field.stringValue = keys[account] ?? ""
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false
        keyFieldsByAccount[account] = field

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.addArrangedSubview(field)
        if saved {
          let forget = NSButton(
            title: "Forget \(provider) key", target: self, action: #selector(forgetKey(_:)))
          forget.tag = idx
          forget.controlSize = .small
          row.addArrangedSubview(forget)
        }
        keysStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: keysStack.widthAnchor).isActive = true
      }
    }

    private func refreshUI() {
      if let idx = DictationKey.allCases.firstIndex(of: shortcutKey) {
        keyPopup.selectItem(at: idx)
      }
      if let idx = DictationMode.allCases.firstIndex(of: shortcutMode) {
        modeControl.selectedSegment = idx
      }
      tapHintLabel.isHidden = shortcutMode == .push
      holdHintLabel.isHidden = shortcutMode == .toggle
      modifierHintLabel.isHidden = shortcutKey.modifier == nil
      pasteCheck.state = pasteFallback ? .on : .off
      soundCheck.state = playSoundEffects ? .on : .off
      launchCheck.state = launchAtLogin ? .on : .off

      if let idx = Route.allCases.firstIndex(of: options.route) {
        providerPopup.selectItem(at: idx)
      }
      languageButton.title =
        (options.route.isLocal ? "Language: " : "Languages: ")
        + MacLanguageHelper.summary(options.languageChoices, onDevice: options.route.isLocal)
      localVoiceNote.isHidden = !options.route.isLocal
      modelRow.isHidden = options.route.isLocal
      if modelField.stringValue != options.model { modelField.stringValue = options.model }
      disclosureLabel.stringValue = options.disclosure

      baseContainer.isHidden = !usesOther
      if baseField.stringValue != options.base { baseField.stringValue = options.base }

      polishCheck.state = options.polish ? .on : .off
      polishContainer.isHidden = !options.polish
      editorPopup.selectItem(at: options.editor == .google ? 0 : 1)
      if textModelField.stringValue != options.textModel {
        textModelField.stringValue = options.textModel
      }
      var cleanupExtras: [String] = []
      if options.includeCursorContext { cleanupExtras.append("bounded cursor text") }
      if options.includeAppContext { cleanupExtras.append("the active app name") }
      if options.includeVocabularyContext { cleanupExtras.append("dictionary terms") }
      cleanupDisclosureLabel.stringValue =
        cleanupExtras.isEmpty
        ? "The text provider receives your transcript and cleanup instructions."
        : "The text provider receives your transcript, cleanup instructions, and \(cleanupExtras.joined(separator: ", "))."

      cursorContextCheck.state = options.includeCursorContext ? .on : .off
      appContextCheck.state = options.includeAppContext ? .on : .off
      vocabContextCheck.state = options.includeVocabularyContext ? .on : .off
      speechHintContainer.isHidden = !options.includeCursorContext
      speechHintCheck.state = options.sendSpeechContextHint ? .on : .off
      if options.route.supportsSpeechPromptHint {
        let host = (try? Wire.endpoint(options.base).host()) ?? "your server"
        let destination = options.route == .compatible ? host : options.route.provider
        speechHintNote.stringValue =
          "Sends up to 200 characters before the cursor to \(destination) using its documented prompt parameter for spelling and punctuation continuity."
      } else {
        speechHintNote.stringValue =
          "Supported by OpenAI and Custom OpenAI-compatible speech routes. \(options.route.provider) speech ignores free-text cursor prompts; cursor text still applies during cleanup."
      }

      testHintLabel.stringValue =
        options.route.isLocal
        ? (options.polish
          ? "Checks on-device speech and sends a sample sentence to your cleanup provider. Charges may apply."
          : "Checks Speech Recognition access and on-device language support.")
        : "Tests Live setup or uploads one second of silence. Cleanup uses a sample sentence if enabled. Provider charges may apply."
      testButton.isEnabled = !checking
      saveButton.isEnabled = !checking
      if checking { testSpinner.startAnimation(nil) } else { testSpinner.stopAnimation(nil) }
      messageLabel.stringValue = message
      messageLabel.textColor = failed ? .systemRed : .secondaryLabelColor
      messageLabel.isHidden = message.isEmpty

      let mic = AccessGuide.microphone
      micLabel.stringValue =
        switch mic {
        case .unknown: "Ask on start"
        case .allowed: "Allowed"
        case .denied: "Denied"
        case .restricted: "Restricted"
        }
      micBtn.isHidden = mic != .denied

      speechAccessRow.isHidden = !options.route.isLocal
      if options.route.isLocal {
        let speechOk = AccessGuide.speechAuthorized
        speechLabel.stringValue = speechOk ? "Allowed" : "Not allowed"
        speechBtn.isHidden = speechOk
      }

      let trusted = AXIsProcessTrusted()
      axLabel.stringValue = trusted ? "Allowed" : "Not allowed"
      axReqBtn.isHidden = trusted
      axSettingsBtn.isHidden = trusted
    }

    func controlTextDidChange(_ obj: Notification) {
      guard let field = obj.object as? NSTextField else { return }
      message = ""
      if field === modelField {
        options.model = field.stringValue
      } else if field === baseField {
        options.base = field.stringValue
        refreshKeychainPresence()
      } else if field === textModelField {
        options.textModel = field.stringValue
      } else {
        for (account, keyField) in keyFieldsByAccount where keyField === field {
          keys[account] = field.stringValue
          break
        }
      }
      refreshUI()
    }

    @objc private func shortcutChanged() {
      if keyPopup.indexOfSelectedItem >= 0, keyPopup.indexOfSelectedItem < DictationKey.allCases.count {
        shortcutKey = DictationKey.allCases[keyPopup.indexOfSelectedItem]
      }
      if modeControl.selectedSegment >= 0, modeControl.selectedSegment < DictationMode.allCases.count {
        shortcutMode = DictationMode.allCases[modeControl.selectedSegment]
      }
      refreshUI()
    }

    @objc private func checkboxChanged() {
      pasteFallback = pasteCheck.state == .on
      playSoundEffects = soundCheck.state == .on
      launchAtLogin = launchCheck.state == .on
    }

    @objc private func providerChanged() {
      let idx = providerPopup.indexOfSelectedItem
      guard idx >= 0, idx < Route.allCases.count else { return }
      options.route = Route.allCases[idx]
      message = ""
      refreshKeychainPresence()
      refreshUI()
    }

    @objc private func openLanguages() {
      guard let sheet = window else { return }
      let langSheet = MacLanguageSheetController(
        selection: options.languageChoices, onDevice: options.route.isLocal
      ) { [weak self] chosen in
        self?.options.languageChoices = chosen
        self?.activeLanguageSheet = nil
        self?.refreshUI()
      }
      activeLanguageSheet = langSheet
      langSheet.present(on: sheet)
    }

    @objc private func browseModels() {
      guard let sheet = window else { return }
      let currentOptions = options
      let browser = MacModelBrowserSheetController(
        options: currentOptions,
        currentModel: currentOptions.model,
        keyProvider: { [weak self] in
          guard let self else { return "" }
          return try self.key(for: currentOptions.account)
        },
        onSelect: { [weak self] model in
          self?.options.model = model
          self?.activeModelSheet = nil
          self?.refreshUI()
        })
      activeModelSheet = browser
      browser.present(on: sheet)
    }

    @objc private func forgetKey(_ sender: NSButton) {
      let list = accounts
      guard sender.tag >= 0, sender.tag < list.count else { return }
      let account = list[sender.tag]
      do {
        try Vault.save("", for: account)
        recorder.refreshAccess()
        keys[account] = nil
        refreshKeychainPresence()
        refreshUI()
      } catch {
        failed = true
        message = error.localizedDescription
        refreshUI()
      }
    }

    @objc private func polishChanged() {
      options.polish = polishCheck.state == .on
      message = ""
      refreshKeychainPresence()
      refreshUI()
    }

    @objc private func editorChanged() {
      options.editor = editorPopup.indexOfSelectedItem == 0 ? .google : .compatible
      message = ""
      refreshKeychainPresence()
      refreshUI()
    }

    @objc private func contextOptionChanged() {
      options.includeCursorContext = cursorContextCheck.state == .on
      options.includeAppContext = appContextCheck.state == .on
      options.includeVocabularyContext = vocabContextCheck.state == .on
      options.sendSpeechContextHint = speechHintCheck.state == .on
      message = ""
      refreshUI()
    }

    @objc private func insertPromptToken(_ sender: NSButton) {
      let allTokens = PromptToken.allCases
      guard sender.tag >= 0, sender.tag < allTokens.count else { return }
      let placeholder = allTokens[sender.tag].placeholder
      let range = instructionView.selectedRange()
      if range.location != NSNotFound {
        instructionView.insertText(placeholder, replacementRange: range)
      } else {
        instructionView.string += placeholder
      }
      options.instruction = instructionView.string
    }

    @objc private func resetInstructions() {
      options.instruction = PromptTemplate.defaultCleanupTemplate
      instructionView.string = options.instruction
    }

    private func key(for account: String) throws -> String {
      let field = keys[account] ?? ""
      return try field.isEmpty ? Vault.read(account) : field
    }

    @objc private func testConnection() {
      options.userPrompt = userPromptView.string
      options.instruction = instructionView.string
      checking = true
      message = ""
      refreshUI()
      Task { [weak self] in
        guard let self else { return }
        defer {
          self.checking = false
          self.refreshUI()
        }
        do {
          try options.validate()
          for check in options.connectionChecks {
            switch check {
            case .localSpeech:
              try await MacExtrasLoader.preflightSpeech(language: options.localLanguage)
            case .live:
              let connection = try Client.live(options.route, key: key(for: options.account))
              do { try await connection.open(options) { _ in } } catch {
                await connection.close()
                throw error
              }
              await connection.close()
            case .batch:
              _ = try await Client.batch(
                options, key: key(for: options.account), pcm: Data(repeating: 0, count: 32000),
                check: true)
            case .cleanup:
              _ = try await Client.polish(
                "Testing one two three.", options: options, key: key(for: options.editorAccount))
            }
          }
          failed = false
          message =
            options.route.isLocal && !options.polish
            ? "On-device speech is available on this device."
            : "Connection successful. Save to use these settings."
        } catch {
          failed = true
          message = error.localizedDescription
        }
      }
    }

    @objc private func openMicSettings() { AccessGuide.openMicrophoneSettings() }
    @objc private func requestSpeech() {
      Task {
        await AccessGuide.requestSpeech()
        refreshUI()
      }
    }
    @objc private func requestAccessibility() { MacAccess.requestAccessibility() }
    @objc private func openAxSettings() {
      if let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
      {
        NSWorkspace.shared.open(url)
      }
    }

    @objc private func cancelTapped() {
      guard let sheet = window else { return }
      hostWindow?.endSheet(sheet)
    }

    @objc private func saveTapped() {
      options.userPrompt = userPromptView.string
      options.instruction = instructionView.string
      do {
        if !usesOther { options.base = recorder.options.base }
        try options.validate()
        for account in accounts {
          if let value = keys[account] {
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
              throw Problem("Enter a valid key.")
            }
          }
        }
        let oldKey =
          DictationKey(rawValue: UserDefaults.standard.string(forKey: "dictationKey") ?? "")
          ?? .command
        let oldMode =
          DictationMode(rawValue: UserDefaults.standard.string(forKey: "dictationMode") ?? "")
          ?? .both
        let oldOptions = recorder.options
        let oldKeys = try Dictionary(uniqueKeysWithValues: accounts.map { ($0, try Vault.read($0)) })
        let oldLaunch = MacAccess.launchAtLogin
        let oldPaste = UserDefaults.standard.object(forKey: "pasteFallback") as? Bool
        let oldSounds = UserDefaults.standard.object(forKey: "playSoundEffects") as? Bool ?? true

        var operations: [() throws -> Void] = [
          {
            guard MacAccess.configure(self.shortcutKey, mode: self.shortcutMode) else {
              throw Problem("That shortcut is unavailable. Choose another key.")
            }
            UserDefaults.standard.set(self.shortcutKey.rawValue, forKey: "dictationKey")
            UserDefaults.standard.set(self.shortcutMode.rawValue, forKey: "dictationMode")
          },
          { try self.recorder.save(self.options) },
        ]
        var rollback: [() throws -> Void] = [
          {
            guard MacAccess.configure(oldKey, mode: oldMode) else {
              throw Problem("Could not restore the previous dictation shortcut.")
            }
            UserDefaults.standard.set(oldKey.rawValue, forKey: "dictationKey")
            UserDefaults.standard.set(oldMode.rawValue, forKey: "dictationMode")
          },
          { try self.recorder.save(oldOptions) },
        ]
        for account in accounts {
          guard let value = keys[account], !value.isEmpty else { continue }
          let previous = oldKeys[account] ?? ""
          operations.append { try Vault.save(value, for: account) }
          rollback.append { try Vault.save(previous, for: account) }
        }
        operations.append { try MacAccess.setLaunchAtLogin(self.launchAtLogin) }
        rollback.append { try MacAccess.setLaunchAtLogin(oldLaunch) }
        operations.append {
          UserDefaults.standard.set(self.pasteFallback, forKey: "pasteFallback")
          UserDefaults.standard.set(self.playSoundEffects, forKey: "playSoundEffects")
        }
        rollback.append {
          UserDefaults.standard.set(oldPaste, forKey: "pasteFallback")
          UserDefaults.standard.set(oldSounds, forKey: "playSoundEffects")
        }
        try TransactionalCommit.run(operations: operations, rollback: rollback)
        recorder.notice = ""
        recorder.refreshAccess()
        guard let sheet = window else { return }
        hostWindow?.endSheet(sheet)
      } catch {
        failed = true
        message = error.localizedDescription
        refreshUI()
      }
    }
  }
#endif
