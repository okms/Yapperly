#if os(macOS)
  import AppKit
  import AudioToolbox
  import CoreAudio
  import Darwin
  import Foundation
  import Security
  import os
#else
  @preconcurrency import AVFoundation
  import Security
  import UIKit
#endif
import YapperCore

#if os(macOS)
  enum MacMemory {
    /// Return freed malloc pages (such as Security's 2.7 MB keychain buffer or closed views) to the OS.
    static func relievePressure() {
      malloc_zone_pressure_relief(nil, 0)
    }
  }
#endif

enum Vault {
  private static let cacheKey = "knownKeyAccounts"

  private static func query(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
      kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Yapperly") + ".provider",
    ]
  }

  /// Non-secret hint indicating whether a credential was last observed in Keychain.
  static func cachedContains(_ account: String) -> Bool? {
    let map = UserDefaults.standard.dictionary(forKey: cacheKey)
    return map?[account] as? Bool
  }

  private static func updateCache(_ account: String, present: Bool) {
    var map = (UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: Bool]) ?? [:]
    if map[account] != present {
      map[account] = present
      UserDefaults.standard.set(map, forKey: cacheKey)
    }
  }

  // A readiness check must never fetch key material or display a Keychain authorization dialog.
  static func contains(_ account: String) -> Bool {
    #if os(macOS)
      defer { MacMemory.relievePressure() }
    #endif
    var q = query(account)
    q[kSecReturnAttributes as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    let found = SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    updateCache(account, present: found)
    return found
  }

  static func read(_ account: String) throws -> String {
    #if os(macOS)
      defer { MacMemory.relievePressure() }
    #endif
    var q = query(account)
    q[kSecReturnData as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &item)
    if status == errSecItemNotFound {
      updateCache(account, present: false)
      return ""
    }
    guard status == errSecSuccess, let bytes = item as? Data else {
      throw Problem("Keychain access failed (\(status)).")
    }
    updateCache(account, present: !bytes.isEmpty)
    return String(decoding: bytes, as: UTF8.self)
  }

  static func save(_ value: String, for account: String) throws {
    #if os(macOS)
      defer { MacMemory.relievePressure() }
    #endif
    var q = query(account)
    let data = value.trimmingCharacters(in: .whitespacesAndNewlines)
    #if os(iOS)
      // Revoke the entire keyboard bundle, including older single-profile formats.
      UserDefaults.standard.removeObject(forKey: "publishedKeyboardSignature")
      if Bridge.hasPublishedKeyboard {
        try Bridge.clearProvider()
      }
    #endif
    if data.isEmpty {
      let status = SecItemDelete(q as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw Problem("Keychain deletion failed.")
      }
      updateCache(account, present: false)
      return
    }
    let attr = [kSecValueData as String: Data(data.utf8)]
    var status = SecItemUpdate(q as CFDictionary, attr as CFDictionary)
    if status == errSecItemNotFound {
      q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      q.merge(attr) { _, new in new }
      status = SecItemAdd(q as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw Problem("Keychain write failed (\(status)).") }
    updateCache(account, present: true)
  }
}

#if os(macOS)
  private final class AudioQueueContext: @unchecked Sendable {
    let sink: AsyncThrowingStream<Frame, Error>.Continuation
    let onLevel: @Sendable (Float) -> Void
    let isolation: VoiceIsolationPipe?
    private let draining = OSAllocatedUnfairLock(initialState: false)

    init(
      sink: AsyncThrowingStream<Frame, Error>.Continuation,
      isolation: VoiceIsolationPipe?,
      onLevel: @escaping @Sendable (Float) -> Void
    ) {
      self.sink = sink
      self.isolation = isolation
      self.onLevel = onLevel
    }

    /// Isolated audio leaves in frames no longer than the microphone's own.
    func deliver(_ pcm: Data) {
      for frame in VoiceIsolationPipe.frames(pcm, limit: Int(Microphone.bufferByteSize)) {
        onLevel(frame.level)
        if case .dropped = sink.yield(frame) {
          sink.finish(throwing: Problem("Network too slow for live dictation."))
        }
      }
    }

    var isDraining: Bool { draining.withLock { $0 } }
    func markDraining() { draining.withLock { $0 = true } }
  }

  private func audioQueueInputCallback(
    _ inUserData: UnsafeMutableRawPointer?,
    _ inAQ: AudioQueueRef,
    _ inBuffer: AudioQueueBufferRef,
    _ inStartTime: UnsafePointer<AudioTimeStamp>,
    _ inNumberPacketDescriptions: UInt32,
    _ inPacketDescs: UnsafePointer<AudioStreamPacketDescription>?
  ) {
    guard let inUserData else { return }
    let ctx = Unmanaged<AudioQueueContext>.fromOpaque(inUserData).takeUnretainedValue()
    let byteSize = Int(inBuffer.pointee.mAudioDataByteSize)
    if byteSize >= 2, let isolation = ctx.isolation {
      let pcm = Data(bytes: inBuffer.pointee.mAudioData, count: byteSize / 2 * 2)
      ctx.deliver(isolation.process(pcm))
    } else if byteSize >= 2 {
      let sampleCount = byteSize / 2
      let pcm = Data(bytes: inBuffer.pointee.mAudioData, count: sampleCount * 2)
      let samples = inBuffer.pointee.mAudioData.assumingMemoryBound(to: Int16.self)
      let rms = MicrophoneHistory.rms(samples: UnsafeBufferPointer(start: samples, count: sampleCount))
      ctx.onLevel(rms)
      if case .dropped = ctx.sink.yield(Frame(pcm: pcm, level: rms)) {
        ctx.sink.finish(throwing: Problem("Network too slow for live dictation."))
      }
    }
    if !ctx.isDraining {
      AudioQueueEnqueueBuffer(inAQ, inBuffer, 0, nil)
    }
  }

  @MainActor
  final class Microphone {
    private nonisolated static let bufferCount = 3
    fileprivate nonisolated static let bufferByteSize: UInt32 = 640  // 20 ms at 16 kHz mono Int16
    private nonisolated static let audioQueue = DispatchQueue(
      label: "yapperly.mac.audio", qos: .userInteractive)

    private struct StartedQueue: @unchecked Sendable {
      let queue: AudioQueueRef
      let contextRef: Unmanaged<AudioQueueContext>
      let frames: AsyncThrowingStream<Frame, Error>
      let sink: AsyncThrowingStream<Frame, Error>.Continuation
    }

    private var queue: AudioQueueRef?
    private var contextRef: Unmanaged<AudioQueueContext>?
    private var pipe: AsyncThrowingStream<Frame, Error>.Continuation?

    /// Opens and starts Core Audio capture off `@MainActor` so Live handshakes and HUD updates
    /// overlap cleanly with microphone startup.
    func startAsync(
      voiceIsolation: Bool, onLevel: @escaping @Sendable (Float) -> Void = { _ in }
    ) async throws -> AsyncThrowingStream<Frame, Error> {
      stop()
      let started: StartedQueue = try await withCheckedThrowingContinuation { continuation in
        Self.audioQueue.async {
          do {
            continuation.resume(
              returning: try Self.makeQueue(voiceIsolation: voiceIsolation, onLevel: onLevel))
          } catch {
            continuation.resume(throwing: error)
          }
        }
      }
      if Task.isCancelled {
        Self.teardown(queue: started.queue, contextRef: started.contextRef, pipe: started.sink)
        throw CancellationError()
      }
      queue = started.queue
      contextRef = started.contextRef
      pipe = started.sink
      return started.frames
    }

    func start(voiceIsolation: Bool, onLevel: @escaping @Sendable (Float) -> Void = { _ in })
      throws -> AsyncThrowingStream<Frame, Error>
    {
      stop()
      let started = try Self.makeQueue(voiceIsolation: voiceIsolation, onLevel: onLevel)
      queue = started.queue
      contextRef = started.contextRef
      pipe = started.sink
      return started.frames
    }

    private nonisolated static func makeQueue(
      voiceIsolation: Bool, onLevel: @escaping @Sendable (Float) -> Void
    ) throws -> StartedQueue {
      var format = AudioStreamBasicDescription(
        mSampleRate: 16_000,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
        mBytesPerPacket: 2,
        mFramesPerPacket: 1,
        mBytesPerFrame: 2,
        mChannelsPerFrame: 1,
        mBitsPerChannel: 16,
        mReserved: 0
      )
      let (frames, sink) = AsyncThrowingStream<Frame, Error>.makeStream(
        bufferingPolicy: .bufferingOldest(400))
      // The isolator starts hot from VoiceIsolatorPool when warm, or loads beside capture.
      let context = AudioQueueContext(
        sink: sink, isolation: voiceIsolation ? VoiceIsolationPipe.loading() : nil,
        onLevel: onLevel)
      let box = Unmanaged.passRetained(context)

      var newQueue: AudioQueueRef?
      let createStatus = AudioQueueNewInput(
        &format, audioQueueInputCallback, box.toOpaque(), nil, nil, 0, &newQueue)
      guard createStatus == noErr, let audioQueue = newQueue else {
        box.release()
        throw Problem("Select an available microphone.")
      }

      if let uid = AudioInput.preferredUID() {
        let cfUID = uid as CFString
        let propStatus = withExtendedLifetime(cfUID) {
          var rawRef = Unmanaged.passUnretained(cfUID).toOpaque()
          return AudioQueueSetProperty(
            audioQueue, kAudioQueueProperty_CurrentDevice, &rawRef,
            UInt32(MemoryLayout<UnsafeMutableRawPointer>.size))
        }
        guard propStatus == noErr else {
          AudioQueueDispose(audioQueue, true)
          box.release()
          throw Problem(
            "Couldn’t select the preferred microphone. Check Microphones in Dictation tools.")
        }
      }

      for _ in 0..<Self.bufferCount {
        var buffer: AudioQueueBufferRef?
        let allocStatus = AudioQueueAllocateBuffer(audioQueue, Self.bufferByteSize, &buffer)
        guard allocStatus == noErr, let buffer else {
          AudioQueueDispose(audioQueue, true)
          box.release()
          throw Problem("Audio buffer unavailable.")
        }
        let enqueueStatus = AudioQueueEnqueueBuffer(audioQueue, buffer, 0, nil)
        guard enqueueStatus == noErr else {
          AudioQueueDispose(audioQueue, true)
          box.release()
          throw Problem("Could not prepare microphone capture.")
        }
      }

      let startStatus = AudioQueueStart(audioQueue, nil)
      guard startStatus == noErr else {
        AudioQueueDispose(audioQueue, true)
        box.release()
        throw Problem("Could not start the microphone.")
      }

      return StartedQueue(queue: audioQueue, contextRef: box, frames: frames, sink: sink)
    }

    private nonisolated static func teardown(
      queue: AudioQueueRef?,
      contextRef: Unmanaged<AudioQueueContext>?,
      pipe: AsyncThrowingStream<Frame, Error>.Continuation?
    ) {
      if let box = contextRef {
        box.takeUnretainedValue().markDraining()
      }
      if let audioQueue = queue {
        // Synchronous stop flushes trailing captured buffers before returning.
        AudioQueueStop(audioQueue, true)
        AudioQueueDispose(audioQueue, true)
      }
      if let box = contextRef {
        // The stop above was synchronous, so the voice still inside the isolator follows
        // the last captured frame.
        let context = box.takeUnretainedValue()
        if let isolation = context.isolation { context.deliver(isolation.finish()) }
        box.release()
      }
      pipe?.finish()
    }

    func stop() {
      let activeQueue = queue
      let activeContext = contextRef
      let activePipe = pipe
      queue = nil
      contextRef = nil
      pipe = nil
      guard activeQueue != nil || activeContext != nil || activePipe != nil else { return }
      Self.teardown(queue: activeQueue, contextRef: activeContext, pipe: activePipe)
    }
  }
#else
  @MainActor
  final class Microphone {
    private var engine: AVAudioEngine?
    private var pipe: AsyncThrowingStream<Frame, Error>.Continuation?
    private var isolation: VoiceIsolationPipe?
    private nonisolated static let audioQueue = DispatchQueue(
      label: "yapperly.audio.session", qos: .userInteractive)
    private struct StartedEngine: @unchecked Sendable {
      let engine: AVAudioEngine
      let frames: AsyncThrowingStream<Frame, Error>
      let sink: AsyncThrowingStream<Frame, Error>.Continuation
      let isolation: VoiceIsolationPipe?
    }

    func start(voiceIsolation: Bool, onLevel: @escaping @Sendable (Float) -> Void = { _ in })
      throws -> AsyncThrowingStream<Frame, Error>
    {
      let started = try Self.makeEngine(
        preferredOrder: AudioInput.order, voiceIsolation: voiceIsolation, onLevel: onLevel)
      engine = started.engine
      pipe = started.sink
      isolation = started.isolation
      return started.frames
    }

    /// Configures AVAudioSession and starts AVAudioEngine off the main thread on iOS so UI
    /// animations stay fluid and Live WebSocket handshakes can overlap with microphone startup.
    func startAsync(
      voiceIsolation: Bool, onLevel: @escaping @Sendable (Float) -> Void = { _ in }
    ) async throws -> AsyncThrowingStream<Frame, Error> {
      let preferredOrder = AudioInput.order
      let started: StartedEngine =
        try await withCheckedThrowingContinuation { continuation in
          Self.audioQueue.async {
            do {
              continuation.resume(
                returning: try Self.makeEngine(
                  preferredOrder: preferredOrder, voiceIsolation: voiceIsolation,
                  onLevel: onLevel))
            } catch {
              continuation.resume(throwing: error)
            }
          }
        }
      if Task.isCancelled {
        Self.teardown(engine: started.engine, sink: started.sink, isolation: nil)
        throw CancellationError()
      }
      self.engine = started.engine
      self.pipe = started.sink
      isolation = started.isolation
      return started.frames
    }

    private nonisolated static func makeEngine(
      preferredOrder: [String], voiceIsolation: Bool,
      onLevel: @escaping @Sendable (Float) -> Void
    ) throws -> StartedEngine {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
      // Set preferred input and IO buffer duration BEFORE setActive(true) to avoid a second route reconfiguration.
      if !preferredOrder.isEmpty, let inputs = session.availableInputs,
        let uid = InputPriority.first(preferredOrder, available: Set(inputs.map(\.uid))),
        let match = inputs.first(where: { $0.uid == uid })
      {
        try session.setPreferredInput(match)
      } else {
        try session.setPreferredInput(nil)
      }
      try? session.setPreferredIOBufferDuration(0.04)
      try session.setActive(true)
      let engine = AVAudioEngine()
      let input = engine.inputNode
      let format = input.outputFormat(forBus: 0)
      let resampler = try Resampler(format)
      let (frames, sink) = AsyncThrowingStream<Frame, Error>.makeStream(
        bufferingPolicy: .bufferingOldest(400))
      // The isolator loads beside the session, so the microphone opens as fast as before. It
      // works on the converted audio and leaves the session and the engine as they were.
      let isolation = voiceIsolation ? VoiceIsolationPipe.loading() : nil
      Self.attach(input, format, resampler, isolation, sink, onLevel)
      engine.prepare()
      try engine.start()
      return StartedEngine(engine: engine, frames: frames, sink: sink, isolation: isolation)
    }

    private nonisolated static func attach(
      _ input: AVAudioInputNode, _ format: AVAudioFormat, _ resampler: Resampler,
      _ isolation: VoiceIsolationPipe?,
      _ sink: AsyncThrowingStream<Frame, Error>.Continuation,
      _ onLevel: @escaping @Sendable (Float) -> Void
    ) {
      // 2048 samples (~42.7 ms at 48 kHz) halves first-frame capture latency compared to 4096.
      input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
        do {
          let frame = try resampler.convert(buffer)
          guard let isolation else {
            if !frame.pcm.isEmpty { onLevel(frame.level) }
            if case .dropped = sink.yield(frame) {
              sink.finish(throwing: Problem("Network too slow for live dictation."))
            }
            return
          }
          // Isolated audio leaves in frames no longer than this one.
          let ready = isolation.process(frame.pcm)
          for isolated in VoiceIsolationPipe.frames(ready, limit: max(640, frame.pcm.count)) {
            onLevel(isolated.level)
            if case .dropped = sink.yield(isolated) {
              sink.finish(throwing: Problem("Network too slow for live dictation."))
            }
          }
        } catch { sink.finish(throwing: error) }
      }
    }

    private nonisolated static func teardown(
      engine: AVAudioEngine?, sink: AsyncThrowingStream<Frame, Error>.Continuation?,
      isolation: VoiceIsolationPipe?
    ) {
      engine?.stop()
      engine?.inputNode.removeTap(onBus: 0)
      // The voice still inside the isolator follows the last captured frame.
      if let isolation, let sink {
        for frame in VoiceIsolationPipe.frames(isolation.finish(), limit: 1_280) {
          sink.yield(frame)
        }
      }
      sink?.finish()
      Self.audioQueue.async {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      }
    }

    func stop() {
      let activeEngine = engine
      let activeSink = pipe
      let activeIsolation = isolation
      engine = nil
      pipe = nil
      isolation = nil
      guard activeEngine != nil || activeSink != nil else { return }
      Self.teardown(engine: activeEngine, sink: activeSink, isolation: activeIsolation)
    }
  }
#endif

@discardableResult
@MainActor func copyText(_ value: String) -> Bool {
  #if os(iOS)
    UIPasteboard.general.string = value
    return true
  #else
    let board = NSPasteboard.general
    board.clearContents()
    return board.setString(value, forType: .string) && board.string(forType: .string) == value
  #endif
}
