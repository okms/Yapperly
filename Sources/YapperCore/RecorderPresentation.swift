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

/// Short-time speech spectrum for the floating Mac recorder. Retains only band levels.
public struct RecorderEnvelope: Sendable {
  private let levels: [Float]
  private static let length = 256
  private static let window = (0..<length).map {
    0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(length - 1))
  }
  // At 16 kHz these bins are 62.5 Hz apart, up to 4 kHz.
  private static let coefficients = (1...64).map {
    2 * cos(2 * Double.pi * Double($0) / Double(length))
  }

  public init(pcm: Data) {
    let size = min(Self.length, pcm.count / 2)
    guard size >= 2 else { levels = []; return }
    var samples: [Double] = pcm.withUnsafeBytes { bytes in
      (0..<size).map { i in
        let offset = (pcm.count / 2 - size + i) * 2
        let value = bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)
        return Double(Int16(littleEndian: value))
      }
    }
    // Remove microphone bias before the taper can spread it into the lowest bin.
    let mean = samples.reduce(0, +) / Double(size)
    for i in samples.indices {
      let windowIndex = i * (Self.length - 1) / (size - 1)
      samples[i] = (samples[i] - mean) * Self.window[windowIndex]
    }
    // Goertzel recurrence. Compress the dynamic range so softer harmonics remain visible.
    let energy = Self.coefficients.map { coefficient in
      var previous = 0.0
      var older = 0.0
      for sample in samples {
        let next = sample + coefficient * previous - older
        older = previous
        previous = next
      }
      return max(0, previous * previous + older * older - coefficient * previous * older)
    }
    guard let peak = energy.max(), peak > 0 else { levels = []; return }
    levels = energy.map { Float(sqrt(sqrt($0 / peak))) }
  }

  public func bars(level: Float, count: Int) -> [Float] {
    guard count > 0 else { return [] }
    guard !levels.isEmpty, level.isFinite, level > 0 else { return Array(repeating: 0, count: count) }
    // Each bar covers a fixed interval. Spread out the low speech frequencies and
    // pool narrow peaks so a small pill does not skip them between adjacent bars.
    func position(_ edge: Int) -> Double {
      let x = Double(edge) / Double(count)
      return (0.35 * x + 0.65 * x * x) * Double(levels.count - 1)
    }
    return (0..<count).map { index in
      let start = position(index)
      let end = position(index + 1)
      let middle = (start + end) / 2
      let left = Int(middle)
      let right = min(left + 1, levels.count - 1)
      let fraction = Float(middle - Double(left))
      var height = levels[left] * (1 - fraction) + levels[right] * fraction
      for bin in Int(ceil(start))..<Int(floor(end)) + 1 {
        height = max(height, levels[bin])
      }
      return min(1, level) * height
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
