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
