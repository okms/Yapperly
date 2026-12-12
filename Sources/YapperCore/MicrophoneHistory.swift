import Foundation

/// Recent frame energy for the meter. No samples or transcripts are retained.
public struct MicrophoneHistory: Sendable {
  public private(set) var bars = [Float](repeating: 0, count: 72)

  private var hadSignal = false

  public init() {}

  /// Keep evidence from the entire take, even after speech scrolls off the meter.
  public func shouldDiscardShortcut(elapsed: Duration, hasPreview: Bool) -> Bool {
    !hasPreview && (elapsed < .milliseconds(150) || !hadSignal)
  }

  public mutating func reset() { self = Self() }

  public mutating func append(rms: Float) {
    guard rms.isFinite, rms >= 0 else { return }
    // Compress the dynamic range so quiet speech is visible above a low noise floor.
    let height = min(1, sqrt(max(0, rms - 0.002)) * 2.4)
    if height > 0 { hadSignal = true }
    bars.removeFirst()
    bars.append(height)
  }

  public mutating func append(pcm: Data) {
    guard !pcm.isEmpty, pcm.count.isMultiple(of: 2) else { return }
    append(rms: Self.rms(pcm))
  }

  /// Signed little-endian 16-bit mono audio, including unaligned Data slices.
  static func rms(_ pcm: Data) -> Float {
    pcm.withUnsafeBytes { bytes in
      var energy: Float = 0
      for offset in stride(from: 0, to: bytes.count, by: 2) {
        let sample = bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)
        let value = Float(Int16(littleEndian: sample)) / 32768
        energy += value * value
      }
      return sqrt(energy / Float(max(1, bytes.count / 2)))
    }
  }
}

/// Streaming 16 kHz mono PCM16. Retain the onset of quiet words and natural phrase breaks.
public struct PauseFilter: Sendable {
  private var pending = Data()
  private var tail = 0

  public init() {}

  public mutating func consume(_ frame: Data) -> Data {
    guard !frame.isEmpty else { return Data() }
    if MicrophoneHistory.rms(frame) > 0.002 {
      tail = 12_800  // 400 ms after signal
      let output = pending + frame
      pending.removeAll(keepingCapacity: true)
      return output
    }
    let keep = min(frame.count, tail)
    tail -= keep
    pending.append(frame.dropFirst(keep))
    if pending.count > 6400 { pending = Data(pending.suffix(6400)) }  // 200 ms before signal
    return frame.prefix(keep)
  }
}
