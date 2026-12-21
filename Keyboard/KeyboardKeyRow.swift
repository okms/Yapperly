import UIKit
import YapperCore

/// Editing bar under the dictation button: `,` `.` space(trackpad) `⌫` `↵`.
@MainActor final class KeyboardKeyRow: UIView {
  /// Edit callbacks return whether the controller actually applied the edit.
  var onInsertText: ((String) -> Bool)?
  var onDeleteBackward: (() -> Bool)?
  var onMoveCursor: ((Int) -> Bool)?
  var onTrackpadStateChanged: ((Bool) -> Void)?
  /// Hold-to-dictate on the spacebar (opt-in); returns whether dictation started.
  var onSpacebarHoldDictateBegan: (() -> Bool)?
  var onSpacebarHoldDictateEnded: (() -> Void)?
  /// The host document's identifier; every touch gesture is bound to the document it started in.
  var documentIdentifier: (() -> UUID?)?

  var spacebarHoldMode: SpacebarHoldMode {
    get { space.holdMode }
    set { space.holdMode = newValue }
  }

  private let comma = KeycapControl(style: .character)
  private let period = KeycapControl(style: .character)
  private let space = SpaceTrackpadKey()
  private let backspace = BackspaceRepeatKey()
  private let returnKey = KeycapControl(style: .functional)
  private let impact = UIImpactFeedbackGenerator(style: .light)
  private var editingEnabled = true
  private var returnKeyRawValue: Int?
  private var keyDocument: UUID?
  private var backspaceDocument: UUID?
  private var spaceDocument: UUID?

  override init(frame: CGRect) {
    super.init(frame: frame)
    setUp()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func updateReturnKey(_ type: UIReturnKeyType) {
    guard returnKeyRawValue != type.rawValue else { return }
    returnKeyRawValue = type.rawValue
    let style = KeyboardReturnStyle(rawReturnKeyType: type.rawValue)
    returnKey.style = style.isProminent ? .prominent : .functional
    returnKey.setSymbol(style.symbolName, pointSize: 17, weight: .medium)
    returnKey.accessibilityLabel = style.accessibilityLabel
  }

  func setEditingEnabled(_ enabled: Bool) {
    let keepSpaceForHold = !enabled && space.isHoldDictating
    let spaceShouldBeEnabled = enabled || keepSpaceForHold
    if editingEnabled == enabled && space.isEnabled == spaceShouldBeEnabled { return }
    editingEnabled = enabled
    if !enabled {
      if keepSpaceForHold {
        keyDocument = nil
        backspaceDocument = nil
        backspace.cancelRepeat()
        for key in [comma, period, returnKey, backspace] as [UIControl]
          where key.isTracking || key.isHighlighted
        {
          key.cancelTracking(with: nil)
          key.isHighlighted = false
        }
      } else {
        cancelInteractions()
      }
    }
    for key in [comma, period, backspace, returnKey] as [UIControl] {
      key.isEnabled = enabled
      key.alpha = enabled ? 1 : 0.45
    }
    space.isEnabled = enabled || keepSpaceForHold
    space.alpha = (enabled || keepSpaceForHold) ? 1 : 0.45
    isUserInteractionEnabled = enabled || keepSpaceForHold
  }

  func setTrackpadDimming(_ active: Bool) {
    let dimmed: CGFloat = active ? 0.18 : 1
    for key in [comma, period, backspace, returnKey] as [UIView] where key.alpha != dimmed {
      key.alpha = dimmed
    }
    if space.alpha != 1 { space.alpha = 1 }
  }

  func cancelInteractions() {
    keyDocument = nil
    backspaceDocument = nil
    spaceDocument = nil
    backspace.cancelRepeat()
    space.cancelInteractions()
    for key in [comma, period, returnKey, backspace] as [UIControl] where key.isTracking || key.isHighlighted {
      key.cancelTracking(with: nil)
      key.isHighlighted = false
    }
  }

  private func setUp() {
    comma.setTitle(",")
    comma.accessibilityLabel = "Comma"
    comma.accessibilityIdentifier = "keyComma"
    period.setTitle(".")
    period.accessibilityLabel = "Period"
    period.accessibilityIdentifier = "keyPeriod"
    space.accessibilityIdentifier = "keySpace"
    backspace.setSymbol("delete.left", pointSize: 17, weight: .regular)
    backspace.accessibilityLabel = "Delete"
    backspace.accessibilityIdentifier = "keyBackspace"
    returnKey.accessibilityIdentifier = "keyReturn"
    updateReturnKey(.default)

    comma.addTarget(self, action: #selector(keyDown), for: .touchDown)
    period.addTarget(self, action: #selector(keyDown), for: .touchDown)
    returnKey.addTarget(self, action: #selector(keyDown), for: .touchDown)
    comma.addTarget(self, action: #selector(insertComma), for: .touchUpInside)
    period.addTarget(self, action: #selector(insertPeriod), for: .touchUpInside)
    returnKey.addTarget(self, action: #selector(insertReturn), for: .touchUpInside)
    for key in [comma, period, returnKey] {
      key.addTarget(self, action: #selector(keyEnded), for: [.touchUpOutside, .touchCancel])
    }
    // VoiceOver activation has no touch-down, so it edits the current field directly and reports the outcome.
    comma.onAccessibilityActivate = { [weak self] in self?.accessibilityInsert(.comma) ?? false }
    period.onAccessibilityActivate = { [weak self] in self?.accessibilityInsert(.period) ?? false }
    returnKey.onAccessibilityActivate = { [weak self] in self?.accessibilityInsert(.returnKey) ?? false }
    space.onAccessibilityActivate = { [weak self] in self?.accessibilityInsert(.space) ?? false }
    backspace.onAccessibilityActivate = { [weak self] in
      guard let self, self.editingEnabled, let onDeleteBackward = self.onDeleteBackward else { return false }
      return onDeleteBackward()
    }
    space.onAccessibilityMoveCursor = { [weak self] offset in
      guard let self, self.editingEnabled, let onMoveCursor = self.onMoveCursor else { return false }
      return onMoveCursor(offset)
    }

    backspace.onDelete = { [weak self] first in
      guard let self, self.editingEnabled else { return false }
      if first { self.backspaceDocument = self.documentIdentifier?() }
      guard self.isSameDocument(self.backspaceDocument), let onDeleteBackward = self.onDeleteBackward
      else { return false }
      if first { self.impact.impactOccurred() }
      return onDeleteBackward()
    }
    backspace.onReleased = { [weak self] in self?.backspaceDocument = nil }
    space.onGestureBegan = { [weak self] in
      guard let self else { return }
      self.spaceDocument = self.editingEnabled ? self.documentIdentifier?() : nil
    }
    space.onGestureEnded = { [weak self] in self?.spaceDocument = nil }
    space.onInsertSpace = { [weak self] in
      guard let self, self.editingEnabled, let text = KeyboardKeyAction.space.insertedText,
        self.isSameDocument(self.spaceDocument) else { return }
      _ = self.onInsertText?(text)
    }
    space.onMoveCursor = { [weak self] offset in
      guard let self, self.editingEnabled, self.isSameDocument(self.spaceDocument) else { return }
      _ = self.onMoveCursor?(offset)
    }
    space.onTrackpadStateChanged = { [weak self] active in
      self?.onTrackpadStateChanged?(active)
    }
    space.onHoldDictateBegan = { [weak self] in
      guard let self, self.editingEnabled, self.isSameDocument(self.spaceDocument) else {
        return false
      }
      return self.onSpacebarHoldDictateBegan?() ?? false
    }
    space.onHoldDictateEnded = { [weak self] in
      self?.onSpacebarHoldDictateEnded?()
    }

    let stack = UIStackView(arrangedSubviews: [comma, period, space, backspace, returnKey])
    stack.axis = .horizontal
    stack.spacing = 6
    stack.alignment = .fill
    stack.distribution = .fill
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)

    space.setContentHuggingPriority(.defaultLow, for: .horizontal)
    space.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let spaceMinimum = space.widthAnchor.constraint(greaterThanOrEqualToConstant: 88)
    spaceMinimum.priority = .defaultHigh
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      comma.widthAnchor.constraint(equalToConstant: 44),
      period.widthAnchor.constraint(equalTo: comma.widthAnchor),
      backspace.widthAnchor.constraint(equalToConstant: 48),
      returnKey.widthAnchor.constraint(equalToConstant: 54),
      spaceMinimum
    ])
  }

  @objc private func keyDown() {
    keyDocument = editingEnabled ? documentIdentifier?() : nil
    guard editingEnabled else { return }
    impact.impactOccurred()
    impact.prepare()
  }

  @objc private func insertComma() { insert(.comma) }
  @objc private func insertPeriod() { insert(.period) }
  @objc private func insertReturn() { insert(.returnKey) }

  @objc private func keyEnded() { keyDocument = nil }

  private func insert(_ action: KeyboardKeyAction) {
    let started = keyDocument
    keyDocument = nil
    guard editingEnabled, let text = action.insertedText, isSameDocument(started) else { return }
    _ = onInsertText?(text)
  }

  /// Accessibility activation: inserts into the current field without a touch binding.
  private func accessibilityInsert(_ action: KeyboardKeyAction) -> Bool {
    guard editingEnabled, let text = action.insertedText, let onInsertText else { return false }
    return onInsertText(text)
  }

  /// Whether a touch gesture recorded its starting document and that document is still focused.
  /// A missing binding (no touch-down, or one cleared by `cancelInteractions()`) is rejected.
  private func isSameDocument(_ expected: UUID?) -> Bool {
    guard let documentIdentifier else { return true }
    if let expected, documentIdentifier() == expected { return true }
    cancelInteractions()
    return false
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil { cancelInteractions() } else { impact.prepare() }
  }
}

/// Native-looking keycap with light/dark fills, a hairline bottom shadow and press feedback.
@MainActor class KeycapControl: UIControl {
  enum Style { case character, functional, prominent }

  static let characterFill = UIColor { traits in
    traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.28) : .white
  }
  static let functionalFill = UIColor { traits in
    traits.userInterfaceStyle == .dark
      ? UIColor(white: 1, alpha: 0.14)
      : UIColor(red: 0.68, green: 0.70, blue: 0.75, alpha: 0.65)
  }

  var style: Style {
    didSet { if oldValue != style { applyAppearance() } }
  }

  let titleLabel = UILabel()
  let iconView = UIImageView()
  /// Direct VoiceOver activation; returns whether the action was applied.
  var onAccessibilityActivate: (() -> Bool)?
  private var shadowSize: CGSize = .zero

  init(style: Style) {
    self.style = style
    super.init(frame: .zero)
    layer.cornerRadius = 8
    layer.cornerCurve = .continuous
    layer.shadowColor = UIColor.black.cgColor
    layer.shadowOpacity = 0.22
    layer.shadowOffset = CGSize(width: 0, height: 1)
    layer.shadowRadius = 0.5
    isExclusiveTouch = true
    isMultipleTouchEnabled = false
    isAccessibilityElement = true
    accessibilityTraits = .keyboardKey

    titleLabel.font = .systemFont(ofSize: 22, weight: .regular)
    titleLabel.textAlignment = .center
    titleLabel.textColor = .label
    titleLabel.isHidden = true
    iconView.contentMode = .center
    iconView.isHidden = true
    for view in [titleLabel, iconView] {
      view.isUserInteractionEnabled = false
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
      NSLayoutConstraint.activate([
        view.centerXAnchor.constraint(equalTo: centerXAnchor),
        view.centerYAnchor.constraint(equalTo: centerYAnchor),
        view.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 2),
        view.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2)
      ])
    }
    applyAppearance()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet { if oldValue != isHighlighted { applyAppearance() } }
  }

  override func accessibilityActivate() -> Bool {
    guard let onAccessibilityActivate else { return super.accessibilityActivate() }
    guard isEnabled else { return false }
    return onAccessibilityActivate()
  }

  func setTitle(_ title: String) {
    titleLabel.text = title
    titleLabel.isHidden = false
    iconView.isHidden = true
  }

  func setSymbol(_ name: String, pointSize: CGFloat, weight: UIImage.SymbolWeight) {
    iconView.image = UIImage(
      systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight))
    iconView.isHidden = false
    titleLabel.isHidden = true
  }

  /// Fills the 6pt gutters between keys so a near-miss still lands on a key.
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    bounds.insetBy(dx: -3, dy: 0).contains(point)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.size != shadowSize else { return }
    shadowSize = bounds.size
    layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
  }

  func applyAppearance() {
    let fill: UIColor
    let tint: UIColor
    switch style {
    case .character:
      fill = isHighlighted ? Self.functionalFill : Self.characterFill
      tint = .label
    case .functional:
      fill = isHighlighted ? Self.characterFill : Self.functionalFill
      tint = .label
    case .prominent:
      fill = isHighlighted ? UIColor.systemIndigo.withAlphaComponent(0.7) : .systemIndigo
      tint = .white
    }
    backgroundColor = fill
    iconView.tintColor = tint
    titleLabel.textColor = tint
  }
}

/// Backspace: deletes on touch-down, then auto-repeats with acceleration until release.
@MainActor final class BackspaceRepeatKey: KeycapControl {
  /// Called with `true` for the initial press and `false` for repeats; returns whether to keep repeating.
  var onDelete: ((Bool) -> Bool)?
  /// Called when the touch ends or is cancelled.
  var onReleased: (() -> Void)?
  private var repeatTask: Task<Void, Never>?

  init() {
    super.init(style: .functional)
    addTarget(self, action: #selector(pressed), for: .touchDown)
    addTarget(self, action: #selector(released),
      for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isEnabled: Bool {
    didSet { if !isEnabled { cancelRepeat() } }
  }

  func cancelRepeat() {
    repeatTask?.cancel()
    repeatTask = nil
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil { cancelRepeat() }
  }

  @objc private func pressed() {
    cancelRepeat()
    guard onDelete?(true) == true else { return }
    repeatTask = Task { [weak self] in
      do { try await Task.sleep(for: KeyboardRepeatSchedule.initialDelay) } catch { return }
      var count = 0
      while !Task.isCancelled {
        guard self?.onDelete?(false) == true else { return }
        count += 1
        do { try await Task.sleep(for: KeyboardRepeatSchedule.interval(forRepeat: count)) } catch { return }
      }
    }
  }

  @objc private func released() {
    cancelRepeat()
    onReleased?()
  }
}

/// Space bar that turns into a cursor trackpad after a hold or a horizontal drag.
@MainActor final class SpaceTrackpadKey: KeycapControl {
  var onInsertSpace: (() -> Void)?
  var onMoveCursor: ((Int) -> Void)?
  var onTrackpadStateChanged: ((Bool) -> Void)?
  var onHoldDictateBegan: (() -> Bool)?
  var onHoldDictateEnded: (() -> Void)?
  var onGestureBegan: (() -> Void)?
  var onGestureEnded: (() -> Void)?
  /// VoiceOver cursor steps; returns whether the cursor moved.
  var onAccessibilityMoveCursor: ((Int) -> Bool)?

  var holdMode: SpacebarHoldMode {
    get { trackpad.holdMode }
    set {
      guard trackpad.holdMode != newValue else { return }
      trackpad.holdMode = newValue
      accessibilityHint =
        newValue == .holdToDictate
        ? "Hold to dictate, or drag to move the cursor"
        : "Hold or drag to move the cursor"
    }
  }
  var isHoldDictating: Bool { trackpad.isHoldDictating }

  private var trackpad = KeyboardTrackpad()
  private var holdTask: Task<Void, Never>?
  private var touchActive = false
  private var lastX: CGFloat = 0
  private var lastTimestamp: TimeInterval = 0
  private let lightImpact = UIImpactFeedbackGenerator(style: .light)
  private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
  private let selectionFeedback = UISelectionFeedbackGenerator()

  init() {
    super.init(style: .character)
    titleLabel.font = .systemFont(ofSize: 15, weight: .regular)
    setTitle("space")
    iconView.image = UIImage(
      systemName: "arrow.left.and.right",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
    accessibilityLabel = "Space"
    accessibilityHint = "Hold or drag to move the cursor"
    accessibilityCustomActions = [
      UIAccessibilityCustomAction(name: "Move cursor left") { [weak self] _ in
        MainActor.assumeIsolated { self?.accessibilityMoveCursor(by: -1) ?? false }
      },
      UIAccessibilityCustomAction(name: "Move cursor right") { [weak self] _ in
        MainActor.assumeIsolated { self?.accessibilityMoveCursor(by: 1) ?? false }
      }
    ]
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (key: SpaceTrackpadKey, _: UITraitCollection) in
      key.applyAppearance()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isEnabled: Bool {
    didSet { if !isEnabled { cancelInteractions() } }
  }

  private func accessibilityMoveCursor(by offset: Int) -> Bool {
    guard isEnabled, let onAccessibilityMoveCursor else { return false }
    return onAccessibilityMoveCursor(offset)
  }

  func cancelInteractions() {
    holdTask?.cancel()
    holdTask = nil
    touchActive = false
    isHighlighted = false
    let wasActive = trackpad.isActive
    let wasHoldDictating = trackpad.isHoldDictating
    trackpad.cancel()
    if wasActive { trackpadDidEnd() }
    if wasHoldDictating {
      holdDictateDidEnd()
      onHoldDictateEnded?()
    }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil { cancelInteractions() }
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard isEnabled, let touch = touches.first else { return }
    holdTask?.cancel()
    onGestureBegan?()
    touchActive = true
    isHighlighted = true
    let x = touch.location(in: referenceView).x
    lastX = x
    lastTimestamp = touch.timestamp
    trackpad.beginTouch(at: Double(x))
    lightImpact.prepare()
    mediumImpact.prepare()
    selectionFeedback.prepare()
    let delay =
      trackpad.holdMode == .holdToDictate
      ? KeyboardHoldDictation.defaultThreshold
      : KeyboardTrackpad.holdActivationDelay
    holdTask = Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      self?.holdElapsed()
    }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard touchActive, let touch = touches.first else { return }
    let x = touch.location(in: referenceView).x
    let dt = max(0.001, touch.timestamp - lastTimestamp)
    let velocity = Double(x - lastX) / dt
    lastX = x
    lastTimestamp = touch.timestamp
    let step = trackpad.move(to: Double(x), velocity: velocity)
    if step.activated {
      holdTask?.cancel()
      holdTask = nil
      trackpadDidBegin()
    }
    if step.characterOffset != 0 {
      selectionFeedback.selectionChanged()
      selectionFeedback.prepare()
      onMoveCursor?(step.characterOffset)
    }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    defer { onGestureEnded?() }
    holdTask?.cancel()
    holdTask = nil
    isHighlighted = false
    guard touchActive, let touch = touches.first else { return }
    touchActive = false
    let wasActive = trackpad.isActive
    let wasHoldDictating = trackpad.isHoldDictating
    let inside = bounds.insetBy(dx: -16, dy: -16).contains(touch.location(in: self))
    let outcome = trackpad.endTouch(inside: inside)
    if wasActive {
      trackpadDidEnd()
    } else if wasHoldDictating {
      holdDictateDidEnd()
      onHoldDictateEnded?()
    } else if outcome == .insertSpace {
      lightImpact.impactOccurred()
      onInsertSpace?()
    }
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    defer { onGestureEnded?() }
    holdTask?.cancel()
    holdTask = nil
    isHighlighted = false
    touchActive = false
    let wasActive = trackpad.isActive
    let wasHoldDictating = trackpad.isHoldDictating
    trackpad.cancel()
    if wasActive { trackpadDidEnd() }
    if wasHoldDictating {
      holdDictateDidEnd()
      onHoldDictateEnded?()
    }
  }

  override func applyAppearance() {
    if trackpad.isHoldDictating {
      let red = UIColor.systemRed
      backgroundColor = red.withAlphaComponent(0.22)
      layer.borderWidth = 1
      layer.borderColor = red.resolvedColor(with: traitCollection).cgColor
      layer.shadowOpacity = 0
      return
    }
    guard trackpad.isActive else {
      super.applyAppearance()
      layer.borderWidth = 0
      layer.shadowOpacity = 0.22
      return
    }
    let indigo = UIColor.systemIndigo
    backgroundColor = indigo.withAlphaComponent(0.22)
    iconView.tintColor = indigo
    layer.borderWidth = 1
    layer.borderColor = indigo.resolvedColor(with: traitCollection).cgColor
    layer.shadowOpacity = 0
  }

  private var referenceView: UIView { window ?? superview ?? self }

  private func holdElapsed() {
    holdTask = nil
    guard touchActive else { return }
    if trackpad.holdMode == .holdToDictate {
      guard trackpad.activateHoldDictation() else { return }
      if onHoldDictateBegan?() == true {
        mediumImpact.impactOccurred()
        titleLabel.text = "Release to finish"
        applyAppearance()
      } else {
        trackpad.cancel()
      }
      return
    }
    guard trackpad.activateFromHold() else { return }
    trackpadDidBegin()
  }

  private func holdDictateDidEnd() {
    titleLabel.text = "space"
    applyAppearance()
  }

  private func trackpadDidBegin() {
    mediumImpact.impactOccurred()
    titleLabel.isHidden = true
    iconView.isHidden = false
    applyAppearance()
    accessibilityValue = "Moving cursor"
    onTrackpadStateChanged?(true)
  }

  private func trackpadDidEnd() {
    titleLabel.isHidden = false
    iconView.isHidden = true
    applyAppearance()
    accessibilityValue = nil
    onTrackpadStateChanged?(false)
  }
}
