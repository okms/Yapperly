public enum DictationMode: String, CaseIterable, Sendable {
  case both = "Tap or hold"
  case push = "Push to talk"
  case toggle = "Toggle"
}

/// Delay modifier-only holds so ordinary keyboard chords never trigger on key down.
public struct DictationGesture: Sendable {
  public enum Input: Sendable { case down, threshold, up, interrupt, send, translate }
  public enum Action: Sendable { case none, arm, begin, end, toggle, cancel, send, translate }
  private enum State: Sendable { case idle, pending, holding }
  private var state = State.idle
  public init() {}
  public mutating func handle(_ input: Input, mode: DictationMode) -> Action {
    switch (state, input) {
    case (_, .send):
      state = .idle
      return .send
    case (_, .translate):
      state = .idle
      return .translate
    case (.idle, .down):
      state = .pending
      return mode == .toggle ? .none : .arm
    case (.pending, .threshold) where mode != .toggle:
      state = .holding
      return .begin
    case (.pending, .up):
      state = .idle
      return mode == .push ? .none : .toggle
    case (.holding, .up):
      state = .idle
      return .end
    case (_, .interrupt):
      defer { state = .idle }
      return state == .holding ? .cancel : .none
    default: return .none
    }
  }
}

/// Detects two quick isolated modifier taps (down -> up -> down -> up) within a short window.
public struct DoubleTapDetector: Sendable {
  public enum Input: Sendable, Equatable { case down, up, interrupt }
  public enum Event: Sendable, Equatable { case none, singleTap, doubleTap }

  private let maxInterval: Duration
  private let maxTapDuration: Duration
  private var pendingDown: ContinuousClock.Instant?
  private var lastTapUp: ContinuousClock.Instant?

  public init(maxInterval: Duration = .milliseconds(320), maxTapDuration: Duration = .milliseconds(250)) {
    self.maxInterval = maxInterval
    self.maxTapDuration = maxTapDuration
  }

  public mutating func handle(_ input: Input, at now: ContinuousClock.Instant = .now) -> Event {
    switch input {
    case .interrupt:
      reset()
      return .none
    case .down:
      if pendingDown == nil { pendingDown = now }
      return .none
    case .up:
      guard let down = pendingDown else { return .none }
      pendingDown = nil
      guard now - down <= maxTapDuration else {
        lastTapUp = nil
        return .none
      }
      if let prev = lastTapUp, now - prev <= maxInterval {
        lastTapUp = nil
        return .doubleTap
      }
      lastTapUp = now
      return .singleTap
    }
  }

  public mutating func reset() {
    pendingDown = nil
    lastTapUp = nil
  }
}

/// Known modifier shortcuts that collide with macOS system features.
public enum ShortcutConflict: Sendable, Equatable {
  case fnSystemDictation

  public var warning: String {
    "macOS uses Fn / Globe for Emoji & Symbols or System Dictation by default. Disable its system shortcut in System Settings → Keyboard if it conflicts."
  }

  public static func detect(keyRawValue: String) -> ShortcutConflict? {
    keyRawValue == "Fn / Globe" ? .fnSystemDictation : nil
  }
}
