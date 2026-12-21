import Foundation

/// The extension can outlive a change to the app's permission. iOS still authorizes capture.
public enum KeyboardMicrophone {
  public static func canRequest(extensionGranted: Bool, appGranted: Bool?) -> Bool {
    appGranted ?? extensionGranted
  }
}

/// One visible keyboard, one take. Late callbacks cannot complete another request.
public struct KeyboardTake: Sendable {
  public enum Phase: Sendable { case idle, starting, listening, transcribing, translating }
  public private(set) var phase = Phase.idle
  public private(set) var id: UUID?
  public private(set) var document: UUID?
  private var audio = Data()
  private var streaming = false
  private var translate = false
  private var byteCount = 0
  public var seconds: Int { byteCount / 32_000 }
  public var atLimit: Bool { byteCount == Self.maximumBytes }
  public static let maximumBytes = 600 * 32_000
  public init() {}

  public mutating func start(document: UUID?, fullAccess: Bool, hostBusy: Bool, streaming: Bool = false) throws -> UUID {
    guard fullAccess else { throw Problem("Enable Allow Full Access in Settings.") }
    guard phase == .idle, !hostBusy else { throw Problem("Finish the current dictation first.") }
    guard let document else { throw KeyboardNotice.destination }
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

  public mutating func finish(id: UUID, translate: Bool = false) throws -> Data {
    guard self.id == id, phase == .listening else { throw Problem("No audio received.") }
    phase = .transcribing
    self.translate = translate
    defer { audio = Data() }
    return audio
  }

  /// Moves a transcribed take into translation and returns the text to translate.
  /// Nil means the take was finished as spoken, or there is nothing to translate.
  public mutating func beginTranslation(_ text: String, id: UUID) -> String? {
    guard self.id == id, phase == .transcribing, translate,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    phase = .translating
    previewText = String(text.suffix(256))
    return text
  }

  public mutating func complete(_ text: String, id: UUID, document: UUID) -> String? {
    guard self.id == id, phase == .transcribing || phase == .translating else { return nil }
    defer { cancel() }
    guard document == self.document, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return text
  }

  /// What a take that has stopped listening still owes, for whoever outlives its keyboard.
  public struct Detached: Sendable, Equatable {
    public let document: UUID
    /// Translation was chosen at Finish and has not started yet.
    public let translate: Bool

    public init(document: UUID, translate: Bool) {
      self.document = document
      self.translate = translate
    }
  }

  /// Hands over a take whose request is already running and returns this take to idle.
  /// Nil while nothing has been sent, so the caller decides what happens to it.
  public mutating func detach(id: UUID) -> Detached? {
    guard self.id == id, let document, phase == .transcribing || phase == .translating else { return nil }
    defer { cancel() }
    return Detached(document: document, translate: translate && phase == .transcribing)
  }

  public mutating func cancel() { self = Self() }
}

/// A finished take whose keyboard went away or whose field changed. The text lives in memory
/// only and is never inserted unasked: a tap inserts it in the document it was spoken into,
/// and anywhere else it can only be copied.
public struct KeyboardSalvage: Sendable, Equatable {
  public enum Offer: Sendable, Equatable {
    case working
    case insert(String)
    case copy(String)
    case retry
  }

  /// How long an unclaimed result is kept, counted from the interruption.
  public static let lifetime: TimeInterval = 3600
  public let document: UUID
  private let started: Date
  private var text: String?
  private var failed = false

  public init(document: UUID, now: Date = Date()) {
    self.document = document
    started = now
  }

  /// Records how the request ended. A missing or blank result uses `fallback`, such as the
  /// words a live provider had already returned, and otherwise counts as a failure.
  public mutating func resolve(_ result: String?, fallback: String? = nil) {
    text = [result, fallback].compactMap { $0 }
      .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    failed = text == nil
  }

  /// Returns a failed take to working. False when there is nothing to retry.
  public mutating func retry() -> Bool {
    guard failed else { return false }
    failed = false
    return true
  }

  /// Nil once the result has expired.
  public func offer(in document: UUID, now: Date = Date()) -> Offer? {
    guard now.timeIntervalSince(started) < Self.lifetime else { return nil }
    if let text { return document == self.document ? .insert(text) : .copy(text) }
    return failed ? .retry : .working
  }
}

/// Only a fixed code may cross the app boundary, even for errors from system frameworks.
public enum KeyboardNotice: String, LocalizedError, Sendable {
  case setup, providerFailed
  case checkingLanguage, openingMicrophone, listening, transcribing, translating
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
    case .translating: "Last step — translating the text."
    case .unsupportedLanguage: "Apple dictation is unavailable for this language. Choose another in Yapperly."
    case .missingLanguage: "Open Yapperly to finish downloading the speech language."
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

/// A translated insertion that can be swapped with what was spoken, and back again.
public struct KeyboardRevert: Sendable, Equatable {
  public let document: UUID
  /// Exactly what the keyboard inserted, including any leading space.
  public let inserted: String
  /// What replaces it.
  public let original: String
  /// Hosts may expose only the end of a long document. A shorter window proves too little.
  static let minimumWindow = 12

  public init(document: UUID, inserted: String, original: String) {
    self.document = document
    self.inserted = inserted
    self.original = original
  }

  /// True when reverting only removes what the keyboard inserted and restores nothing.
  public var isUndo: Bool { original.isEmpty }

  /// An undo removes the inserted text; nothing replaces it.
  public static func undo(document: UUID, inserted: String) -> KeyboardRevert {
    KeyboardRevert(document: document, inserted: inserted, original: "")
  }

  /// The number of backward deletions that remove the insertion, or nil unless the text
  /// before the cursor still ends with it.
  public func deletions(document: UUID, before: String?) -> Int? {
    guard document == self.document, let before, !inserted.isEmpty else { return nil }
    if before.hasSuffix(inserted) { return inserted.count }
    guard before.count >= Self.minimumWindow, inserted.hasSuffix(before) else { return nil }
    return inserted.count
  }

  /// The same pair after a swap: the other wording is now in the document.
  public var swapped: KeyboardRevert {
    KeyboardRevert(document: document, inserted: original, original: inserted)
  }
}

/// The text provider for keyboard translation. Stored in its own device-only Keychain item
/// and never encoded into shared preferences.
public struct KeyboardTranslator: Codable, Sendable, Equatable {
  public let options: Options
  public let key: String
  public var target: TranslationTarget { options.translationTarget }

  public init(_ settings: Options, key: String) throws {
    var text = Options()
    text.editor = settings.editor
    text.textModel = settings.textModel
    if text.editor == .compatible { text.base = try settings.compatibleAccount }
    text.translate = true
    text.translationTarget = settings.translationTarget
    text.writingRules = settings.writingRules
    _ = try text.translationRequest("")
    self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !self.key.isEmpty else { throw KeyboardNotice.setup }
    options = text
  }

  public func translate(_ text: String) async throws -> String {
    try await Client.translate(text, options: options, key: key)
  }
}

/// The text provider for keyboard cleanup, paired with per-preset instructions. Stored in
/// its own device-only Keychain item and never encoded into shared preferences. Only the
/// settings cleanup needs travel here: never voice options, never the speech key.
public struct KeyboardCleaner: Codable, Sendable, Equatable {
  /// Sanitized text-editor options: editor, text model, compatible base, polish, prompt
  /// and writing rules.
  public let options: Options
  public let key: String
  /// Custom cleanup instruction per preset, when the preset defines one.
  public let presetPrompts: [UUID: String]
  /// Presets that keep the spoken text as-is, so no cleanup request is sent for them.
  public let presetSkipsCleanup: [UUID]

  public init(_ settings: Options, style: StudioStyle = StudioStyle(), key: String) throws {
    var text = Options()
    text.editor = settings.editor
    text.textModel = settings.textModel
    if text.editor == .compatible { text.base = try settings.compatibleAccount }
    text.polish = true
    text.instruction = settings.instruction
    text.writingRules = settings.writingRules
    _ = try text.cleanupRequest("")
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw KeyboardNotice.setup }
    self.key = trimmed
    var prompts: [UUID: String] = [:]
    var skips: [UUID] = []
    for preset in style.presets {
      if preset.skipsCleanup {
        skips.append(preset.id)
      } else if !preset.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        prompts[preset.id] = preset.instruction
      }
    }
    presetPrompts = prompts
    presetSkipsCleanup = skips
    options = text
  }

  /// True when the selected preset keeps the text as spoken and skips cleanup entirely.
  public func skipsCleanup(for presetID: UUID?) -> Bool {
    guard let presetID else { return false }
    return presetSkipsCleanup.contains(presetID)
  }

  /// Cleanup options for a preset, with its custom instruction when it defines one.
  public func options(for presetID: UUID?) -> Options {
    var result = options
    if let presetID, let custom = presetPrompts[presetID], !custom.isEmpty {
      result.instruction = custom
    }
    return result
  }

  /// Cleans up text, or returns it unchanged for a preset that skips cleanup.
  public func polish(
    _ text: String, presetID: UUID? = nil, softTimeout: Duration? = nil
  ) async throws -> String {
    guard !skipsCleanup(for: presetID) else { return text }
    return try await Client.polish(
      text, options: options(for: presetID), key: key, stream: true, softTimeout: softTimeout)
  }
}

/// Stored as a single device-only Keychain item. Never encode into shared preferences.
public struct KeyboardProvider: Codable, Sendable, Equatable {
  public let options: Options
  public let key: String
  private var storedRules: String?
  public var rules: String { storedRules ?? "" }
  public var requiresSpeechAssets: Bool { options.route.isLocal }

  public init(_ settings: Options, key: String, rules: String = "") throws {
    var speech = Options()
    speech.route = settings.route
    speech.model = settings.model
    speech.languageChoices = settings.languageChoices
    speech.cursorContext = settings.cursorContext
    speech.voiceIsolation = settings.voiceIsolation
    speech.vocabularyHints = settings.vocabularyHints
    speech.speechPrompt = settings.speechPrompt
    if speech.route == .compatible { speech.base = try settings.compatibleAccount }
    try speech.validate()
    self.key = speech.route.isLocal ? "" : key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard speech.route.isLocal || !self.key.isEmpty else { throw KeyboardNotice.setup }
    options = speech
    let trimmedRules = rules.trimmingCharacters(in: .whitespacesAndNewlines)
    storedRules = trimmedRules.isEmpty ? nil : rules
  }

  public func stream(
    _ frames: AsyncThrowingStream<Data, Error>, using socket: any LiveTransport,
    context: CursorContext? = nil,
    update: @escaping @Sendable (Transcript) -> Void
  ) async throws -> String {
    try await withTaskCancellationHandler {
      do {
        try Task.checkCancellation()
        let activeContext = options.cursorContext ? context : nil
        try await socket.open(options, context: activeContext, update: update)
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
    context: CursorContext? = nil,
    send: @escaping @Sendable (Options, String, Data) async throws -> String
  ) async throws -> String {
    guard !requiresSpeechAssets, !options.route.isLive, !pcm.isEmpty, pcm.count.isMultiple(of: 2)
    else { throw KeyboardNotice.audio }
    let payload = trimSilence ? PauseFilter.trim(pcm) : pcm
    guard !payload.isEmpty else { throw KeyboardNotice.noSpeech }
    let ranges = AudioSegments.ranges(in: payload, seconds: 300)
    if ranges.count == 1 {
      try Task.checkCancellation()
      return try await send(options, key, payload[ranges[0]])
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
        nextIndex += 1
        group.addTask {
          try Task.checkCancellation()
          return (index, try await send(options, key, slice))
        }
      }
      while let (index, text) = try await group.next() {
        results[index] = text
        if nextIndex < ranges.count {
          let index = nextIndex
          let slice = payload[ranges[index]]
          nextIndex += 1
          group.addTask {
            try Task.checkCancellation()
            return (index, try await send(options, key, slice))
          }
        }
      }
    }
    return results.joined(separator: " ")
  }

  public func batch(
    _ pcm: Data,
    trimSilence: Bool = true,
    context: CursorContext? = nil
  ) async throws -> String {
    let activeContext = options.cursorContext ? context : nil
    return try await batch(pcm, trimSilence: trimSilence, context: activeContext) {
      try await Client.batch($0, key: $1, pcm: $2, context: activeContext)
    }
  }
}

/// The hosts a keyboard take will call after the user stops, for credential-free preconnects
/// while they speak. A Live take opens its socket at the tap and an on-device take sends nothing,
/// so only a batch speech host is listed. Cleanup and translation hosts follow, each host once.
public enum KeyboardWarmup {
  public static func urls(
    provider: KeyboardProvider, cleaner: KeyboardCleaner?, translator: KeyboardTranslator? = nil,
    presetID: UUID?
  ) -> [URL] {
    var urls: [URL] = []
    // One origin once: hosts compare without case, and HTTPS's default port equals none.
    func origin(_ url: URL) -> String {
      "\(url.host()?.lowercased() ?? ""):\(url.port ?? 443)"
    }
    func add(_ url: URL?) {
      guard let url, !urls.contains(where: { origin($0) == origin(url) }) else { return }
      urls.append(url)
    }
    let route = provider.options.route
    if !route.isLive && !route.isLocal { add(Client.speechPreconnectURL(provider.options)) }
    if let cleaner, !cleaner.skipsCleanup(for: presetID) {
      add(Client.textPreconnectURL(cleaner.options))
    }
    if let translator { add(url(for: translator)) }
    return urls
  }

  /// The translation host alone, for a take whose user asks for translation as they stop.
  public static func url(for translator: KeyboardTranslator) -> URL? {
    Client.textPreconnectURL(translator.options)
  }
}

public enum KeyboardSpeechAssets {
  /// The app and its extension can have separate reservations for the same installed model.
  public static func ensureReady(
    check: () async throws -> Void, reserve: () async throws -> Void
  ) async throws {
    do {
      try await check()
    } catch KeyboardNotice.missingLanguage {
      try Task.checkCancellation()
      try await reserve()
      try Task.checkCancellation()
      try await check()
    }
  }
}
