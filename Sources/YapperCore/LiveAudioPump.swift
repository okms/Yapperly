import Foundation

private struct TransportBox: @unchecked Sendable {
  let transport: any LiveTransport
}

private struct ErrorBox: @unchecked Sendable {
  let error: any Error
}

private enum DrainAction: Sendable {
  case wait
  case write(TransportBox, Data, Int)
}

/// Decouples real-time microphone capture from Live WebSocket setup and network sends.
public actor LiveAudioPump {
  public struct AudioRetention: Sendable, Equatable {
    public let originalPCM: Data
    public let filteredPCM: Data
    public let uploadPCM: Data
    public let hadSpeech: Bool

    public init(
      originalPCM: Data, filteredPCM: Data, uploadPCM: Data, hadSpeech: Bool
    ) {
      self.originalPCM = originalPCM
      self.filteredPCM = filteredPCM
      self.uploadPCM = uploadPCM
      self.hadSpeech = hadSpeech
    }
  }

  private let filterPauses: Bool
  private let retainOriginalPCM: Bool
  private let needsTrailingSilence: Bool
  private let batchBytes: Int
  private let maxBufferedBytes: Int
  private let openTransport: @Sendable () async throws -> any LiveTransport
  private let wakeStream: AsyncStream<Void>
  private let wakeContinuation: AsyncStream<Void>.Continuation

  private var pauseFilter = PauseFilter()
  private var originalPCM = Data()
  private var filteredPCM = Data()
  private var outbound = Data()

  private var transport: (any LiveTransport)?
  private var connectTask: Task<Void, Never>?
  private var connectionStarted = false
  private var openSettled = false
  private var drainTask: Task<Void, Never>?
  private var failure: Error?
  private var cancelled = false
  private var inputClosed = false

  public init(
    filterPauses: Bool,
    retainOriginalPCM: Bool,
    needsTrailingSilence: Bool,
    batchBytes: Int = 1_920,
    maxBufferedBytes: Int = 640_000,
    openTransport: @escaping @Sendable () async throws -> any LiveTransport
  ) {
    self.filterPauses = filterPauses
    self.retainOriginalPCM = retainOriginalPCM
    self.needsTrailingSilence = needsTrailingSilence
    self.batchBytes = max(1, batchBytes)
    self.maxBufferedBytes = max(1, maxBufferedBytes)
    self.openTransport = openTransport
    let (stream, continuation) = AsyncStream<Void>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    wakeStream = stream
    wakeContinuation = continuation
  }

  /// Start the TLS/WebSocket handshake immediately, even before the first frame arrives.
  public func startConnecting() {
    guard !cancelled, failure == nil else { return }
    startConnection()
  }

  /// Record a captured frame and queue its audio for sending. Never waits for the network.
  public func enqueue(_ frame: Frame) throws {
    let outgoing = record(frame)
    if let failure { throw failure }
    if cancelled { throw CancellationError() }
    if !outgoing.isEmpty {
      if outbound.count + outgoing.count > maxBufferedBytes {
        let problem = Problem("Network too slow for live dictation.")
        failure = problem
        drainTask?.cancel()
        wakeDrain()
        throw problem
      }
      outbound.append(outgoing)
    }
    if !connectionStarted { startConnection() }
    startDrainIfNeeded()
    wakeDrain()
  }

  /// Feed every captured frame into the pump until the capture ends. Frames are read on this
  /// actor, so a take that runs on the main actor does not resume it once per frame. `onFrame`
  /// sees each frame first, off the main actor.
  public func consume(
    _ frames: AsyncThrowingStream<Frame, Error>, onFrame: @Sendable (Frame) -> Void
  ) async throws {
    for try await frame in frames {
      try Task.checkCancellation()
      onFrame(frame)
      try enqueue(frame)
    }
  }

  /// Record audio for retry without sending it to the provider.
  public func collectOnly(_ frame: Frame) {
    _ = record(frame)
  }

  public func finish() async throws -> (transcript: String, audio: AudioRetention) {
    inputClosed = true
    if filterPauses && filteredPCM.isEmpty {
      await cancel()
      throw Problem("No speech detected.", reason: .noSpeech)
    }
    if cancelled { throw CancellationError() }
    if let failure {
      await cancel()
      throw failure
    }
    if !connectionStarted { startConnection() }
    startDrainIfNeeded()
    wakeDrain()
    if let drain = drainTask {
      await drain.value
    }
    drainTask = nil
    wakeContinuation.finish()
    if cancelled { throw CancellationError() }
    if let failure {
      await cancel()
      throw failure
    }
    guard let transport else {
      await cancel()
      throw Problem("Live connection unavailable.")
    }
    do {
      if needsTrailingSilence {
        let padBytes = filterPauses ? pauseFilter.trailingSilenceNeeded : 12_800
        if padBytes > 0 {
          try await transport.write(Data(repeating: 0, count: padBytes))
        }
      }
      let transcript = try await transport.finish()
      await transport.close()
      self.transport = nil
      connectTask = nil
      return (transcript, audioSnapshot())
    } catch {
      await transport.close()
      self.transport = nil
      connectTask = nil
      throw error
    }
  }

  public func cancel() async {
    guard !cancelled else { return }
    cancelled = true
    inputClosed = true
    connectTask?.cancel()
    drainTask?.cancel()
    wakeContinuation.finish()
    // Give a handshake that is already completing a brief chance to hand us its transport
    // so it can be closed before cancel returns.
    if connectionStarted && transport == nil && !openSettled {
      let deadline = ContinuousClock.now + .milliseconds(100)
      while !openSettled && transport == nil && ContinuousClock.now < deadline {
        do { try await Task.sleep(for: .milliseconds(2)) } catch { break }
      }
    }
    if let current = transport {
      transport = nil
      await current.close()
    }
    connectTask = nil
    drainTask = nil
  }

  public func audioSnapshot() -> AudioRetention {
    let upload = filterPauses ? filteredPCM : originalPCM
    return AudioRetention(
      originalPCM: originalPCM, filteredPCM: filteredPCM, uploadPCM: upload,
      hadSpeech: !upload.isEmpty)
  }

  private func record(_ frame: Frame) -> Data {
    if retainOriginalPCM { originalPCM.append(frame.pcm) }
    guard filterPauses else { return frame.pcm }
    let outgoing = pauseFilter.consume(frame.pcm, rms: frame.level)
    if !outgoing.isEmpty { filteredPCM.append(outgoing) }
    return outgoing
  }

  private func startConnection() {
    guard !connectionStarted, !cancelled, failure == nil else { return }
    connectionStarted = true
    let open = openTransport
    connectTask = Task.detached(priority: .userInitiated) { [weak self] in
      do {
        let transport = try await open()
        if let pump = self {
          await pump.transportOpened(TransportBox(transport: transport))
        } else {
          await transport.close()
        }
      } catch {
        if let pump = self {
          await pump.transportOpenFailed(ErrorBox(error: error))
        }
      }
    }
  }

  private func startDrainIfNeeded() {
    guard drainTask == nil, !cancelled else { return }
    let stream = wakeStream
    drainTask = Task.detached(priority: .userInitiated) { [weak self] in
      var iterator = stream.makeAsyncIterator()
      while !Task.isCancelled {
        let action: DrainAction?
        if let pump = self {
          action = await pump.nextDrainAction()
        } else {
          return
        }
        guard let action else { return }
        if Task.isCancelled { return }
        switch action {
        case .wait:
          guard await iterator.next() != nil else { return }
        case .write(let box, let data, let count):
          let transport = box.transport
          do {
            try await transport.write(data)
            if let pump = self {
              await pump.writeCompleted(count)
            } else {
              await transport.close()
              return
            }
          } catch {
            if let pump = self {
              await pump.writeFailed(ErrorBox(error: error))
            } else {
              await transport.close()
              return
            }
          }
        }
      }
    }
  }

  private func nextDrainAction() -> DrainAction? {
    if cancelled || failure != nil { return nil }
    guard let transport else {
      if !connectionStarted { startConnection() }
      return .wait
    }
    let pending = outbound.count
    if pending >= batchBytes || (inputClosed && pending > 0) {
      let count = min(batchBytes, pending)
      let data = Data(outbound.prefix(count))
      return .write(TransportBox(transport: transport), data, count)
    }
    if inputClosed { return nil }
    return .wait
  }

  private func writeCompleted(_ count: Int) {
    let remove = min(max(0, count), outbound.count)
    if remove > 0 { outbound.removeFirst(remove) }
    wakeDrain()
  }

  private func writeFailed(_ box: ErrorBox) {
    if cancelled { return }
    if failure == nil { failure = box.error }
    wakeDrain()
  }

  private func transportOpened(_ box: TransportBox) async {
    let transport = box.transport
    if cancelled || failure != nil {
      await transport.close()
      openSettled = true
      return
    }
    self.transport = transport
    openSettled = true
    wakeDrain()
  }

  private func transportOpenFailed(_ box: ErrorBox) {
    openSettled = true
    guard !cancelled else { return }
    if failure == nil { failure = box.error }
    wakeDrain()
  }

  private func wakeDrain() {
    _ = wakeContinuation.yield(())
  }
}

public typealias AudioRetention = LiveAudioPump.AudioRetention
