#if os(macOS)
  import AppKit
  import UniformTypeIdentifiers
  import YapperCore

  /// Configures an NSTextView with zero SpellChecker / Grammar / TextReplacement overhead.
  @MainActor
  func makeLeanTextView(font: NSFont = .systemFont(ofSize: 13)) -> (NSScrollView, NSTextView) {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = false
    scroll.autohidesScrollers = true
    scroll.borderType = .bezelBorder
    scroll.translatesAutoresizingMaskIntoConstraints = false

    let textView = NSTextView()
    textView.isEditable = true
    textView.isSelectable = true
    textView.isRichText = false
    textView.usesFontPanel = false
    textView.usesRuler = false
    textView.allowsUndo = true
    textView.font = font
    textView.textColor = .labelColor
    textView.drawsBackground = true
    textView.backgroundColor = .textBackgroundColor
    textView.isContinuousSpellCheckingEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.isGrammarCheckingEnabled = false
    textView.isAutomaticDataDetectionEnabled = false
    textView.isAutomaticLinkDetectionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.textContainer?.widthTracksTextView = true
    textView.textContainer?.containerSize = NSSize(
      width: 0, height: CGFloat.greatestFiniteMagnitude)
    scroll.documentView = textView
    return (scroll, textView)
  }

  // MARK: - Dictate in other apps (Extras / Access + Shortcut test)

  @MainActor
  final class MacExtrasSheetController: NSWindowController {
    private let recorder: Recorder
    private weak var hostWindow: NSWindow?
    private var onDismiss: (() -> Void)?
    private var stateToken: UUID?

    private let micStatusLabel = makeMacLabel("", font: .systemFont(ofSize: 12), color: .secondaryLabelColor, wrapping: true)
    private let micSettingsButton = NSButton(title: "Settings", target: nil, action: nil)
    private let speechRow = NSStackView()
    private let speechStatusLabel = makeMacLabel("", font: .systemFont(ofSize: 12), color: .secondaryLabelColor, wrapping: true)
    private let speechAllowButton = NSButton(title: "Allow", target: nil, action: nil)
    private let axStatusLabel = makeMacLabel("", font: .systemFont(ofSize: 12), color: .secondaryLabelColor, wrapping: true)
    private let axButtons = NSStackView()
    private let shortcutPromptLabel = makeMacLabel("", font: .systemFont(ofSize: 13))
    private let shortcutDetectedLabel = makeMacLabel("", font: .systemFont(ofSize: 13, weight: .medium))

    init(recorder: Recorder) {
      self.recorder = recorder
      let sheet = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 450, height: 360),
        styleMask: [.titled],
        backing: .buffered,
        defer: false)
      sheet.colorSpace = .sRGB
      sheet.title = "Dictate in other apps"
      sheet.isReleasedWhenClosed = false
      super.init(window: sheet)
      buildUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present(on parent: NSWindow, onDismiss: @escaping () -> Void) {
      guard let sheet = window else { return }
      hostWindow = parent
      self.onDismiss = onDismiss
      recorder.shortcutDetected = false
      recorder.shortcutTesting = true
      stateToken = recorder.addStateObserver { [weak self] in self?.refresh() }
      refresh()
      parent.beginSheet(sheet) { [weak self] _ in
        guard let self else { return }
        self.recorder.shortcutTesting = false
        if let token = self.stateToken { self.recorder.removeStateObserver(token) }
        self.stateToken = nil
        self.recorder.refreshAccess()
        self.onDismiss?()
        self.onDismiss = nil
        MacMemory.relievePressure()
      }
    }

    private func buildUI() {
      guard let content = window?.contentView else { return }
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 14
      stack.translatesAutoresizingMaskIntoConstraints = false
      content.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
        stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
        stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
        stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
      ])

      stack.addArrangedSubview(
        makeMacLabel("Dictation access", font: .systemFont(ofSize: 14, weight: .semibold)))

      // Microphone row
      let micRow = NSStackView()
      micRow.orientation = .horizontal
      micRow.alignment = .top
      micRow.spacing = 10
      let micText = NSStackView(views: [
        makeMacLabel("Microphone", font: .systemFont(ofSize: 13, weight: .medium)),
        micStatusLabel,
      ])
      micText.orientation = .vertical
      micText.alignment = .leading
      micText.spacing = 2
      let micSpacer = NSView()
      micSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      micSettingsButton.target = self
      micSettingsButton.action = #selector(openMicSettings)
      micSettingsButton.controlSize = .small
      micRow.addArrangedSubview(micText)
      micRow.addArrangedSubview(micSpacer)
      micRow.addArrangedSubview(micSettingsButton)
      stack.addArrangedSubview(micRow)
      micRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      // Speech row (only when Apple On-device Speech selected)
      speechRow.orientation = .horizontal
      speechRow.alignment = .top
      speechRow.spacing = 10
      let speechText = NSStackView(views: [
        makeMacLabel("Speech Recognition", font: .systemFont(ofSize: 13, weight: .medium)),
        speechStatusLabel,
      ])
      speechText.orientation = .vertical
      speechText.alignment = .leading
      speechText.spacing = 2
      let speechSpacer = NSView()
      speechSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      speechAllowButton.target = self
      speechAllowButton.action = #selector(allowSpeech)
      speechAllowButton.controlSize = .small
      speechRow.addArrangedSubview(speechText)
      speechRow.addArrangedSubview(speechSpacer)
      speechRow.addArrangedSubview(speechAllowButton)
      stack.addArrangedSubview(speechRow)
      speechRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      // Accessibility row
      let axRow = NSStackView()
      axRow.orientation = .horizontal
      axRow.alignment = .top
      axRow.spacing = 10
      let axText = NSStackView(views: [
        makeMacLabel("Insert at the cursor", font: .systemFont(ofSize: 13, weight: .medium)),
        axStatusLabel,
      ])
      axText.orientation = .vertical
      axText.alignment = .leading
      axText.spacing = 2
      let axSpacer = NSView()
      axSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      let reqBtn = NSButton(
        title: "Request access", target: self, action: #selector(requestAccessibility))
      reqBtn.controlSize = .small
      let axSettingsBtn = NSButton(
        title: "Settings", target: self, action: #selector(openAccessibilitySettings))
      axSettingsBtn.controlSize = .small
      axButtons.orientation = .vertical
      axButtons.alignment = .trailing
      axButtons.spacing = 6
      axButtons.addArrangedSubview(reqBtn)
      axButtons.addArrangedSubview(axSettingsBtn)
      axRow.addArrangedSubview(axText)
      axRow.addArrangedSubview(axSpacer)
      axRow.addArrangedSubview(axButtons)
      stack.addArrangedSubview(axRow)
      axRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      let sep = NSBox()
      sep.boxType = .separator
      stack.addArrangedSubview(sep)
      sep.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      // Test shortcut section
      stack.addArrangedSubview(
        makeMacLabel("Test shortcut", font: .systemFont(ofSize: 14, weight: .semibold)))
      stack.addArrangedSubview(shortcutPromptLabel)
      stack.addArrangedSubview(shortcutDetectedLabel)

      let bottomSpacer = NSView()
      bottomSpacer.setContentHuggingPriority(.defaultLow, for: .vertical)
      stack.addArrangedSubview(bottomSpacer)

      let doneRow = NSStackView()
      doneRow.orientation = .horizontal
      let hSpacer = NSView()
      hSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      let doneBtn = NSButton(title: "Done", target: self, action: #selector(doneTapped))
      doneBtn.keyEquivalent = "\r"
      doneRow.addArrangedSubview(hSpacer)
      doneRow.addArrangedSubview(doneBtn)
      stack.addArrangedSubview(doneRow)
      doneRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    func refresh() {
      let mic = AccessGuide.microphone
      micStatusLabel.stringValue =
        switch mic {
        case .unknown: "You’ll be asked when you start recording."
        case .allowed: "Access allowed."
        case .denied: "Allow access in system settings to record."
        case .restricted: "Microphone access is restricted on this device."
        }
      micSettingsButton.isHidden = mic != .denied

      let showSpeech = recorder.options.usesAppleSpeech
      speechRow.isHidden = !showSpeech
      if showSpeech {
        let ok = AccessGuide.speechAuthorized
        speechStatusLabel.stringValue =
          ok
            ? "Access allowed. Audio recognition is configured for on-device use."
            : "Allow speech recognition to use Apple On-device Speech."
        speechAllowButton.isHidden = ok
      }

      let trusted = AXIsProcessTrusted()
      axStatusLabel.stringValue =
        trusted
          ? "Accessibility is allowed."
          : "Allow Accessibility for single modifier shortcuts and cursor insertion in other apps. For clipboard delivery without access, choose ⌃⌥Space in Settings."
      axButtons.isHidden = trusted

      let keyName =
        (DictationKey(rawValue: UserDefaults.standard.string(forKey: "dictationKey") ?? "")
          ?? .command).rawValue
      shortcutPromptLabel.stringValue = "Press \(keyName) to test without recording."
      shortcutDetectedLabel.stringValue =
        recorder.shortcutDetected ? "Shortcut detected" : "Waiting for shortcut…"
      shortcutDetectedLabel.textColor =
        recorder.shortcutDetected ? .systemGreen : .secondaryLabelColor
    }

    @objc private func openMicSettings() { AccessGuide.openMicrophoneSettings() }
    @objc private func allowSpeech() {
      Task {
        await AccessGuide.requestSpeech()
        refresh()
      }
    }
    @objc private func requestAccessibility() { MacAccess.requestAccessibility() }
    @objc private func openAccessibilitySettings() {
      if let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
      {
        NSWorkspace.shared.open(url)
      }
    }
    @objc private func doneTapped() {
      guard let sheet = window else { return }
      hostWindow?.endSheet(sheet)
    }
  }

  // MARK: - Microphones (InputsSheet)

  @MainActor
  final class MacInputsSheetController: NSWindowController {
    private var devices = AudioInput.list()
    private var order = AudioInput.order
    private weak var hostWindow: NSWindow?
    private var onDismiss: (() -> Void)?

    private let preferredStack = NSStackView()
    private let availableStack = NSStackView()
    private let defaultButton = NSButton(title: "Use system default", target: nil, action: nil)

    init() {
      let sheet = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: false)
      sheet.colorSpace = .sRGB
      sheet.title = "Microphones"
      sheet.isReleasedWhenClosed = false
      super.init(window: sheet)
      buildUI()
      rebuildLists()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present(on parent: NSWindow, onDismiss: @escaping () -> Void) {
      guard let sheet = window else { return }
      hostWindow = parent
      self.onDismiss = onDismiss
      parent.beginSheet(sheet) { [weak self] _ in
        self?.onDismiss?()
        self?.onDismiss = nil
        MacMemory.relievePressure()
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
        stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 20),
        stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -20),
        doc.widthAnchor.constraint(equalToConstant: 460),
      ])
      scroll.documentView = doc

      stack.addArrangedSubview(
        makeMacLabel("Preferred microphones", font: .systemFont(ofSize: 14, weight: .semibold)))
      stack.addArrangedSubview(
        makeMacLabel(
          "The first connected microphone wins. If none are available, Yapperly follows the system input.",
          font: .systemFont(ofSize: 12), color: .secondaryLabelColor, wrapping: true))

      preferredStack.orientation = .vertical
      preferredStack.alignment = .leading
      preferredStack.spacing = 6
      preferredStack.translatesAutoresizingMaskIntoConstraints = false
      stack.addArrangedSubview(preferredStack)
      preferredStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      defaultButton.target = self
      defaultButton.action = #selector(useDefault)
      stack.addArrangedSubview(defaultButton)

      let sep = NSBox()
      sep.boxType = .separator
      stack.addArrangedSubview(sep)
      sep.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      stack.addArrangedSubview(
        makeMacLabel("Available inputs", font: .systemFont(ofSize: 14, weight: .semibold)))
      availableStack.orientation = .vertical
      availableStack.alignment = .leading
      availableStack.spacing = 6
      availableStack.translatesAutoresizingMaskIntoConstraints = false
      stack.addArrangedSubview(availableStack)
      availableStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      let refreshBtn = NSButton(
        title: "Refresh microphones", target: self, action: #selector(refreshDevices))
      stack.addArrangedSubview(refreshBtn)

      let cancelBtn = NSButton(title: "Cancel", target: self, action: #selector(cancelTapped))
      cancelBtn.keyEquivalent = "\u{1b}"
      let saveBtn = NSButton(title: "Save", target: self, action: #selector(saveTapped))
      saveBtn.keyEquivalent = "\r"
      let footer = NSStackView(views: [cancelBtn, NSView(), saveBtn])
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
        footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
      ])
    }

    private func rebuildLists() {
      for view in preferredStack.arrangedSubviews {
        preferredStack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }
      for (idx, id) in order.enumerated() {
        let name = devices.first { $0.id == id }?.name ?? "Disconnected input"
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        let label = makeMacLabel(name)
        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let firstBtn = NSButton(title: "First", target: self, action: #selector(moveFirst(_:)))
        firstBtn.tag = idx
        firstBtn.controlSize = .small
        let removeBtn = NSButton(title: "Remove", target: self, action: #selector(removeItem(_:)))
        removeBtn.tag = idx
        removeBtn.controlSize = .small
        row.addArrangedSubview(label)
        row.addArrangedSubview(sp)
        row.addArrangedSubview(firstBtn)
        row.addArrangedSubview(removeBtn)
        preferredStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: preferredStack.widthAnchor).isActive = true
      }
      defaultButton.isEnabled = !order.isEmpty

      for view in availableStack.arrangedSubviews {
        availableStack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }
      let remaining = devices.filter { !order.contains($0.id) }
      for (idx, item) in remaining.enumerated() {
        let btn = NSButton(title: "+ \(item.name)", target: self, action: #selector(addAvailable(_:)))
        btn.tag = idx
        btn.bezelStyle = .rounded
        availableStack.addArrangedSubview(btn)
      }
    }

    @objc private func moveFirst(_ sender: NSButton) {
      guard sender.tag >= 0, sender.tag < order.count else { return }
      let id = order.remove(at: sender.tag)
      order.insert(id, at: 0)
      rebuildLists()
    }

    @objc private func removeItem(_ sender: NSButton) {
      guard sender.tag >= 0, sender.tag < order.count else { return }
      order.remove(at: sender.tag)
      rebuildLists()
    }

    @objc private func addAvailable(_ sender: NSButton) {
      let remaining = devices.filter { !order.contains($0.id) }
      guard sender.tag >= 0, sender.tag < remaining.count else { return }
      order.append(remaining[sender.tag].id)
      rebuildLists()
    }

    @objc private func useDefault() {
      order = []
      rebuildLists()
    }

    @objc private func refreshDevices() {
      devices = AudioInput.list()
      rebuildLists()
    }

    @objc private func cancelTapped() {
      guard let sheet = window else { return }
      hostWindow?.endSheet(sheet)
    }

    @objc private func saveTapped() {
      UserDefaults.standard.set(order, forKey: "microphoneOrder")
      guard let sheet = window else { return }
      hostWindow?.endSheet(sheet)
    }
  }

  // MARK: - History Sheet

  @MainActor
  final class MacHistorySheetController: NSWindowController, NSSearchFieldDelegate {
    private let recorder: Recorder
    private weak var hostWindow: NSWindow?
    private var onDismiss: (() -> Void)?
    private var items: [Take] = []
    private var searchQuery = ""
    private var message = ""

    private let retentionPopup = NSPopUpButton()
    private let statsLabel = makeMacLabel("", font: .systemFont(ofSize: 12, weight: .medium), color: .secondaryLabelColor, wrapping: true)
    private let exportButton = NSButton(title: "Export ▾", target: nil, action: nil)
    private let deleteAllButton = NSButton(title: "Delete all history", target: nil, action: nil)
    private let messageLabel = makeMacLabel("", font: .systemFont(ofSize: 12), color: .systemOrange, wrapping: true)
    private let searchField = NSSearchField()
    private let listStack = NSStackView()
    private var reprocessingID: UUID?

    init(recorder: Recorder) {
      self.recorder = recorder
      let sheet = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 520, height: 540),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: false)
      sheet.colorSpace = .sRGB
      sheet.title = "History"
      sheet.isReleasedWhenClosed = false
      super.init(window: sheet)
      buildUI()
      reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present(on parent: NSWindow, onDismiss: @escaping () -> Void) {
      guard let sheet = window else { return }
      hostWindow = parent
      self.onDismiss = onDismiss
      reload()
      parent.beginSheet(sheet) { [weak self] _ in
        self?.recorder.library.stop()
        self?.onDismiss?()
        self?.onDismiss = nil
        MacMemory.relievePressure()
      }
    }

    private func buildUI() {
      guard let content = window?.contentView else { return }
      let top = NSStackView()
      top.orientation = .vertical
      top.alignment = .leading
      top.spacing = 8
      top.translatesAutoresizingMaskIntoConstraints = false

      let modeRow = NSStackView()
      modeRow.orientation = .horizontal
      modeRow.alignment = .centerY
      modeRow.addArrangedSubview(makeMacLabel("Keep on this device"))
      let sp = NSView()
      sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
      modeRow.addArrangedSubview(sp)
      for mode in Retention.allCases { retentionPopup.addItem(withTitle: mode.rawValue) }
      if let idx = Retention.allCases.firstIndex(of: recorder.library.mode) {
        retentionPopup.selectItem(at: idx)
      }
      retentionPopup.target = self
      retentionPopup.action = #selector(modeChanged)
      modeRow.addArrangedSubview(retentionPopup)
      top.addArrangedSubview(modeRow)
      modeRow.widthAnchor.constraint(equalTo: top.widthAnchor).isActive = true

      top.addArrangedSubview(
        makeMacLabel(
          "Keep the last 30 results. Turning this off stops future saves. Delete existing entries below.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      top.addArrangedSubview(statsLabel)
      let historyActions = NSStackView()
      historyActions.orientation = .horizontal
      historyActions.spacing = 8
      exportButton.target = self
      exportButton.action = #selector(exportMenuClicked(_:))
      deleteAllButton.target = self
      deleteAllButton.action = #selector(confirmEraseAll)
      historyActions.addArrangedSubview(exportButton)
      historyActions.addArrangedSubview(deleteAllButton)
      top.addArrangedSubview(historyActions)
      top.addArrangedSubview(messageLabel)

      searchField.placeholderString = "Search history"
      searchField.delegate = self
      searchField.translatesAutoresizingMaskIntoConstraints = false
      top.addArrangedSubview(searchField)
      searchField.widthAnchor.constraint(equalTo: top.widthAnchor).isActive = true

      let scroll = NSScrollView()
      scroll.hasVerticalScroller = true
      scroll.drawsBackground = false
      scroll.translatesAutoresizingMaskIntoConstraints = false
      let doc = NSView()
      doc.translatesAutoresizingMaskIntoConstraints = false
      listStack.orientation = .vertical
      listStack.alignment = .leading
      listStack.spacing = 12
      listStack.translatesAutoresizingMaskIntoConstraints = false
      doc.addSubview(listStack)
      NSLayoutConstraint.activate([
        listStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 20),
        listStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -20),
        listStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 8),
        listStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -16),
        doc.widthAnchor.constraint(equalToConstant: 500),
      ])
      scroll.documentView = doc

      let doneBtn = NSButton(title: "Done", target: self, action: #selector(doneTapped))
      doneBtn.keyEquivalent = "\r"
      doneBtn.translatesAutoresizingMaskIntoConstraints = false

      content.addSubview(top)
      content.addSubview(scroll)
      content.addSubview(doneBtn)
      NSLayoutConstraint.activate([
        top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
        top.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
        top.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
        scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10),
        scroll.bottomAnchor.constraint(equalTo: doneBtn.topAnchor, constant: -10),
        doneBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
        doneBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
      ])
    }

    private func reload(_ operation: () throws -> Void = {}) {
      do {
        try operation()
        items = try recorder.library.store.entries()
        message = ""
      } catch {
        message = error.localizedDescription
      }
      renderList()
    }

    private func filteredItems() -> [Take] {
      items.filter { searchQuery.isEmpty || $0.text.localizedCaseInsensitiveContains(searchQuery) }
    }

    private func metadataLine(for item: Take) -> String {
      var parts = [item.date.formatted(), "\(item.wordCount) words"]
      if let secs = item.durationSeconds, secs > 0 { parts.append("\(secs)s") }
      if let route = item.routeName, !route.isEmpty { parts.append(route) }
      if let preset = item.presetName, !preset.isEmpty { parts.append(preset) }
      return parts.joined(separator: " · ")
    }

    private func renderList() {
      statsLabel.stringValue = DictationStats.compute(from: items).summaryLine
      statsLabel.isHidden = items.isEmpty
      exportButton.isHidden = items.isEmpty
      deleteAllButton.isHidden = items.isEmpty
      messageLabel.stringValue = message
      messageLabel.isHidden = message.isEmpty

      for view in listStack.arrangedSubviews {
        listStack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }
      let visible = filteredItems()
      if visible.isEmpty {
        listStack.addArrangedSubview(
          makeMacLabel(
            items.isEmpty ? "No saved history." : "No matching entries.",
            font: .systemFont(ofSize: 12), color: .secondaryLabelColor))
        return
      }
      for (idx, item) in visible.enumerated() {
        let card = MacCardView(fillColor: .controlBackgroundColor, cornerRadius: 10)
        card.translatesAutoresizingMaskIntoConstraints = false
        let inner = NSStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 6
        inner.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(inner)
        NSLayoutConstraint.activate([
          inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
          inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
          inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
          inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])

        inner.addArrangedSubview(
          makeMacLabel(
            metadataLine(for: item), font: .systemFont(ofSize: 11), color: .secondaryLabelColor))
        let textLabel = makeMacLabel(item.text, font: .systemFont(ofSize: 13), wrapping: true)
        textLabel.maximumNumberOfLines = 4
        textLabel.isSelectable = true
        inner.addArrangedSubview(textLabel)

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        let openBtn = NSButton(title: "Open", target: self, action: #selector(openItem(_:)))
        openBtn.tag = idx
        openBtn.controlSize = .small
        row.addArrangedSubview(openBtn)
        if item.hasAudio {
          let playBtn = NSButton(title: "Play", target: self, action: #selector(playItem(_:)))
          playBtn.tag = idx
          playBtn.controlSize = .small
          let stopBtn = NSButton(title: "Stop", target: self, action: #selector(stopPlayback))
          stopBtn.controlSize = .small
          row.addArrangedSubview(playBtn)
          row.addArrangedSubview(stopBtn)
        }
        let reprocessBtn = NSButton(
          title: reprocessingID == item.id ? "Working…" : "Reprocess ▾",
          target: self, action: #selector(reprocessMenuClicked(_:)))
        reprocessBtn.tag = idx
        reprocessBtn.controlSize = .small
        reprocessBtn.isEnabled = reprocessingID == nil && !recorder.busy
        row.addArrangedSubview(reprocessBtn)
        let shareBtn = NSButton(title: "Share", target: self, action: #selector(shareItem(_:)))
        shareBtn.tag = idx
        shareBtn.controlSize = .small
        row.addArrangedSubview(shareBtn)

        let sp = NSView()
        sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(sp)

        let delBtn = NSButton(title: "Delete", target: self, action: #selector(deleteItem(_:)))
        delBtn.tag = idx
        delBtn.controlSize = .small
        row.addArrangedSubview(delBtn)

        inner.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        listStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
      }
    }

    func controlTextDidChange(_ obj: Notification) {
      searchQuery = searchField.stringValue
      renderList()
    }

    @objc private func modeChanged() {
      let idx = retentionPopup.indexOfSelectedItem
      if idx >= 0, idx < Retention.allCases.count {
        recorder.library.mode = Retention.allCases[idx]
      }
    }

    @objc private func confirmEraseAll() {
      guard let sheet = window else { return }
      let alert = NSAlert()
      alert.messageText = "Delete saved text and recordings?"
      alert.addButton(withTitle: "Delete all")
      alert.addButton(withTitle: "Cancel")
      alert.beginSheetModal(for: sheet) { [weak self] response in
        guard response == .alertFirstButtonReturn else { return }
        self?.reload {
          self?.recorder.library.stop()
          try self?.recorder.library.store.erase()
        }
      }
    }

    @objc private func openItem(_ sender: NSButton) {
      let visible = filteredItems()
      guard sender.tag >= 0, sender.tag < visible.count else { return }
      let item = visible[sender.tag]
      recorder.text = item.text
      recorder.original = item.text
      doneTapped()
    }

    @objc private func playItem(_ sender: NSButton) {
      let visible = filteredItems()
      guard sender.tag >= 0, sender.tag < visible.count else { return }
      reload { try recorder.library.play(visible[sender.tag]) }
    }

    @objc private func stopPlayback() { recorder.library.stop() }

    @objc private func exportMenuClicked(_ sender: NSButton) {
      guard !items.isEmpty else { return }
      let menu = NSMenu()
      let md = NSMenuItem(title: "Export Markdown (.md)…", action: #selector(exportMarkdown), keyEquivalent: "")
      md.target = self
      menu.addItem(md)
      let jsonl = NSMenuItem(title: "Export JSONL (.jsonl)…", action: #selector(exportJSONL), keyEquivalent: "")
      jsonl.target = self
      menu.addItem(jsonl)
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func exportMarkdown() {
      saveExport(
        content: HistoryExport.markdown(items),
        suggestedName: "Yapperly-History.md",
        allowedType: UTType(filenameExtension: "md") ?? .plainText)
    }

    @objc private func exportJSONL() {
      do {
        saveExport(
          content: try HistoryExport.jsonl(items),
          suggestedName: "Yapperly-History.jsonl",
          allowedType: UTType(filenameExtension: "jsonl") ?? .plainText)
      } catch {
        message = error.localizedDescription
        renderList()
      }
    }

    private func saveExport(content: String, suggestedName: String, allowedType: UTType) {
      let panel = NSSavePanel()
      panel.nameFieldStringValue = suggestedName
      panel.allowedContentTypes = [allowedType]
      panel.allowsOtherFileTypes = true
      guard panel.runModal() == .OK, let url = panel.url else { return }
      do {
        try Data(content.utf8).write(to: url, options: [.atomic])
        message = ""
      } catch {
        message = error.localizedDescription
      }
      renderList()
    }

    private struct ReprocessChoice {
      let item: Take
      let presetID: UUID?
      let localOnly: Bool
      let retranscribe: Bool
    }

    @objc private func reprocessMenuClicked(_ sender: NSButton) {
      let visible = filteredItems()
      guard sender.tag >= 0, sender.tag < visible.count, reprocessingID == nil, !recorder.busy
      else { return }
      let item = visible[sender.tag]
      let menu = NSMenu()
      let localItem = NSMenuItem(
        title: "Apply local formatting & rules",
        action: #selector(runReprocessMenuItem(_:)), keyEquivalent: "")
      localItem.target = self
      localItem.representedObject = ReprocessChoice(
        item: item, presetID: nil, localOnly: true, retranscribe: false)
      menu.addItem(localItem)
      if recorder.options.polish {
        menu.addItem(.separator())
        for preset in recorder.style.presets {
          let pItem = NSMenuItem(
            title: "Preset: \(preset.name)",
            action: #selector(runReprocessMenuItem(_:)), keyEquivalent: "")
          pItem.target = self
          pItem.representedObject = ReprocessChoice(
            item: item, presetID: preset.id, localOnly: false, retranscribe: false)
          menu.addItem(pItem)
        }
      }
      if item.hasAudio {
        menu.addItem(.separator())
        let audioItem = NSMenuItem(
          title: "Re-transcribe audio",
          action: #selector(runReprocessMenuItem(_:)), keyEquivalent: "")
        audioItem.target = self
        audioItem.representedObject = ReprocessChoice(
          item: item, presetID: nil, localOnly: false, retranscribe: true)
        menu.addItem(audioItem)
      }
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func runReprocessMenuItem(_ sender: NSMenuItem) {
      guard let choice = sender.representedObject as? ReprocessChoice else { return }
      if choice.retranscribe {
        do {
          let pcm = try recorder.library.store.audio(choice.item)
          doneTapped()
          recorder.importPCM(pcm)
        } catch {
          message = error.localizedDescription
          renderList()
        }
        return
      }
      guard reprocessingID == nil else { return }
      reprocessingID = choice.item.id
      message = ""
      renderList()
      Task { @MainActor [weak self] in
        guard let self else { return }
        defer {
          self.reprocessingID = nil
          self.renderList()
        }
        do {
          _ = try await self.recorder.reprocess(
            choice.item, presetID: choice.presetID, localOnly: choice.localOnly)
          self.items = try self.recorder.library.store.entries()
        } catch {
          self.message = error.localizedDescription
        }
      }
    }

    @objc private func shareItem(_ sender: NSButton) {
      let visible = filteredItems()
      guard sender.tag >= 0, sender.tag < visible.count else { return }
      let picker = NSSharingServicePicker(items: [visible[sender.tag].text])
      picker.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    @objc private func deleteItem(_ sender: NSButton) {
      let visible = filteredItems()
      guard sender.tag >= 0, sender.tag < visible.count else { return }
      let item = visible[sender.tag]
      reload {
        recorder.library.stop()
        try recorder.library.store.remove(item)
      }
    }

    @objc private func doneTapped() {
      guard let sheet = window else { return }
      hostWindow?.endSheet(sheet)
    }
  }

  // MARK: - Writing Presets, Replacements & Dictionary (StylesSheet)

  @MainActor
  final class MacWritingSheetController: NSWindowController {
    private let recorder: Recorder
    private var style: StudioStyle
    private weak var hostWindow: NSWindow?
    private var onDismiss: (() -> Void)?

    private let activePopup = NSPopUpButton()
    private let presetsStack = NSStackView()
    private let rulesText: NSTextView
    private let rulesScroll: NSScrollView
    private let vocabText: NSTextView
    private let vocabScroll: NSScrollView
    private let shareVocabularyCheck = NSButton(checkboxWithTitle: "Send to speech and text providers", target: nil, action: nil)
    private let spokenFormattingCheck = NSButton(checkboxWithTitle: "Spoken punctuation & formatting", target: nil, action: nil)
    private let selfCorrectionsCheck = NSButton(checkboxWithTitle: "Spoken self-corrections (“scratch that”, “no wait”)", target: nil, action: nil)
    private let fuzzyVocabularyCheck = NSButton(checkboxWithTitle: "Fuzzy dictionary matching", target: nil, action: nil)
    private let modelInstructionsStack = NSStackView()
    private let errorLabel = makeMacLabel("", font: .systemFont(ofSize: 12), color: .systemOrange, wrapping: true)

    private struct PresetEditors {
      let id: UUID
      let nameField: NSTextField
      let instructionView: NSTextView
      let bundleField: NSTextField
      let domainsField: NSTextField
      let languagesField: NSTextField
      let cleanupPopup: NSPopUpButton
    }
    private var presetEditors: [PresetEditors] = []

    private struct ModelInstructionEditors {
      let id: UUID
      let rolePopup: NSPopUpButton
      let modelField: NSTextField
      let instructionView: NSTextView
    }
    private var modelInstructionEditors: [ModelInstructionEditors] = []

    init(recorder: Recorder) {
      self.recorder = recorder
      self.style = recorder.style
      (rulesScroll, rulesText) = makeLeanTextView()
      (vocabScroll, vocabText) = makeLeanTextView()
      let sheet = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 520, height: 580),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: false)
      sheet.colorSpace = .sRGB
      sheet.title = "Writing"
      sheet.isReleasedWhenClosed = false
      super.init(window: sheet)
      buildUI()
      rebuildPresets()
      rebuildModelInstructions()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present(on parent: NSWindow, onDismiss: @escaping () -> Void) {
      guard let sheet = window else { return }
      hostWindow = parent
      self.onDismiss = onDismiss
      parent.beginSheet(sheet) { [weak self] _ in
        self?.onDismiss?()
        self?.onDismiss = nil
        MacMemory.relievePressure()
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
        stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 20),
        stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -20),
        doc.widthAnchor.constraint(equalToConstant: 500),
      ])
      scroll.documentView = doc

      stack.addArrangedSubview(
        makeMacLabel("Writing preset", font: .systemFont(ofSize: 14, weight: .semibold)))

      let activeRow = NSStackView()
      activeRow.orientation = .horizontal
      activeRow.alignment = .centerY
      activeRow.addArrangedSubview(makeMacLabel("Use"))
      let sp = NSView()
      sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
      activeRow.addArrangedSubview(sp)
      activePopup.target = self
      activePopup.action = #selector(activeChanged)
      activeRow.addArrangedSubview(activePopup)
      stack.addArrangedSubview(activeRow)
      activeRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      stack.addArrangedSubview(
        makeMacLabel(
          "Empty instructions skip cleanup. Other instructions use the text provider only when cleanup is enabled in Settings.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      presetsStack.orientation = .vertical
      presetsStack.alignment = .leading
      presetsStack.spacing = 10
      presetsStack.translatesAutoresizingMaskIntoConstraints = false
      stack.addArrangedSubview(presetsStack)
      presetsStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      stack.addArrangedSubview(
        NSButton(title: "Add preset", target: self, action: #selector(addPreset)))

      let sep1 = NSBox()
      sep1.boxType = .separator
      stack.addArrangedSubview(sep1)
      sep1.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      stack.addArrangedSubview(
        makeMacLabel("Word replacements", font: .systemFont(ofSize: 14, weight: .semibold)))
      stack.addArrangedSubview(
        makeMacLabel(
          "One phrase = replacement per line. Applied on this Mac after cleanup, ignoring case. With the dictionary switch below on, short replacements are also sent as spelling hints.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))
      rulesText.string = style.rules
      stack.addArrangedSubview(rulesScroll)
      NSLayoutConstraint.activate([
        rulesScroll.heightAnchor.constraint(equalToConstant: 90),
        rulesScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
      ])

      stack.addArrangedSubview(
        makeMacLabel("Dictionary", font: .systemFont(ofSize: 14, weight: .semibold)))
      stack.addArrangedSubview(
        makeMacLabel(
          "One name, product or term per line. Stays on this Mac, where Apple Speech uses the first 100 as hints, unless you turn on the switch below.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))
      vocabText.string = style.vocabulary
      stack.addArrangedSubview(vocabScroll)
      NSLayoutConstraint.activate([
        vocabScroll.heightAnchor.constraint(equalToConstant: 90),
        vocabScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
      ])
      shareVocabularyCheck.state = style.sharesVocabulary ? .on : .off
      stack.addArrangedSubview(shareVocabularyCheck)
      stack.addArrangedSubview(
        makeMacLabel(
          "When this is on, dictionary terms and short replacements are sent as spelling hints to your speech provider where it supports them, and to the text model when cleanup is on.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      let importCSVBtn = NSButton(
        title: "Import CSV or TSV…", target: self, action: #selector(importCSVTapped))
      stack.addArrangedSubview(importCSVBtn)

      let sepOffline = NSBox()
      sepOffline.boxType = .separator
      stack.addArrangedSubview(sepOffline)
      sepOffline.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      stack.addArrangedSubview(
        makeMacLabel("Offline formatting", font: .systemFont(ofSize: 14, weight: .semibold)))
      spokenFormattingCheck.state = style.spokenFormatting ? .on : .off
      selfCorrectionsCheck.state = style.selfCorrections ? .on : .off
      fuzzyVocabularyCheck.state = style.fuzzyVocabulary ? .on : .off
      stack.addArrangedSubview(spokenFormattingCheck)
      stack.addArrangedSubview(selfCorrectionsCheck)
      stack.addArrangedSubview(fuzzyVocabularyCheck)
      stack.addArrangedSubview(
        makeMacLabel(
          "Runs locally on this Mac with zero cloud calls. Spoken formatting converts commands like “new line”, “period”, and “bullet point”; self-corrections handle “scratch that” and “no wait”; fuzzy matching corrects near-miss dictionary terms.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      let sep2 = NSBox()
      sep2.boxType = .separator
      stack.addArrangedSubview(sep2)
      sep2.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      stack.addArrangedSubview(
        makeMacLabel("Model instructions", font: .systemFont(ofSize: 14, weight: .semibold)))
      stack.addArrangedSubview(
        makeMacLabel(
          "Optional guidance for a specific speech model (OpenAI and compatible endpoints) or cleanup model (when cleanup is enabled in Settings). Never enables cleanup on its own.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))

      modelInstructionsStack.orientation = .vertical
      modelInstructionsStack.alignment = .leading
      modelInstructionsStack.spacing = 10
      modelInstructionsStack.translatesAutoresizingMaskIntoConstraints = false
      stack.addArrangedSubview(modelInstructionsStack)
      modelInstructionsStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

      stack.addArrangedSubview(
        NSButton(
          title: "Add model instruction", target: self, action: #selector(addModelInstruction)))

      errorLabel.isHidden = true
      stack.addArrangedSubview(errorLabel)

      let cancelBtn = NSButton(title: "Cancel", target: self, action: #selector(cancelTapped))
      cancelBtn.keyEquivalent = "\u{1b}"
      let saveBtn = NSButton(title: "Save", target: self, action: #selector(saveTapped))
      saveBtn.keyEquivalent = "\r"
      let footer = NSStackView(views: [cancelBtn, NSView(), saveBtn])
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
        footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
      ])
    }

    private func syncEditorsIntoStyle() {
      func splitCSV(_ raw: String) -> [String] {
        raw.split(separator: ",")
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
          .filter { !$0.isEmpty }
      }
      for editor in presetEditors {
        if let idx = style.presets.firstIndex(where: { $0.id == editor.id }) {
          style.presets[idx].name = editor.nameField.stringValue
          style.presets[idx].instruction = editor.instructionView.string
          style.presets[idx].bundleIDs = splitCSV(editor.bundleField.stringValue)
          style.presets[idx].urlDomains = splitCSV(editor.domainsField.stringValue)
          style.presets[idx].languagesOverride = Array(splitCSV(editor.languagesField.stringValue).prefix(2))
          switch editor.cleanupPopup.indexOfSelectedItem {
          case 1: style.presets[idx].enableCleanupOverride = false
          case 2: style.presets[idx].enableCleanupOverride = true
          default: style.presets[idx].enableCleanupOverride = nil
          }
        }
      }
      for editor in modelInstructionEditors {
        if let idx = style.modelInstructions.firstIndex(where: { $0.id == editor.id }) {
          let roleIdx = editor.rolePopup.indexOfSelectedItem
          if roleIdx >= 0, roleIdx < ModelInstruction.Role.allCases.count {
            style.modelInstructions[idx].role = ModelInstruction.Role.allCases[roleIdx]
          }
          style.modelInstructions[idx].model = editor.modelField.stringValue
          style.modelInstructions[idx].instruction = editor.instructionView.string
        }
      }
      style.rules = rulesText.string
      style.vocabulary = vocabText.string
      style.sharesVocabulary = shareVocabularyCheck.state == .on
      style.spokenFormatting = spokenFormattingCheck.state == .on
      style.selfCorrections = selfCorrectionsCheck.state == .on
      style.fuzzyVocabulary = fuzzyVocabularyCheck.state == .on
    }

    @objc private func importCSVTapped() {
      let panel = NSOpenPanel()
      panel.title = "Import vocabulary or replacements (CSV / TSV)"
      panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]
      panel.allowsMultipleSelection = false
      guard panel.runModal() == .OK, let url = panel.url else { return }
      do {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        if let size = values.fileSize, size > VocabCSV.maxBytes {
          throw Problem("Import file is too large (maximum 64 KB).")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: VocabCSV.maxBytes + 1) ?? Data()
        guard data.count <= VocabCSV.maxBytes else {
          throw Problem("Import file is too large (maximum 64 KB).")
        }
        guard let text = String(data: data, encoding: .utf8) else {
          throw Problem("Choose a UTF-8 CSV or TSV file.")
        }
        let parsed = try VocabCSV.parse(text)
        let merged = try VocabCSV.merge(
          existingVocabulary: vocabText.string, existingRules: rulesText.string, imported: parsed)
        vocabText.string = merged.vocabulary
        rulesText.string = merged.rules
        errorLabel.textColor = .secondaryLabelColor
        errorLabel.stringValue =
          "Imported \(parsed.vocabulary.count) terms and \(parsed.rules.count) replacements. Save to keep."
        errorLabel.isHidden = false
      } catch {
        errorLabel.textColor = .systemOrange
        errorLabel.stringValue = error.localizedDescription
        errorLabel.isHidden = false
      }
    }

    private func rebuildActivePopup() {
      activePopup.removeAllItems()
      activePopup.addItem(withTitle: "Provider settings")
      for preset in style.presets {
        activePopup.addItem(withTitle: preset.name.isEmpty ? "Unnamed" : preset.name)
      }
      if let active = style.active, let idx = style.presets.firstIndex(where: { $0.id == active }) {
        activePopup.selectItem(at: idx + 1)
      } else {
        activePopup.selectItem(at: 0)
      }
    }

    private func rebuildPresets() {
      rebuildActivePopup()
      presetEditors.removeAll()
      for view in presetsStack.arrangedSubviews {
        presetsStack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }
      for (idx, preset) in style.presets.enumerated() {
        let box = NSBox()
        box.title = preset.name.isEmpty ? "Unnamed" : preset.name
        box.translatesAutoresizingMaskIntoConstraints = false
        let inner = NSStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 6
        inner.translatesAutoresizingMaskIntoConstraints = false

        let nameField = NSTextField(string: preset.name)
        nameField.placeholderString = "Name"
        nameField.translatesAutoresizingMaskIntoConstraints = false

        let (instScroll, instView) = makeLeanTextView(font: .systemFont(ofSize: 12))
        instView.string = preset.instruction

        let bundleField = NSTextField(string: preset.bundleIDs.joined(separator: ", "))
        bundleField.placeholderString = "Apps (optional comma-separated bundle IDs)"
        bundleField.translatesAutoresizingMaskIntoConstraints = false

        let domainsField = NSTextField(string: preset.urlDomains.joined(separator: ", "))
        domainsField.placeholderString = "Browser domains (e.g. github.com, mail.google.com)"
        domainsField.translatesAutoresizingMaskIntoConstraints = false

        let languagesField = NSTextField(string: preset.languagesOverride.joined(separator: ", "))
        languagesField.placeholderString = "Language override (optional, e.g. nb-NO, en-US)"
        languagesField.translatesAutoresizingMaskIntoConstraints = false

        let cleanupPopup = NSPopUpButton()
        cleanupPopup.controlSize = .small
        cleanupPopup.addItems(withTitles: [
          "Cleanup: Follow instructions",
          "Cleanup: Skip cleanup",
          "Cleanup: Use if enabled in Settings",
        ])
        switch preset.enableCleanupOverride {
        case false: cleanupPopup.selectItem(at: 1)
        case true: cleanupPopup.selectItem(at: 2)
        default: cleanupPopup.selectItem(at: 0)
        }

        let removeBtn = NSButton(
          title: "Remove", target: self, action: #selector(removePreset(_:)))
        removeBtn.tag = idx
        removeBtn.controlSize = .small

        let footerRow = NSStackView(views: [cleanupPopup, NSView(), removeBtn])
        footerRow.orientation = .horizontal
        footerRow.translatesAutoresizingMaskIntoConstraints = false

        inner.addArrangedSubview(nameField)
        inner.addArrangedSubview(instScroll)
        inner.addArrangedSubview(bundleField)
        inner.addArrangedSubview(domainsField)
        inner.addArrangedSubview(languagesField)
        inner.addArrangedSubview(footerRow)

        box.contentView = inner
        NSLayoutConstraint.activate([
          inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
          inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
          inner.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
          inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10),
          nameField.widthAnchor.constraint(equalTo: inner.widthAnchor),
          instScroll.widthAnchor.constraint(equalTo: inner.widthAnchor),
          instScroll.heightAnchor.constraint(equalToConstant: 56),
          bundleField.widthAnchor.constraint(equalTo: inner.widthAnchor),
          domainsField.widthAnchor.constraint(equalTo: inner.widthAnchor),
          languagesField.widthAnchor.constraint(equalTo: inner.widthAnchor),
          footerRow.widthAnchor.constraint(equalTo: inner.widthAnchor),
        ])
        presetsStack.addArrangedSubview(box)
        box.widthAnchor.constraint(equalTo: presetsStack.widthAnchor).isActive = true

        presetEditors.append(
          PresetEditors(
            id: preset.id, nameField: nameField, instructionView: instView,
            bundleField: bundleField, domainsField: domainsField,
            languagesField: languagesField, cleanupPopup: cleanupPopup)
        )
      }
    }

    @objc private func activeChanged() {
      let idx = activePopup.indexOfSelectedItem
      if idx <= 0 {
        style.active = nil
      } else if idx - 1 < style.presets.count {
        style.active = style.presets[idx - 1].id
      }
    }

    @objc private func addPreset() {
      syncEditorsIntoStyle()
      style.presets.append(WritingPreset(name: "New preset", instruction: ""))
      rebuildPresets()
    }

    @objc private func removePreset(_ sender: NSButton) {
      syncEditorsIntoStyle()
      guard sender.tag >= 0, sender.tag < style.presets.count else { return }
      let id = style.presets[sender.tag].id
      if style.active == id { style.active = nil }
      style.presets.remove(at: sender.tag)
      rebuildPresets()
    }

    private func rebuildModelInstructions() {
      modelInstructionEditors.removeAll()
      for view in modelInstructionsStack.arrangedSubviews {
        modelInstructionsStack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }
      for (idx, entry) in style.modelInstructions.enumerated() {
        let box = NSBox()
        let titleModel = entry.model.trimmingCharacters(in: .whitespacesAndNewlines)
        box.title = titleModel.isEmpty ? "\(entry.role.label) model" : "\(entry.role.label): \(titleModel)"
        box.translatesAutoresizingMaskIntoConstraints = false
        let inner = NSStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 6
        inner.translatesAutoresizingMaskIntoConstraints = false

        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let rolePopup = NSPopUpButton()
        for role in ModelInstruction.Role.allCases { rolePopup.addItem(withTitle: role.label) }
        if let roleIdx = ModelInstruction.Role.allCases.firstIndex(of: entry.role) {
          rolePopup.selectItem(at: roleIdx)
        }

        let modelField = NSTextField(string: entry.model)
        modelField.placeholderString = "Model ID (e.g. gpt-transcribe)"
        modelField.translatesAutoresizingMaskIntoConstraints = false

        headerRow.addArrangedSubview(rolePopup)
        headerRow.addArrangedSubview(modelField)

        let (instScroll, instView) = makeLeanTextView(font: .systemFont(ofSize: 12))
        instView.string = entry.instruction

        let removeBtn = NSButton(
          title: "Remove", target: self, action: #selector(removeModelInstruction(_:)))
        removeBtn.tag = idx
        removeBtn.controlSize = .small

        inner.addArrangedSubview(headerRow)
        inner.addArrangedSubview(instScroll)
        inner.addArrangedSubview(removeBtn)

        box.contentView = inner
        NSLayoutConstraint.activate([
          inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
          inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
          inner.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
          inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10),
          headerRow.widthAnchor.constraint(equalTo: inner.widthAnchor),
          instScroll.widthAnchor.constraint(equalTo: inner.widthAnchor),
          instScroll.heightAnchor.constraint(equalToConstant: 56),
        ])
        modelInstructionsStack.addArrangedSubview(box)
        box.widthAnchor.constraint(equalTo: modelInstructionsStack.widthAnchor).isActive = true

        modelInstructionEditors.append(
          ModelInstructionEditors(
            id: entry.id, rolePopup: rolePopup, modelField: modelField, instructionView: instView))
      }
    }

    @objc private func addModelInstruction() {
      syncEditorsIntoStyle()
      let defaultRole: ModelInstruction.Role =
        recorder.options.route.acceptsSpeechPrompt ? .speech : .cleanup
      let defaultModel =
        defaultRole == .speech ? recorder.options.model : recorder.options.textModel
      style.modelInstructions.append(
        ModelInstruction(role: defaultRole, model: defaultModel, instruction: ""))
      rebuildModelInstructions()
    }

    @objc private func removeModelInstruction(_ sender: NSButton) {
      syncEditorsIntoStyle()
      guard sender.tag >= 0, sender.tag < style.modelInstructions.count else { return }
      style.modelInstructions.remove(at: sender.tag)
      rebuildModelInstructions()
    }

    @objc private func cancelTapped() {
      guard let sheet = window else { return }
      hostWindow?.endSheet(sheet)
    }

    @objc private func saveTapped() {
      syncEditorsIntoStyle()
      do {
        try recorder.saveStyle(style)
        guard let sheet = window else { return }
        hostWindow?.endSheet(sheet)
      } catch {
        errorLabel.textColor = .systemOrange
        errorLabel.stringValue = error.localizedDescription
        errorLabel.isHidden = false
      }
    }
  }

  // MARK: - Language Selection Sheet

  @MainActor
  final class MacLanguageSheetController: NSWindowController, NSSearchFieldDelegate,
    NSTableViewDataSource, NSTableViewDelegate
  {
    private var selection: [String]
    private let onDevice: Bool
    private let onComplete: ([String]) -> Void
    private weak var hostWindow: NSWindow?

    private var search = ""
    private var rows: [String?] = []  // nil == Auto
    private let searchField = NSSearchField()
    private let tableView = NSTableView()

    init(selection: [String], onDevice: Bool, onComplete: @escaping ([String]) -> Void) {
      self.selection = selection
      self.onDevice = onDevice
      self.onComplete = onComplete
      let sheet = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 420, height: 480),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: false)
      sheet.colorSpace = .sRGB
      sheet.title = "Dictation languages"
      sheet.isReleasedWhenClosed = false
      super.init(window: sheet)
      buildUI()
      rebuildRows()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present(on parent: NSWindow) {
      guard let sheet = window else { return }
      hostWindow = parent
      parent.beginSheet(sheet) { [weak self] _ in
        guard let self else { return }
        self.onComplete(self.selection)
        MacMemory.relievePressure()
      }
    }

    private func buildUI() {
      guard let content = window?.contentView else { return }
      searchField.placeholderString = "Find a language"
      searchField.delegate = self
      searchField.translatesAutoresizingMaskIntoConstraints = false

      let hint = makeMacLabel(
        onDevice
          ? "On-device dictation uses one language. Auto uses your device language."
          : "Choose up to two languages. Click a checked language to remove it.",
        font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)

      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("lang"))
      column.title = "Language"
      tableView.addTableColumn(column)
      tableView.headerView = nil
      tableView.rowHeight = 28
      tableView.dataSource = self
      tableView.delegate = self
      tableView.target = self
      tableView.action = #selector(rowClicked)

      let scroll = NSScrollView()
      scroll.documentView = tableView
      scroll.hasVerticalScroller = true
      scroll.borderType = .bezelBorder
      scroll.translatesAutoresizingMaskIntoConstraints = false

      let doneBtn = NSButton(title: "Done", target: self, action: #selector(doneTapped))
      doneBtn.keyEquivalent = "\r"
      doneBtn.translatesAutoresizingMaskIntoConstraints = false

      content.addSubview(searchField)
      content.addSubview(hint)
      content.addSubview(scroll)
      content.addSubview(doneBtn)
      NSLayoutConstraint.activate([
        searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
        searchField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        searchField.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
        hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
        hint.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        hint.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
        scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
        scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        scroll.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 10),
        scroll.bottomAnchor.constraint(equalTo: doneBtn.topAnchor, constant: -12),
        doneBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        doneBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
      ])
    }

    private var visibleChoices: [String] {
      onDevice ? Array(selection.prefix(1)) : selection
    }

    private func rebuildRows() {
      let featured =
        MacLanguageHelper.pinned + visibleChoices.filter { !MacLanguageHelper.pinned.contains($0) }
      let featuredSet = Set(featured)
      var list: [String?] = [nil]
      for id in featured {
        if visibleChoices.contains(id) || search.isEmpty
          || MacLanguageHelper.displayName(id).localizedCaseInsensitiveContains(search)
        {
          list.append(id)
        }
      }
      for id in MacLanguageHelper.allLocales where !featuredSet.contains(id) {
        if search.isEmpty
          || MacLanguageHelper.displayName(id).localizedCaseInsensitiveContains(search)
        {
          list.append(id)
        }
      }
      rows = list
      tableView.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
      let id = rows[row]
      let checked = id.map { visibleChoices.contains($0) } ?? visibleChoices.isEmpty
      let disabled = !onDevice && id != nil && !checked && selection.count >= 2
      let cell = NSTableCellView()
      let label = makeMacLabel(
        (checked ? "✓  " : "     ") + (id.map(MacLanguageHelper.displayName) ?? "Auto"),
        font: .systemFont(ofSize: 13),
        color: disabled ? .tertiaryLabelColor : .labelColor)
      cell.addSubview(label)
      NSLayoutConstraint.activate([
        label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
        label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
        label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      ])
      return cell
    }

    func controlTextDidChange(_ obj: Notification) {
      search = searchField.stringValue
      rebuildRows()
    }

    @objc private func rowClicked() {
      let row = tableView.clickedRow
      guard row >= 0, row < rows.count else { return }
      let id = rows[row]
      let checked = id.map { visibleChoices.contains($0) } ?? visibleChoices.isEmpty
      if let id {
        if onDevice {
          selection = [id]
        } else if checked {
          selection.removeAll { $0 == id }
        } else if selection.count < 2 {
          selection.append(id)
        }
      } else {
        selection = []
      }
      rebuildRows()
    }

    @objc private func doneTapped() {
      guard let sheet = window else { return }
      hostWindow?.endSheet(sheet)
    }
  }

  // MARK: - Model Browser Sheet

  @MainActor
  final class MacModelBrowserSheetController: NSWindowController, NSSearchFieldDelegate,
    NSTableViewDataSource, NSTableViewDelegate
  {
    private let options: Options
    private var selectedModel: String
    private let keyProvider: () throws -> String
    private let onSelect: (String) -> Void
    private weak var hostWindow: NSWindow?

    private var results: SpeechCatalog?
    private var scope: CatalogView = .recommended
    private var query = ""
    private var loading = false
    private var problem: String?
    private var matches: [String] = []
    private var fetchTask: Task<Void, Never>?

    private let scopeControl = NSSegmentedControl(
      labels: CatalogView.allCases.map(\.rawValue), trackingMode: .selectOne, target: nil,
      action: nil)
    private let discoverButton = NSButton(title: "Discover models", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private let hintLabel = makeMacLabel("", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
    private let problemLabel = makeMacLabel("", font: .systemFont(ofSize: 12), color: .systemRed, wrapping: true)
    private let searchField = NSSearchField()
    private let countLabel = makeMacLabel("", font: .systemFont(ofSize: 11, weight: .semibold), color: .secondaryLabelColor)
    private let tableView = NSTableView()

    init(
      options: Options,
      currentModel: String,
      keyProvider: @escaping () throws -> String,
      onSelect: @escaping (String) -> Void
    ) {
      self.options = options
      self.selectedModel = currentModel
      self.keyProvider = keyProvider
      self.onSelect = onSelect
      let sheet = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 460, height: 480),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: false)
      sheet.colorSpace = .sRGB
      sheet.title = options.route.label
      sheet.isReleasedWhenClosed = false
      super.init(window: sheet)
      buildUI()
      refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present(on parent: NSWindow) {
      guard let sheet = window else { return }
      hostWindow = parent
      parent.beginSheet(sheet) { [weak self] _ in
        self?.fetchTask?.cancel()
        MacMemory.relievePressure()
      }
    }

    private var catalog: SpeechCatalog { results ?? SpeechCatalog(route: options.route) }

    private func buildUI() {
      guard let content = window?.contentView else { return }
      let top = NSStackView()
      top.orientation = .vertical
      top.alignment = .leading
      top.spacing = 8
      top.translatesAutoresizingMaskIntoConstraints = false

      scopeControl.selectedSegment = 0
      scopeControl.target = self
      scopeControl.action = #selector(scopeChanged)
      top.addArrangedSubview(scopeControl)

      let discoverRow = NSStackView()
      discoverRow.orientation = .horizontal
      discoverRow.alignment = .centerY
      discoverRow.spacing = 8
      discoverButton.target = self
      discoverButton.action = #selector(discoverTapped)
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isDisplayedWhenStopped = false
      discoverRow.addArrangedSubview(discoverButton)
      discoverRow.addArrangedSubview(spinner)
      top.addArrangedSubview(discoverRow)

      top.addArrangedSubview(hintLabel)
      top.addArrangedSubview(problemLabel)

      searchField.placeholderString = "Search model IDs"
      searchField.delegate = self
      searchField.translatesAutoresizingMaskIntoConstraints = false
      top.addArrangedSubview(searchField)
      searchField.widthAnchor.constraint(equalTo: top.widthAnchor).isActive = true
      top.addArrangedSubview(countLabel)

      let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("model"))
      tableView.addTableColumn(col)
      tableView.headerView = nil
      tableView.usesAutomaticRowHeights = true
      tableView.dataSource = self
      tableView.delegate = self
      tableView.target = self
      tableView.action = #selector(rowClicked)

      let scroll = NSScrollView()
      scroll.documentView = tableView
      scroll.hasVerticalScroller = true
      scroll.borderType = .bezelBorder
      scroll.translatesAutoresizingMaskIntoConstraints = false

      let closeBtn = NSButton(title: "Close", target: self, action: #selector(closeTapped))
      closeBtn.keyEquivalent = "\u{1b}"
      closeBtn.translatesAutoresizingMaskIntoConstraints = false

      content.addSubview(top)
      content.addSubview(scroll)
      content.addSubview(closeBtn)
      NSLayoutConstraint.activate([
        top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
        top.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        top.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
        scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
        scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
        scroll.bottomAnchor.constraint(equalTo: closeBtn.topAnchor, constant: -12),
        closeBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        closeBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
      ])
    }

    private func refresh() {
      discoverButton.title = results == nil ? "Discover models" : "Refresh models"
      discoverButton.isEnabled = !loading
      if loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }

      if scope == .recommended {
        hintLabel.stringValue =
          "Available offline. Discover models queries your provider without sending audio."
      } else if results == nil {
        hintLabel.stringValue =
          "Choose Discover models to load the catalog. No audio is sent."
      } else if scope == .all {
        hintLabel.stringValue =
          "Every ID returned by the provider, including models for other tasks."
      } else {
        hintLabel.stringValue =
          "Based on API capabilities and speech model names. Support and access can vary."
      }

      problemLabel.stringValue = problem ?? ""
      problemLabel.isHidden = problem == nil

      if results != nil || scope == .recommended {
        matches = catalog.matches(scope, query: query)
        countLabel.stringValue = "\(matches.count) models"
      } else {
        matches = []
        countLabel.stringValue = ""
      }
      tableView.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
      if matches.isEmpty && (results != nil || scope == .recommended) { return 1 }
      return matches.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
      let cell = NSTableCellView()
      if matches.isEmpty {
        let empty = makeMacLabel(
          query.isEmpty
            ? "No candidates found. Try All models or enter an ID manually."
            : "No matching models.",
          font: .systemFont(ofSize: 12), color: .secondaryLabelColor, wrapping: true)
        cell.addSubview(empty)
        NSLayoutConstraint.activate([
          empty.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
          empty.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
          empty.topAnchor.constraint(equalTo: cell.topAnchor, constant: 6),
          empty.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -6),
        ])
        return cell
      }
      let id = matches[row]
      let warning = catalog.warning(id)
      let vStack = NSStackView()
      vStack.orientation = .vertical
      vStack.alignment = .leading
      vStack.spacing = 2
      vStack.translatesAutoresizingMaskIntoConstraints = false
      let prefix = id == selectedModel ? "✓ " : "  "
      vStack.addArrangedSubview(
        makeMacLabel(prefix + id, font: .monospacedSystemFont(ofSize: 12, weight: .regular)))
      if let warning {
        vStack.addArrangedSubview(
          makeMacLabel(
            "⚠ \(warning)", font: .systemFont(ofSize: 11), color: .secondaryLabelColor,
            wrapping: true))
      }
      cell.addSubview(vStack)
      NSLayoutConstraint.activate([
        vStack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
        vStack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
        vStack.topAnchor.constraint(equalTo: cell.topAnchor, constant: 4),
        vStack.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -4),
      ])
      return cell
    }

    func controlTextDidChange(_ obj: Notification) {
      query = searchField.stringValue
      refresh()
    }

    @objc private func scopeChanged() {
      let idx = scopeControl.selectedSegment
      if idx >= 0, idx < CatalogView.allCases.count {
        scope = CatalogView.allCases[idx]
        refresh()
      }
    }

    @objc private func discoverTapped() {
      if scope == .recommended {
        scope = .compatible
        scopeControl.selectedSegment = CatalogView.allCases.firstIndex(of: .compatible) ?? 1
      }
      loading = true
      problem = nil
      refresh()
      fetchTask?.cancel()
      fetchTask = Task { [weak self] in
        guard let self else { return }
        defer {
          self.loading = false
          self.refresh()
        }
        do {
          let secret = options.route.provider == "Deepgram" ? "" : try keyProvider()
          results = try await Client.catalog(options, key: secret)
        } catch {
          problem =
            error is Problem
            ? error.localizedDescription : "Couldn’t load models. Check your connection."
        }
      }
    }

    @objc private func rowClicked() {
      let row = tableView.clickedRow
      guard row >= 0, row < matches.count else { return }
      let id = matches[row]
      if let warning = catalog.warning(id), let sheet = window {
        let alert = NSAlert()
        alert.messageText = "Check model compatibility"
        alert.informativeText = warning
        if (try? options.route.resolve(id)) != nil {
          alert.addButton(withTitle: "Use anyway")
        }
        alert.addButton(withTitle: "Back")
        alert.beginSheetModal(for: sheet) { [weak self] response in
          guard let self else { return }
          if (try? self.options.route.resolve(id)) != nil && response == .alertFirstButtonReturn {
            self.choose(id)
          }
        }
      } else {
        choose(id)
      }
    }

    private func choose(_ id: String) {
      selectedModel = id
      onSelect(id)
      closeTapped()
    }

    @objc private func closeTapped() {
      guard let sheet = window else { return }
      hostWindow?.endSheet(sheet)
    }
  }

  // MARK: - Meetings Workspace Sheet (Search, Private Notes & Summary Templates)

  @MainActor
  final class MacMeetingsSheetController: NSWindowController, NSSearchFieldDelegate {
    private var hits: [MeetingArchiveSearch.Hit] = []
    private var selectedFile: URL?
    private var searchQuery = ""
    private var regenerating = false
    private var searchTask: Task<Void, Never>?

    private let searchField = NSSearchField()
    private let listStack = NSStackView()
    private let titleLabel = makeMacLabel(
      "Select a meeting", font: .systemFont(ofSize: 15, weight: .semibold), wrapping: true)
    private let templatePopup = NSPopUpButton()
    private let notesScroll: NSScrollView
    private let notesTextView: NSTextView
    private let previewScroll: NSScrollView
    private let previewTextView: NSTextView
    private let statusLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 12), color: .secondaryLabelColor, wrapping: true)
    private let regenerateBtn = NSButton(title: "Regenerate summary", target: nil, action: nil)
    private let saveNotesBtn = NSButton(title: "Save notes", target: nil, action: nil)
    private let openBtn = NSButton(title: "Open", target: nil, action: nil)
    private let speakersBtn = NSButton(title: "Speakers…", target: nil, action: nil)
    private let finderBtn = NSButton(title: "Finder", target: nil, action: nil)

    init() {
      let (nScroll, nView) = makeLeanTextView(font: .systemFont(ofSize: 12))
      self.notesScroll = nScroll
      self.notesTextView = nView
      let (pScroll, pView) = makeLeanTextView(font: .systemFont(ofSize: 12))
      pView.isEditable = false
      self.previewScroll = pScroll
      self.previewTextView = pView

      let win = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
        styleMask: [.titled, .closable, .resizable],
        backing: .buffered, defer: false)
      win.title = "Meetings"
      win.minSize = NSSize(width: 640, height: 420)
      super.init(window: win)
      buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func showStandalone() {
      if let idx = MeetingSummaryTemplate.allCases.firstIndex(of: MacMeetingSession.summaryTemplate) {
        templatePopup.selectItem(at: idx)
      }
      reload()
      window?.center()
      window?.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    }

    private func buildUI() {
      guard let content = window?.contentView else { return }

      let left = NSView()
      left.translatesAutoresizingMaskIntoConstraints = false

      searchField.placeholderString = "Search meetings…"
      searchField.delegate = self
      searchField.translatesAutoresizingMaskIntoConstraints = false
      left.addSubview(searchField)

      let listScroll = NSScrollView()
      listScroll.hasVerticalScroller = true
      listScroll.drawsBackground = false
      listScroll.translatesAutoresizingMaskIntoConstraints = false
      let listDoc = NSView()
      listDoc.translatesAutoresizingMaskIntoConstraints = false
      listStack.orientation = .vertical
      listStack.alignment = .leading
      listStack.spacing = 6
      listStack.translatesAutoresizingMaskIntoConstraints = false
      listDoc.addSubview(listStack)
      NSLayoutConstraint.activate([
        listStack.leadingAnchor.constraint(equalTo: listDoc.leadingAnchor, constant: 6),
        listStack.trailingAnchor.constraint(equalTo: listDoc.trailingAnchor, constant: -6),
        listStack.topAnchor.constraint(equalTo: listDoc.topAnchor, constant: 6),
        listStack.bottomAnchor.constraint(equalTo: listDoc.bottomAnchor, constant: -6),
        listDoc.widthAnchor.constraint(equalToConstant: 240),
      ])
      listScroll.documentView = listDoc
      left.addSubview(listScroll)

      NSLayoutConstraint.activate([
        searchField.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 12),
        searchField.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -12),
        searchField.topAnchor.constraint(equalTo: left.topAnchor, constant: 12),
        listScroll.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 6),
        listScroll.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -6),
        listScroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
        listScroll.bottomAnchor.constraint(equalTo: left.bottomAnchor, constant: -12),
      ])

      let right = NSStackView()
      right.orientation = .vertical
      right.alignment = .leading
      right.spacing = 8
      right.translatesAutoresizingMaskIntoConstraints = false

      right.addArrangedSubview(titleLabel)

      let controls = NSStackView()
      controls.orientation = .horizontal
      controls.spacing = 8
      for template in MeetingSummaryTemplate.allCases {
        templatePopup.addItem(withTitle: template.title)
      }
      if let idx = MeetingSummaryTemplate.allCases.firstIndex(of: MacMeetingSession.summaryTemplate) {
        templatePopup.selectItem(at: idx)
      }
      templatePopup.target = self
      templatePopup.action = #selector(templateChanged)
      regenerateBtn.bezelStyle = .rounded
      regenerateBtn.target = self
      regenerateBtn.action = #selector(regenerateTapped)
      saveNotesBtn.target = self
      saveNotesBtn.action = #selector(saveNotesTapped)
      controls.addArrangedSubview(templatePopup)
      controls.addArrangedSubview(regenerateBtn)
      controls.addArrangedSubview(saveNotesBtn)
      right.addArrangedSubview(controls)

      right.addArrangedSubview(
        makeMacLabel("Private notes (local, used when regenerating summary)", font: .systemFont(ofSize: 11), color: .secondaryLabelColor))
      right.addArrangedSubview(notesScroll)
      right.addArrangedSubview(
        makeMacLabel("Meeting document", font: .systemFont(ofSize: 11), color: .secondaryLabelColor))
      right.addArrangedSubview(previewScroll)
      right.addArrangedSubview(statusLabel)

      let actions = NSStackView()
      actions.orientation = .horizontal
      actions.spacing = 8
      openBtn.target = self
      openBtn.action = #selector(openTapped)
      speakersBtn.target = self
      speakersBtn.action = #selector(speakersTapped)
      finderBtn.target = self
      finderBtn.action = #selector(finderTapped)
      actions.addArrangedSubview(openBtn)
      actions.addArrangedSubview(speakersBtn)
      actions.addArrangedSubview(finderBtn)
      right.addArrangedSubview(actions)

      content.addSubview(left)
      content.addSubview(right)
      NSLayoutConstraint.activate([
        left.leadingAnchor.constraint(equalTo: content.leadingAnchor),
        left.topAnchor.constraint(equalTo: content.topAnchor),
        left.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        left.widthAnchor.constraint(equalToConstant: 260),
        right.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: 12),
        right.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        right.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
        right.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        notesScroll.widthAnchor.constraint(equalTo: right.widthAnchor),
        notesScroll.heightAnchor.constraint(equalToConstant: 84),
        previewScroll.widthAnchor.constraint(equalTo: right.widthAnchor),
        previewScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 180),
      ])
    }

    func controlTextDidChange(_ obj: Notification) {
      searchQuery = searchField.stringValue
      let query = searchQuery
      let folder = MacMeetingSession.shared.transcriptsFolder
      searchTask?.cancel()
      searchTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        let results = await Task.detached(priority: .userInitiated) {
          MeetingArchiveSearch.search(in: folder, query: query, limit: 50)
        }.value
        guard !Task.isCancelled, let self, self.searchQuery == query else { return }
        self.applySearchResults(results)
      }
    }

    private func reload() {
      let query = searchQuery
      let folder = MacMeetingSession.shared.transcriptsFolder
      searchTask?.cancel()
      searchTask = Task { @MainActor [weak self] in
        let results = await Task.detached(priority: .userInitiated) {
          MeetingArchiveSearch.search(in: folder, query: query, limit: 50)
        }.value
        guard !Task.isCancelled, let self, self.searchQuery == query else { return }
        self.applySearchResults(results)
      }
    }

    private func applySearchResults(_ results: [MeetingArchiveSearch.Hit]) {
      hits = results
      if let selected = selectedFile, !hits.contains(where: { $0.file == selected }) {
        selectedFile = hits.first?.file
      } else if selectedFile == nil {
        selectedFile = hits.first?.file
      }
      renderList()
      loadSelected()
    }

    private func renderList() {
      for view in listStack.arrangedSubviews {
        listStack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }
      if hits.isEmpty {
        listStack.addArrangedSubview(
          makeMacLabel(
            searchQuery.isEmpty ? "No saved meetings yet." : "No matching meetings.",
            font: .systemFont(ofSize: 12), color: .secondaryLabelColor, wrapping: true))
        return
      }
      for (idx, hit) in hits.enumerated() {
        let btn = NSButton(
          title: hit.title, target: self, action: #selector(hitSelected(_:)))
        btn.tag = idx
        btn.bezelStyle = .recessed
        btn.alignment = .left
        btn.state = hit.file == selectedFile ? .on : .off
        btn.translatesAutoresizingMaskIntoConstraints = false
        listStack.addArrangedSubview(btn)
        btn.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        if !hit.snippet.isEmpty {
          let snip = makeMacLabel(
            hit.snippet, font: .systemFont(ofSize: 10), color: .secondaryLabelColor, wrapping: true)
          snip.maximumNumberOfLines = 2
          listStack.addArrangedSubview(snip)
        }
      }
    }

    private func loadSelected() {
      let hasFile = selectedFile != nil
      regenerateBtn.isEnabled = hasFile && !regenerating
      saveNotesBtn.isEnabled = hasFile && !regenerating
      openBtn.isEnabled = hasFile
      speakersBtn.isEnabled = hasFile
      finderBtn.isEnabled = hasFile
      guard let file = selectedFile else {
        titleLabel.stringValue = "No meeting selected"
        notesTextView.string = ""
        previewTextView.string = ""
        return
      }
      titleLabel.stringValue = hits.first(where: { $0.file == file })?.title ?? file.lastPathComponent
      if let handle = try? FileHandle(forReadingFrom: file) {
        defer { try? handle.close() }
        if let data = try? handle.read(upToCount: MeetingArchiveSearch.maxFileBytes) {
          let md = String(decoding: data, as: UTF8.self)
          notesTextView.string = MeetingMarkdownDocument.extractPrivateNotes(from: md)
          previewTextView.string = md
        } else {
          notesTextView.string = ""
          previewTextView.string = ""
        }
      } else {
        notesTextView.string = ""
        previewTextView.string = ""
      }
    }

    @objc private func hitSelected(_ sender: NSButton) {
      guard sender.tag >= 0, sender.tag < hits.count else { return }
      selectedFile = hits[sender.tag].file
      statusLabel.stringValue = ""
      renderList()
      loadSelected()
    }

    @objc private func templateChanged() {
      let idx = templatePopup.indexOfSelectedItem
      if idx >= 0, idx < MeetingSummaryTemplate.allCases.count {
        MacMeetingSession.summaryTemplate = MeetingSummaryTemplate.allCases[idx]
      }
    }

    @objc private func saveNotesTapped() {
      guard let file = selectedFile else { return }
      do {
        try MacMeetingSession.shared.savePrivateNotes(notesTextView.string, for: file)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = "Saved private notes."
        loadSelected()
      } catch {
        statusLabel.textColor = .systemOrange
        statusLabel.stringValue = error.localizedDescription
      }
    }

    @objc private func regenerateTapped() {
      guard !regenerating, let file = selectedFile else { return }
      let idx = templatePopup.indexOfSelectedItem
      let template =
        (idx >= 0 && idx < MeetingSummaryTemplate.allCases.count)
        ? MeetingSummaryTemplate.allCases[idx] : .standard
      let notes = notesTextView.string
      regenerating = true
      regenerateBtn.isEnabled = false
      saveNotesBtn.isEnabled = false
      statusLabel.textColor = .secondaryLabelColor
      statusLabel.stringValue = "Regenerating \(template.title)…"
      Task { @MainActor [weak self] in
        guard let self else { return }
        defer {
          self.regenerating = false
          self.regenerateBtn.isEnabled = self.selectedFile != nil
          self.saveNotesBtn.isEnabled = self.selectedFile != nil
        }
        do {
          let updated = try await MacMeetingSession.shared.regenerateSummary(
            for: file, template: template, privateNotes: notes)
          if self.selectedFile == file {
            self.previewTextView.string = updated
            self.statusLabel.textColor = .secondaryLabelColor
            self.statusLabel.stringValue = "Updated summary (\(template.title))."
          }
        } catch {
          if self.selectedFile == file {
            self.statusLabel.textColor = .systemOrange
            self.statusLabel.stringValue = error.localizedDescription
          }
        }
      }
    }

    @objc private func openTapped() {
      guard let file = selectedFile else { return }
      NSWorkspace.shared.open(file)
    }

    @objc private func speakersTapped() {
      guard let file = selectedFile else { return }
      MacMeetingSession.shared.editSpeakers(file)
      loadSelected()
    }

    @objc private func finderTapped() {
      guard let file = selectedFile else { return }
      NSWorkspace.shared.activateFileViewerSelecting([file])
    }
  }
#endif
