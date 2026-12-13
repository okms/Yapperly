import Foundation

/// The extension can outlive a change to the app's permission. iOS still authorizes capture.
public enum KeyboardMicrophone {
  public static func canRequest(extensionGranted: Bool, appGranted: Bool?) -> Bool {
    appGranted ?? extensionGranted
  }
}

/// One visible keyboard, one take. Late callbacks cannot complete another request.
public struct KeyboardTake: Sendable {
  public enum Phase: Sendable { case idle, starting, listening, transcribing }
  public private(set) var phase = Phase.idle
  public private(set) var id: UUID?
  public private(set) var document: UUID?
  private var audio = Data()
  private var streaming = false
  private var byteCount = 0
  public var seconds: Int { byteCount / 32_000 }
  public var atLimit: Bool { byteCount == Self.maximumBytes }
  public static let maximumBytes = 600 * 32_000
  public init() {}

  public mutating func start(document: UUID, fullAccess: Bool, hostBusy: Bool, streaming: Bool = false) throws -> UUID {
    guard fullAccess else { throw Problem("Enable Allow Full Access in Settings.") }
    guard phase == .idle, !hostBusy else { throw Problem("Finish the current dictation first.") }
    let token = UUID()
    self.document = document
    self.streaming = streaming
    id = token
    phase = .starting
    return token
  }

  public mutating func append(_ frame: Data, id: UUID, filtered: Data? = nil) throws {
    guard self.id == id, phase == .starting || phase == .listening else { return }
    guard !frame.isEmpty, frame.count.isMultiple(of: 2),
      frame.count <= Self.maximumBytes - byteCount else { throw Problem("Invalid or oversized recording.") }
    byteCount += frame.count
    if !streaming {
      let stored = filtered ?? frame
      if !stored.isEmpty { audio.append(stored) }
    }
    phase = .listening
  }

  public private(set) var previewText = ""

  /// Each provider update replaces the previous hypothesis. Only finish can deliver text.
  public mutating func preview(_ transcript: Transcript, id: UUID) {
    guard self.id == id, streaming, phase == .listening || phase == .transcribing else { return }
    previewText = Transcript.preview(text: transcript.text, draft: transcript.draft)
  }

  public mutating func finish(id: UUID) throws -> Data {
    guard self.id == id, phase == .listening else { throw Problem("No audio received.") }
    phase = .transcribing
    defer { audio = Data() }
    return audio
  }

  public mutating func complete(_ text: String, id: UUID, document: UUID) -> String? {
    guard self.id == id, phase == .transcribing else { return nil }
    defer { cancel() }
    guard document == self.document, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return text
  }

  public mutating func cancel() { self = Self() }
}

/// Only a fixed code may cross the app boundary, even for errors from system frameworks.
public enum KeyboardNotice: String, LocalizedError, Sendable {
  case setup, providerFailed
  case checkingLanguage, openingMicrophone, listening, transcribing
  case unsupportedLanguage, missingLanguage, permission, unsupported, ended, format, busy
  case interrupted, timeout, audio, destination, noSpeech, recognition

  public var errorDescription: String? {
    switch self {
    case .setup: "Open Yapperly and save your provider key."
    case .providerFailed: "Cloud dictation failed. Check connection, model and key."
    case .checkingLanguage: "Last step — checking the speech language."
    case .openingMicrophone: "Last step — starting the microphone."
    case .listening: "Last step — receiving microphone audio."
    case .transcribing: "Last step — transcribing audio."
    case .unsupportedLanguage: "Apple dictation is unavailable for this language. Choose another in Yapperly."
    case .missingLanguage: "In Yapperly Settings, tap Prepare keyboard dictation."
    case .permission: "Open Yapperly and allow microphone access, then retry."
    case .unsupported: "iOS did not expose a microphone to the keyboard."
    case .ended: "iOS ended microphone capture. Tap to retry."
    case .format: "Unsupported audio format. Try the built-in microphone."
    case .busy: "Microphone unavailable. End other recordings and retry."
    case .interrupted: "Microphone interrupted. Try again."
    case .timeout: "No audio arrived within 25 seconds. Check microphone access."
    case .audio: "Keyboard audio failed. Tap to retry."
    case .destination: "Dictation cancelled because the destination changed."
    case .noSpeech: "No speech recognized. Try again."
    case .recognition: "Speech recognition failed. Check the language in Yapperly."
    }
  }

  public static func read(_ file: URL) -> Self? {
    guard let code = try? String(contentsOf: file, encoding: .utf8) else { return nil }
    return Self(rawValue: code)
  }

  public static func save(_ notice: Self?, to file: URL) {
    if let notice {
      try? Data(notice.rawValue.utf8).write(to: file, options: .atomic)
    } else {
      try? FileManager.default.removeItem(at: file)
    }
  }
}

/// Stored as a single device-only Keychain item. Never encode into shared preferences.
public struct KeyboardProvider: Codable, Sendable, Equatable {
  public let options: Options
  public let key: String
  public var requiresSpeechAssets: Bool { options.route.isLocal }

  public init(_ settings: Options, key: String) throws {
    var speech = Options()
    speech.route = settings.route
    speech.model = settings.model
    speech.languageChoices = settings.languageChoices
    if speech.route == .compatible { speech.base = try settings.compatibleAccount }
    if settings.shouldSendSpeechContextHint {
      speech.includeCursorContext = true
      speech.sendSpeechContextHint = true
    }
    try speech.validate()
    self.key = speech.route.isLocal ? "" : key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard speech.route.isLocal || !self.key.isEmpty else { throw KeyboardNotice.setup }
    options = speech
  }

  public func stream(
    _ frames: AsyncThrowingStream<Data, Error>, using socket: any LiveTransport,
    context: DictationContext? = nil,
    update: @escaping @Sendable (Transcript) -> Void
  ) async throws -> String {
    try await withTaskCancellationHandler {
      do {
        try Task.checkCancellation()
        try await socket.open(options, context: context, update: update)
        var filter = PauseFilter()
        for try await frame in frames {
          try Task.checkCancellation()
          let audio = filter.consume(frame)
          guard !audio.isEmpty else { continue }
          try await socket.write(audio)
        }
        try Task.checkCancellation()
        guard filter.sentBytes > 0 else {
          throw KeyboardNotice.noSpeech
        }
        if options.route.needsTrailingSilence, filter.trailingSilenceNeeded > 0 {
          try await socket.write(Data(repeating: 0, count: filter.trailingSilenceNeeded))
        }
        let text = try await socket.finish()
        await socket.close()
        return text
      } catch {
        await socket.close()
        throw error
      }
    } onCancel: {
      Task { await socket.close() }
    }
  }

  public func batch(
    _ pcm: Data,
    trimSilence: Bool = true,
    send: @escaping @Sendable (Options, String, Data) async throws -> String = {
      try await Client.batch($0, key: $1, pcm: $2)
    }
  ) async throws -> String {
    try await batch(pcm, trimSilence: trimSilence, context: nil) { options, key, data, _ in
      try await send(options, key, data)
    }
  }

  public func batch(
    _ pcm: Data,
    trimSilence: Bool = true,
    context: DictationContext?,
    send: @escaping @Sendable (Options, String, Data, DictationContext?) async throws -> String = {
      try await Client.batch($0, key: $1, pcm: $2, context: $3)
    }
  ) async throws -> String {
    guard !requiresSpeechAssets, !options.route.isLive, !pcm.isEmpty, pcm.count.isMultiple(of: 2)
    else { throw KeyboardNotice.audio }
    let payload = trimSilence ? PauseFilter.trim(pcm) : pcm
    guard !payload.isEmpty else { throw KeyboardNotice.noSpeech }
    let ranges = AudioSegments.ranges(in: payload, seconds: 300)
    if ranges.count == 1 {
      try Task.checkCancellation()
      return try await send(options, key, payload[ranges[0]], context)
    }
    let maxConcurrent = 3
    let options = self.options
    let key = self.key
    var results = Array(repeating: "", count: ranges.count)
    try await withThrowingTaskGroup(of: (Int, String).self) { group in
      var nextIndex = 0
      for _ in 0..<min(maxConcurrent, ranges.count) {
        let index = nextIndex
        let slice = payload[ranges[index]]
        let segmentContext = index == 0 ? context : nil
        nextIndex += 1
        group.addTask {
          try Task.checkCancellation()
          return (index, try await send(options, key, slice, segmentContext))
        }
      }
      while let (index, text) = try await group.next() {
        results[index] = text
        if nextIndex < ranges.count {
          let index = nextIndex
          let slice = payload[ranges[index]]
          let segmentContext = index == 0 ? context : nil
          nextIndex += 1
          group.addTask {
            try Task.checkCancellation()
            return (index, try await send(options, key, slice, segmentContext))
          }
        }
      }
    }
    return results.joined(separator: " ")
  }
}
