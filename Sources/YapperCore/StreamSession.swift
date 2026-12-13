#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Foundation

protocol Channel: Sendable {
  func send(_ text: String) async throws
  func receive() async throws -> Event
  func close() async
}

private final class GoogleChannel: Channel {
  private let socket: URLSessionWebSocketTask
  init(key: String) throws {
    let endpoint =
      "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
    let request = try Client.authorize(
      URLRequest(url: URL(string: endpoint)!), key: key, google: true)
    socket = Client.session.webSocketTask(with: request)
    socket.resume()
  }
  func send(_ text: String) async throws { try await socket.send(.string(text)) }
  func receive() async throws -> Event {
    switch try await socket.receive() {
    case .string(let text): return try Wire.event(Data(text.utf8))
    case .data(let bytes): return try Wire.event(bytes)
    @unknown default: return .other
    }
  }
  func close() { socket.cancel(with: .normalClosure, reason: nil) }
  deinit { close() }
}

public actor StreamSession {
  private let channel: any Channel
  private let timeout: Duration
  private var transcript = Transcript()
  private var reader: Task<Void, Never>?
  private var failure: Error?
  private var lastUpdate: ContinuousClock.Instant = .now
  private var turnCompleted = false
  private var finishWaiter: CheckedContinuation<Void, Never>?
  private var finishTimer: Task<Void, Never>?
  private enum Phase { case new, connecting, active, finishing, closed }
  private var phase = Phase.new

  public init(key: String) throws {
    channel = try GoogleChannel(key: key)
    timeout = .seconds(8)
  }
  init(channel: any Channel, timeout: Duration = .seconds(8)) {
    self.channel = channel
    self.timeout = timeout
  }

  public func open(_ options: Options, update: @escaping @Sendable (Transcript) -> Void = { _ in })
    async throws
  {
    guard options.route == .live else { throw Problem("Select a Live route.") }
    let setup = try Wire.setup(options.model, languages: options.languageChoices)
    guard phase == .new else { throw Problem("Create a new Live session.") }
    phase = .connecting
    let deadline = Task { [channel] in
      do {
        try await Task.sleep(for: .seconds(12))
        await channel.close()
      } catch {}
    }
    defer { deadline.cancel() }
    try await channel.send(setup)
    guard try await channel.receive() == .ready else {
      throw Problem("Missing Live acknowledgement.")
    }
    guard phase == .connecting else { throw CancellationError() }
    phase = .active
    reader = Task { [weak self, channel] in
      do {
        while !Task.isCancelled {
          let event = try await channel.receive()
          guard let self else { break }
          await self.accept(event, update)
        }
      } catch { await self?.failed(error) }
    }
  }

  private func accept(_ event: Event, _ update: @Sendable (Transcript) -> Void) {
    guard phase == .active || phase == .finishing, event != .other else { return }
    lastUpdate = .now
    if event == .turnComplete {
      turnCompleted = true
    } else {
      turnCompleted = false
      transcript.accept(event)
      update(transcript)
    }
    wakeFinish()
  }
  private func failed(_ error: Error) {
    if phase == .active || phase == .finishing {
      failure = error
      wakeFinish()
    }
  }

  private func wakeFinish() {
    finishTimer?.cancel()
    finishTimer = nil
    finishWaiter?.resume()
    finishWaiter = nil
  }

  private func waitForSignal(until wakeTime: ContinuousClock.Instant) async throws {
    try Task.checkCancellation()
    defer {
      finishTimer?.cancel()
      finishTimer = nil
    }
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled || phase != .finishing {
          continuation.resume()
          return
        }
        finishWaiter = continuation
        finishTimer = Task { [weak self] in
          try? await Task.sleep(until: wakeTime, clock: .continuous)
          guard !Task.isCancelled else { return }
          await self?.wakeFinish()
        }
      }
    } onCancel: {
      Task { await self.wakeFinish() }
    }
    try Task.checkCancellation()
  }

  public func write(_ pcm: Data) async throws {
    if let failure { throw failure }
    guard phase == .active else { throw Problem("Live connection unavailable.") }
    let frame =
      #"{"realtimeInput":{"audio":{"mimeType":"audio/pcm;rate=16000","data":""#
      + pcm.base64EncodedString() + #""}}}"#
    try await channel.send(frame)
  }

  public func finish() async throws -> String {
    guard phase == .active else { throw Problem("Live connection unavailable.") }
    if let failure { throw failure }
    phase = .finishing
    try await channel.send(#"{"realtimeInput":{"audioStreamEnd":true}}"#)
    let end = ContinuousClock.now
    let deadline = end + timeout
    // Return immediately once turnComplete arrives; otherwise keep the 1.2s quiet-window fallback.
    while true {
      guard phase == .finishing else { throw CancellationError() }
      if let failure { throw failure }
      let now = ContinuousClock.now
      if !transcript.text.isEmpty && transcript.draft.isEmpty {
        if turnCompleted { return transcript.text }
        let quietDeadline = max(end, lastUpdate) + .milliseconds(1200)
        if now >= quietDeadline { return transcript.text }
      }
      if now >= deadline {
        throw Problem(
          "No final transcription arrived. Check the connection and retry.", reason: .finalTimeout)
      }
      var nextWake = deadline
      if !transcript.text.isEmpty && transcript.draft.isEmpty {
        let quietDeadline = max(end, lastUpdate) + .milliseconds(1200)
        if quietDeadline < nextWake { nextWake = quietDeadline }
      }
      try await waitForSignal(until: nextWake)
    }
  }

  public func close() async {
    guard phase != .closed else { return }
    phase = .closed
    reader?.cancel()
    reader = nil
    wakeFinish()
    await channel.close()
  }
}
