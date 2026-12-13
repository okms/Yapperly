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
  public static func rms(_ pcm: Data) -> Float {
    pcm.withUnsafeBytes { bytes in
      let samples = bytes.count / 2
      guard samples > 0 else { return 0 }
      var energy: Float = 0
      for offset in stride(from: 0, to: samples * 2, by: 2) {
        let sample = bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)
        let value = Float(Int16(littleEndian: sample)) * (1.0 / 32768.0)
        energy += value * value
      }
      return sqrt(energy / Float(samples))
    }
  }

  /// Fast path for aligned host-endian 16-bit PCM buffers directly from AVAudioConverter.
  static func rms(_ samples: UnsafeBufferPointer<Int16>) -> Float {
    guard !samples.isEmpty else { return 0 }
    var energy: Float = 0
    for sample in samples {
      let value = Float(sample) * (1.0 / 32768.0)
      energy += value * value
    }
    return sqrt(energy / Float(samples.count))
  }
}

/// Streaming 16 kHz mono PCM16. Retain the onset of quiet words and natural phrase breaks.
public struct PauseFilter: Sendable {
  public static let preRollBytes = 6_400     // 200 ms before signal
  public static let hangoverBytes = 12_800   // 400 ms after signal
  private var pending = Data()
  private var tail = 0
  public private(set) var sentBytes = 0

  public init() {
    pending.reserveCapacity(Self.preRollBytes + 4096)
  }

  /// Remaining trailing silence needed to complete a 400 ms endpointing tail after active speech.
  public var trailingSilenceNeeded: Int { sentBytes > 0 ? tail : 0 }

  public mutating func consume(_ frame: Data, rms knownRMS: Float? = nil) -> Data {
    guard !frame.isEmpty else { return Data() }
    let level = knownRMS ?? MicrophoneHistory.rms(frame)
    if level > 0.002 {
      tail = Self.hangoverBytes
      if pending.isEmpty {
        sentBytes += frame.count
        return frame
      }
      var output = Data(capacity: pending.count + frame.count)
      output.append(pending)
      output.append(frame)
      pending.removeAll(keepingCapacity: true)
      sentBytes += output.count
      return output
    }
    let keep = min(frame.count, tail)
    tail -= keep
    let dropStart = frame.startIndex + keep
    if dropStart < frame.endIndex {
      pending.append(frame[dropStart..<frame.endIndex])
      if pending.count > Self.preRollBytes {
        pending.removeFirst(pending.count - Self.preRollBytes)
      }
    }
    guard keep > 0 else { return Data() }
    sentBytes += keep
    return Data(frame[frame.startIndex..<dropStart])
  }

  /// Trims quiet sections from an entire 16 kHz mono PCM16 buffer in 100 ms frames.
  public static func trim(_ pcm: Data, frameBytes: Int = 3_200) -> Data {
    guard !pcm.isEmpty else { return Data() }
    let step = max(2, frameBytes - (frameBytes % 2))
    var filter = PauseFilter()
    var output = Data()
    output.reserveCapacity(pcm.count)
    var offset = pcm.startIndex
    while offset < pcm.endIndex {
      let end = min(offset + step, pcm.endIndex)
      let chunk = filter.consume(pcm[offset..<end])
      if !chunk.isEmpty { output.append(chunk) }
      offset = end
    }
    return output
  }
}
