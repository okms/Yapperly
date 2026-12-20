#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import Foundation
import Testing

@testable import YapperCore

private final class AttemptCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var attempts = 0

  func next() -> Int {
    lock.lock()
    defer { lock.unlock() }
    attempts += 1
    return attempts
  }

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return attempts
  }
}

private func response(_ status: Int) -> HTTPURLResponse {
  HTTPURLResponse(
    url: URL(string: "https://text.example/v1/chat/completions")!, statusCode: status,
    httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
}

@Test func streamingCleanupAndTranslationRequests() throws {
  var options = Options()
  options.editor = .compatible
  options.base = "https://text.example/v1"
  options.textModel = "editor-model"
  options.instruction = "Keep it short"

  let cleanup = try options.cleanupRequest("Hello", stream: true)
  #expect(cleanup.httpMethod == "POST")
  #expect(cleanup.value(forHTTPHeaderField: "Content-Type") == "application/json")
  #expect(cleanup.value(forHTTPHeaderField: "Accept") == "text/event-stream")
  let cleanupBody = try #require(cleanup.httpBody)
  let cleanupJSON = try #require(JSONSerialization.jsonObject(with: cleanupBody) as? [String: Any])
  #expect(cleanupJSON["stream"] as? Bool == true)
  #expect(cleanupJSON["temperature"] == nil)
  #expect(cleanupJSON["max_tokens"] == nil)

  let defaultCleanup = try options.cleanupRequest("Hello")
  #expect(defaultCleanup.value(forHTTPHeaderField: "Accept") == nil)
  let defaultCleanupBody = try #require(defaultCleanup.httpBody)
  let defaultCleanupJSON = try #require(
    JSONSerialization.jsonObject(with: defaultCleanupBody) as? [String: Any])
  #expect(defaultCleanupJSON["stream"] == nil)

  let translation = try options.translationRequest("Hei", to: .german, stream: true)
  #expect(translation.value(forHTTPHeaderField: "Content-Type") == "application/json")
  #expect(translation.value(forHTTPHeaderField: "Accept") == "text/event-stream")
  let translationBody = try #require(translation.httpBody)
  let translationJSON = try #require(
    JSONSerialization.jsonObject(with: translationBody) as? [String: Any])
  #expect(translationJSON["stream"] as? Bool == true)
  #expect(translationJSON["temperature"] == nil)
  #expect(translationJSON["max_tokens"] == nil)

  let defaultTranslation = try options.translationRequest("Hei")
  #expect(defaultTranslation.value(forHTTPHeaderField: "Accept") == nil)
  let defaultTranslationBody = try #require(defaultTranslation.httpBody)
  let defaultTranslationJSON = try #require(
    JSONSerialization.jsonObject(with: defaultTranslationBody) as? [String: Any])
  #expect(defaultTranslationJSON["stream"] == nil)

  let streamedDefaultTarget = try options.translationRequest("Hei", stream: true)
  #expect(streamedDefaultTarget.value(forHTTPHeaderField: "Accept") == "text/event-stream")
  let streamedDefaultBody = try #require(streamedDefaultTarget.httpBody)
  let streamedDefaultJSON = try #require(
    JSONSerialization.jsonObject(with: streamedDefaultBody) as? [String: Any])
  #expect(streamedDefaultJSON["stream"] as? Bool == true)
}

@Test func sseTextAccumulatorParsesChunkedStream() throws {
  let sse = [
    ": keepalive\n\n",
    "event: message\n",
    "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\n",
    "data: {\"choices\":[{\"delta\":{\"content\":\"Hello \"}}]}\n\n",
    "data: {\"choices\":[{\"delta\":{\"content\":\"😀\"}}]}\r\n\r\n",
    "data: {\"choices\":[{\"delta\":{\"content\":\"\"}}]}\n\n",
    "data: {\"choices\":[{\"delta\":{\"content\":\"world\"}}]}\n\n",
    "data: [DONE]\n\n",
  ].joined()
  let bytes = Data(sse.utf8)
  var accumulator = SSETextAccumulator()
  var offset = 0
  while offset < bytes.count {
    let end = min(offset + 5, bytes.count)
    accumulator.ingestBytes(bytes.subdata(in: offset..<end))
    offset = end
  }
  #expect(try accumulator.result() == "Hello 😀world")
  #expect(accumulator.isDone)

  var lineByLine = SSETextAccumulator()
  #expect(lineByLine.ingest(": comment") == false)
  #expect(lineByLine.ingest("") == false)
  #expect(lineByLine.ingest("data: {\"choices\":[{\"delta\":{\"content\":\"Hi\"}}]}\r") == false)
  #expect(
    lineByLine.ingest("data: {\"choices\":[{\"delta\":{\"content\":\" 👋\"}}]}\r\n") == false)
  #expect(try lineByLine.result() == "Hi 👋")
  #expect(lineByLine.ingest("data: [DONE]") == true)
  #expect(lineByLine.isDone)

  let empty = SSETextAccumulator()
  #expect(throws: Problem.self) { try empty.result() }
  var onlySentinel = SSETextAccumulator()
  onlySentinel.ingestBytes(Data(": ping\n\ndata: [DONE]\n\n".utf8))
  #expect(throws: Problem.self) { try onlySentinel.result() }
}

@Test func streamedTextFallsBackToPlainJSON() async throws {
  let json = Data(#"{"choices":[{"message":{"content":"  Fixed.  "}}]}"#.utf8)
  #expect(
    try Options.cleanedStreamOrJSON(json, contentType: "application/json; charset=utf-8")
      == "  Fixed.  ")
  #expect(try Options.cleanedStreamOrJSON(json, contentType: nil) == "  Fixed.  ")

  let sse = Data(
    "data: {\"choices\":[{\"delta\":{\"content\":\"Hi \"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"there\"}}]}\n\ndata: [DONE]\n\n"
      .utf8)
  #expect(try Options.cleanedStreamOrJSON(sse, contentType: "text/event-stream") == "Hi there")
  #expect(try Options.cleanedStreamOrJSON(sse, contentType: nil) == "Hi there")
  #expect(
    try Options.cleanedStreamOrJSON(sse, contentType: "text/event-stream; charset=utf-8")
      == "Hi there")
  #expect(throws: Problem.self) {
    try Options.cleanedStreamOrJSON(Data("data: [DONE]\n\n".utf8), contentType: "text/event-stream")
  }

  var options = Options()
  options.editor = .compatible
  options.base = "https://text.example/v1"
  options.textModel = "editor-model"

  let stream = AsyncThrowingStream<Data, Error> { continuation in
    continuation.yield(json)
    continuation.finish()
  }
  let text = try await Client.polishStreaming(
    "Hello", options: options, key: "test-key", stream: true,
    transport: { request in
      #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
      let body = try #require(request.httpBody)
      let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
      #expect(object["stream"] as? Bool == true)
      return TextStreamResponse(statusCode: 200, contentType: "application/json", chunks: stream)
    })
  #expect(text == "  Fixed.  ")

  let sseStream = AsyncThrowingStream<Data, Error> { continuation in
    continuation.yield(Data("data: {\"choices\":[{\"delta\":{\"content\":\"Hel\"}}]}\n".utf8))
    continuation.yield(Data("data: {\"choices\":[{\"delta\":{\"content\":\"lo\"}}]}\n".utf8))
    continuation.yield(Data("data: [DONE]\n".utf8))
    continuation.finish()
  }
  let streamed = try await Client.polishStreaming(
    "Hello", options: options, key: "test-key", stream: true,
    transport: { _ in
      TextStreamResponse(statusCode: 200, contentType: "text/event-stream", chunks: sseStream)
    })
  #expect(streamed == "Hello")

  let translated = try await Client.translate(
    "Hei", to: .german, options: options, key: "test-key", stream: true, send: { _ in json })
  #expect(translated == "Fixed.")
}

@Test func streamedTextCompletesWhenDoneTokenArrives() async throws {
  var options = Options()
  options.editor = .compatible
  options.base = "https://text.example/v1"
  options.textModel = "editor-model"
  let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
  continuation.yield(Data("data: {\"choices\":[{\"delta\":{\"content\":\"Done\"}}]}\n\n".utf8))
  continuation.yield(Data("data: [DONE]\n\n".utf8))
  // Keep the stream open on purpose: completion must not wait for EOF.
  let clock = ContinuousClock()
  let start = clock.now
  let text = try await Client.polishStreaming(
    "Hello", options: options, key: "test-key", stream: true,
    transport: { _ in
      TextStreamResponse(statusCode: 200, contentType: "text/event-stream", chunks: stream)
    })
  let elapsed = clock.now - start
  continuation.finish()
  #expect(text == "Done")
  #expect(elapsed < .milliseconds(250))
}

@Test func polishSoftTimeoutCancelsPromptly() async throws {
  var options = Options()
  options.editor = .compatible
  options.base = "https://text.example/v1"
  options.textModel = "editor-model"
  let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
  let clock = ContinuousClock()
  let start = clock.now
  do {
    _ = try await Client.polishStreaming(
      "Hello", options: options, key: "test-key", stream: true,
      softTimeout: .milliseconds(10),
      transport: { _ in
        TextStreamResponse(statusCode: 200, contentType: "text/event-stream", chunks: stream)
      })
    Issue.record("Expected soft timeout")
  } catch let problem as Problem {
    #expect(problem.reason == .finalTimeout)
    #expect(problem.errorDescription == "Text edit timed out.")
  } catch {
    Issue.record("Unexpected error: \(error)")
  }
  let elapsed = clock.now - start
  continuation.finish()
  #expect(elapsed < .milliseconds(100))
}

@Test func sendWithRetryRetriesTransientFailuresOnce() async throws {
  let url = URL(string: "https://text.example/v1/chat/completions")!
  let request = URLRequest(url: url)
  let okData = Data(#"{"ok":true}"#.utf8)

  for status in [502, 503, 504] {
    let counter = AttemptCounter()
    let data = try await Client.sendWithRetry(request, retryDelay: .milliseconds(1)) { _ in
      let attempt = counter.next()
      if attempt == 1 { return (Data(), response(status)) }
      return (okData, response(200))
    }
    #expect(data == okData)
    #expect(counter.count == 2)
  }

  let network = AttemptCounter()
  let recovered = try await Client.sendWithRetry(request, retryDelay: .milliseconds(1)) { _ in
    if network.next() == 1 { throw URLError(.networkConnectionLost) }
    return (okData, response(200))
  }
  #expect(recovered == okData)
  #expect(network.count == 2)

  for code in [URLError.Code.timedOut, .cannotConnectToHost, .dnsLookupFailed] {
    let counter = AttemptCounter()
    let data = try await Client.sendWithRetry(request, retryDelay: .milliseconds(1)) { _ in
      if counter.next() == 1 { throw URLError(code) }
      return (okData, response(200))
    }
    #expect(data == okData)
    #expect(counter.count == 2)
  }

  let exhausted = AttemptCounter()
  await #expect(throws: Problem.self) {
    try await Client.sendWithRetry(request, retryDelay: .milliseconds(1)) { _ in
      _ = exhausted.next()
      return (Data(), response(503))
    }
  }
  #expect(exhausted.count == 2)

  let networkExhausted = AttemptCounter()
  do {
    _ = try await Client.sendWithRetry(request, retryDelay: .milliseconds(1)) { _ in
      _ = networkExhausted.next()
      throw URLError(.timedOut)
    }
    Issue.record("Expected URLError")
  } catch let error as URLError {
    #expect(error.code == .timedOut)
  }
  #expect(networkExhausted.count == 2)
}

@Test func sendWithRetryDoesNotRetryClientErrorsOrCancellation() async throws {
  let url = URL(string: "https://text.example/v1/chat/completions")!
  let request = URLRequest(url: url)

  let unauthorized = AttemptCounter()
  do {
    _ = try await Client.sendWithRetry(request, retryDelay: .milliseconds(1)) { _ in
      _ = unauthorized.next()
      return (Data(), response(401))
    }
    Issue.record("Expected access denied")
  } catch let problem as Problem {
    #expect(problem.errorDescription == "Access denied. Check your key and model permissions.")
  }
  #expect(unauthorized.count == 1)

  let forbidden = AttemptCounter()
  await #expect(throws: Problem.self) {
    try await Client.sendWithRetry(request, retryDelay: .milliseconds(1)) { _ in
      _ = forbidden.next()
      return (Data(), response(403))
    }
  }
  #expect(forbidden.count == 1)

  let limited = AttemptCounter()
  do {
    _ = try await Client.sendWithRetry(request, retryDelay: .milliseconds(1)) { _ in
      _ = limited.next()
      return (Data(), response(429))
    }
    Issue.record("Expected rate limit")
  } catch let problem as Problem {
    #expect(problem.reason == .rateLimited(retryAfter: nil))
  }
  #expect(limited.count == 1)

  let badRequest = AttemptCounter()
  do {
    _ = try await Client.sendWithRetry(request, retryDelay: .milliseconds(1)) { _ in
      _ = badRequest.next()
      return (Data(), response(400))
    }
    Issue.record("Expected HTTP error")
  } catch let problem as Problem {
    #expect(problem.errorDescription?.contains("HTTP 400") == true)
  }
  #expect(badRequest.count == 1)

  let cancelled = AttemptCounter()
  await #expect(throws: CancellationError.self) {
    try await Client.sendWithRetry(request, retryDelay: .milliseconds(1)) { _ in
      _ = cancelled.next()
      throw CancellationError()
    }
  }
  #expect(cancelled.count == 1)
}

@Test func preconnectResolvesCloudHostsOnly() {
  var options = Options()
  options.route = .apple
  #expect(Client.speechPreconnectURL(options) == nil)

  options.route = .openAIBatch
  #expect(Client.speechPreconnectURL(options)?.host() == "api.openai.com")
  options.route = .batch
  #expect(Client.speechPreconnectURL(options)?.host() == "generativelanguage.googleapis.com")
  options.route = .deepgramBatch
  #expect(Client.speechPreconnectURL(options)?.host() == "api.deepgram.com")
  options.route = .xaiBatch
  #expect(Client.speechPreconnectURL(options)?.host() == "api.x.ai")

  options.route = .compatible
  options.editor = .compatible
  options.base = "https://text.example/v1"
  #expect(Client.speechPreconnectURL(options)?.host() == "text.example")
  #expect(Client.speechPreconnectURL(options)?.scheme == "https")
  #expect(Client.textPreconnectURL(options)?.host() == "text.example")

  options.editor = .google
  #expect(Client.textPreconnectURL(options)?.host() == "generativelanguage.googleapis.com")
  options.editor = .compatible
  options.base = "http://insecure.example/v1"
  #expect(Client.textPreconnectURL(options) == nil)
  var apple = Options()
  apple.route = .apple
  Client.preconnectSpeech(apple)
}
