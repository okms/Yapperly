#if os(macOS)
  import AppKit
  import YapperCore

  /// Top-anchored scroll document so Settings opens scrolled to the top.
  private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
  }

  /// Pure AppKit Settings sheet matching `App/Preferences.swift` with transactional save & rollback.
  @MainActor
  final class MacPreferencesSheetController: NSWindowController, NSTextFieldDelegate,
    NSPopoverDelegate
  {
    private let recorder: Recorder
    private var options: Options
    private var style: StudioStyle
    private var activeSpeechModelForHint: String
    private var activeCleanupModelForHint: String
    private var keys: [String: String] = [:]
    private var stored: Set<String> = []
    private var shortcutKey: DictationKey
    private var shortcutMode: DictationMode
    private var pasteFallback: Bool
    private var playSoundEffects: Bool
    private var panelStyle: MacPanelStyle
    private var alwaysShowMini: Bool
    private var clickMenuBarToRecord: Bool
    private var duckOtherAudio: Bool
    private var selectedTextCommands: Bool
    private var launchAtLogin: Bool
    private var meetingMode: MacMeetingSession.Mode
    private var meetingVoices = MacMeetingSession.identifyVoices
    private var meetingSummary: Bool
    private var message = ""
    private var failed = false
    private var checking = false
    private var textCatalog: TextCatalog?
    private var textCatalogChoices: [String] = []
    private var textCatalogLoading = false
    private var textCatalogProblem: String?
    private var textCatalogEmpty = false
    private var textModelManual = false
    private var textCatalogShowAll = false
    private var textCatalogLoadedSource: String?
    private var textCatalogTask: Task<Void, Never>?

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
    private let sendHintLabel = makeMacLabel(
      "While dictating, press Shift + Right Command to paste and send with Enter.",
      font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
    private let translateHintLabel = makeMacLabel(
      "While dictating, press Control + Shift + Right Command to translate and paste.",
      font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
    private let shortcutConflictLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 11), color: .systemOrange, wrapping: true)
    private let panelPopup = NSPopUpButton()
    private let panelHintLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
    private let alwaysShowMiniCheck = NSButton(
      checkboxWithTitle: "Always show mini capsule", target: nil, action: nil)
    private let clickMenuBarCheck = NSButton(
      checkboxWithTitle: "Click menu bar icon to record (right-click for menu)", target: nil,
      action: nil)
    private let duckAudioCheck = NSButton(
      checkboxWithTitle: "Lower other audio while dictating", target: nil, action: nil)
    private let pasteCheck = NSButton(
      checkboxWithTitle: "Allow automatic paste", target: nil, action: nil)
    private let soundCheck = NSButton(
      checkboxWithTitle: "Play recording sounds", target: nil, action: nil)
    private let launchCheck = NSButton(
      checkboxWithTitle: "Launch at login", target: nil, action: nil)
    private let meetingPopup = NSPopUpButton()
    private let meetingVoicesCheck = NSButton(
      checkboxWithTitle: "Distinguish remote speakers on this Mac", target: nil, action: nil)
    private let meetingSummaryCheck = NSButton(
      checkboxWithTitle: "Add a title and summary to meeting transcripts", target: nil, action: nil)

    // Voice controls
    private let providerPopup = NSPopUpButton()
    private let contextBadgeLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
    private let languageButton = NSButton(title: "", target: nil, action: nil)
    private let localVoiceNote = makeMacLabel(
      "On-device speech keeps audio on this device. Availability depends on the selected language and installed speech assets.",
      font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
    private let localModelsView = MacLocalModelsView()
    private let modelRow = NSStackView()
    private let modelField = NSTextField()
    private let browseButton = NSButton(title: "Browse models", target: nil, action: nil)
    private let speechHintContainer = NSStackView()
    private let speechHintScroll: NSScrollView
    private let speechHintView: NSTextView
    private let speechHintSupportLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
    private let disclosureLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)

    private let isolationCheck = NSButton(
      checkboxWithTitle: "Voice isolation", target: nil, action: nil)

    // Keys controls
    private let baseContainer = NSStackView()
    private let baseField = NSTextField()
    private let keysStack = NSStackView()
    private var keyFieldsByAccount: [String: NSSecureTextField] = [:]

    // Text cleanup controls
    private let polishCheck = NSButton(
      checkboxWithTitle: "Clean up after dictation", target: nil, action: nil)
    private let polishContainer = NSStackView()
    private let translateCheck = NSButton(
      checkboxWithTitle: "Offer translation", target: nil, action: nil)
    private let translateContainer = NSStackView()
    private let translationTargetPopup = NSPopUpButton()
    private let textProviderContainer = NSStackView()
    private let editorPopup = NSPopUpButton()
    private let textModelPickerRow = NSStackView()
    private let textModelPopup = NSPopUpButton()
    private let textModelUnknownLabel = makeMacLabel(
      "This model ID isn’t in the provider’s catalog.",
      font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
    private let textModelManualRow = NSStackView()
    private let textModelManualLabel = makeMacLabel("Text model")
    private let textModelField = NSTextField()
    private let textCatalogActionsRow = NSStackView()
    private let textCatalogShowAllCheck = NSButton(
      checkboxWithTitle: "Show all models", target: nil, action: nil)
    private let textCatalogSpinner = NSProgressIndicator()
    private let textModelsRefreshButton = NSButton(
      title: "Load models", target: nil, action: nil)
    private let textCatalogStatusLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
    private let instructionScroll: NSScrollView
    private let instructionView: NSTextView
    private let cleanupModelHintScroll: NSScrollView
    private let cleanupModelHintView: NSTextView
    private let writingRulesLabel = makeMacLabel(
      "Writing rules (optional)", font: .systemFont(ofSize: 12))
    private let writingRulesScroll: NSScrollView
    private let writingRulesView: NSTextView
    private let textRecipientLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)

    // Cursor context controls
    private let contextCheck = NSButton(
      checkboxWithTitle: "Include cursor context", target: nil, action: nil)
    private let appContextCheck = NSButton(
      checkboxWithTitle: "Include the active app’s name", target: nil, action: nil)
    private let selectedTextCommandsCheck = NSButton(
      checkboxWithTitle: "Voice commands on selected text", target: nil, action: nil)
    private let contextInfoButton = NSButton()
    private var contextPopover: NSPopover?
    private var contextPopoverClosedAt: Date?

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
    private let axDragBtn = NSButton(title: "Drag Helper", target: nil, action: nil)
    private let axReqBtn = NSButton(title: "Request access", target: nil, action: nil)
    private let axSettingsBtn = NSButton(title: "Settings", target: nil, action: nil)

    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)

    init(recorder: Recorder) {
      self.recorder = recorder
      self.options = recorder.options
      self.style = recorder.style
      self.activeSpeechModelForHint = recorder.options.model
      self.activeCleanupModelForHint = recorder.options.textModel
      self.shortcutKey =
        DictationKey(rawValue: UserDefaults.standard.string(forKey: "dictationKey") ?? "")
        ?? .command
      self.shortcutMode =
        DictationMode(rawValue: UserDefaults.standard.string(forKey: "dictationMode") ?? "")
        ?? .both
      self.pasteFallback = MacAccess.pasteFallback
      self.playSoundEffects =
        UserDefaults.standard.object(forKey: "playSoundEffects") as? Bool ?? true
      self.panelStyle = MacAccess.panelStyle
      self.alwaysShowMini = MacAccess.alwaysShowMiniCapsule
      self.clickMenuBarToRecord = MacAccess.clickMenuBarToRecord
      self.duckOtherAudio = MacAccess.mediaDuckingMode != .off
      self.selectedTextCommands = MacAccess.selectedTextCommands
      self.launchAtLogin = MacAccess.launchAtLogin
      self.meetingMode = MacMeetingSession.mode
      self.meetingSummary = UserDefaults.standard.bool(forKey: MacMeetingSession.summaryKey)
      (speechHintScroll, speechHintView) = makeLeanTextView(font: .systemFont(ofSize: 12))
      (instructionScroll, instructionView) = makeLeanTextView(font: .systemFont(ofSize: 12))
      (cleanupModelHintScroll, cleanupModelHintView) = makeLeanTextView(
        font: .systemFont(ofSize: 12))
      (writingRulesScroll, writingRulesView) = makeLeanTextView(font: .systemFont(ofSize: 12))
      writingRulesView.string = options.writingRules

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
      syncTextCatalogIfNeeded()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var textCatalogAccount: String? { try? options.editorAccount }

    private var hasTextCatalogKey: Bool {
      guard let account = textCatalogAccount else { return false }
      let typed = keys[account]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return !typed.isEmpty || stored.contains(account)
    }

    func present(on parent: NSWindow, onDismiss: @escaping () -> Void) {
      guard let sheet = window else { return }
      hostWindow = parent
      self.onDismiss = onDismiss
      parent.beginSheet(sheet) { [weak self] _ in
        self?.textCatalogTask?.cancel()
        self?.textCatalogTask = nil
        self?.recorder.refreshAccess()
        self?.onDismiss?()
        self?.onDismiss = nil
        MacMemory.relievePressure()
      }
    }

    private var usesOther: Bool {
      options.route == .compatible
        || (options.usesTextProvider && options.editor == .compatible)
    }

    private var accounts: [String] {
      var list: [String] = []
      if !options.route.isLocal, let speech = try? options.account { list.append(speech) }
      if options.usesTextProvider, let editor = try? options.editorAccount, !list.contains(editor) {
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

      let doc = FlippedView()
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
      addLabeledRow("Key", control: keyPopup, to: stack)

      modeControl.target = self
      modeControl.action = #selector(shortcutChanged)
      addLabeledRow("Activation", control: modeControl, to: stack)
      stack.addArrangedSubview(tapHintLabel)
      stack.addArrangedSubview(holdHintLabel)
      stack.addArrangedSubview(modifierHintLabel)
      stack.addArrangedSubview(sendHintLabel)
      stack.addArrangedSubview(translateHintLabel)
      stack.addArrangedSubview(shortcutConflictLabel)

      panelPopup.addItems(withTitles: MacPanelStyle.allCases.map(\.displayName))
      panelPopup.target = self
      panelPopup.action = #selector(panelStyleChanged)
      addLabeledRow("Dictation panel", control: panelPopup, to: stack)
      stack.addArrangedSubview(panelHintLabel)

      alwaysShowMiniCheck.target = self
      alwaysShowMiniCheck.action = #selector(checkboxChanged)
      stack.addArrangedSubview(alwaysShowMiniCheck)

      clickMenuBarCheck.target = self
      clickMenuBarCheck.action = #selector(checkboxChanged)
      stack.addArrangedSubview(clickMenuBarCheck)

      pasteCheck.target = self
      pasteCheck.action = #selector(checkboxChanged)
      stack.addArrangedSubview(pasteCheck)
      stack.addArrangedSubview(
        makeMacLabel(
          "Uses ⌘V in the original text field for web and Electron editors such as Teams and T3 Code, or when other apps reject direct insertion. After a confirmed paste, Yapperly restores the previous clipboard when it can read it and you haven’t copied something else.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      soundCheck.target = self
      soundCheck.action = #selector(checkboxChanged)
      stack.addArrangedSubview(soundCheck)

      launchCheck.target = self
      launchCheck.action = #selector(checkboxChanged)
      stack.addArrangedSubview(launchCheck)

      addSeparator(to: stack)

      // Section: Voice
      stack.addArrangedSubview(sectionHeader("Voice"))
      for route in Route.allCases { providerPopup.addItem(withTitle: route.label) }
      providerPopup.target = self
      providerPopup.action = #selector(providerChanged)
      addLabeledRow("Provider", control: providerPopup, to: stack)
      stack.addArrangedSubview(contextBadgeLabel)

      languageButton.bezelStyle = .rounded
      languageButton.target = self
      languageButton.action = #selector(openLanguages)
      stack.addArrangedSubview(languageButton)
      stack.addArrangedSubview(localVoiceNote)
      localModelsView.onSelect = { [weak self] model in
        guard let self, self.options.route.isLocal else { return }
        self.options.model = model
        self.message = ""
        self.refreshUI()
      }
      stack.addArrangedSubview(localModelsView)
      localModelsView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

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

      speechHintContainer.orientation = .vertical
      speechHintContainer.alignment = .leading
      speechHintContainer.spacing = 4
      speechHintContainer.translatesAutoresizingMaskIntoConstraints = false
      speechHintContainer.addArrangedSubview(
        makeMacLabel("Model-specific speech hint (optional)", font: .systemFont(ofSize: 12)))
      speechHintView.string = style.modelInstruction(for: options.model, role: .speech) ?? ""
      speechHintContainer.addArrangedSubview(speechHintScroll)
      NSLayoutConstraint.activate([
        speechHintScroll.heightAnchor.constraint(equalToConstant: 56),
        speechHintScroll.widthAnchor.constraint(equalTo: speechHintContainer.widthAnchor),
      ])
      stack.addArrangedSubview(speechHintContainer)
      speechHintContainer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      stack.addArrangedSubview(speechHintSupportLabel)
      stack.addArrangedSubview(disclosureLabel)

      isolationCheck.target = self
      isolationCheck.action = #selector(voiceIsolationChanged)
      stack.addArrangedSubview(isolationCheck)
      stack.addArrangedSubview(
        makeMacLabel(
          "Keeps your voice and reduces background sound on this Mac before dictation is transcribed, using Apple’s sound isolation. It does not change where audio goes and is separate from the Mic Mode that macOS offers during calls. Meeting recordings keep the unprocessed microphone.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      duckAudioCheck.target = self
      duckAudioCheck.action = #selector(checkboxChanged)
      stack.addArrangedSubview(duckAudioCheck)
      stack.addArrangedSubview(
        makeMacLabel(
          "Lowers system output volume during dictation and restores it afterwards unless you change volume yourself. Meetings are unaffected.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      addSeparator(to: stack)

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

      addSeparator(to: stack)

      // Section: Text
      stack.addArrangedSubview(sectionHeader("Text"))
      polishCheck.target = self
      polishCheck.action = #selector(polishChanged)
      stack.addArrangedSubview(polishCheck)

      polishContainer.orientation = .vertical
      polishContainer.alignment = .leading
      polishContainer.spacing = 8
      polishContainer.translatesAutoresizingMaskIntoConstraints = false
      polishContainer.addArrangedSubview(makeMacLabel("Instructions"))
      instructionView.string = options.instruction
      polishContainer.addArrangedSubview(instructionScroll)
      NSLayoutConstraint.activate([
        instructionScroll.heightAnchor.constraint(equalToConstant: 80),
        instructionScroll.widthAnchor.constraint(equalTo: polishContainer.widthAnchor),
      ])

      polishContainer.addArrangedSubview(
        makeMacLabel(
          "Placeholders: " + PromptToken.allCases.map(\.placeholder).joined(separator: ", ")
            + ". Each is replaced with its value when cleanup runs. Wrap text in {{#name}} and {{/name}} to keep it only when that value exists.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      polishContainer.addArrangedSubview(
        makeMacLabel("Model-specific cleanup guidance (optional)", font: .systemFont(ofSize: 12)))
      cleanupModelHintView.string =
        style.modelInstruction(for: options.textModel, role: .cleanup) ?? ""
      polishContainer.addArrangedSubview(cleanupModelHintScroll)
      NSLayoutConstraint.activate([
        cleanupModelHintScroll.heightAnchor.constraint(equalToConstant: 56),
        cleanupModelHintScroll.widthAnchor.constraint(equalTo: polishContainer.widthAnchor),
      ])

      let resetBtn = NSButton(
        title: "Reset instructions", target: self, action: #selector(resetInstructions))
      polishContainer.addArrangedSubview(resetBtn)
      stack.addArrangedSubview(polishContainer)
      polishContainer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      translateCheck.target = self
      translateCheck.action = #selector(translateChanged)
      stack.addArrangedSubview(translateCheck)

      translateContainer.orientation = .vertical
      translateContainer.alignment = .leading
      translateContainer.spacing = 8
      translateContainer.translatesAutoresizingMaskIntoConstraints = false
      translationTargetPopup.addItems(
        withTitles: TranslationTarget.allCases.map(\.name))
      translationTargetPopup.target = self
      translationTargetPopup.action = #selector(translationTargetChanged)
      addLabeledRow("Target language", control: translationTargetPopup, to: translateContainer)
      translateContainer.addArrangedSubview(
        makeMacLabel(
          "Translate finished dictation into the selected language using the text provider below. Translation tidies the wording on its own without using cleanup instructions, cursor context or the active app name.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))
      stack.addArrangedSubview(translateContainer)
      translateContainer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      textProviderContainer.orientation = .vertical
      textProviderContainer.alignment = .leading
      textProviderContainer.spacing = 8
      textProviderContainer.translatesAutoresizingMaskIntoConstraints = false
      editorPopup.addItems(withTitles: ["Google Gemini", "OpenAI compatible"])
      editorPopup.target = self
      editorPopup.action = #selector(editorChanged)
      addLabeledRow("Text provider", control: editorPopup, to: textProviderContainer)

      textModelPopup.target = self
      textModelPopup.action = #selector(textModelPopupChanged)
      textModelPopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      textModelPickerRow.orientation = .horizontal
      textModelPickerRow.alignment = .centerY
      textModelPickerRow.spacing = 10
      textModelPickerRow.translatesAutoresizingMaskIntoConstraints = false
      textModelPickerRow.addArrangedSubview(makeMacLabel("Text model"))
      let pickerSpacer = NSView()
      pickerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      textModelPickerRow.addArrangedSubview(pickerSpacer)
      textModelPickerRow.addArrangedSubview(textModelPopup)
      textProviderContainer.addArrangedSubview(textModelPickerRow)
      textModelPickerRow.widthAnchor.constraint(equalTo: textProviderContainer.widthAnchor).isActive =
        true

      textProviderContainer.addArrangedSubview(textModelUnknownLabel)

      textModelField.placeholderString = "Text model"
      textModelField.delegate = self
      textModelField.translatesAutoresizingMaskIntoConstraints = false
      textModelField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
      textModelManualRow.orientation = .horizontal
      textModelManualRow.alignment = .centerY
      textModelManualRow.spacing = 10
      textModelManualRow.translatesAutoresizingMaskIntoConstraints = false
      textModelManualRow.addArrangedSubview(textModelManualLabel)
      let manualSpacer = NSView()
      manualSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      textModelManualRow.addArrangedSubview(manualSpacer)
      textModelManualRow.addArrangedSubview(textModelField)
      textProviderContainer.addArrangedSubview(textModelManualRow)
      textModelManualRow.widthAnchor.constraint(equalTo: textProviderContainer.widthAnchor).isActive =
        true

      textCatalogShowAllCheck.target = self
      textCatalogShowAllCheck.action = #selector(textCatalogShowAllChanged)
      textCatalogSpinner.style = .spinning
      textCatalogSpinner.controlSize = .small
      textCatalogSpinner.isDisplayedWhenStopped = false
      textModelsRefreshButton.controlSize = .small
      textModelsRefreshButton.target = self
      textModelsRefreshButton.action = #selector(refreshTextModelsTapped)
      textCatalogActionsRow.orientation = .horizontal
      textCatalogActionsRow.alignment = .centerY
      textCatalogActionsRow.spacing = 8
      textCatalogActionsRow.translatesAutoresizingMaskIntoConstraints = false
      textCatalogActionsRow.addArrangedSubview(textCatalogShowAllCheck)
      let catalogSpacer = NSView()
      catalogSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      textCatalogActionsRow.addArrangedSubview(catalogSpacer)
      textCatalogActionsRow.addArrangedSubview(textCatalogSpinner)
      textCatalogActionsRow.addArrangedSubview(textModelsRefreshButton)
      textProviderContainer.addArrangedSubview(textCatalogActionsRow)
      textCatalogActionsRow.widthAnchor.constraint(equalTo: textProviderContainer.widthAnchor)
        .isActive = true

      textProviderContainer.addArrangedSubview(textCatalogStatusLabel)

      textProviderContainer.addArrangedSubview(writingRulesLabel)
      textProviderContainer.addArrangedSubview(writingRulesScroll)
      NSLayoutConstraint.activate([
        writingRulesScroll.heightAnchor.constraint(equalToConstant: 64),
        writingRulesScroll.widthAnchor.constraint(equalTo: textProviderContainer.widthAnchor),
      ])
      textProviderContainer.addArrangedSubview(
        makeMacLabel(
          "Applies to both cleanup and translation, such as punctuation or tone preferences. Empty by default.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))
      textProviderContainer.addArrangedSubview(textRecipientLabel)
      stack.addArrangedSubview(textProviderContainer)
      textProviderContainer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      contextCheck.target = self
      contextCheck.action = #selector(cursorContextChanged)
      contextInfoButton.image = NSImage(
        systemSymbolName: "info.circle",
        accessibilityDescription: "Cursor context provider support")
      contextInfoButton.isBordered = false
      contextInfoButton.imagePosition = .imageOnly
      contextInfoButton.imageScaling = .scaleProportionallyDown
      contextInfoButton.contentTintColor = .secondaryLabelColor
      contextInfoButton.toolTip = "Cursor context provider support"
      contextInfoButton.target = self
      contextInfoButton.action = #selector(toggleCursorContextInfo(_:))
      contextInfoButton.setContentHuggingPriority(.required, for: .horizontal)
      let contextRow = NSStackView(views: [contextCheck, contextInfoButton])
      contextRow.orientation = .horizontal
      contextRow.alignment = .centerY
      contextRow.spacing = 4
      stack.addArrangedSubview(contextRow)
      stack.addArrangedSubview(
        makeMacLabel(
          "Sends a small window of text around the cursor to providers that support it during cursor dictation. Requires Accessibility. Password fields are always skipped, and surrounding text is never saved.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      selectedTextCommandsCheck.target = self
      selectedTextCommandsCheck.action = #selector(checkboxChanged)
      stack.addArrangedSubview(selectedTextCommandsCheck)
      stack.addArrangedSubview(
        makeMacLabel(
          "When text is selected during cursor dictation and cleanup is on, treat your spoken words as a rewrite command for the selected text. Replaces in place only if the selection is unchanged; otherwise copies to clipboard.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      appContextCheck.target = self
      appContextCheck.action = #selector(appContextChanged)
      stack.addArrangedSubview(appContextCheck)
      stack.addArrangedSubview(
        makeMacLabel(
          "Sends the name and bundle identifier of the app you dictate into to the cleanup text model, so it can match the tone and formatting of that app. Only used with cleanup during cursor dictation.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      addSeparator(to: stack)

      // Section: Meetings
      stack.addArrangedSubview(sectionHeader("Meetings"))
      stack.addArrangedSubview(
        makeMacLabel(
          "Record meeting in the menu bar captures your microphone and your Mac’s sound, then writes a transcript with your Mac account name for the microphone and Others for Mac audio. The audio stays on this Mac until the transcript is saved and is then deleted. Get everyone’s permission first.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))
      meetingPopup.addItems(withTitles: [
        "Record manually", "Ask before recording", "Automatically record detected meetings",
      ])
      meetingPopup.target = self
      meetingPopup.action = #selector(checkboxChanged)
      addLabeledRow("When calls start", control: meetingPopup, to: stack)
      stack.addArrangedSubview(
        makeMacLabel(
          "Detection checks microphone use in calling apps and browsers. It can miss the first 3–20 seconds or mistake other activity for a call. Automatic mode records without asking and transcribes with your selected speech provider. Detected meetings stop after 30 seconds without microphone use by the calling app unless you choose Keep recording.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))
      meetingVoicesCheck.target = self
      meetingVoicesCheck.action = #selector(checkboxChanged)
      stack.addArrangedSubview(meetingVoicesCheck)
      stack.addArrangedSubview(
        makeMacLabel(
          "Labels voices in Mac audio as Speaker 1, Speaker 2 and so on. Downloads a model once. Speaker changes can increase transcription requests. You can correct names in Speakers.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))
      meetingSummaryCheck.target = self
      meetingSummaryCheck.action = #selector(checkboxChanged)
      stack.addArrangedSubview(meetingSummaryCheck)
      stack.addArrangedSubview(
        makeMacLabel(
          "Sends the finished transcript, including your Mac account name, to the text model above. Needs that provider’s key.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      addSeparator(to: stack)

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

      addSeparator(to: stack)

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
      axDragBtn.controlSize = .small
      axDragBtn.target = self
      axDragBtn.action = #selector(openAccessibilityDragHelper)
      axSettingsBtn.controlSize = .small
      axSettingsBtn.target = self
      axSettingsBtn.action = #selector(openAxSettings)
      let axRow = NSStackView(views: [
        makeMacLabel("Accessibility", font: .systemFont(ofSize: 12, weight: .medium)), axLabel,
        NSView(), axDragBtn, axReqBtn, axSettingsBtn,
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
      let versionLabel = makeMacLabel(
        BuildIdentity.label, font: .systemFont(ofSize: 10), color: .tertiaryLabelColor)
      let footer = NSStackView(views: [versionLabel, NSView(), cancelButton, NSView(), saveButton])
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

    private func addSeparator(to container: NSStackView) {
      let box = NSBox()
      box.boxType = .separator
      box.translatesAutoresizingMaskIntoConstraints = false
      container.addArrangedSubview(box)
      box.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
    }

    private func addLabeledRow(_ label: String, control: NSView, to container: NSStackView) {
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
      container.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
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
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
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
      modifierHintLabel.isHidden =
        shortcutKey.modifier == nil && shortcutKey.mouseButtonNumber == nil
      sendHintLabel.isHidden = shortcutKey != .command
      translateHintLabel.isHidden = shortcutKey != .command || !options.translate
      let conflict = ShortcutConflict.detect(keyRawValue: shortcutKey.rawValue)
      shortcutConflictLabel.stringValue = conflict?.warning ?? ""
      shortcutConflictLabel.isHidden = conflict == nil
      if let idx = MacPanelStyle.allCases.firstIndex(of: panelStyle) {
        panelPopup.selectItem(at: idx)
      }
      panelHintLabel.stringValue = panelStyle.summary
      alwaysShowMiniCheck.state = alwaysShowMini ? .on : .off
      alwaysShowMiniCheck.isEnabled = !panelStyle.isHidden
      clickMenuBarCheck.state = clickMenuBarToRecord ? .on : .off
      pasteCheck.state = pasteFallback ? .on : .off
      soundCheck.state = playSoundEffects ? .on : .off
      launchCheck.state = launchAtLogin ? .on : .off
      meetingPopup.selectItem(at: meetingMode.rawValue)
      meetingVoicesCheck.state = meetingVoices ? .on : .off
      meetingSummaryCheck.state = meetingSummary ? .on : .off

      if let idx = Route.allCases.firstIndex(of: options.route) {
        providerPopup.selectItem(at: idx)
      }
      languageButton.title =
        (options.route.isLocal ? "Language: " : "Languages: ")
        + MacLanguageHelper.summary(options.languageChoices, onDevice: options.route.isLocal)
      localVoiceNote.isHidden = !options.route.isLocal
      localVoiceNote.stringValue =
        options.usesAppleSpeech
        ? "On-device speech keeps audio on this device. Availability depends on the selected language and installed speech assets."
        : "On-device speech keeps audio on this device."
      localModelsView.isHidden = !options.route.isLocal
      if options.route.isLocal {
        localModelsView.update(selected: options.model, languages: options.languageChoices)
      }
      modelRow.isHidden = options.route.isLocal
      if modelField.stringValue != options.model { modelField.stringValue = options.model }
      let hideSpeechHint = options.route.isLocal || !options.route.acceptsSpeechPrompt
      if activeSpeechModelForHint != options.model || speechHintContainer.isHidden != hideSpeechHint {
        syncModelHintViews()
        activeSpeechModelForHint = options.model
        speechHintView.string = style.modelInstruction(for: options.model, role: .speech) ?? ""
      }
      speechHintContainer.isHidden = hideSpeechHint
      // The dictionary reaches a cloud speech provider only when its own switch is on.
      speechHintSupportLabel.stringValue =
        options.route.isLocal || style.sharesVocabulary ? options.speechHintSupport : ""
      disclosureLabel.stringValue = options.disclosure
      let contextSupport = options.cursorContextSupport
      contextBadgeLabel.stringValue = contextSupport.badge
      contextBadgeLabel.toolTip = contextSupport.summary
      contextCheck.state = options.cursorContext ? .on : .off
      selectedTextCommandsCheck.state = selectedTextCommands ? .on : .off
      selectedTextCommandsCheck.isEnabled = options.cursorContext && options.polish
      appContextCheck.state = options.appContext ? .on : .off
      appContextCheck.isEnabled = options.polish
      isolationCheck.state = options.voiceIsolation ? .on : .off
      duckAudioCheck.state = duckOtherAudio ? .on : .off

      baseContainer.isHidden = !usesOther
      if baseField.stringValue != options.base { baseField.stringValue = options.base }

      polishCheck.state = options.polish ? .on : .off
      let hidePolish = !options.polish
      if activeCleanupModelForHint != options.textModel || polishContainer.isHidden != hidePolish {
        syncModelHintViews()
        activeCleanupModelForHint = options.textModel
        cleanupModelHintView.string =
          style.modelInstruction(for: options.textModel, role: .cleanup) ?? ""
      }
      polishContainer.isHidden = hidePolish
      translateCheck.state = options.translate ? .on : .off
      translateContainer.isHidden = !options.translate
      if let idx = TranslationTarget.allCases.firstIndex(of: options.translationTarget) {
        translationTargetPopup.selectItem(at: idx)
      }
      textProviderContainer.isHidden = !options.usesTextProvider
      editorPopup.selectItem(at: options.editor == .google ? 0 : 1)
      if textModelField.stringValue != options.textModel {
        textModelField.stringValue = options.textModel
      }
      refreshTextModelPickerUI()
      if options.polish && options.translate {
        textRecipientLabel.stringValue =
          "The text provider receives your transcript for cleanup and when you choose translation."
      } else if options.polish {
        textRecipientLabel.stringValue =
          "The text provider receives your transcript and instructions."
      } else if options.translate {
        textRecipientLabel.stringValue =
          "The text provider receives your transcript when you choose translation."
      } else {
        textRecipientLabel.stringValue = ""
      }

      if options.route.isLocal {
        if options.polish && options.translate {
          testHintLabel.stringValue =
            "Checks on-device speech and sends a sample sentence to test cleanup and translation. Charges may apply."
        } else if options.polish {
          testHintLabel.stringValue =
            "Checks on-device speech and sends a sample sentence to your cleanup provider. Charges may apply."
        } else if options.translate {
          testHintLabel.stringValue =
            "Checks on-device speech and sends a sample sentence to your translation provider. Charges may apply."
        } else {
          testHintLabel.stringValue = options.localCheckNote
        }
      } else {
        if options.polish && options.translate {
          testHintLabel.stringValue =
            "Tests Live setup or uploads one second of silence. Cleanup and translation each send a sample sentence. Provider charges may apply."
        } else if options.translate {
          testHintLabel.stringValue =
            "Tests Live setup or uploads one second of silence. Translation uses a sample sentence. Provider charges may apply."
        } else {
          testHintLabel.stringValue =
            "Tests Live setup or uploads one second of silence. Cleanup uses a sample sentence if enabled. Provider charges may apply."
        }
      }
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

      speechAccessRow.isHidden = !options.usesAppleSpeech
      if options.usesAppleSpeech {
        let speechOk = AccessGuide.speechAuthorized
        speechLabel.stringValue = speechOk ? "Allowed" : "Not allowed"
        speechBtn.isHidden = speechOk
      }

      let trusted = AXIsProcessTrusted()
      if trusted {
        AccessibilityHealthMonitor.recordCurrentTrust()
        axLabel.stringValue = "Allowed"
        axLabel.textColor = .secondaryLabelColor
      } else if AccessibilityHealthMonitor.trustBroken {
        axLabel.stringValue = "Needs re-enabling"
        axLabel.textColor = .systemOrange
      } else {
        axLabel.stringValue = "Not allowed"
        axLabel.textColor = .secondaryLabelColor
      }
      axDragBtn.isHidden = trusted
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
        resetTextCatalogIfSourceChanged()
      } else if field === textModelField {
        options.textModel = field.stringValue
      } else {
        for (account, keyField) in keyFieldsByAccount where keyField === field {
          keys[account] = field.stringValue
          if account == textCatalogAccount && !hasTextCatalogKey {
            clearTextCatalogState()
          }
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

    @objc private func panelStyleChanged() {
      let idx = panelPopup.indexOfSelectedItem
      if idx >= 0, idx < MacPanelStyle.allCases.count {
        panelStyle = MacPanelStyle.allCases[idx]
      }
      refreshUI()
    }

    @objc private func checkboxChanged() {
      alwaysShowMini = alwaysShowMiniCheck.state == .on
      clickMenuBarToRecord = clickMenuBarCheck.state == .on
      duckOtherAudio = duckAudioCheck.state == .on
      selectedTextCommands = selectedTextCommandsCheck.state == .on
      pasteFallback = pasteCheck.state == .on
      playSoundEffects = soundCheck.state == .on
      launchAtLogin = launchCheck.state == .on
      meetingMode = MacMeetingSession.Mode(rawValue: meetingPopup.indexOfSelectedItem) ?? .manual
      meetingVoices = meetingVoicesCheck.state == .on
      meetingSummary = meetingSummaryCheck.state == .on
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
        if account == textCatalogAccount && !hasTextCatalogKey {
          clearTextCatalogState()
        }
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
      syncTextCatalogIfNeeded()
    }

    @objc private func translateChanged() {
      options.translate = translateCheck.state == .on
      message = ""
      refreshKeychainPresence()
      refreshUI()
      syncTextCatalogIfNeeded()
    }

    @objc private func translationTargetChanged() {
      let idx = translationTargetPopup.indexOfSelectedItem
      guard idx >= 0, idx < TranslationTarget.allCases.count else { return }
      options.translationTarget = TranslationTarget.allCases[idx]
      message = ""
      refreshUI()
    }

    @objc private func cursorContextChanged() {
      options.cursorContext = contextCheck.state == .on
      message = ""
      refreshUI()
    }

    @objc private func appContextChanged() {
      options.appContext = appContextCheck.state == .on
      message = ""
      refreshUI()
    }

    @objc private func voiceIsolationChanged() {
      options.voiceIsolation = isolationCheck.state == .on
      message = ""
      refreshUI()
    }

    @objc private func toggleCursorContextInfo(_ sender: NSButton) {
      if let contextPopover, contextPopover.isShown {
        contextPopover.performClose(sender)
        return
      }
      // A transient popover closes on the same click that targets this button. Keep it closed.
      if let closed = contextPopoverClosedAt, Date().timeIntervalSince(closed) < 0.3 {
        contextPopoverClosedAt = nil
        return
      }
      let popover = contextPopover ?? makeCursorContextPopover()
      contextPopover = popover
      popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    func popoverWillClose(_ notification: Notification) {
      contextPopoverClosedAt = Date()
    }

    private func makeCursorContextPopover() -> NSPopover {
      let controller = NSViewController()
      controller.view = MacCursorContextInfoView()
      controller.preferredContentSize = controller.view.frame.size
      let popover = NSPopover()
      popover.behavior = .transient
      popover.animates = true
      popover.contentViewController = controller
      popover.contentSize = controller.preferredContentSize
      popover.delegate = self
      return popover
    }

    @objc private func editorChanged() {
      options.editor = editorPopup.indexOfSelectedItem == 0 ? .google : .compatible
      message = ""
      refreshKeychainPresence()
      resetTextCatalogIfSourceChanged()
      refreshUI()
      syncTextCatalogIfNeeded()
    }

    private func clearTextCatalogState() {
      textCatalogTask?.cancel()
      textCatalogTask = nil
      textCatalog = nil
      textCatalogChoices = []
      textCatalogLoading = false
      textCatalogProblem = nil
      textCatalogEmpty = false
      textModelManual = false
      textCatalogShowAll = false
      textCatalogLoadedSource = nil
    }

    private func resetTextCatalogIfSourceChanged() {
      guard textCatalogLoadedSource != nil, textCatalogLoadedSource != options.textCatalogSource
      else { return }
      clearTextCatalogState()
    }

    private func syncTextCatalogIfNeeded(force: Bool = false) {
      guard options.usesTextProvider else {
        textCatalogTask?.cancel()
        textCatalogTask = nil
        textCatalogLoading = false
        return
      }
      resetTextCatalogIfSourceChanged()
      guard hasTextCatalogKey else {
        clearTextCatalogState()
        refreshUI()
        return
      }
      let source = options.textCatalogSource
      if !force, textCatalogLoadedSource == source,
        textCatalog != nil || textCatalogLoading || textCatalogEmpty || textCatalogProblem != nil
      {
        return
      }
      loadTextCatalog()
    }

    private func loadTextCatalog() {
      textCatalogTask?.cancel()
      textCatalogTask = nil
      guard options.usesTextProvider, let account = textCatalogAccount,
        let secret = try? key(for: account).trimmingCharacters(in: .whitespacesAndNewlines),
        !secret.isEmpty
      else {
        clearTextCatalogState()
        refreshUI()
        return
      }
      let snapshot = options
      let source = snapshot.textCatalogSource
      textCatalogLoadedSource = source
      textCatalogLoading = true
      textCatalogProblem = nil
      textCatalogEmpty = false
      refreshUI()

      textCatalogTask = Task { @MainActor [weak self] in
        do {
          let loaded = try await Client.textCatalog(snapshot, key: secret)
          guard !Task.isCancelled, let self,
            self.options.usesTextProvider, self.options.textCatalogSource == source
          else { return }
          self.textCatalogLoading = false
          self.textCatalog = loaded.all.isEmpty ? nil : loaded
          self.textCatalogEmpty = loaded.all.isEmpty
          self.textModelManual = false
          self.refreshUI()
        } catch is CancellationError {
          return
        } catch {
          guard let self, self.options.usesTextProvider, self.options.textCatalogSource == source
          else { return }
          self.textCatalogLoading = false
          self.textCatalog = nil
          self.textCatalogProblem =
            (error as? Problem)?.localizedDescription
            ?? "Couldn’t load models. Check your connection or type a model ID."
          self.refreshUI()
        }
      }
    }

    private func refreshTextModelPickerUI() {
      let hasCatalog = textCatalog != nil
      textModelPickerRow.isHidden = !hasCatalog
      textModelManualRow.isHidden = hasCatalog && !textModelManual
      textModelManualLabel.stringValue = hasCatalog ? "Other model ID" : "Text model"

      if let catalog = textCatalog {
        let choices = catalog.choices(
          current: textModelManual ? "" : options.textModel, showAll: textCatalogShowAll)
        if choices != textCatalogChoices || textModelPopup.numberOfItems == 0 {
          textCatalogChoices = choices
          textModelPopup.removeAllItems()
          for id in choices {
            textModelPopup.menu?.addItem(
              NSMenuItem(title: id, action: nil, keyEquivalent: ""))
          }
          textModelPopup.menu?.addItem(.separator())
          textModelPopup.menu?.addItem(
            NSMenuItem(title: "Other…", action: nil, keyEquivalent: ""))
        }
        if textModelManual {
          textModelPopup.selectItem(at: textModelPopup.numberOfItems - 1)
        } else if let idx = choices.firstIndex(of: options.textModel) {
          textModelPopup.selectItem(at: idx)
        } else {
          textModelPopup.selectItem(at: textModelPopup.numberOfItems - 1)
        }
        let trimmed = options.textModel.trimmingCharacters(in: .whitespacesAndNewlines)
        textModelUnknownLabel.isHidden =
          textModelManual || trimmed.isEmpty || catalog.containsModel(options.textModel)
        textCatalogShowAllCheck.isHidden = !catalog.hasExtraModels
        textCatalogShowAllCheck.state = textCatalogShowAll ? .on : .off
      } else {
        textCatalogChoices = []
        textModelUnknownLabel.isHidden = true
        textCatalogShowAllCheck.isHidden = true
      }

      let hasKey = hasTextCatalogKey
      textModelsRefreshButton.isHidden = !hasKey
      textModelsRefreshButton.title = hasCatalog ? "Refresh models" : "Load models"
      textModelsRefreshButton.isEnabled = !textCatalogLoading
      if textCatalogLoading {
        textCatalogSpinner.startAnimation(nil)
      } else {
        textCatalogSpinner.stopAnimation(nil)
      }
      textCatalogActionsRow.isHidden =
        textCatalogShowAllCheck.isHidden && textModelsRefreshButton.isHidden && !textCatalogLoading

      if let problem = textCatalogProblem {
        textCatalogStatusLabel.stringValue = problem
        textCatalogStatusLabel.textColor = .systemRed
      } else if textCatalogLoading {
        textCatalogStatusLabel.stringValue = "Loading models…"
        textCatalogStatusLabel.textColor = .secondaryLabelColor
      } else if hasCatalog {
        textCatalogStatusLabel.stringValue =
          "The list is your provider’s catalog. Access and suitability for text can vary."
        textCatalogStatusLabel.textColor = .secondaryLabelColor
      } else if textCatalogAccount == nil {
        textCatalogStatusLabel.stringValue =
          "Enter a valid HTTPS endpoint above to add its API key. You can also type a model ID."
        textCatalogStatusLabel.textColor = .secondaryLabelColor
      } else if !hasKey {
        textCatalogStatusLabel.stringValue =
          "Add the key above to browse your provider’s catalog. You can also type a model ID."
        textCatalogStatusLabel.textColor = .secondaryLabelColor
      } else if textCatalogEmpty {
        textCatalogStatusLabel.stringValue = "The provider returned no models. Type a model ID."
        textCatalogStatusLabel.textColor = .secondaryLabelColor
      } else {
        textCatalogStatusLabel.stringValue =
          "Click Load models to browse your provider’s catalog, or type a model ID."
        textCatalogStatusLabel.textColor = .secondaryLabelColor
      }
    }

    @objc private func textModelPopupChanged() {
      let idx = textModelPopup.indexOfSelectedItem
      if idx >= 0 && idx < textCatalogChoices.count {
        textModelManual = false
        options.textModel = textCatalogChoices[idx]
        message = ""
        refreshUI()
      } else {
        textModelManual = true
        refreshUI()
        window?.makeFirstResponder(textModelField)
      }
    }

    @objc private func textCatalogShowAllChanged() {
      textCatalogShowAll = textCatalogShowAllCheck.state == .on
      refreshUI()
    }

    @objc private func refreshTextModelsTapped() {
      syncTextCatalogIfNeeded(force: true)
    }

    @objc private func resetInstructions() {
      options.instruction = Options().instruction
      instructionView.string = options.instruction
    }

    private func key(for account: String) throws -> String {
      let field = keys[account] ?? ""
      return try field.isEmpty ? Vault.read(account) : field
    }

    @objc private func testConnection() {
      options.instruction = instructionView.string
      options.writingRules = writingRulesView.string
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
              try await OnDeviceSpeech.check(options)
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
            case .translation:
              _ = try await Client.translate(
                "Testing one two three.", options: options, key: key(for: options.editorAccount))
            }
          }
          failed = false
          message =
            options.route.isLocal && !options.usesTextProvider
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
    @objc private func openAccessibilityDragHelper() { AccessibilityDragHelperPanel.show() }
    @objc private func openAxSettings() {
      if let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
      {
        NSWorkspace.shared.open(url)
      }
    }

    @objc private func cancelTapped() {
      textCatalogTask?.cancel()
      textCatalogTask = nil
      contextPopover?.close()
      guard let sheet = window else { return }
      hostWindow?.endSheet(sheet)
    }

    private func syncModelHintViews() {
      if !speechHintContainer.isHidden {
        style.setModelInstruction(
          speechHintView.string, for: activeSpeechModelForHint, role: .speech)
      }
      if !polishContainer.isHidden {
        style.setModelInstruction(
          cleanupModelHintView.string, for: activeCleanupModelForHint, role: .cleanup)
      }
    }

    @objc private func saveTapped() {
      options.instruction = instructionView.string
      options.writingRules = writingRulesView.string
      syncModelHintViews()
      do {
        if !usesOther { options.base = recorder.options.base }
        try options.validate()
        let styleChanged = style != recorder.style
        if styleChanged { _ = try style.validated() }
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
        let oldStyle = recorder.style
        let oldKeys = try Dictionary(uniqueKeysWithValues: accounts.map { ($0, try Vault.read($0)) })
        let oldLaunch = MacAccess.launchAtLogin
        let oldPaste = UserDefaults.standard.object(forKey: "pasteFallback") as? Bool
        let oldSounds = UserDefaults.standard.object(forKey: "playSoundEffects") as? Bool ?? true
        let oldPanelStyle = UserDefaults.standard.string(forKey: MacPanelStyle.storageKey)
        let oldAlwaysMini = UserDefaults.standard.bool(forKey: MacPanelStyle.alwaysShowMiniKey)
        let oldClickMenuBar = UserDefaults.standard.bool(
          forKey: MacPanelStyle.clickMenuBarToRecordKey)
        let oldDuckMode = UserDefaults.standard.string(forKey: MacAccess.mediaDuckingKey)
        let oldSelectedCommands = UserDefaults.standard.bool(
          forKey: SelectedTextCommand.preferenceKey)
        let oldMeetingMode = MacMeetingSession.mode
        let oldMeetingVoices = MacMeetingSession.identifyVoices
        let oldMeetingSummary = UserDefaults.standard.bool(forKey: MacMeetingSession.summaryKey)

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
        if styleChanged {
          operations.append { try self.recorder.saveStyle(self.style) }
          rollback.append { try self.recorder.saveStyle(oldStyle) }
        }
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
          UserDefaults.standard.set(self.panelStyle.rawValue, forKey: MacPanelStyle.storageKey)
          UserDefaults.standard.set(self.alwaysShowMini, forKey: MacPanelStyle.alwaysShowMiniKey)
          UserDefaults.standard.set(
            self.clickMenuBarToRecord, forKey: MacPanelStyle.clickMenuBarToRecordKey)
          UserDefaults.standard.set(
            (self.duckOtherAudio ? MediaDuckingMode.lowerVolume : .off).rawValue,
            forKey: MacAccess.mediaDuckingKey)
          UserDefaults.standard.set(
            self.selectedTextCommands, forKey: SelectedTextCommand.preferenceKey)
          MacMeetingSession.mode = self.meetingMode
          UserDefaults.standard.set(self.meetingVoices, forKey: MacMeetingSession.voicesKey)
          UserDefaults.standard.set(self.meetingSummary, forKey: MacMeetingSession.summaryKey)
        }
        rollback.append {
          UserDefaults.standard.set(oldPaste, forKey: "pasteFallback")
          UserDefaults.standard.set(oldSounds, forKey: "playSoundEffects")
          UserDefaults.standard.set(oldPanelStyle, forKey: MacPanelStyle.storageKey)
          UserDefaults.standard.set(oldAlwaysMini, forKey: MacPanelStyle.alwaysShowMiniKey)
          UserDefaults.standard.set(oldClickMenuBar, forKey: MacPanelStyle.clickMenuBarToRecordKey)
          UserDefaults.standard.set(oldDuckMode, forKey: MacAccess.mediaDuckingKey)
          UserDefaults.standard.set(
            oldSelectedCommands, forKey: SelectedTextCommand.preferenceKey)
          MacMeetingSession.mode = oldMeetingMode
          UserDefaults.standard.set(oldMeetingVoices, forKey: MacMeetingSession.voicesKey)
          UserDefaults.standard.set(oldMeetingSummary, forKey: MacMeetingSession.summaryKey)
        }
        let newTranslate = self.options.translate
        operations.append { MacAccess.translationChordEnabled = newTranslate }
        rollback.append { MacAccess.translationChordEnabled = oldOptions.translate }
        try TransactionalCommit.run(operations: operations, rollback: rollback)
        MacMeetingSession.shared.applyOfferSetting()
        CapturePanel.syncPersistentMini(recorder)
        recorder.notice = ""
        recorder.refreshAccess()
        textCatalogTask?.cancel()
        textCatalogTask = nil
        contextPopover?.close()
        guard let sheet = window else { return }
        hostWindow?.endSheet(sheet)
      } catch {
        failed = true
        message = error.localizedDescription
        refreshUI()
      }
    }
  }

  /// Fixed-width popover content listing how each provider uses cursor context.
  @MainActor
  private final class MacCursorContextInfoView: NSView {
    private static let contentWidth: CGFloat = 360
    private static let providerWidth: CGFloat = 132
    private static let columnSpacing: CGFloat = 12
    private static let inset: CGFloat = 16

    init() {
      super.init(frame: .zero)
      let detailWidth = Self.contentWidth - Self.providerWidth - Self.columnSpacing

      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 8
      stack.translatesAutoresizingMaskIntoConstraints = false

      stack.addArrangedSubview(
        Self.label(CursorContextInfo.title, font: .systemFont(ofSize: 13, weight: .semibold)))
      stack.addArrangedSubview(
        Self.label(
          CursorContextInfo.overview, font: .systemFont(ofSize: 11),
          color: .secondaryLabelColor, width: Self.contentWidth))
      let cleanupNote = Self.label(
        CursorContextInfo.cleanupNote, font: .systemFont(ofSize: 11),
        color: .secondaryLabelColor, width: Self.contentWidth)
      stack.addArrangedSubview(cleanupNote)
      stack.setCustomSpacing(12, after: cleanupNote)

      let separator = NSBox()
      separator.boxType = .separator
      separator.translatesAutoresizingMaskIntoConstraints = false
      stack.addArrangedSubview(separator)
      stack.setCustomSpacing(12, after: separator)

      let rows: [[NSView]] = CursorContextInfo.providerRows.map { row in
        let provider = Self.label(
          row.provider, font: .systemFont(ofSize: 11, weight: .medium),
          width: Self.providerWidth)
        let support = Self.label(
          row.support, font: .systemFont(ofSize: 11, weight: .semibold),
          color: .controlAccentColor, width: detailWidth)
        let detail = Self.label(
          row.detail, font: .systemFont(ofSize: 11), color: .secondaryLabelColor,
          width: detailWidth)
        let cell = NSStackView(views: [support, detail])
        cell.orientation = .vertical
        cell.alignment = .leading
        cell.spacing = 2
        return [provider, cell]
      }
      let grid = NSGridView(views: rows)
      grid.translatesAutoresizingMaskIntoConstraints = false
      grid.rowSpacing = 10
      grid.columnSpacing = Self.columnSpacing
      grid.yPlacement = .top
      grid.xPlacement = .leading
      grid.column(at: 0).width = Self.providerWidth
      grid.column(at: 1).width = detailWidth
      stack.addArrangedSubview(grid)

      addSubview(stack)
      // The popover sizes this view from fittingSize. Trailing and bottom yield to its frame so
      // sub-point rounding never produces an unsatisfiable layout.
      let trailing = stack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -Self.inset)
      trailing.priority = .init(999)
      let bottom = stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.inset)
      bottom.priority = .init(999)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
        stack.topAnchor.constraint(equalTo: topAnchor, constant: Self.inset),
        trailing, bottom,
        stack.widthAnchor.constraint(equalToConstant: Self.contentWidth),
        separator.widthAnchor.constraint(equalTo: stack.widthAnchor),
      ])
      frame.size = fittingSize
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func label(
      _ text: String, font: NSFont, color: NSColor = .labelColor, width: CGFloat? = nil
    ) -> NSTextField {
      let field = makeMacLabel(text, font: font, color: color, wrapping: width != nil)
      if let width {
        field.preferredMaxLayoutWidth = width
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
      }
      return field
    }
  }
#endif
