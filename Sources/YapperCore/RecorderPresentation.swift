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

/// A spatial envelope, not a timeline. Speech changes height at fixed horizontal positions.
public enum RecorderEnvelope {
  public static func bars(level: Float, count: Int) -> [Float] {
    guard count > 0 else { return [] }
    let amplitude = level.isFinite ? min(1, max(0, level)) : 0
    return (0..<count).map { index in
      let x = (Double(index) + 0.5) / Double(count)
      let taper = min(1, min(x, 1 - x) * 5)
      let lobes = abs(sin(.pi * (8 * x + 0.22 * sin(10 * .pi * x))))
      let texture = 0.76 + 0.24 * cos(27 * .pi * x)
      return amplitude * Float(taper * (0.12 + 0.88 * lobes) * texture)
    }
  }
}

/// Compact visual cues only. The original result remains available to assistive technology.
public enum MiniStatus {
  public static func result(_ message: String) -> String {
    switch message {
    case "", "No speech detected", "Cancelled": return ""
    case "Copied to clipboard · Check before pasting": return "Check"
    case "No transcript received · Retry in Yapperly": return "Retry"
    case "Inserted and copied to clipboard", "Restored original": return "✓"
    default:
      if message.hasPrefix("Copied "), message.hasSuffix("⌘V to paste") { return "⌘V" }
      if message.hasPrefix("Translated to ") { return "✓" }
      return "!"
    }
  }
}
