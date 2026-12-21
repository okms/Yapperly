import Foundation

/// Recent frame energy for the meter. No samples or transcripts are retained.
public struct MicrophoneHistory: Sendable {
  private static let displayFloor: Float = 0.0005
  private static let adaptiveMinReference: Float = 0.004
  private static let adaptiveDecay: Float = 0.945
  private static let adaptiveHeadroomWeight: Float = 0.22
  private static let adaptiveMaxCurve: Float = sqrt(0.95 / (0.95 + 0.02))

  public private(set) var bars = [Float](repeating: 0, count: 72)

  private var hadSignal = false
  private var recentPeak: Float = 0

  public var hasObservedSignal: Bool { hadSignal }

  public init() {}

  /// Keep evidence from the entire take, even after speech scrolls off the meter.
  public func shouldDiscardShortcut(elapsed: Duration, hasPreview: Bool) -> Bool {
    !hasPreview && (elapsed < .milliseconds(150) || !hadSignal)
  }

  public mutating func reset() { self = Self() }

  public enum DisplayScale: Sendable {
    case standard, keyboard, meeting
  }

  public mutating func append(rms: Float, scale: DisplayScale = .standard) {
    guard rms.isFinite, rms >= 0 else { return }
    let height: Float
    switch scale {
    case .standard, .keyboard:
      // Adapt amplitude to recent speech energy so quiet microphones still show clear movement
      // while louder speech retains dynamic variation above a low display floor.
      let signal = max(0, rms - Self.displayFloor)
      recentPeak = max(signal, recentPeak * Self.adaptiveDecay)
      if signal > 0 {
        let reference = max(Self.adaptiveMinReference, recentPeak)
        let relative = pow(signal / reference, 0.72)
        let headroom =
          (1 - Self.adaptiveHeadroomWeight)
          + Self.adaptiveHeadroomWeight * (sqrt(signal / (signal + 0.02)) / Self.adaptiveMaxCurve)
        height = min(1, relative * headroom)
      } else {
        height = 0
      }
    case .meeting:
      // Meeting sources can be quiet after ScreenCaptureKit's gain and channel mixing.
      let meetingSignal = max(0, rms - 0.00015)
      height = sqrt(meetingSignal / (meetingSignal + 0.006))
    }
    if rms > 0.002 { hadSignal = true }
    bars.removeFirst()
    bars.append(height)
  }

  public mutating func append(pcm: Data) {
    guard !pcm.isEmpty, pcm.count.isMultiple(of: 2) else { return }
    append(rms: Self.rms(pcm))
  }

  /// Signed little-endian 16-bit mono audio, including unaligned Data slices.
  public static func rms(_ pcm: Data) -> Float {
    let sampleCount = pcm.count / 2
    guard sampleCount > 0 else { return 0 }
    return pcm.withUnsafeBytes { bytes in
      let invScale = SIMD8<Float>(repeating: 1.0 / 32768.0)
      var acc0 = SIMD8<Float>.zero
      var acc1 = SIMD8<Float>.zero
      var offset = 0
      let byteLimit = sampleCount * 2

      #if _endian(little)
        let stride32Limit = byteLimit &- (byteLimit % 32)
        while offset < stride32Limit {
          let v0 = SIMD8<Float>(bytes.loadUnaligned(fromByteOffset: offset, as: SIMD8<Int16>.self)) * invScale
          let v1 = SIMD8<Float>(bytes.loadUnaligned(fromByteOffset: offset &+ 16, as: SIMD8<Int16>.self)) * invScale
          acc0.addProduct(v0, v0)
          acc1.addProduct(v1, v1)
          offset &+= 32
        }
        let stride16Limit = byteLimit &- (byteLimit % 16)
        while offset < stride16Limit {
          let v = SIMD8<Float>(bytes.loadUnaligned(fromByteOffset: offset, as: SIMD8<Int16>.self)) * invScale
          acc0.addProduct(v, v)
          offset &+= 16
        }
      #endif

      let sumVec = acc0 + acc1
      var energy: Float = sumVec.sum()
      while offset < byteLimit {
        let sample = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self))
        let value = Float(sample) * (1.0 / 32768.0)
        energy += value * value
        offset &+= 2
      }
      return sqrt(energy / Float(sampleCount))
    }
  }

  public static func rms(samples: UnsafeBufferPointer<Int16>) -> Float {
    let count = samples.count
    guard count > 0, let base = samples.baseAddress else { return 0 }
    let raw = UnsafeRawBufferPointer(start: base, count: count * 2)
    let invScale = SIMD8<Float>(repeating: 1.0 / 32768.0)
    var acc0 = SIMD8<Float>.zero
    var acc1 = SIMD8<Float>.zero
    var i = 0

    #if _endian(little)
      let limit16 = count &- (count % 16)
      while i < limit16 {
        let v0 = SIMD8<Float>(raw.loadUnaligned(fromByteOffset: i &* 2, as: SIMD8<Int16>.self)) * invScale
        let v1 = SIMD8<Float>(raw.loadUnaligned(fromByteOffset: (i &+ 8) &* 2, as: SIMD8<Int16>.self)) * invScale
        acc0.addProduct(v0, v0)
        acc1.addProduct(v1, v1)
        i &+= 16
      }
      let limit8 = count &- (count % 8)
      while i < limit8 {
        let v = SIMD8<Float>(raw.loadUnaligned(fromByteOffset: i &* 2, as: SIMD8<Int16>.self)) * invScale
        acc0.addProduct(v, v)
        i &+= 8
      }
    #endif

    let sumVec = acc0 + acc1
    var energy: Float = sumVec.sum()
    while i < count {
      let value = Float(Int16(littleEndian: base[i])) * (1.0 / 32768.0)
      energy += value * value
      i &+= 1
    }
    return sqrt(energy / Float(count))
  }
}

/// Streaming 16 kHz mono PCM16. Retain the onset of quiet words and natural phrase breaks.
public struct PauseFilter: Sendable {
  public static let preRollBytes = 6_400     // 200 ms before signal
  public static let hangoverBytes = 12_800   // 400 ms after signal
  private var ring = [UInt8](repeating: 0, count: preRollBytes)
  private var head = 0
  private var count = 0
  private var tail = 0
  public private(set) var sentBytes = 0

  public init() {}

  /// Remaining trailing silence needed to complete a 400 ms endpointing tail after active speech.
  public var trailingSilenceNeeded: Int { sentBytes > 0 ? tail : 0 }

  public mutating func consume(_ frame: Data, rms: Float? = nil) -> Data {
    guard !frame.isEmpty else { return Data() }
    let level = rms ?? MicrophoneHistory.rms(frame)
    if level > 0.002 {
      tail = Self.hangoverBytes
      guard count > 0 else {
        sentBytes += frame.count
        return frame
      }
      var output = Data(count: count + frame.count)
      output.withUnsafeMutableBytes { dstRaw in
        guard let dst = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        let firstPart = min(count, Self.preRollBytes - head)
        ring.withUnsafeBufferPointer { ringBuf in
          guard let src = ringBuf.baseAddress else { return }
          memcpy(dst, src + head, firstPart)
          let secondPart = count - firstPart
          if secondPart > 0 {
            memcpy(dst + firstPart, src, secondPart)
          }
        }
        frame.withUnsafeBytes { frameRaw in
          if let src = frameRaw.baseAddress {
            memcpy(dst + count, src, frame.count)
          }
        }
      }
      head = 0
      count = 0
      sentBytes += output.count
      return output
    }
    let keep = min(frame.count, tail)
    tail -= keep
    let dropCount = frame.count - keep
    if dropCount > 0 {
      appendToRing(frame, offset: keep, length: dropCount)
    }
    guard keep > 0 else { return Data() }
    sentBytes += keep
    return Data(frame.prefix(keep))
  }

  private mutating func appendToRing(_ frame: Data, offset: Int, length: Int) {
    frame.withUnsafeBytes { frameRaw in
      guard let frameBase = frameRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
        return
      }
      if length >= Self.preRollBytes {
        let srcOffset = offset + length - Self.preRollBytes
        ring.withUnsafeMutableBufferPointer { ringBuf in
          guard let dst = ringBuf.baseAddress else { return }
          memcpy(dst, frameBase + srcOffset, Self.preRollBytes)
        }
        head = 0
        count = Self.preRollBytes
        return
      }
      let writePos = (head + count) % Self.preRollBytes
      let first = min(length, Self.preRollBytes - writePos)
      let second = length - first
      ring.withUnsafeMutableBufferPointer { ringBuf in
        guard let dst = ringBuf.baseAddress else { return }
        memcpy(dst + writePos, frameBase + offset, first)
        if second > 0 {
          memcpy(dst, frameBase + offset + first, second)
        }
      }
      let total = count + length
      if total <= Self.preRollBytes {
        count = total
      } else {
        head = (head + (total - Self.preRollBytes)) % Self.preRollBytes
        count = Self.preRollBytes
      }
    }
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

/// Microphone audio of a batch take: everything heard, when it is kept, and what survives pause
/// filtering. The same bookkeeping `LiveAudioPump` does for a Live take.
public struct CapturedAudio: Sendable {
  public let filterPauses: Bool
  public let retainOriginalPCM: Bool
  public private(set) var originalPCM = Data()
  public private(set) var filteredPCM = Data()
  private var pauseFilter = PauseFilter()

  public init(filterPauses: Bool, retainOriginalPCM: Bool) {
    self.filterPauses = filterPauses
    self.retainOriginalPCM = retainOriginalPCM
  }

  /// What a batch request uploads.
  public var uploadPCM: Data { filterPauses ? filteredPCM : originalPCM }
  public var trailingSilenceNeeded: Int { pauseFilter.trailingSilenceNeeded }

  /// Records one frame and returns the audio to pass on: the frame itself, or what the pause
  /// filter lets through.
  public mutating func consume(_ frame: Frame) -> Data {
    if retainOriginalPCM { originalPCM.append(frame.pcm) }
    guard filterPauses else { return frame.pcm }
    let audio = pauseFilter.consume(frame.pcm, rms: frame.level)
    if !audio.isEmpty { filteredPCM.append(audio) }
    return audio
  }

  /// Collects frames until the capture ends, off the caller's actor. `onFrame` sees each frame,
  /// `onAudio` each piece of audio to pass on. What was collected stays when the capture fails,
  /// for a retry.
  public mutating func drain(
    _ frames: AsyncThrowingStream<Frame, Error>, onFrame: @Sendable (Frame) -> Void,
    onAudio: @Sendable (Data) -> Void
  ) async throws {
    for try await frame in frames {
      try Task.checkCancellation()
      onFrame(frame)
      let audio = consume(frame)
      if !audio.isEmpty { onAudio(audio) }
    }
  }
}

/// Hands values produced off the main actor to main-actor code in order, without making the
/// producer wait. At most one main-actor job is pending; it delivers everything pushed meanwhile.
public final class MainActorRelay<Element: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var pending: [Element] = []
  private var scheduled = false
  private let deliver: @MainActor @Sendable ([Element]) -> Void

  public init(deliver: @escaping @MainActor @Sendable ([Element]) -> Void) {
    self.deliver = deliver
  }

  public func push(_ element: Element) {
    lock.lock()
    pending.append(element)
    let schedule = !scheduled
    scheduled = true
    lock.unlock()
    guard schedule else { return }
    Task { @MainActor in self.flush() }
  }

  @MainActor private func flush() {
    lock.lock()
    let batch = pending
    pending = []
    scheduled = false
    lock.unlock()
    deliver(batch)
  }
}
