#if canImport(AudioToolbox)
import AudioToolbox
import Foundation

/// What the unit reads while it renders: the samples of the current slice.
private struct VoiceIsolatorFeed {
  let samples: UnsafeMutablePointer<Float>
  let capacity: Int
  var count: Int
}

private func voiceIsolatorSupply(
  _ refCon: UnsafeMutableRawPointer,
  _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
  _ stamp: UnsafePointer<AudioTimeStamp>,
  _ bus: UInt32,
  _ frames: UInt32,
  _ data: UnsafeMutablePointer<AudioBufferList>?
) -> OSStatus {
  let feed = refCon.assumingMemoryBound(to: VoiceIsolatorFeed.self)
  let wanted = Int(frames)
  guard let data, data.pointee.mNumberBuffers > 0, wanted <= feed.pointee.capacity else {
    return kAudioUnitErr_TooManyFramesToProcess
  }
  // Past the end of a take the unit is fed silence, which pushes out what it still holds.
  let supplied = min(feed.pointee.count, wanted)
  if supplied < wanted {
    (feed.pointee.samples + supplied).update(repeating: 0, count: wanted - supplied)
  }
  if let target = data.pointee.mBuffers.mData {
    target.copyMemory(
      from: UnsafeRawPointer(feed.pointee.samples), byteCount: wanted * MemoryLayout<Float>.size)
  } else {
    data.pointee.mBuffers.mData = UnsafeMutableRawPointer(feed.pointee.samples)
  }
  data.pointee.mBuffers.mDataByteSize = UInt32(wanted * MemoryLayout<Float>.size)
  return noErr
}

/// Apple's sound isolation effect, applied to 16 kHz mono 16-bit audio the app already holds.
/// It keeps the voice and removes other sound on the device. One instance serves one take.
///
/// The system's Voice Isolation microphone mode is a choice only the user can make. This unit
/// is the part an app controls, and it needs no audio session change and no voice-processing
/// input, so it leaves other audio and the capture path alone.
public final class VoiceIsolator: @unchecked Sendable {
  private static let slice = 1_024
  private static let sampleRate = 16_000

  private let unit: AudioUnit
  private let feed: UnsafeMutablePointer<VoiceIsolatorFeed>
  private let source: UnsafeMutablePointer<Float>
  private let rendered: UnsafeMutablePointer<Float>
  private let scratch: UnsafeMutablePointer<Int16>
  private let lock = NSLock()
  private let latency: Int
  // Output samples still to drop so that the take starts where the microphone did.
  private var skip: Int
  private var position: Float64 = 0
  private var finished = false
  private var heard = 0
  private var spent: UInt64 = 0
  private var degraded = false

  /// Nil when the unit is missing or refuses this format. Loading its model can take tens of
  /// milliseconds, so create it away from the main thread and from audio callbacks.
  public init?() {
    var description = AudioComponentDescription(
      componentType: kAudioUnitType_Effect,
      componentSubType: kAudioUnitSubType_AUSoundIsolation,
      componentManufacturer: kAudioUnitManufacturer_Apple,
      componentFlags: 0,
      componentFlagsMask: 0)
    guard let component = AudioComponentFindNext(nil, &description) else { return nil }
    var created: AudioUnit?
    guard AudioComponentInstanceNew(component, &created) == noErr, let unit = created else {
      return nil
    }
    let source = UnsafeMutablePointer<Float>.allocate(capacity: Self.slice)
    let feed = UnsafeMutablePointer<VoiceIsolatorFeed>.allocate(capacity: 1)
    feed.initialize(to: VoiceIsolatorFeed(samples: source, capacity: Self.slice, count: 0))

    var format = AudioStreamBasicDescription(
      mSampleRate: Float64(Self.sampleRate),
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
        | kAudioFormatFlagIsNonInterleaved,
      mBytesPerPacket: 4,
      mFramesPerPacket: 1,
      mBytesPerFrame: 4,
      mChannelsPerFrame: 1,
      mBitsPerChannel: 32,
      mReserved: 0)
    let formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    var callback = AURenderCallbackStruct(
      inputProc: voiceIsolatorSupply, inputProcRefCon: UnsafeMutableRawPointer(feed))
    var slice = UInt32(Self.slice)
    var seconds: Float64 = 0
    var secondsSize = UInt32(MemoryLayout<Float64>.size)
    guard
      AudioUnitSetProperty(
        unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, formatSize)
        == noErr,
      AudioUnitSetProperty(
        unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &format, formatSize)
        == noErr,
      AudioUnitSetProperty(
        unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &slice,
        UInt32(MemoryLayout<UInt32>.size)) == noErr,
      AudioUnitSetProperty(
        unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback,
        UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr,
      AudioUnitInitialize(unit) == noErr,
      AudioUnitGetProperty(
        unit, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &seconds, &secondsSize)
        == noErr,
      seconds >= 0, seconds < 1
    else {
      AudioUnitUninitialize(unit)
      AudioComponentInstanceDispose(unit)
      feed.deallocate()
      source.deallocate()
      return nil
    }
    self.unit = unit
    self.feed = feed
    self.source = source
    rendered = .allocate(capacity: Self.slice)
    scratch = .allocate(capacity: Self.slice)
    latency = Int((seconds * Float64(Self.sampleRate)).rounded())
    skip = latency
  }

  deinit {
    AudioUnitUninitialize(unit)
    AudioComponentInstanceDispose(unit)
    feed.deallocate()
    source.deallocate()
    rendered.deallocate()
    scratch.deallocate()
  }

  /// False once a render failed or the device could not keep up in real time. A degraded unit
  /// is never reused, so the pool discards it instead of handing out a worse take.
  public var isHealthy: Bool {
    lock.withLock { !degraded }
  }

  /// Returns the unit to the start of a take so the next one reuses the loaded model. Only a
  /// healthy unit can be reset; a reset that fails marks the unit degraded and returns false.
  public func reset() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard !degraded else { return false }
    guard AudioUnitReset(unit, kAudioUnitScope_Global, 0) == noErr else {
      degraded = true
      return false
    }
    skip = latency
    position = 0
    finished = false
    heard = 0
    spent = 0
    feed.pointee.count = 0
    return true
  }

  /// Returns the isolated audio that is ready, aligned with the audio passed in so far. The
  /// first frames of a take return less than they were given, because the voice is still
  /// inside the unit; `drain` returns that remainder. A frame is returned unchanged once the
  /// take is drained, if the unit fails, or if this device cannot isolate in real time.
  public func process(_ frame: Data) -> Data {
    lock.lock()
    defer { lock.unlock() }
    let total = frame.count / 2
    guard !finished, total > 0, frame.count % 2 == 0 else { return frame }
    let began = DispatchTime.now().uptimeNanoseconds
    var output = Data(capacity: frame.count)
    var offset = 0
    while offset < total {
      let count = min(Self.slice, total - offset)
      frame.withUnsafeBytes { raw in
        for index in 0..<count {
          let sample = Int16(
            littleEndian: raw.loadUnaligned(fromByteOffset: (offset + index) * 2, as: Int16.self))
          source[index] = Float(sample) / 32_768
        }
      }
      guard render(count, supplied: count, into: &output) else {
        // Keep the rest of the take unprocessed. Only what the unit still held is lost.
        finished = true
        degraded = true
        output.append(frame.suffix((total - offset) * 2))
        return output
      }
      offset += count
    }
    heard += total
    spent += DispatchTime.now().uptimeNanoseconds - began
    // Slower than the microphone would back capture up, so the take continues unprocessed.
    let allowed = Double(heard) / Double(Self.sampleRate) * 0.8 * 1_000_000_000
    if heard >= 2 * Self.sampleRate, Double(spent) > allowed {
      degraded = true
      output.append(flush())
    }
    return output
  }

  /// Ends the take and returns the voice still inside the unit, so the isolated take is as
  /// long as the captured one. Call it once, after the last frame.
  public func drain() -> Data {
    lock.lock()
    defer { lock.unlock() }
    return flush()
  }

  private func flush() -> Data {
    guard !finished else { return Data() }
    finished = true
    guard skip < latency else { return Data() }
    var output = Data(capacity: latency * 2)
    var remaining = latency
    while remaining > 0 {
      let count = min(Self.slice, remaining)
      guard render(count, supplied: 0, into: &output) else {
        degraded = true
        break
      }
      remaining -= count
    }
    return output
  }

  /// Renders one slice from `source` and appends what belongs to the take as 16-bit samples.
  private func render(_ count: Int, supplied: Int, into output: inout Data) -> Bool {
    feed.pointee.count = supplied
    var flags = AudioUnitRenderActionFlags()
    var stamp = AudioTimeStamp()
    stamp.mSampleTime = position
    stamp.mFlags = .sampleTimeValid
    var list = AudioBufferList(
      mNumberBuffers: 1,
      mBuffers: AudioBuffer(
        mNumberChannels: 1, mDataByteSize: UInt32(count * MemoryLayout<Float>.size),
        mData: UnsafeMutableRawPointer(rendered)))
    let status = AudioUnitRender(unit, &flags, &stamp, 0, UInt32(count), &list)
    position += Float64(count)
    guard status == noErr, let data = list.mBuffers.mData,
      Int(list.mBuffers.mDataByteSize) >= count * MemoryLayout<Float>.size
    else { return false }
    // The unit may answer in a buffer of its own instead of filling the one it was given.
    let samples = data.assumingMemoryBound(to: Float.self)
    let dropped = min(skip, count)
    skip -= dropped
    let kept = count - dropped
    for index in 0..<kept {
      let value = (samples[dropped + index] * 32_768).rounded()
      scratch[index] = value.isNaN ? 0 : Int16(max(-32_768, min(32_767, value)))
    }
    output.append(UnsafeBufferPointer(start: scratch, count: kept))
    return true
  }
}

/// A single-slot warm cache of isolators. Loading the unit can take tens of milliseconds, so a
/// finished healthy take is kept around briefly for the next one to start with.
public final class VoiceIsolatorPool: @unchecked Sendable {
  public static let shared = VoiceIsolatorPool()

  private let lock = NSLock()
  private let idleTimeout: Duration
  private var cached: VoiceIsolator?
  private var expiry = DispatchTime.distantFuture
  private var generation = 0
  private var prewarming = false

  public init(idleTimeout: Duration = .seconds(60)) {
    self.idleTimeout = idleTimeout
  }

  /// Takes the warm unit out of the cache, or nil when the cache is empty or its unit expired.
  public func acquire() -> VoiceIsolator? {
    lock.lock()
    defer { lock.unlock() }
    guard let cached else { return nil }
    let warm = DispatchTime.now() <= expiry
    self.cached = nil
    generation += 1
    expiry = .distantFuture
    return warm ? cached : nil
  }

  /// Puts a finished unit back for the next take, but only when it ended cleanly and resets.
  public func release(_ isolator: VoiceIsolator) {
    guard isolator.isHealthy, isolator.reset() else { return }
    lock.lock()
    defer { lock.unlock() }
    storeLocked(isolator)
  }

  /// Loads a unit in the background when the cache is empty, so the next take starts hot.
  public func prewarm() {
    lock.lock()
    guard cached == nil, !prewarming else {
      lock.unlock()
      return
    }
    prewarming = true
    lock.unlock()
    DispatchQueue.global(qos: .utility).async { [weak self] in
      guard let self else { return }
      let isolator = VoiceIsolator()
      self.lock.lock()
      self.prewarming = false
      let empty = self.cached == nil
      self.lock.unlock()
      if empty, let isolator { self.release(isolator) }
    }
  }

  /// Drops the cached unit immediately.
  public func clear() {
    lock.lock()
    defer { lock.unlock() }
    generation += 1
    cached = nil
    expiry = .distantFuture
  }

  private func storeLocked(_ isolator: VoiceIsolator) {
    generation += 1
    cached = isolator
    expiry = deadline(from: .now())
    let token = generation
    // A generation check retires stale eviction work without retaining the pool.
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: expiry) { [weak self] in
      guard let self else { return }
      self.lock.lock()
      defer { self.lock.unlock() }
      guard self.generation == token else { return }
      self.cached = nil
      self.expiry = .distantFuture
    }
  }

  private func deadline(from now: DispatchTime) -> DispatchTime {
    let parts = idleTimeout.components
    let nanos = parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000
    return now + .nanoseconds(Int(clamping: nanos))
  }
}

/// One take's way through the isolator. The microphone starts at once: frames captured while
/// the unit loads wait here and are isolated when it is ready. If it does not load in time,
/// or not at all, they leave unprocessed and the take continues as a plain recording.
public final class VoiceIsolationPipe: @unchecked Sendable {
  private enum Stage {
    case waiting
    case isolating(VoiceIsolator)
    case plain
  }

  private let lock = NSLock()
  private let patienceBytes: Int
  private let pool: VoiceIsolatorPool?
  private var stage = Stage.waiting
  private var backlog = Data()

  /// Waits for `resolve`. Half a second of audio is 16,000 bytes.
  public init(patienceBytes: Int = 16_000) {
    self.patienceBytes = patienceBytes
    pool = nil
  }

  private init(patienceBytes: Int, pool: VoiceIsolatorPool?) {
    self.patienceBytes = patienceBytes
    self.pool = pool
  }

  /// A pipe that starts hot from the pool's warm cache when one is ready, and otherwise loads
  /// a unit in the background.
  public static func loading(pool: VoiceIsolatorPool = .shared) -> VoiceIsolationPipe {
    if let warm = pool.acquire() {
      let pipe = VoiceIsolationPipe(patienceBytes: 16_000, pool: pool)
      pipe.resolve(warm)
      return pipe
    }
    let pipe = VoiceIsolationPipe(patienceBytes: 16_000, pool: pool)
    DispatchQueue.global(qos: .userInitiated).async { pipe.resolve(VoiceIsolator()) }
    return pipe
  }

  /// Supplies the loaded isolator, or nil when there is none. Ignored once the wait is over;
  /// a unit that arrives after the wait ended goes back to the pool instead of being wasted.
  public func resolve(_ isolator: VoiceIsolator?) {
    lock.lock()
    defer { lock.unlock() }
    guard case .waiting = stage else {
      if let isolator, let pool { pool.release(isolator) }
      return
    }
    stage = isolator.map(Stage.isolating) ?? .plain
  }

  /// Returns the audio that is ready to use, which is empty while frames wait.
  public func process(_ pcm: Data) -> Data {
    lock.lock()
    defer { lock.unlock() }
    switch stage {
    case .plain:
      return release(pcm)
    case .isolating(let isolator):
      return isolator.process(release(pcm))
    case .waiting:
      backlog.append(pcm)
      guard backlog.count > patienceBytes else { return Data() }
      stage = .plain
      return release(Data())
    }
  }

  /// Ends the take and returns everything still held. Later frames pass through unchanged.
  public func finish() -> Data {
    lock.lock()
    defer { lock.unlock() }
    defer { stage = .plain }
    guard case .isolating(let isolator) = stage else { return release(Data()) }
    var output = isolator.process(release(Data()))
    output.append(isolator.drain())
    // The pool never calls back into the pipe, so handing the reset unit back here cannot
    // deadlock; the next take that loads from this pool starts hot.
    if let pool { pool.release(isolator) }
    return output
  }

  private func release(_ pcm: Data) -> Data {
    guard !backlog.isEmpty else { return pcm }
    let held = backlog + pcm
    backlog = Data()
    return held
  }

  /// Splits released audio into frames no longer than the microphone's own, each with its
  /// level, so a backlog is judged by the quiet-frame filter in the same steps as live audio.
  public static func frames(_ pcm: Data, limit: Int) -> [Frame] {
    let step = max(2, limit - limit % 2)
    return stride(from: 0, to: pcm.count, by: step).map { offset in
      let part = Data(pcm.dropFirst(offset).prefix(step))
      return Frame(pcm: part, level: MicrophoneHistory.rms(part))
    }
  }
}
#endif
