import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

protocol OpenAIChannel: Sendable {
  func send(_ text: String) async throws
  func receive() async throws -> String
  func close() async
}

private final class OpenAIWebSocket: OpenAIChannel, @unchecked Sendable {
  private let socket: URLSessionWebSocketTask
  init(key: String) throws {
    var request = URLRequest(
      url: URL(string: "wss://api.openai.com/v1/realtime?intent=transcription")!)
    request.timeoutInterval = 20
    request = try Client.authorize(request, key: key, google: false)
    socket = Client.session.webSocketTask(with: request)
    socket.resume()
  }
  func send(_ text: String) async throws { try await socket.send(.string(text)) }
  func receive() async throws -> String {
    switch try await socket.receive() {
    case .string(let text): text
    case .data(let data): String(decoding: data, as: UTF8.self)
    @unknown default: throw Problem("OpenAI closed the transcription connection.")
    }
  }
  func close() async { socket.cancel(with: .normalClosure, reason: nil) }
  deinit { socket.cancel(with: .normalClosure, reason: nil) }
}

actor OpenAILive: LiveTransport {
  private let channel: any OpenAIChannel
  private var transcript = Transcript()
  private var reader: Task<Void, Never>?
  private var failure: Error?
  private var phase: Phase = .new
  private var update: @Sendable (Transcript) -> Void = { _ in }
  private var resampler = StreamingUpsampler24()
  private var finishWaiter: CheckedContinuation<String, Error>?
  private var finishTimeout: Task<Void, Never>?
  private enum Phase { case new, connecting, active, finishing, closed }

  init(key: String) throws { channel = try OpenAIWebSocket(key: key) }
  init(channel: any OpenAIChannel) { self.channel = channel }

  func open(_ options: Options, update: @escaping @Sendable (Transcript) -> Void = { _ in })
    async throws
  {
    try await open(options, context: nil, update: update)
  }

  func open(
    _ options: Options, context: CursorContext?,
    update: @escaping @Sendable (Transcript) -> Void = { _ in }
  ) async throws {
    guard options.route == .openAILive else { throw Problem("Select OpenAI Live transcription.") }
    guard phase == .new else { throw Problem("Create a new Live session.") }
    phase = .connecting
    self.update = update
    do {
      let created = try await receiveWithTimeout()
      try validateServerEvent(created, expected: "session.created")
      let model = try Route.openAILive.resolve(options.model)
      var transcription: Wire.Object = ["model": model]
      let hints = Wire.languageHints(options.languageChoices)
      if !hints.isEmpty && (model == "gpt-live-transcribe" || model == "gpt-transcribe") {
        transcription["languages"] = hints
      } else if hints.count == 1 {
        transcription["language"] = hints[0]
      }
      let activeContext = options.cursorContext ? context : nil
      let prompt = Wire.speechPrompt(
        model: model, prompt: options.speechPrompt, vocabulary: options.vocabularyHints,
        context: activeContext)
      if !prompt.isEmpty {
        transcription["prompt"] = prompt
      }
      let session: Wire.Object = [
        "type": "transcription",
        "audio": [
          "input": [
            "format": ["type": "audio/pcm", "rate": 24000],
            "transcription": transcription,
            "turn_detection": NSNull(),
          ] as Wire.Object
        ] as Wire.Object,
      ]
      try await channel.send(Wire.json(["type": "session.update", "session": session]))
      let configured = try await receiveWithTimeout()
      try validateServerEvent(configured, expected: "session.updated")
      guard phase == .connecting else { throw CancellationError() }
      phase = .active
      reader = Task { [weak self, channel] in
        do {
          while !Task.isCancelled {
            let message = try await channel.receive()
            guard let self else { break }
            await self.accept(message)
          }
        } catch { await self?.failed(error) }
      }
    } catch {
      phase = .closed
      await channel.close()
      throw error
    }
  }

  func write(_ pcm: Data) async throws {
    if let failure { throw failure }
    guard phase == .active else { throw Problem("OpenAI Live connection unavailable.") }
    let audio = resampler.convert(pcm)
    guard !audio.isEmpty else { return }
    let append =
      #"{"type":"input_audio_buffer.append","audio":""# + audio.base64EncodedString() + #""}"#
    try await channel.send(append)
  }

  func finish() async throws -> String {
    guard phase == .active else { throw Problem("OpenAI Live connection unavailable.") }
    if let failure { throw failure }
    phase = .finishing
    try await channel.send(#"{"type":"input_audio_buffer.commit"}"#)
    if let failure { throw failure }
    if !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return transcript.text
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        if phase != .finishing {
          continuation.resume(throwing: CancellationError())
          return
        }
        if let failure {
          continuation.resume(throwing: failure)
          return
        }
        if !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          continuation.resume(returning: transcript.text)
          return
        }
        finishWaiter = continuation
        finishTimeout = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(12)) } catch { return }
          await self?.resolveFinish(
            .failure(
              Problem(
                "No final OpenAI transcription arrived. Check the connection and retry.",
                reason: .finalTimeout)))
        }
      }
    } onCancel: {
      Task { await self.resolveFinish(.failure(CancellationError())) }
    }
  }

  func close() async {
    guard phase != .closed else { return }
    phase = .closed
    resolveFinish(.failure(CancellationError()))
    reader?.cancel()
    reader = nil
    await channel.close()
  }

  private func resolveFinish(_ result: Result<String, Error>) {
    finishTimeout?.cancel()
    finishTimeout = nil
    guard let waiter = finishWaiter else { return }
    finishWaiter = nil
    waiter.resume(with: result)
  }

  private func receiveWithTimeout() async throws -> String {
    try await withThrowingTaskGroup(of: String.self) { group in
      group.addTask { try await self.channel.receive() }
      group.addTask {
        try await Task.sleep(for: .seconds(12))
        await self.channel.close()
        throw Problem("OpenAI transcription setup timed out.")
      }
      guard let result = try await group.next() else {
        throw Problem("OpenAI setup ended unexpectedly.")
      }
      group.cancelAll()
      return result
    }
  }

  private func validateServerEvent(_ text: String, expected: String) throws {
    let object = try Self.object(text)
    if object["type"] as? String == "error" || object["error"] != nil {
      throw Problem("OpenAI rejected the transcription setup. Check the API key and model.")
    }
    guard object["type"] as? String == expected else {
      throw Problem("OpenAI did not acknowledge transcription setup.")
    }
  }

  private func accept(_ text: String) {
    guard phase == .active || phase == .finishing else { return }
    do {
      let object = try Self.object(text)
      let type = object["type"] as? String ?? ""
      if type == "error" || object["error"] != nil {
        let error = Problem("OpenAI transcription failed. Check the API key, model and connection.")
        failure = error
        resolveFinish(.failure(error))
        return
      }
      switch type {
      case "conversation.item.input_audio_transcription.delta":
        if let delta = object["delta"] as? String {
          transcript.accept(.draft(transcript.draft + delta))
          update(transcript)
        }
      case "conversation.item.input_audio_transcription.completed":
        let final = object["transcript"] as? String ?? ""
        transcript.accept(.final(final))
        update(transcript)
        if phase == .finishing && !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          resolveFinish(.success(transcript.text))
        }
      case "conversation.item.input_audio_transcription.failed":
        let error = Problem(
          "OpenAI could not transcribe the audio. Check the selected model and retry.")
        failure = error
        resolveFinish(.failure(error))
      default: break
      }
    } catch {
      failure = error
      resolveFinish(.failure(error))
    }
  }

  private func failed(_ error: Error) {
    if phase == .active || phase == .finishing {
      failure = error
      resolveFinish(.failure(error))
    }
  }

  private static func object(_ text: String) throws -> Wire.Object {
    guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Wire.Object
    else {
      throw Problem("OpenAI sent an invalid transcription event.")
    }
    return object
  }

  static func resample16kTo24k(_ pcm: Data) -> Data {
    var converter = StreamingUpsampler24()
    return converter.convert(pcm)
  }
}

struct StreamingUpsampler24 {
  private var totalInput = 0
  private var previous: Int16?
  private var nextOutputNumerator = 0

  mutating func convert(_ pcm: Data) -> Data {
    let count = pcm.count / 2
    guard count > 0 else { return Data() }
    let inputBase = totalInput
    let prevSample = previous ?? 0
    totalInput += count
    let lastIndex = totalInput - 1
    let maxNumerator = lastIndex * 3
    let outSamples =
      nextOutputNumerator <= maxNumerator ? ((maxNumerator - nextOutputNumerator) / 2 + 1) : 0

    return pcm.withUnsafeBytes { srcRaw in
      let lastIncoming = Int16(
        littleEndian: srcRaw.loadUnaligned(fromByteOffset: (count - 1) * 2, as: Int16.self))
      defer { previous = lastIncoming }
      guard outSamples > 0 else { return Data() }

      var output = Data(count: outSamples * 2)
      var numerator = nextOutputNumerator
      output.withUnsafeMutableBytes { dstRaw in
        guard let dst = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }

        @inline(__always)
        func sampleAt(_ index: Int) -> Int {
          let local = index - inputBase
          if local < 0 { return Int(prevSample) }
          return Int(
            Int16(littleEndian: srcRaw.loadUnaligned(fromByteOffset: local &* 2, as: Int16.self)))
        }

        var outOffset = 0
        for _ in 0..<outSamples {
          let leftIndex = numerator / 3
          let fraction = numerator - leftIndex * 3
          let value: Int16
          if fraction == 0 {
            value = Int16(clamping: sampleAt(leftIndex))
          } else {
            let left = sampleAt(leftIndex)
            let right = sampleAt(leftIndex + 1)
            value = Int16(clamping: (left * (3 - fraction) + right * fraction) / 3)
          }
          let bits = UInt16(bitPattern: value)
          dst[outOffset] = UInt8(truncatingIfNeeded: bits)
          dst[outOffset + 1] = UInt8(truncatingIfNeeded: bits >> 8)
          outOffset &+= 2
          numerator &+= 2
        }
      }
      nextOutputNumerator = numerator
      return output
    }
  }
}
