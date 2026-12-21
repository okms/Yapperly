import UIKit
import YapperCore
import os

@MainActor final class KeyboardController: UIInputViewController {
  private struct ActionAppearance: Equatable {
    let title: String
    let symbol: String
    let cancellable: Bool
  }

  /// Maximum live preview height; the preview shows only whole lines within it.
  private static let previewMaxHeight: CGFloat = 52
  private let action = UIButton(type: .system)
  /// Second finish button, shown only while listening with translation shared by the app.
  private let translateAction = UIButton(type: .system)
  private let actionRow = UIStackView()
  private var translateTarget: TranslationTarget?
  private var translateWidth: NSLayoutConstraint?
  /// Swaps the last translated insertion with the spoken wording, back and forth.
  private let revertChip = UIButton(type: .system)
  private let revertRow = UIView()
  private var revert: KeyboardRevert?
  private var revertTarget: TranslationTarget?
  /// Stores a recently undone plain dictation so the user can tap "Restore dictation" in the same document.
  private var undoneInsertion: (document: UUID, text: String)?
  /// Whether the translation, rather than the spoken wording, is in the document now.
  private var showsTranslation = true
  /// Press-and-hold state machine for the Dictate button.
  private var holdDictation = KeyboardHoldDictation()
  private var holdDictationTask: Task<Void, Never>?
  private var activeHoldSession: UUID?
  /// Active writing preset ID snapshotted at take start so mid-take changes don't shift cleanup.
  private var activePresetID: UUID?
  /// True while `request` is already running in-keyboard cleanup, so `hold()` does not clean twice.
  private var cleaning = false
  /// Neutral outcome of the last take. Unlike `message`, it does not ask for a retry.
  private var note: String?
  private let cancel = UIButton(type: .system)
  private let status = UILabel()
  private var preview: UITextView?
  private var previewHeightConstraint: NSLayoutConstraint?
  private let meter = KeyboardWaveform()
  private let header = UIStackView()
  private let body = UIStackView()
  private let stage = UIView()
  private let stageStack = UIStackView()
  private let model = ModelBadgeButton()
  private let keyRow = KeyboardKeyRow()
  private var actionAppearance: ActionAppearance?
  private var trackpadOverlay: UIView?
  private var trackpadActive = false
  private var choicesView: UIScrollView?
  private var rows: UIStackView?
  private var isPickerVisible: Bool { choicesView?.isHidden == false }
  private var pickerRevision: UUID?
  private var displayedRevision: UUID?
  private var handoffObserver: Bridge.HandoffObserver?
  private var poll: Task<Void, Never>?
  private var fastPolling = false
  private var work: Task<Void, Never>?
  /// The provider request of the current take. It can outlive this keyboard view, see `hold`.
  private var request: Task<String, Error>?
  /// Transcribes the stored audio again. Nil for a streamed take, whose audio is not kept.
  private var transcribe: (@Sendable () async throws -> String)?
  /// What was said, while its translation runs.
  private var spoken: String?
  /// Everything a live provider has returned so far, in case the final answer never arrives.
  private var liveText = ""
  private var holding = false
  private let wake = ScreenWake()
  private var stopCapture: (() -> Void)?
  private var take = KeyboardTake()
  private var takeContext: CursorContext?
  private var batchFilter = PauseFilter()
  private var current: Handoff?
  private var message: String?
  private var provider: KeyboardProvider?
  private var revision: UUID?
  private var liveInput: AsyncThrowingStream<Data, Error>.Continuation?
  private var deadline: Task<Void, Never>?
  private var lastDocumentID: UUID?
  /// Stage instants of the current take, logged as milliseconds when its text is inserted.
  private var waterfall: DictationWaterfall?
  /// When this controller began loading, for the one open-to-ready log line.
  private var loadStarted: ContinuousClock.Instant?
  private static let timingLog = Logger(subsystem: "org.yapperly.keyboard", category: "timing")
  /// The app is recording or finishing a handoff, so the host text must not change underneath it.
  private var isHostBusy: Bool {
    guard let action = current?.action else { return false }
    return action == .recording || action == .stop || action == .waiting || action == .cancel
  }

  override func viewDidLoad() {
    loadStarted = .now
    super.viewDidLoad()
    let globe = UIButton(type: .system)
    globe.setImage(UIImage(systemName: "globe"), for: .normal)
    globe.accessibilityLabel = "Switch keyboard"
    globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
    cancel.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
    cancel.accessibilityLabel = "Cancel dictation"
    cancel.addTarget(self, action: #selector(discard), for: .touchUpInside)
    model.addTarget(self, action: #selector(toggleChoices), for: .touchUpInside)
    let modelContainer = UIView()
    model.translatesAutoresizingMaskIntoConstraints = false
    modelContainer.addSubview(model)
    header.addArrangedSubview(globe)
    header.addArrangedSubview(modelContainer)
    header.addArrangedSubview(cancel)
    header.axis = .horizontal
    header.alignment = .center
    header.spacing = 6

    status.textAlignment = .center
    status.numberOfLines = 2
    status.font = .preferredFont(forTextStyle: .footnote)
    status.adjustsFontForContentSizeCategory = true
    status.adjustsFontSizeToFitWidth = true
    status.minimumScaleFactor = 0.78
    status.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    meter.isHidden = true
    meter.isOpaque = false
    meter.isUserInteractionEnabled = false
    meter.accessibilityIdentifier = "inputWaveform"
    stageStack.axis = .vertical
    stageStack.spacing = 4
    stageStack.addArrangedSubview(status)
    stageStack.addArrangedSubview(revertRow)
    stageStack.addArrangedSubview(meter)
    var chip = UIButton.Configuration.gray()
    chip.imagePadding = 6
    chip.cornerStyle = .capsule
    chip.buttonSize = .small
    chip.baseForegroundColor = .label
    chip.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
    revertChip.configuration = chip
    revertChip.accessibilityIdentifier = "voiceOriginal"
    updateRevertChip()
    revertChip.maximumContentSizeCategory = .extraExtraLarge
    revertChip.addTarget(self, action: #selector(swapTranslation), for: .touchUpInside)
    revertChip.translatesAutoresizingMaskIntoConstraints = false
    revertRow.addSubview(revertChip)
    revertRow.isHidden = true
    stageStack.translatesAutoresizingMaskIntoConstraints = false
    stage.addSubview(stageStack)

    action.addTarget(self, action: #selector(actionTouchDown), for: .touchDown)
    action.addTarget(self, action: #selector(actionTouchUpInside), for: .touchUpInside)
    action.addTarget(self, action: #selector(actionTouchUpOutside), for: .touchUpOutside)
    action.addTarget(self, action: #selector(actionTouchCancel), for: .touchCancel)
    action.accessibilityIdentifier = "voiceAction"
    action.maximumContentSizeCategory = .extraExtraLarge
    action.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    translateAction.addTarget(self, action: #selector(tapTranslate), for: .touchUpInside)
    translateAction.accessibilityIdentifier = "voiceTranslate"
    translateAction.maximumContentSizeCategory = .extraExtraLarge
    translateAction.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    actionRow.axis = .horizontal
    actionRow.spacing = 8
    actionRow.addArrangedSubview(action)

    keyRow.onInsertText = { [weak self] text in
      guard let self, self.canApplyEditingAction() else { return false }
      self.textDocumentProxy.insertText(text)
      self.forgetTranslation()
      return true
    }
    keyRow.onDeleteBackward = { [weak self] in
      guard let self, self.canApplyEditingAction() else { return false }
      self.textDocumentProxy.deleteBackward()
      self.forgetTranslation()
      return true
    }
    keyRow.onMoveCursor = { [weak self] offset in
      guard let self, self.canApplyEditingAction() else { return false }
      self.textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
      return true
    }
    keyRow.onTrackpadStateChanged = { [weak self] active in self?.setTrackpadActive(active) }
    keyRow.onSpacebarHoldDictateBegan = { [weak self] in
      self?.beginSpacebarHoldDictation() ?? false
    }
    keyRow.onSpacebarHoldDictateEnded = { [weak self] in
      self?.endSpacebarHoldDictation()
    }
    keyRow.documentIdentifier = { [weak self] in self?.currentDocumentID }

    body.axis = .vertical
    body.spacing = 8
    body.addArrangedSubview(stage)
    body.addArrangedSubview(actionRow)
    body.addArrangedSubview(keyRow)
    let stack = UIStackView(arrangedSubviews: [header, body])
    stack.axis = .vertical
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)

    let guide = view.safeAreaLayoutGuide
    let height = view.heightAnchor.constraint(equalToConstant: 256)
    height.priority = .defaultHigh
    let preferredWidth = stack.widthAnchor.constraint(equalTo: guide.widthAnchor, constant: -24)
    preferredWidth.priority = .defaultHigh
    let stageHeight = stage.heightAnchor.constraint(equalToConstant: 80)
    stageHeight.priority = .defaultHigh
    let meterHeight = meter.heightAnchor.constraint(equalToConstant: 24)
    meterHeight.priority = UILayoutPriority(999)
    let actionHeight = action.heightAnchor.constraint(equalToConstant: 58)
    actionHeight.priority = .defaultHigh
    // Active only while the button is in the row, so an idle row is a single full-width button.
    translateWidth = translateAction.widthAnchor.constraint(equalTo: actionRow.widthAnchor, multiplier: 0.38)
    NSLayoutConstraint.activate([
      height,
      stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
      stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
      stack.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
      stack.widthAnchor.constraint(lessThanOrEqualToConstant: 600),
      preferredWidth,
      stack.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 12),
      stack.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor, constant: -12),
      header.heightAnchor.constraint(equalToConstant: 36),
      globe.widthAnchor.constraint(equalToConstant: 36),
      globe.heightAnchor.constraint(equalToConstant: 36),
      cancel.widthAnchor.constraint(equalToConstant: 36),
      cancel.heightAnchor.constraint(equalToConstant: 36),
      model.topAnchor.constraint(equalTo: modelContainer.topAnchor),
      model.bottomAnchor.constraint(equalTo: modelContainer.bottomAnchor),
      model.centerXAnchor.constraint(equalTo: modelContainer.centerXAnchor),
      model.leadingAnchor.constraint(greaterThanOrEqualTo: modelContainer.leadingAnchor),
      model.trailingAnchor.constraint(lessThanOrEqualTo: modelContainer.trailingAnchor),
      stageHeight,
      stageStack.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
      stageStack.topAnchor.constraint(greaterThanOrEqualTo: stage.topAnchor),
      stageStack.bottomAnchor.constraint(lessThanOrEqualTo: stage.bottomAnchor),
      stageStack.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
      stageStack.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
      meterHeight,
      actionHeight,
      revertChip.topAnchor.constraint(equalTo: revertRow.topAnchor),
      revertChip.bottomAnchor.constraint(equalTo: revertRow.bottomAnchor),
      revertChip.centerXAnchor.constraint(equalTo: revertRow.centerXAnchor),
      revertChip.leadingAnchor.constraint(greaterThanOrEqualTo: revertRow.leadingAnchor),
      revertChip.trailingAnchor.constraint(lessThanOrEqualTo: revertRow.trailingAnchor),
      action.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
      keyRow.heightAnchor.constraint(equalToConstant: 44)
    ])
  }

  override func textDidChange(_ textInput: (any UITextInput)?) {
    super.textDidChange(textInput)
    syncDocument()
    updateReturnKey()
    if take.id != nil { refresh() }
  }

  private func updateReturnKey() {
    keyRow.updateReturnKey(textDocumentProxy.returnKeyType ?? .default)
  }

  // UIKit can return nil during textDidChange despite the nonoptional Swift declaration.
  // Read the public Objective-C getter before bridging, so a missing NSUUID cannot trap.
  private var currentDocumentID: UUID? {
    let value = textDocumentProxy.perform(#selector(getter: UITextDocumentProxy.documentIdentifier))
    return value?.takeUnretainedValue() as? UUID
  }

  /// Cancels any in-flight key gesture when the host switches to another text document.
  private func syncDocument() {
    let document = currentDocumentID
    guard lastDocumentID != document else { return }
    lastDocumentID = document
    cancelHoldDictation()
    keyRow.cancelInteractions()
    revert = nil
    undoneInsertion = nil
    note = nil
  }

  /// An edit after a dictation insertion ends the offer to swap or undo it.
  private func forgetTranslation() {
    guard revert != nil || undoneInsertion != nil || note != nil else { return }
    revert = nil
    undoneInsertion = nil
    note = nil
    refresh()
  }

  private func updateEditingEnabled() {
    keyRow.setEditingEnabled(take.phase == .idle && !isHostBusy && !isPickerVisible)
  }

  /// Revalidates live state before an editing key mutates the host text.
  /// A handoff the app published between refresh ticks blocks the edit immediately; the
  /// file-existence check keeps idle editing free of JSON decoding.
  @discardableResult private func canApplyEditingAction() -> Bool {
    syncDocument()
    guard take.phase == .idle && !isPickerVisible else { return false }
    if hasFullAccess && Bridge.hasHandoffFile {
      current = Bridge.read()
      if isHostBusy {
        updateEditingEnabled()
        refresh()
        return false
      }
    } else if current != nil {
      current = nil
    }
    return !isHostBusy
  }

  private func ensureTrackpadOverlay() -> UIView {
    if let trackpadOverlay { return trackpadOverlay }
    let pill = UIView()
    pill.backgroundColor = .secondarySystemBackground.withAlphaComponent(0.92)
    pill.layer.cornerRadius = 17
    pill.layer.cornerCurve = .continuous
    pill.isUserInteractionEnabled = false
    pill.accessibilityElementsHidden = true
    pill.alpha = 0
    pill.translatesAutoresizingMaskIntoConstraints = false
    let label = UILabel()
    label.text = "\u{2190}  Move cursor  \u{2192}"
    label.font = UIFontMetrics(forTextStyle: .subheadline)
      .scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
    label.adjustsFontForContentSizeCategory = true
    label.maximumContentSizeCategory = .extraExtraLarge
    label.textColor = .label
    label.translatesAutoresizingMaskIntoConstraints = false
    pill.addSubview(label)
    view.addSubview(pill)
    // Centre over the stage + dictation button region.
    let region = UILayoutGuide()
    view.addLayoutGuide(region)
    NSLayoutConstraint.activate([
      region.topAnchor.constraint(equalTo: stage.topAnchor),
      region.bottomAnchor.constraint(equalTo: actionRow.bottomAnchor),
      label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 8),
      label.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -8),
      label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 16),
      label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -16),
      pill.heightAnchor.constraint(greaterThanOrEqualToConstant: 34),
      pill.centerXAnchor.constraint(equalTo: body.centerXAnchor),
      pill.centerYAnchor.constraint(equalTo: region.centerYAnchor)
    ])
    trackpadOverlay = pill
    return pill
  }

  private func setTrackpadActive(_ active: Bool, animated: Bool = true) {
    guard trackpadActive != active else { return }
    trackpadActive = active
    let overlay = active ? ensureTrackpadOverlay() : trackpadOverlay
    let changes = { [self] in
      let dimmed: CGFloat = active ? 0.18 : 1
      header.alpha = dimmed
      stage.alpha = dimmed
      actionRow.alpha = dimmed
      keyRow.setTrackpadDimming(active)
      overlay?.alpha = active ? 1 : 0
    }
    if animated {
      UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
        animations: changes)
    } else {
      changes()
    }
  }

  private func ensurePreview() -> UITextView {
    if let preview { return preview }
    let view = UITextView()
    view.isEditable = false
    view.isSelectable = false
    view.isUserInteractionEnabled = false
    view.autocorrectionType = .no
    view.spellCheckingType = .no
    view.smartQuotesType = .no
    view.smartDashesType = .no
    if #available(iOS 18.0, *) {
      view.writingToolsBehavior = .none
    }
    view.backgroundColor = .clear
    view.textColor = .label
    view.font = .preferredFont(forTextStyle: .subheadline)
    view.adjustsFontForContentSizeCategory = true
    view.maximumContentSizeCategory = .extraExtraLarge
    view.textContainerInset = .zero
    view.textContainer.lineFragmentPadding = 0
    view.showsVerticalScrollIndicator = false
    view.showsHorizontalScrollIndicator = false
    view.clipsToBounds = true
    Self.disableScrollEdgeEffects(view)
    view.accessibilityIdentifier = "livePreview"
    view.accessibilityLabel = "Live transcription"
    view.isHidden = true
    stageStack.insertArrangedSubview(view, at: 1)
    // Below the stack view's required hiding constraint, so hiding the preview never conflicts.
    let heightConstraint = view.heightAnchor.constraint(equalToConstant: Self.previewHeight(for: view.font))
    heightConstraint.priority = .defaultHigh
    heightConstraint.isActive = true
    previewHeightConstraint = heightConstraint
    preview = view
    return view
  }

  /// A whole number of lines (two or three) that fits in `previewMaxHeight`, so a scrolled
  /// preview never shows a half-clipped top line.
  private static func previewHeight(for font: UIFont?) -> CGFloat {
    let lineHeight = font?.lineHeight ?? 20
    let lines = max(2, min(3, Int(floor(previewMaxHeight / lineHeight))))
    return ceil(CGFloat(lines) * lineHeight)
  }

  /// iOS 26 adds Liquid Glass blur at scrolled edges and automatic insets; the keyboard's
  /// compact scroll views show neither.
  private static func disableScrollEdgeEffects(_ scrollView: UIScrollView) {
    scrollView.contentInsetAdjustmentBehavior = .never
    if #available(iOS 26.0, *) {
      scrollView.topEdgeEffect.isHidden = true
      scrollView.bottomEdgeEffect.isHidden = true
      scrollView.leftEdgeEffect.isHidden = true
      scrollView.rightEdgeEffect.isHidden = true
    }
  }

  private func ensureChoicesView() -> (UIScrollView, UIStackView) {
    if let choicesView, let rows { return (choicesView, rows) }
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.isHidden = true
    Self.disableScrollEdgeEffects(scroll)
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)
    view.addSubview(scroll)
    let content = scroll.contentLayoutGuide
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: body.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: body.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: body.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: body.trailingAnchor),
      stack.topAnchor.constraint(equalTo: content.topAnchor),
      stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
    ])
    choicesView = scroll
    rows = stack
    return (scroll, stack)
  }

  private func displayPreview(_ text: String) {
    if text.isEmpty {
      if let preview {
        if !preview.isHidden { preview.isHidden = true }
        if !preview.text.isEmpty {
          preview.text = ""
          preview.accessibilityValue = ""
        }
      }
      if status.isHidden { status.isHidden = false }
      return
    }
    let preview = ensurePreview()
    if preview.isHidden { preview.isHidden = false }
    if !status.isHidden { status.isHidden = true }
    guard preview.text != text else { return }
    preview.text = text
    preview.accessibilityValue = text
    let height = Self.previewHeight(for: preview.font)
    if previewHeightConstraint?.constant != height { previewHeightConstraint?.constant = height }
    preview.layoutIfNeeded()
    // Scroll to a whole-line boundary: the bounds hold an exact number of lines, so the
    // first and last visible lines are both complete.
    let overflow = preview.contentSize.height - preview.bounds.height
    var offset: CGFloat = 0
    if overflow > 0.5 {
      let line = preview.font?.lineHeight ?? 20
      offset = ceil(overflow / line - 0.01) * line
    }
    preview.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
  }

  private func setPickerVisible(_ visible: Bool) {
    guard visible || choicesView != nil || body.alpha != 1 else {
      pickerRevision = nil
      return
    }
    if visible {
      keyRow.cancelInteractions()
      keyRow.setEditingEnabled(false)
      ensureChoicesView().0.isHidden = false
    } else {
      choicesView?.isHidden = true
    }
    body.alpha = visible ? 0 : 1
    body.accessibilityElementsHidden = visible
    body.isUserInteractionEnabled = !visible
    if !visible {
      pickerRevision = nil
      updateEditingEnabled()
    }
  }

  private func updateModel(_ choice: KeyboardChoice?, presetName: String?, canSwitch: Bool) {
    if pickerRevision != nil && (!canSwitch || pickerRevision != displayedRevision) { setPickerVisible(false) }
    model.configure(
      choice: choice, presetName: presetName, canSwitch: canSwitch, pickerOpen: isPickerVisible)
  }

  @objc private func toggleChoices() {
    guard !isPickerVisible else {
      setPickerVisible(false)
      refresh()
      return
    }
    guard hasFullAccess, take.id == nil, Bridge.read() == nil,
      let menu = Bridge.keyboardMenu, displayedRevision == menu.revision else { refresh(); return }
    let revision = menu.revision
    let choices = menu.choices
    let presets = menu.presets
    guard choices.count > 1 || !presets.isEmpty else { refresh(); return }
    let (choicesView, rows) = ensureChoicesView()
    pickerRevision = revision
    for row in rows.arrangedSubviews { row.removeFromSuperview() }
    if choices.count > 1 {
      for choice in choices {
        let row = ModelChoiceRow(choice: choice, selected: choice.route == menu.route)
        row.addAction(UIAction { [weak self] _ in
          guard let self, self.pickerRevision == revision else { return }
          self.setPickerVisible(false)
          guard self.hasFullAccess, self.take.id == nil, Bridge.read() == nil else { self.refresh(); return }
          do {
            try Bridge.selectKeyboard(choice.route, revision: revision)
            self.message = nil
          } catch { self.message = KeyboardNotice.setup.errorDescription }
          self.refresh()
        }, for: .touchUpInside)
        rows.addArrangedSubview(row)
      }
    }
    if !presets.isEmpty {
      let headerLabel = UILabel()
      headerLabel.text = "Writing preset"
      headerLabel.font = .preferredFont(forTextStyle: .caption1)
      headerLabel.adjustsFontForContentSizeCategory = true
      headerLabel.textColor = .secondaryLabel
      rows.addArrangedSubview(headerLabel)
      let hasCleaner = menu.cleans
      let defaultRow = PresetChoiceRow(
        name: "Default",
        subtitle: hasCleaner ? "Uses default cleanup instructions" : "Standard dictation",
        selected: menu.selectedPresetID == nil,
        identifier: "default")
      defaultRow.addAction(UIAction { [weak self] _ in
        guard let self, self.pickerRevision == revision else { return }
        self.setPickerVisible(false)
        guard self.hasFullAccess, self.take.id == nil, Bridge.read() == nil else { self.refresh(); return }
        do {
          try Bridge.selectKeyboardPreset(nil, revision: revision)
          self.message = nil
        } catch { self.message = KeyboardNotice.setup.errorDescription }
        self.refresh()
      }, for: .touchUpInside)
      rows.addArrangedSubview(defaultRow)
      for preset in presets {
        let presetSubtitle: String =
          if preset.skipsCleanup {
            "Raw transcript (skips cleanup)"
          } else if hasCleaner {
            "Custom cleanup preset"
          } else {
            "Cleanup is off in Settings"
          }
        let row = PresetChoiceRow(
          name: preset.name,
          subtitle: presetSubtitle,
          selected: menu.selectedPresetID == preset.id,
          identifier: preset.id.uuidString)
        row.addAction(UIAction { [weak self] _ in
          guard let self, self.pickerRevision == revision else { return }
          self.setPickerVisible(false)
          guard self.hasFullAccess, self.take.id == nil, Bridge.read() == nil else { self.refresh(); return }
          do {
            try Bridge.selectKeyboardPreset(preset.id, revision: revision)
            self.message = nil
          } catch { self.message = KeyboardNotice.setup.errorDescription }
          self.refresh()
        }, for: .touchUpInside)
        rows.addArrangedSubview(row)
      }
    }
    choicesView.setContentOffset(.zero, animated: false)
    setPickerVisible(true)
    refresh()
  }

  private func startPoll() {
    poll?.cancel()
    fastPolling = current != nil || take.id != nil
    poll = Task { [weak self] in
      while !Task.isCancelled {
        let active = self.map { $0.current != nil || $0.take.id != nil } ?? false
        self?.fastPolling = active
        try? await Task.sleep(for: .milliseconds(active ? 400 : 1500))
        guard !Task.isCancelled else { break }
        self?.refresh()
      }
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    if hasFullAccess { message = HeldTake.current == nil ? Bridge.keyboardNotice?.errorDescription : nil }
    HeldTake.changed = { [weak self] in self?.heldChanged() }
    HeldTake.current?.resume()
    handoffObserver = Bridge.HandoffObserver { [weak self] in
      guard let self else { return }
      Task { @MainActor in
        self.refresh()
      }
    }
    syncDocument()
    refresh()
    startPoll()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    // Once per controller: load to on screen, and process start to on screen. Numbers only.
    guard let started = loadStarted else { return }
    loadStarted = nil
    let process = ProcessLaunch.elapsed().map { "\(DictationTimings.milliseconds($0))ms" } ?? "none"
    Self.timingLog.notice(
      "open load=\(DictationTimings.milliseconds(started.duration(to: .now)))ms process=\(process, privacy: .public)")
  }

  override func viewWillDisappear(_ animated: Bool) {
    cancelHoldDictation()
    setTrackpadActive(false, animated: false)
    keyRow.cancelInteractions()
    poll?.cancel()
    poll = nil
    fastPolling = false
    handoffObserver = nil
    // A lock or a dismissal must not cost the user what they said.
    if take.id != nil, !hold(), take.id != nil { reset(hasFullAccess ? Bridge.keyboardNotice : nil) }
    wake.set(false, behind: actionRow)
    HeldTake.changed = nil
    revert = nil
    undoneInsertion = nil
    note = nil
    current = nil
    setPickerVisible(false)
    status.text = nil
    displayPreview("")
    super.viewWillDisappear(animated)
  }

  private func show(_ title: String, _ symbol: String, _ detail: String,
                    enabled: Bool = true, cancellable: Bool = false, dismissible: Bool = false) {
    if status.text != detail { status.text = detail }
    let showCancel = cancellable || dismissible
    let cancelLabel = dismissible ? "Dismiss keyboard status" : "Cancel dictation"
    if cancel.accessibilityLabel != cancelLabel { cancel.accessibilityLabel = cancelLabel }
    let cancelAlpha: CGFloat = showCancel ? 1 : 0
    if cancel.alpha != cancelAlpha { cancel.alpha = cancelAlpha }
    if cancel.isEnabled != showCancel { cancel.isEnabled = showCancel }
    if action.isEnabled != enabled { action.isEnabled = enabled }
    let timer = take.phase == .listening ? String(format: "%d:%02d", take.seconds / 60, take.seconds % 60) : nil
    let appearance = ActionAppearance(title: title, symbol: symbol, cancellable: cancellable)
    if appearance == actionAppearance, var currentConfig = action.configuration {
      if currentConfig.subtitle == timer { return }
      currentConfig.subtitle = timer
      action.configuration = currentConfig
      return
    }
    actionAppearance = appearance
    var config = UIButton.Configuration.filled()
    config.title = title
    config.subtitle = timer
    config.titleAlignment = .center
    config.titlePadding = 1
    config.image = UIImage(systemName: symbol)
    config.imagePadding = 10
    config.cornerStyle = .large
    config.buttonSize = .large
    config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)
    config.baseBackgroundColor = cancellable ? .systemRed : .systemIndigo
    config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var attributes = attributes
      attributes.font = UIFontMetrics(forTextStyle: .headline)
        .scaledFont(for: .systemFont(ofSize: 17, weight: .semibold))
      return attributes
    }
    config.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var attributes = attributes
      attributes.font = UIFontMetrics(forTextStyle: .footnote)
        .scaledFont(for: .monospacedDigitSystemFont(ofSize: 13, weight: .medium))
      return attributes
    }
    action.configuration = config
  }

  private func refresh() {
    syncDocument()
    updateReturnKey()
    let access = hasFullAccess
    current = access ? Bridge.read() : nil
    if access, take.phase == .idle, !holding, viewIfLoaded?.window != nil,
      let job = current, job.action == .deliver,
      Bridge.autoInsertHandoff, currentDocumentID != nil,
      textDocumentProxy.isSecureTextEntry != true,
      !Self.holdsSensitiveText(textDocumentProxy.textContentType ?? nil),
      let delivery = Bridge.claimDelivery(job.id)
    {
      current = nil
      insertWithUndo(delivery.text, note: "Inserted from Yapperly")
    }
    let menu = access && current == nil ? Bridge.keyboardMenu : nil
    displayedRevision = menu?.revision
    if take.id != nil, !holding {
      if !access || revision != displayedRevision || current != nil {
        reset(.destination)
      } else if take.document != currentDocumentID, !hold(), take.id != nil {
        // Nothing was captured yet, so there is nothing to keep.
        reset(.destination)
      }
    }
    wake.set(take.id != nil, behind: actionRow)
    let active = current != nil || take.id != nil
    if active && !fastPolling && poll != nil { startPoll() }
    let choices = menu?.choices ?? []
    let presets = menu?.presets ?? []
    let selected = provider?.choice ?? choices.first { $0.route == menu?.route }
    let route = selected?.route
    updateModel(
      selected, presetName: menu?.selectedPreset?.name,
      canSwitch: take.id == nil && (choices.count > 1 || !presets.isEmpty))
    keyRow.spacebarHoldMode =
      (access && Bridge.holdSpacebarToDictate) ? .holdToDictate : .cursorTrackpad
    updateEditingEnabled()
    displayPreview(take.previewText)
    let translating = take.phase == .translating
    if let preview, preview.alpha != (translating ? 0.45 : 1) { preview.alpha = translating ? 0.45 : 1 }
    let offered = access && take.phase == .listening ? menu?.translation : nil
    showTranslate(offered)
    if current != nil {
      revert = nil
      undoneInsertion = nil
      note = nil
    }
    let restorable =
      access && take.phase == .idle && message == nil && (revert != nil || undoneInsertion != nil)
    if revertRow.isHidden == restorable { revertRow.isHidden = !restorable }
    if restorable { updateRevertChip() }
    guard access else {
      show("Dictate", "mic.fill", "Turn on Allow Full Access for Yapperly in Settings.", enabled: false)
      return
    }
    switch take.phase {
    case .starting:
      // Keep the Dictate button enabled while its press-and-hold touch is still active so UIKit
      // delivers touchUp/touchCancel instead of aborting the hold session mid-start.
      let holdingAction = activeHoldSession != nil && activeHoldSession == take.id && holdDictation.phase == .held
      show("Starting…", "mic", "Wait for the microphone", enabled: holdingAction, cancellable: true)
      return
    case .listening:
      show(offered == nil ? "Finish and insert" : "Finish", "stop.fill",
        route?.isLive == true ? "Listening · Waiting for live text…" : "Listening", cancellable: true)
      return
    case .transcribing:
      show("Transcribing…", "waveform", provider?.options.route.provider ?? "Transcribing", enabled: false, cancellable: true)
      return
    case .translating:
      show("Translating…", "translate", "Translating…", enabled: false, cancellable: true)
      return
    case .idle: break
    }
    if let job = current {
      switch job.action {
      case .recording:
        show("Finish", "stop.fill", Bridge.readPreview(job.id) ?? "Listening in Yapperly", cancellable: true)
      case .stop, .waiting, .cancel:
        show("Please wait", "waveform", job.action == .cancel ? "Cancelling…" : "Finishing…", enabled: false)
      case .deliver:
        show("Insert", "text.cursor", job.text, cancellable: true)
      case .failed:
        show("Dismiss", "xmark", job.text)
      }
    } else if let offer = heldOffer() {
      switch offer {
      case .working:
        show("Transcribing…", "waveform", "Finishing the take that was interrupted", enabled: false, dismissible: true)
      case .insert(let text):
        show("Insert", "text.cursor", text, dismissible: true)
      case .copy(let text):
        show("Copy", "doc.on.doc", text, dismissible: true)
      case .retry:
        show("Try again", "arrow.clockwise", "The interrupted take was not transcribed.", dismissible: true)
      }
    } else if #available(iOS 26.0, *) {
      let detail = route.map { route in
        route.isLocal ? "Transcribes on this device" : (route.isLive ? "Streams as you speak" : "Sends when you finish")
      }
      show(message == nil ? "Dictate" : "Try again", "mic.fill",
        message ?? note ?? detail ?? "Open Yapperly to set up your provider.",
        dismissible: message != nil || note != nil)
    } else {
      show("Dictate", "mic.fill", "Run Toggle Yapperly Dictation in Shortcuts or start in Yapperly.", enabled: false)
    }
  }

  // MARK: - Hold-to-dictate & Tap actions

  private func cancelHoldDictation() {
    holdDictationTask?.cancel()
    holdDictationTask = nil
    holdDictation.cancel()
    activeHoldSession = nil
  }

  private func finishOrResetHoldSession() {
    guard let id = activeHoldSession else { return }
    activeHoldSession = nil
    guard take.id == id else { return }
    if #available(iOS 26.0, *), take.phase == .listening {
      finish(id)
    } else if take.phase == .starting {
      reset()
    }
    refresh()
  }

  private func beginSpacebarHoldDictation() -> Bool {
    guard #available(iOS 26.0, *), hasFullAccess, !isPickerVisible,
      take.id == nil, current == nil, heldOffer() == nil
    else { return false }
    start()
    activeHoldSession = take.id
    refresh()
    return take.id != nil
  }

  private func endSpacebarHoldDictation() {
    finishOrResetHoldSession()
  }

  @objc private func actionTouchDown() {
    holdDictationTask?.cancel()
    holdDictationTask = nil
    guard #available(iOS 26.0, *), hasFullAccess, !isPickerVisible,
      take.id == nil, current == nil, heldOffer() == nil
    else {
      holdDictation.cancel()
      return
    }
    holdDictation.pressDown()
    holdDictationTask = Task { [weak self] in
      do { try await Task.sleep(for: KeyboardHoldDictation.defaultThreshold) } catch { return }
      guard let self, self.holdDictation.holdTimerFired() else { return }
      self.start()
      self.activeHoldSession = self.take.id
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      self.refresh()
    }
  }

  @objc private func actionTouchUpInside() {
    holdDictationTask?.cancel()
    holdDictationTask = nil
    if holdDictation.phase == .idle {
      tap()
      return
    }
    switch holdDictation.release(inside: true) {
    case .finishHold:
      if activeHoldSession != nil {
        finishOrResetHoldSession()
      } else {
        tap()
      }
    case .tap:
      tap()
    case .none:
      break
    }
  }

  @objc private func actionTouchUpOutside() {
    holdDictationTask?.cancel()
    holdDictationTask = nil
    if holdDictation.release(inside: false) == .finishHold {
      finishOrResetHoldSession()
    }
  }

  @objc private func actionTouchCancel() {
    holdDictationTask?.cancel()
    holdDictationTask = nil
    let wasHeld = holdDictation.phase == .held
    holdDictation.cancel()
    if wasHeld {
      finishOrResetHoldSession()
    }
  }

  @objc private func tap() {
    guard hasFullAccess, !isPickerVisible else { refresh(); return }
    if let id = take.id {
      if #available(iOS 26.0, *), take.phase == .listening { finish(id) }
      return
    }
    if let job = current {
      guard let fresh = Bridge.read(), fresh.id == job.id, fresh.action == job.action else { refresh(); return }
      switch job.action {
      case .recording: send(.stop, job.id)
      case .deliver:
        if let delivery = Bridge.claimDelivery(job.id) { insertWithUndo(delivery.text) }
      case .failed: Bridge.clear()
      default: break
      }
    } else if let offer = heldOffer() {
      accept(offer)
    } else if #available(iOS 26.0, *) {
      start()
    }
    refresh()
  }

  /// The result of a take that outlived its keyboard or its field, if it is still worth offering.
  private func heldOffer() -> KeyboardSalvage.Offer? {
    guard let held = HeldTake.current else { return nil }
    guard let document = currentDocumentID else { return nil }
    if let offer = held.salvage.offer(in: document) { return offer }
    held.discard()
    return nil
  }

  /// Only a tap puts a held result anywhere: into the document it was spoken into, or onto the
  /// clipboard from any other field.
  private func accept(_ offer: KeyboardSalvage.Offer) {
    switch offer {
    case .working: break
    case .insert(let text):
      guard canApplyEditingAction() else { return }
      insertWithUndo(text)
      HeldTake.current?.discard()
    case .copy(let text):
      UIPasteboard.general.string = text
      HeldTake.current?.discard()
      note = "Copied. Paste it where it belongs."
    case .retry: HeldTake.current?.retry()
    }
  }

  private func heldChanged() {
    if HeldTake.current == nil, hasFullAccess { message = Bridge.keyboardNotice?.errorDescription }
    refresh()
  }

  @objc private func tapTranslate() {
    guard hasFullAccess, !isPickerVisible, let id = take.id else { refresh(); return }
    if #available(iOS 26.0, *), take.phase == .listening { finish(id, translate: true) }
  }

  private func showTranslate(_ target: TranslationTarget?) {
    let shown = translateAction.superview != nil
    if target == nil, shown {
      translateWidth?.isActive = false
      actionRow.removeArrangedSubview(translateAction)
      translateAction.removeFromSuperview()
    } else if target != nil, !shown {
      actionRow.addArrangedSubview(translateAction)
      translateAction.isHidden = false
      translateWidth?.isActive = true
    }
    guard let target, translateTarget != target else { return }
    translateTarget = target
    var config = UIButton.Configuration.filled()
    config.title = target.name
    config.titleLineBreakMode = .byTruncatingTail
    config.image = UIImage(systemName: "translate")
    config.imagePadding = 7
    config.cornerStyle = .large
    config.buttonSize = .large
    config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
    config.baseBackgroundColor = .systemIndigo
    config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var attributes = attributes
      attributes.font = UIFontMetrics(forTextStyle: .headline)
        .scaledFont(for: .systemFont(ofSize: 16, weight: .semibold))
      return attributes
    }
    translateAction.configuration = config
    translateAction.accessibilityLabel = "Finish and translate to \(target.name)"
  }

  /// The chip names the wording or undo action it will perform in the document.
  private func updateRevertChip() {
    let title: String
    let symbol: String
    let accessibility: String
    if let revert {
      if revert.isUndo {
        title = "Undo dictation"
        symbol = "arrow.uturn.backward"
        accessibility = "Undo last dictation insertion"
      } else {
        let language = revertTarget?.name ?? "Translation"
        title = showsTranslation ? "Original" : language
        symbol = showsTranslation ? "arrow.uturn.backward" : "arrow.uturn.forward"
        accessibility =
          showsTranslation ? "Restore the original wording" : "Restore the \(language) translation"
      }
    } else if undoneInsertion != nil {
      title = "Restore dictation"
      symbol = "arrow.uturn.forward"
      accessibility = "Restore the undone dictation"
    } else {
      return
    }
    guard var chip = revertChip.configuration else { return }
    if chip.title != title {
      chip.title = title
      chip.image = UIImage(systemName: symbol)
      revertChip.configuration = chip
    }
    revertChip.accessibilityLabel = accessibility
  }

  /// Swaps the translation and the spoken wording, or undoes/restores a plain dictation insertion
  /// while the text is provably intact in the same document.
  @objc private func swapTranslation() {
    guard take.phase == .idle, canApplyEditingAction() else { refresh(); return }
    guard let document = currentDocumentID else { return }
    let proxy = textDocumentProxy
    if let revert {
      if revert.isUndo {
        if let count = revert.deletions(
          document: document, before: proxy.documentContextBeforeInput)
        {
          for _ in 0..<count { proxy.deleteBackward() }
          undoneInsertion = (document: revert.document, text: revert.inserted)
          self.revert = nil
          updateRevertChip()
          note = "Dictation undone"
        } else {
          self.revert = nil
          undoneInsertion = nil
          note = "The text has changed."
        }
        refresh()
        return
      }
      if let count = revert.deletions(
        document: document, before: proxy.documentContextBeforeInput)
      {
        for _ in 0..<count { proxy.deleteBackward() }
        proxy.insertText(revert.original)
        self.revert = revert.swapped
        showsTranslation.toggle()
        updateRevertChip()
        note = showsTranslation
          ? "Translated to \(revertTarget?.name ?? "the chosen language")" : "Original wording restored"
      } else {
        self.revert = nil
        UIPasteboard.general.string = revert.original.trimmingCharacters(in: .whitespaces)
        note = "The text has changed. \(showsTranslation ? "Original" : "Translation") copied to the clipboard."
      }
      refresh()
      return
    }
    if let undone = undoneInsertion, undone.document == document {
      proxy.insertText(undone.text)
      revert = KeyboardRevert.undo(document: undone.document, inserted: undone.text)
      undoneInsertion = nil
      updateRevertChip()
      note = "Dictation restored"
    } else {
      undoneInsertion = nil
    }
    refresh()
  }

  private func insertWithUndo(_ text: String, note: String? = nil) {
    let document = currentDocumentID
    let before = textDocumentProxy.documentContextBeforeInput
    let inserted = KeyboardText.dictation(text, before: before)
    textDocumentProxy.insertText(inserted)
    revert = document.map { KeyboardRevert.undo(document: $0, inserted: inserted) }
    revertTarget = nil
    undoneInsertion = nil
    showsTranslation = false
    updateRevertChip()
    if let note { self.note = note }
  }

  private func send(_ command: Handoff.Action, _ id: UUID) {
    do { try Bridge.send(Handoff(id: id, action: command)) }
    catch { status.text = "Try again or finish in Yapperly." }
  }

  @objc private func discard() {
    if take.id != nil || current == nil {
      if take.id == nil { HeldTake.current?.discard() }
      reset()
    }
    else if let job = current, let fresh = Bridge.read(), fresh.id == job.id, fresh.action == job.action {
      if job.action == .recording { send(.cancel, job.id) }
      if job.action == .deliver { Bridge.invalidateDelivery(job.id) }
    }
    refresh()
  }

  private func reset(_ reason: KeyboardNotice? = nil) {
    request?.cancel()
    liveInput?.finish(throwing: CancellationError())
    release()
    if hasFullAccess { Bridge.keyboardNotice = reason }
    message = reason?.errorDescription
  }

  /// Returns the keyboard to idle. A running request is left alone: `reset` cancels it first,
  /// `hold` hands it on.
  private func release() {
    take.cancel()
    waterfall = nil
    takeContext = nil
    batchFilter = PauseFilter()
    meter.clear()
    displayPreview("")
    deadline?.cancel()
    deadline = nil
    work?.cancel()
    work = nil
    request = nil
    transcribe = nil
    spoken = nil
    liveText = ""
    liveInput = nil
    provider = nil
    stopCapture?()
    stopCapture = nil
    wake.set(false, behind: actionRow)
    revert = nil
    undoneInsertion = nil
    activePresetID = nil
    activeHoldSession = nil
    cleaning = false
    note = nil
  }

  private nonisolated static func cleanupSoftTimeout(for text: String) -> Duration {
    let words = text.split(whereSeparator: \.isWhitespace).count
    let seconds = min(12.0, max(4.0, 4.0 + Double(words) * 0.04))
    return .milliseconds(Int((seconds * 1000).rounded()))
  }

  /// Keeps a take whose keyboard went away or whose field changed. Listening ends, what was
  /// captured is transcribed, and the result is offered later instead of being inserted or lost.
  /// False when there is nothing to keep.
  private func hold() -> Bool {
    guard #available(iOS 26.0, *), !holding, hasFullAccess, let id = take.id else { return false }
    holding = true
    defer { holding = false }
    if take.phase == .listening { finish(id) }
    let alreadyTranslating = take.phase == .translating
    guard take.id == id, let request, let detached = take.detach(id: id) else { return false }
    var translator: KeyboardTranslator?
    var cleaner: KeyboardCleaner?
    let presetID = activePresetID
    if detached.translate {
      translator = try? Bridge.keyboardTranslator()
    } else if !alreadyTranslating, !cleaning, let sharedCleaner = Bridge.keyboardCleaner(),
      !sharedCleaner.skipsCleanup(for: presetID)
    {
      cleaner = sharedCleaner
    }
    // A long take is worth more than post-processing: any failure keeps what was said.
    let polish: @Sendable (String) async -> String = { [translator, cleaner, presetID] spoken in
      guard !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return spoken }
      if let translator {
        return (try? await translator.translate(spoken)) ?? spoken
      }
      if let cleaner {
        let timeout = Self.cleanupSoftTimeout(for: spoken)
        return (try? await cleaner.polish(spoken, presetID: presetID, softTimeout: timeout)) ?? spoken
      }
      return spoken
    }
    let running = Task<String, Error> {
      let text = try await withTaskCancellationHandler { try await request.value } onCancel: { request.cancel() }
      return await polish(text)
    }
    var rerun: (@Sendable () async throws -> String)?
    if let transcribe {
      rerun = {
        let text = try await transcribe()
        return await polish(text)
      }
    }
    HeldTake.hold(
      document: detached.document, running: running, rerun: rerun,
      fallback: spoken ?? (liveText.isEmpty ? nil : liveText))
    release()
    message = nil
    return true
  }

  /// Waits for the take's request without owning it, so `hold` can hand the request on.
  private func follow(_ job: Task<String, Error>, id: UUID, failure: KeyboardNotice) {
    request = job
    work = Task { [weak self] in
      do {
        let text = try await job.value
        guard !Task.isCancelled else { return }
        self?.deliver(text, id: id)
      } catch {
        guard !Task.isCancelled, let self, self.take.id == id else { return }
        self.reset(error as? KeyboardNotice ?? failure)
        self.refresh()
      }
    }
  }

  @available(iOS 26.0, *)
  private func startCapture(id: UUID) {
    guard take.id == id, hasFullAccess else { return }
    Bridge.keyboardNotice = .openingMicrophone
    // Capture requested: from here to the first frame is the web page opening the microphone.
    waterfall?.mark(.micStarted)
    let capture = VoiceCapture()
    stopCapture = { capture.stop() }
    // The take's provider carries the setting. Profiles published before it existed mean on.
    let voiceIsolation = provider?.options.voiceIsolation ?? true
    capture.start(in: view, voiceIsolation: voiceIsolation, onFrame: { [weak self] frame in
      self?.receive(frame, id: id)
    }, onFailure: { [weak self] reason in
      if self?.take.id == id {
        self?.reset(reason)
        self?.refresh()
      }
    })
  }

  /// Fields an app marks as a password, a sign-in code or a payment card never give cursor context,
  /// also when the app does not make them secure text fields.
  private static func holdsSensitiveText(_ type: UITextContentType?) -> Bool {
    guard let type else { return false }
    switch type {
    case .password, .newPassword, .oneTimeCode, .creditCardNumber, .creditCardExpiration,
      .creditCardExpirationMonth, .creditCardExpirationYear, .creditCardSecurityCode,
      .creditCardType, .creditCardName:
      return true
    default:
      return false
    }
  }

  @available(iOS 26.0, *)
  private func startLiveStream(_ provider: KeyboardProvider, id: UUID, context: CursorContext?) {
    let (frames, sink) = AsyncThrowingStream<Data, Error>.makeStream(
      bufferingPolicy: .bufferingOldest(256))
    liveInput = sink
    let job = Task<String, Error> { [weak self] in
      try Task.checkCancellation()
      let socket = try Client.live(provider.options.route, key: provider.key)
      let (updates, updateSink) = AsyncStream<Transcript>.makeStream(bufferingPolicy: .bufferingNewest(1))
      let listener = Task { [weak self] in
        for await transcript in updates {
          guard let self, !Task.isCancelled, self.take.id == id else { return }
          self.take.preview(transcript, id: id)
          if transcript.text.contains(where: { !$0.isWhitespace })
            || transcript.draft.contains(where: { !$0.isWhitespace })
          {
            self.waterfall?.markOnce(.firstText)
          }
          self.liveText = [transcript.text, transcript.draft]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
          self.displayPreview(self.take.previewText)
        }
      }
      defer {
        updateSink.finish()
        listener.cancel()
      }
      return try await provider.stream(frames, using: socket, context: context) { update in
        updateSink.yield(update)
      }
    }
    follow(job, id: id, failure: .providerFailed)
  }

  @available(iOS 26.0, *)
  private func start() {
    let tapped = ContinuousClock.now
    message = nil
    revert = nil
    undoneInsertion = nil
    note = nil
    takeContext = nil
    batchFilter = PauseFilter()
    do {
      let revision = displayedRevision
      let selected = try Bridge.keyboardProvider()
      guard let revision, revision == Bridge.keyboardRevision else { throw KeyboardNotice.setup }
      self.revision = revision
      self.activePresetID = Bridge.keyboardMenu?.selectedPresetID
      let id = try take.start(document: currentDocumentID,
        fullAccess: hasFullAccess, hostBusy: Bridge.read() != nil, streaming: selected.options.route.isLive)
      provider = selected
      waterfall = DictationWaterfall(route: selected.options.route, start: tapped)
      Self.warm(selected, presetID: activePresetID)
      if selected.options.cursorContext, textDocumentProxy.isSecureTextEntry != true,
        !Self.holdsSensitiveText(textDocumentProxy.textContentType ?? nil)
      {
        let ctx = CursorContext(
          before: textDocumentProxy.documentContextBeforeInput ?? "",
          after: textDocumentProxy.documentContextAfterInput ?? "")
        takeContext = ctx.isEmpty ? nil : ctx
      } else {
        takeContext = nil
      }
      if selected.requiresSpeechAssets {
        work = Task { [weak self] in
          do {
            Bridge.keyboardNotice = .checkingLanguage
            try await KeyboardSpeech.checkForCapture(locale: Self.locale(selected))
            self?.startCapture(id: id)
          } catch {
            if self?.take.id == id {
              self?.reset(error as? KeyboardNotice ?? .recognition)
              self?.refresh()
            }
          }
        }
      } else {
        if selected.options.route.isLive {
          startLiveStream(selected, id: id, context: takeContext)
        }
        startCapture(id: id)
      }
    } catch { reset(error as? KeyboardNotice ?? .destination) }
  }

  /// Opens the connections this take will use after the user stops, while they speak. The
  /// requests carry no key or audio, and the Keychain reads stay off the tap.
  private nonisolated static func warm(_ provider: KeyboardProvider, presetID: UUID?) {
    Task.detached(priority: .utility) {
      // An on-device take without cleanup reads no cleanup profile and sends nothing.
      let cleans = Bridge.keyboardMenu?.cleans == true
      let urls = KeyboardWarmup.urls(
        provider: provider, cleaner: cleans ? Bridge.keyboardCleaner() : nil, presetID: presetID)
      for url in urls { Client.preconnect(to: url) }
    }
  }

  /// Translation follows transcription, so its connection opens while the words are fetched.
  private nonisolated static func warmTranslation() {
    Task.detached(priority: .utility) {
      if let translator = try? Bridge.keyboardTranslator(),
        let url = KeyboardWarmup.url(for: translator)
      {
        Client.preconnect(to: url)
      }
    }
  }

  private static func locale(_ provider: KeyboardProvider) -> Locale {
    provider.options.languageChoices.first.map { Locale(identifier: $0) } ?? .current
  }

  @available(iOS 26.0, *)
  private func receive(_ frame: Data, id: UUID) {
    guard take.id == id, let provider, take.phase == .starting || take.phase == .listening else { return }
    do {
      let first = take.phase == .starting
      let level = MicrophoneHistory.rms(frame)
      let filtered: Data? = (!provider.options.route.isLive && !provider.requiresSpeechAssets)
        ? batchFilter.consume(frame, rms: level)
        : nil
      try take.append(frame, id: id, filtered: filtered)
      meter.receive(pcm: frame, rms: level)
      if first {
        waterfall?.markOnce(.firstFrame)
        refresh()
        guard take.id == id else { return }
        Bridge.keyboardNotice = .listening
        deadline = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(600)) } catch { return }
          self?.finish(id)
        }
      }
      if let liveInput, case .dropped = liveInput.yield(frame) {
        reset(.providerFailed)
        refresh()
        return
      }
      if take.atLimit { finish(id) }
    } catch {
      reset(.audio)
      refresh()
    }
  }

  @available(iOS 26.0, *)
  private func finish(_ id: UUID, translate: Bool = false) {
    guard take.id == id, take.phase == .listening, let provider else { return }
    waterfall?.mark(.stopped)
    deadline?.cancel()
    deadline = nil
    batchFilter = PauseFilter()
    meter.clear()
    stopCapture?()
    stopCapture = nil
    do {
      let pcm = try take.finish(id: id, translate: translate)
      if let liveInput {
        refresh()
        guard take.id == id else { return }
        if translate { Self.warmTranslation() }
        Bridge.keyboardNotice = .transcribing
        liveInput.finish()
        self.liveInput = nil
        return
      }
      if !provider.options.route.isLive && !provider.requiresSpeechAssets && pcm.isEmpty {
        reset(.noSpeech)
        refresh()
        return
      }
      refresh()
      guard take.id == id else { return }
      if translate { Self.warmTranslation() }
      Bridge.keyboardNotice = .transcribing
      let context = takeContext
      let local = provider.requiresSpeechAssets
      let locale = Self.locale(provider)
      let hints = provider.options.vocabularyHints
      // The audio stays in this closure, in memory, so an interrupted request can run again.
      let run: @Sendable () async throws -> String = {
        if local { return try await KeyboardSpeech.transcribe(pcm, locale: locale, context: context, terms: hints) }
        return try await provider.batch(pcm, trimSilence: false, context: context)
      }
      transcribe = run
      follow(Task { try await run() }, id: id, failure: local ? .recognition : .providerFailed)
    } catch {
      reset(.audio)
      refresh()
    }
  }

  private func deliver(_ text: String, id: UUID) {
    guard take.id == id else { return }
    // Batch words arrive here. A streamed take marked its first partial earlier.
    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      waterfall?.markOnce(.firstText)
    }
    waterfall?.mark(.transcriptionDone)
    refresh()
    guard take.id == id else { return }
    guard let spoken = take.beginTranslation(text, id: id) else {
      let presetID = activePresetID
      if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        let cleaner = Bridge.keyboardCleaner(),
        !cleaner.skipsCleanup(for: presetID)
      {
        self.spoken = text
        cleaning = true
        transcribe = nil
        let timeout = Self.cleanupSoftTimeout(for: text)
        let job = Task<String, Error> {
          try await cleaner.polish(text, presetID: presetID, softTimeout: timeout)
        }
        request = job
        work = Task { [weak self] in
          let polished = try? await job.value
          guard !Task.isCancelled else { return }
          if self?.take.id == id { self?.waterfall?.mark(.postProcessDone) }
          if let polished, !polished.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self?.complete(polished, id: id)
          } else {
            self?.complete(text, id: id)
          }
        }
        return
      }
      complete(text, id: id)
      return
    }
    // A long take is worth more than the translation: any failure inserts what was said.
    guard let translator = try? Bridge.keyboardTranslator() else {
      complete(spoken, id: id, failed: true)
      return
    }
    Bridge.keyboardNotice = .translating
    refresh()
    guard take.id == id else { return }
    self.spoken = spoken
    transcribe = nil
    let job = Task<String, Error> { try await translator.translate(spoken) }
    request = job
    work = Task { [weak self] in
      let translated = try? await job.value
      guard !Task.isCancelled else { return }
      if self?.take.id == id { self?.waterfall?.mark(.postProcessDone) }
      if let translated {
        self?.complete(translated, id: id, translatedFrom: spoken, target: translator.target)
      } else {
        self?.complete(spoken, id: id, failed: true)
      }
    }
  }

  private func complete(
    _ text: String, id: UUID, translatedFrom spoken: String? = nil, target: TranslationTarget? = nil,
    failed: Bool = false
  ) {
    guard take.id == id else { return }
    let document = currentDocumentID
    if let origin = take.document, origin != document,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      // The field changed while the request ran. The words are kept for it, never put elsewhere.
      HeldTake.keep(text, document: origin)
      release()
      if hasFullAccess { Bridge.keyboardNotice = nil }
      message = nil
      refresh()
      return
    }
    guard let document, let result = take.complete(text, id: id, document: document) else {
      reset(.noSpeech)
      refresh()
      return
    }
    let rulesSource = provider?.rules ?? ""
    batchFilter = PauseFilter()
    takeContext = nil
    provider = nil
    work = nil
    request = nil
    transcribe = nil
    self.spoken = nil
    liveText = ""
    Bridge.keyboardNotice = nil
    let finalText: String
    if !rulesSource.isEmpty, let applied = try? WritingRules(rulesSource).apply(result),
      !applied.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      finalText = applied
    } else {
      finalText = result
    }
    let before = textDocumentProxy.documentContextBeforeInput
    let inserted = KeyboardText.dictation(finalText, before: before)
    textDocumentProxy.insertText(inserted)
    if var finished = waterfall {
      finished.mark(.delivered)
      Self.timingLog.notice("take \(finished.timings().summary, privacy: .public)")
    }
    waterfall = nil
    undoneInsertion = nil
    activePresetID = nil
    activeHoldSession = nil
    cleaning = false
    if let spoken, let target {
      revert = KeyboardRevert(
        document: document, inserted: inserted, original: KeyboardText.dictation(spoken, before: before))
      revertTarget = target
      showsTranslation = true
      updateRevertChip()
      note = "Translated to \(target.name)"
    } else {
      revert = KeyboardRevert.undo(document: document, inserted: inserted)
      revertTarget = nil
      showsTranslation = false
      updateRevertChip()
      if failed {
        note = "Translation failed. Inserted as spoken."
      }
    }
    refresh()
  }
}

/// A take that outlived its keyboard view or its text field. iOS may build a new controller each
/// time the keyboard appears, so the request and its result live here, once per extension
/// process and in memory only. Nothing is written to shared preferences or the status file
/// beyond the usual fixed status code.
@MainActor final class HeldTake {
  static private(set) var current: HeldTake?
  /// Set by the visible keyboard, to redraw when a held take changes.
  static var changed: (() -> Void)?

  private(set) var salvage: KeyboardSalvage
  private var running: Task<String, Error>?
  private var watcher: Task<Void, Never>?
  private let rerun: (@Sendable () async throws -> String)?
  private let fallback: String?

  private init(document: UUID, rerun: (@Sendable () async throws -> String)?, fallback: String?) {
    salvage = KeyboardSalvage(document: document)
    self.rerun = rerun
    self.fallback = fallback
  }

  static func hold(
    document: UUID, running: Task<String, Error>, rerun: (@Sendable () async throws -> String)?,
    fallback: String?
  ) {
    current?.discard()
    let held = HeldTake(document: document, rerun: rerun, fallback: fallback)
    current = held
    held.watch(running)
  }

  /// A result that is already final but may not go into the current document.
  static func keep(_ text: String, document: UUID) {
    current?.discard()
    let held = HeldTake(document: document, rerun: nil, fallback: nil)
    held.salvage.resolve(text)
    current = held
  }

  private func watch(_ job: Task<String, Error>) {
    running = job
    let watcher = Task { [weak self] in
      let result = try? await job.value
      guard let self, !Task.isCancelled, HeldTake.current === self else { return }
      self.running = nil
      self.salvage.resolve(result, fallback: self.fallback)
      if self.salvage.offer(in: self.salvage.document) == .retry {
        // Without stored audio there is nothing to try again.
        if self.rerun == nil { HeldTake.current = nil }
        Bridge.keyboardNotice = .providerFailed
      } else {
        Bridge.keyboardNotice = nil
      }
      HeldTake.changed?()
    }
    self.watcher = watcher
    let done = DispatchSemaphore(value: 0)
    Task {
      await watcher.value
      done.signal()
    }
    Self.stayAwake(until: done)
  }

  /// Asks iOS for time to finish after the keyboard is gone. The system decides how much.
  /// The block runs off the main thread and holds the grant until the request ends or expires.
  private nonisolated static func stayAwake(until done: DispatchSemaphore) {
    ProcessInfo.processInfo.performExpiringActivity(withReason: "Finish dictation") { expired in
      if expired { done.signal() } else { done.wait() }
    }
  }

  /// Runs a failed request again when the keyboard is back, since a suspended extension
  /// usually loses its connection.
  func resume() {
    if salvage.offer(in: salvage.document) == .retry { retry() }
  }

  func retry() {
    guard let rerun, salvage.retry() else { return }
    Bridge.keyboardNotice = .transcribing
    watch(Task { try await rerun() })
    HeldTake.changed?()
  }

  func discard() {
    watcher?.cancel()
    running?.cancel()
    if HeldTake.current === self {
      HeldTake.current = nil
      Bridge.keyboardNotice = nil
    }
  }
}

/// The keyboard's speech meter: the app's speech bars, in the label color.
@MainActor private final class KeyboardWaveform: UIView {
  private let bars = SpeechBarsView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    bars.frame = bounds
    bars.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    bars.barColor = .label
    bars.scale = .keyboard
    addSubview(bars)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  func receive(pcm: Data, rms: Float) {
    if isHidden { isHidden = false }
    bars.push(pcm: pcm, level: rms)
  }

  func clear() {
    isHidden = true
    bars.reset()
  }
}
