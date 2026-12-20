import Foundation

public enum MacMenuBarDotState: Sendable, Equatable {
  case none, starting, recording, processing, complete

  public static func from(phase: Flow.Phase, meetingRecording: Bool, recentlyCompleted: Bool) -> MacMenuBarDotState {
    switch phase {
    case .preparing: return .starting
    case .recording: return .recording
    case .finishing, .translating, .delivering: return .processing
    case .idle:
      if meetingRecording { return .recording }
      if recentlyCompleted { return .complete }
      return .none
    }
  }
}

public enum RecorderPresentationState: Sendable, Equatable {
  case hidden, idleMini, starting, recording, cancelGuard(seconds: Int), processing(label: String), result(text: String, swapTitle: String?), error(text: String)
}

public enum CancelGuardPolicy: Sendable {
  public static let confirmationThresholdSeconds = 30
  public static func requiresConfirmation(elapsedSeconds: Int, phase: Flow.Phase) -> Bool {
    phase == .recording && elapsedSeconds >= confirmationThresholdSeconds
  }
}

public enum SilentMicPolicy: Sendable {
  public static let detectionDelaySeconds = 2
  public static func shouldWarn(phase: Flow.Phase, elapsedSeconds: Int, hadSignal: Bool, hasPreview: Bool) -> Bool {
    phase == .recording && elapsedSeconds >= detectionDelaySeconds && !hadSignal && !hasPreview
  }
}

public struct WaveformSmoother: Sendable, Equatable {
  public private(set) var displayed: [Float]

  public init(count: Int = 72) {
    let n = max(0, count)
    displayed = Array(repeating: 0, count: n)
  }

  public mutating func reset() {
    displayed = Array(repeating: 0, count: displayed.count)
  }

  public mutating func step(toward target: [Float], attack: Float = 0.52, release: Float = 0.20) -> [Float] {
    if displayed.count != target.count {
      displayed = Array(repeating: 0, count: target.count)
    }
    for i in target.indices {
      let t = target[i]
      let safe = t.isFinite ? min(max(t, 0), 1) : displayed[i]
      let rate = safe > displayed[i] ? attack : release
      displayed[i] = displayed[i] + (safe - displayed[i]) * rate
      displayed[i] = min(max(displayed[i], 0), 1)
    }
    return displayed
  }

  public func isSettled(against target: [Float], epsilon: Float = 0.004) -> Bool {
    guard displayed.count == target.count else { return false }
    for i in displayed.indices {
      if abs(displayed[i] - target[i]) >= epsilon { return false }
    }
    return true
  }
}
