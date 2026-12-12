import UIKit
import YapperCore

@MainActor final class KeyboardController: UIInputViewController {
  private let action = UIButton(type: .system)
  private let cancel = UIButton(type: .system)
  private let status = UILabel()
  private let preview = UILabel()
  private let shift = UIButton(type: .system)
  private let symbol = UIButton(type: .system)
  private let space = UIButton(type: .system)
  private let languageButton = UIButton(type: .system)
  private var poll: Task<Void, Never>?
  private var current: Handoff?
  private var shifted = true
  private var symbols = false
  private var emojiMode = false
  private var undoState = KeyboardUndoState()
  private var undoDocument: UUID?
  private var languageOverride: String?
  private var letterButtons: [UIButton] = []

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .secondarySystemBackground
    configureControls()
    buildKeyboard()
  }

  private func configureControls() {
    let globe = UIButton(type: .system)
    globe.setImage(UIImage(systemName: "globe"), for: .normal)
    globe.accessibilityLabel = "Switch keyboard"
    globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
    let emoji = UIButton(type: .system)
    emoji.setTitle("☺︎", for: .normal)
    emoji.accessibilityLabel = "Emoji keyboard"
    emoji.addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        self.emojiMode.toggle()
        self.symbols = false
        self.refreshKeys()
      }, for: .touchUpInside)
    emoji.widthAnchor.constraint(equalToConstant: 34).isActive = true
    languageButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
    languageButton.accessibilityLabel = "Change keyboard language"
    languageButton.addAction(UIAction { [weak self] _ in self?.cycleLanguage() }, for: .touchUpInside)
    languageButton.widthAnchor.constraint(equalToConstant: 34).isActive = true
    cancel.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
    cancel.accessibilityLabel = "Cancel dictation"
    cancel.addAction(UIAction { [weak self] _ in self?.cancelRecording() }, for: .touchUpInside)
    status.font = .preferredFont(forTextStyle: .caption1)
    status.textAlignment = .center
    status.numberOfLines = 1
    status.adjustsFontForContentSizeCategory = true
    preview.font = .preferredFont(forTextStyle: .caption1)
    preview.textAlignment = .center
    preview.numberOfLines = 2
    preview.textColor = .secondaryLabel
    preview.adjustsFontForContentSizeCategory = true
    action.configuration = .filled()
    action.configuration?.cornerStyle = .capsule
    action.configuration?.baseBackgroundColor = .systemIndigo
    action.addTarget(self, action: #selector(tap), for: .touchUpInside)
    let head = UIStackView(arrangedSubviews: [globe, emoji, languageButton, status, cancel, action])
    head.axis = .horizontal
    head.alignment = .center
    head.spacing = 8
    head.translatesAutoresizingMaskIntoConstraints = false
    let stack = UIStackView(arrangedSubviews: [head, preview])
    stack.axis = .vertical
    stack.spacing = 3
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
      globe.widthAnchor.constraint(equalToConstant: 34),
      cancel.widthAnchor.constraint(equalToConstant: 34),
      action.heightAnchor.constraint(equalToConstant: 34),
    ])
    controlsStack = stack
  }
  private var controlsStack: UIStackView!

  private func buildKeyboard() {
    let row1 = makeLetters(11)
    let row2 = makeLetters(11)
    let row3 = UIStackView()
    row3.axis = .horizontal
    row3.spacing = 4
    shift.setTitle("⇧", for: .normal)
    shift.accessibilityLabel = "Shift"
    shift.addAction(
      UIAction { [weak self] _ in
        self?.shifted.toggle()
        self?.refreshKeys()
      }, for: .touchUpInside)
    styleKey(shift, prominent: true)
    row3.addArrangedSubview(shift)
    row3.addArrangedSubview(makeLetters(9))
    let remove = UIButton(type: .system)
    remove.setTitle("⌫", for: .normal)
    remove.accessibilityLabel = "Delete backward"
    remove.addAction(
      UIAction { [weak self] _ in
        self?.textDocumentProxy.deleteBackward()
        self?.undoState.clear()
      }, for: .touchUpInside)
    styleKey(remove, prominent: true)
    row3.addArrangedSubview(remove)
    row3.arrangedSubviews[1].setContentHuggingPriority(.defaultLow, for: .horizontal)
    shift.widthAnchor.constraint(equalTo: row3.widthAnchor, multiplier: 0.11).isActive = true
    remove.widthAnchor.constraint(equalTo: shift.widthAnchor).isActive = true

    let row4 = UIStackView()
    row4.axis = .horizontal
    row4.spacing = 4
    symbol.setTitle("123", for: .normal)
    symbol.accessibilityLabel = "Switch to numbers and symbols"
    symbol.addAction(
      UIAction { [weak self] _ in
        self?.symbols.toggle()
        self?.refreshKeys()
      }, for: .touchUpInside)
    styleKey(symbol, prominent: true)
    let undo = UIButton(type: .system)
    undo.setTitle("Undo", for: .normal)
    undo.accessibilityLabel = "Undo last keyboard input"
    undo.addAction(UIAction { [weak self] _ in self?.undoLastInput() }, for: .touchUpInside)
    styleKey(undo, prominent: true)
    space.setTitle("space", for: .normal)
    space.accessibilityLabel = "Space"
    space.addAction(UIAction { [weak self] _ in self?.insert(" ") }, for: .touchUpInside)
    styleKey(space)
    let comma = UIButton(type: .system)
    comma.setTitle(",", for: .normal)
    comma.addAction(UIAction { [weak self] _ in self?.insertPunctuation(",") }, for: .touchUpInside)
    styleKey(comma)
    let period = UIButton(type: .system)
    period.setTitle(".", for: .normal)
    period.addAction(
      UIAction { [weak self] _ in self?.insertPunctuation(".") }, for: .touchUpInside)
    styleKey(period)
    let enter = UIButton(type: .system)
    enter.setTitle("↵", for: .normal)
    enter.accessibilityLabel = "Return"
    enter.addAction(UIAction { [weak self] _ in self?.insert("\n") }, for: .touchUpInside)
    styleKey(enter, prominent: true)
    [symbol, undo, comma, space, period, enter].forEach(row4.addArrangedSubview)
    symbol.widthAnchor.constraint(equalTo: row4.widthAnchor, multiplier: 0.14).isActive = true
    undo.widthAnchor.constraint(equalTo: row4.widthAnchor, multiplier: 0.13).isActive = true
    comma.widthAnchor.constraint(equalTo: row4.widthAnchor, multiplier: 0.08).isActive = true
    period.widthAnchor.constraint(equalTo: comma.widthAnchor).isActive = true
    enter.widthAnchor.constraint(equalTo: symbol.widthAnchor).isActive = true
    space.setContentHuggingPriority(.defaultLow, for: .horizontal)

    for row in [row1, row2, row3, row4] {
      row.translatesAutoresizingMaskIntoConstraints = false
      row.heightAnchor.constraint(equalToConstant: 39).isActive = true
    }
    let keys = UIStackView(arrangedSubviews: [row1, row2, row3, row4])
    keys.axis = .vertical
    keys.spacing = 5
    keys.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(keys)
    NSLayoutConstraint.activate([
      keys.topAnchor.constraint(equalTo: controlsStack.bottomAnchor, constant: 5),
      keys.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
      keys.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
      keys.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -5),
    ])
    let preferredHeight = view.heightAnchor.constraint(
      equalToConstant: traitCollection.horizontalSizeClass == .regular ? 286 : 246)
    preferredHeight.priority = .defaultHigh
    preferredHeight.isActive = true
    refreshKeys()
  }

  private var selectedLanguage: String {
    languageOverride
      ?? KeyboardLayout.identifier(
        for: textDocumentProxy.documentInputMode?.primaryLanguage ?? textInputMode?.primaryLanguage)
  }
  private func cycleLanguage() {
    languageOverride = KeyboardLayout.next(after: selectedLanguage)
    refreshKeys()
  }
  private func makeLetters(_ count: Int) -> UIStackView {
    let stack = UIStackView()
    stack.axis = .horizontal
    stack.spacing = 3
    for _ in 0..<count {
      let key = UIButton(type: .system)
      key.accessibilityLabel = ""
      key.addAction(
        UIAction { [weak self, weak key] _ in
          guard let self else { return }
          guard let title = key?.currentTitle, !title.isEmpty else { return }
          self.insert(title)
          if self.shifted {
            self.shifted = false
            self.refreshKeys()
          }
        }, for: .touchUpInside)
      styleKey(key)
      stack.addArrangedSubview(key)
      key.widthAnchor.constraint(greaterThanOrEqualToConstant: 18).isActive = true
      letterButtons.append(key)
    }
    return stack
  }
  private func styleKey(_ button: UIButton, prominent: Bool = false) {
    button.titleLabel?.font = .systemFont(ofSize: prominent ? 15 : 17, weight: .regular)
    button.backgroundColor = prominent ? .tertiarySystemFill : .systemBackground
    button.layer.cornerRadius = 5
    button.layer.shadowColor = UIColor.black.cgColor
    button.layer.shadowOpacity = 0.12
    button.layer.shadowRadius = 0.5
    button.layer.shadowOffset = CGSize(width: 0, height: 1)
    button.setTitleColor(.label, for: .normal)
  }
  private func refreshKeys() {
    let mode: KeyboardLayout.Mode = emojiMode ? .emoji : symbols ? .symbols : .letters
    let map = KeyboardLayout.keyTitles(language: selectedLanguage, mode: mode)
    for (index, key) in letterButtons.enumerated() {
      let value = index < map.count ? map[index] : ""
      let title = shifted && !symbols && !emojiMode ? value.uppercased() : value
      key.setTitle(title.isEmpty ? nil : title, for: .normal)
      key.isHidden = value.isEmpty
      key.accessibilityLabel = value.isEmpty ? nil : emojiMode ? "Emoji \(value)" : title
    }
    symbol.setTitle(symbols ? "ABC" : "123", for: .normal)
    languageButton.setTitle(selectedLanguage.uppercased(), for: .normal)
    languageButton.accessibilityValue = selectedLanguage
    shift.alpha = symbols ? 0.45 : 1
  }
  private func insert(_ text: String) {
    undoDocument = textDocumentProxy.documentIdentifier
    let before = textDocumentProxy.documentContextBeforeInput
    let after = textDocumentProxy.documentContextAfterInput
    if text == " ",
      let previous = textDocumentProxy.documentContextBeforeInput?.reversed().first(where: {
        !$0.isWhitespace
      }), ".!?…".contains(previous)
    {
      shifted = true
      refreshKeys()
    }
    textDocumentProxy.insertText(text)
    undoState.record(inserted: text, beforeContext: before, afterContext: after)
  }
  private func insertPunctuation(_ mark: String) {
    undoDocument = textDocumentProxy.documentIdentifier
    let before = textDocumentProxy.documentContextBeforeInput
    let after = textDocumentProxy.documentContextAfterInput
    let change = KeyboardText.punctuation(mark, before: before)
    let restore = String(before?.suffix(change.remove) ?? "")
    for _ in 0..<change.remove { textDocumentProxy.deleteBackward() }
    textDocumentProxy.insertText(change.insert)
    undoState.record(
      inserted: change.insert, restore: restore, beforeContext: before,
      afterContext: after, replacingTrailing: change.remove)
    shifted = [".", "?", "!"].contains(mark)
    refreshKeys()
  }
  private func insertDictation(_ text: String) {
    undoDocument = textDocumentProxy.documentIdentifier
    let before = textDocumentProxy.documentContextBeforeInput
    let after = textDocumentProxy.documentContextAfterInput
    let value = KeyboardText.dictation(text, before: before)
    textDocumentProxy.insertText(value)
    undoState.record(inserted: value, beforeContext: before, afterContext: after)
  }
  private func undoLastInput() {
    guard !undoState.isEmpty else { return }
    guard undoDocument == textDocumentProxy.documentIdentifier,
      textDocumentProxy.selectedText?.isEmpty != false,
      let change = undoState.take(
      before: textDocumentProxy.documentContextBeforeInput,
      after: textDocumentProxy.documentContextAfterInput)
    else {
      undoState.clear()
      status.text = "Undo unavailable because the cursor moved."
      return
    }
    for _ in 0..<change.deleteCount { textDocumentProxy.deleteBackward() }
    if !change.restore.isEmpty { textDocumentProxy.insertText(change.restore) }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    refreshKeys()
    poll?.cancel()
    poll = Task { [weak self] in
      while !Task.isCancelled {
        self?.refresh()
        try? await Task.sleep(for: .milliseconds(250))
      }
    }
  }
  override func viewWillDisappear(_ animated: Bool) {
    poll?.cancel()
    undoState.clear()
    undoDocument = nil
    current = nil
    preview.text = nil
    super.viewWillDisappear(animated)
  }
  override func textDidChange(_ textInput: UITextInput?) {
    super.textDidChange(textInput)
    refreshKeys()
  }
  private func refresh() {
    current = hasFullAccess ? Bridge.read() : nil
    action.isEnabled = false
    cancel.isHidden = true
    preview.isHidden = true
    switch current?.action {
    case .recording:
      let draft = current.flatMap { Bridge.readPreview($0.id) }
      status.text = draft?.isEmpty == false ? "Listening · live words" : "Listening · speak now"
      preview.text = draft
      preview.isHidden = draft?.isEmpty != false
      action.setTitle("Finish", for: .normal)
      action.isEnabled = true
      cancel.isHidden = false
    case .stop:
      status.text = "Stopping…"
      action.setTitle("Please wait", for: .normal)
    case .waiting:
      status.text = "Transcribing…"
      action.setTitle("Please wait", for: .normal)
    case .deliver:
      status.text = "Ready to insert"
      preview.text = current?.text
      preview.isHidden = false
      action.setTitle("Insert", for: .normal)
      action.isEnabled = true
    case .failed:
      status.text = current?.text ?? "Dictation failed. Open Yapperly to try again."
      action.setTitle("Open Yapperly", for: .normal)
      action.isEnabled = true
    default:
      status.text =
        hasFullAccess
        ? "Open Yapperly → Keyboard guide → Start keyboard recording."
        : "Enable Allow Full Access in Settings, then open Yapperly to start dictation."
      action.setTitle("Open Yapperly", for: .normal)
      action.isEnabled = hasFullAccess
    }
  }
  @objc private func tap() {
    guard let current else {
      if !hasFullAccess { return }
      openYapperly()
      return
    }
    guard let fresh = Bridge.read(), fresh.id == current.id, fresh.action == current.action else {
      refresh()
      return
    }
    switch current.action {
    case .recording:
      do { try Bridge.send(Handoff(id: current.id, action: .stop)) } catch {
        status.text = "Couldn’t finish. Tap again or cancel."
      }
    case .deliver:
      guard let delivery = Bridge.claimDelivery(current.id) else {
        refresh()
        return
      }
      insertDictation(delivery.text)
      refresh()
    case .failed:
      Bridge.clear()
      openYapperly()
    default: break
    }
  }
  private func openYapperly() {
    guard let url = URL(string: "yapperly://keyboard") else { return }
    extensionContext?.open(url) { [weak self] opened in
      Task { @MainActor in
        guard !opened else { return }
        self?.status.text = "Open Yapperly → Keyboard guide → Start keyboard recording."
      }
    }
  }
  private func cancelRecording() {
    guard let current, current.action == .recording,
      let fresh = Bridge.read(), fresh.id == current.id, fresh.action == .recording
    else {
      refresh()
      return
    }
    do { try Bridge.send(Handoff(id: current.id, action: .cancel)) } catch {
      status.text = "Couldn’t cancel. Try again."
    }
    refresh()
  }
}
