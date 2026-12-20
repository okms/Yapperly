import Foundation

public enum Route: String, Codable, CaseIterable, Sendable {
  case live, batch, openAILive, openAIBatch, xaiLive, xaiBatch, deepgramLive, deepgramBatch,
    compatible, apple
  public var isLive: Bool { [.live, .openAILive, .xaiLive, .deepgramLive].contains(self) }
  /// OpenAI Realtime uses manual commit without VAD, so trailing zero-audio padding wastes tokens.
  public var needsTrailingSilence: Bool { isLive && self != .openAILive }
  public var isLocal: Bool { self == .apple }
  /// Speech routes that accept a free-form transcription prompt alongside vocabulary terms.
  public var acceptsSpeechPrompt: Bool {
    [.openAILive, .openAIBatch, .compatible].contains(self)
  }
  /// User-facing explanation of how this route uses dictionary hints and speech instructions.
  public var speechHintSupport: String {
    switch self {
    case .live, .batch:
      "Your dictionary terms are sent as speech biasing hints."
    case .openAILive, .openAIBatch, .compatible:
      "Your dictionary terms and optional speech model instructions are sent as a transcription prompt."
    case .deepgramLive, .deepgramBatch:
      "Your dictionary terms are sent as keyterms (nova-3 and nova-3-general) or single-word keywords (older models)."
    case .xaiLive, .xaiBatch:
      "Up to 100 of your dictionary terms (50 characters each) are sent as keyterms."
    case .apple:
      "The first 100 dictionary terms are used as hints on this device."
    }
  }
  public var provider: String {
    switch self {
    case .live, .batch: "Google"
    case .openAILive, .openAIBatch: "OpenAI"
    case .xaiLive, .xaiBatch: "xAI"
    case .deepgramLive, .deepgramBatch: "Deepgram"
    case .compatible: "Custom"
    case .apple: "On-device"
    }
  }
  public var defaultModel: String {
    switch self {
    case .live: "gemini-transcribe-live-1"
    case .batch: "gemini-transcribe-1"
    case .openAILive: "gpt-live-transcribe"
    case .openAIBatch: "gpt-transcribe"
    case .xaiLive, .xaiBatch: "grok-voice-transcribe-2.0"
    case .deepgramLive, .deepgramBatch: "nova-3"
    case .compatible: "whisper-1"
    case .apple: "apple-speech"
    }
  }
  public func resolve(_ name: String) throws -> String {
    var id = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if self == .apple {
      guard id == LocalModels.appleSpeech || LocalModels.model(id) != nil else {
        throw Problem("Choose an on-device speech model.")
      }
      return id
    }
    if (self == .live || self == .batch) && id.hasPrefix("models/") { id.removeFirst(7) }
    guard !id.isEmpty, !id.contains(where: { $0.isWhitespace }) else {
      throw Problem("Enter a model identifier without spaces.")
    }
    if self != .live && self != .batch { return id }
    guard !id.contains("/") else { throw Problem("Use a bare Gemini ID or one models/ prefix.") }
    switch id.lowercased() {
    case "gemini-4-live":
      throw Problem(
        "Conversational audio needs a different client. Select Gemini Transcribe Live 1.")
    case "gemini-transcribe-live-1", "gemini-3.5-transcribe-live":
      guard self == .live else { throw Problem("Select Gemini Live for this model.") }
    case "gemini-transcribe-1", "gemini-3.5-transcribe":
      guard self == .batch else { throw Problem("Select Gemini batch for this model.") }
    default: break
    }
    return id
  }
}

public struct Problem: LocalizedError, Sendable {
  public let errorDescription: String?
  public enum Reason: Sendable, Equatable {
    case noSpeech, finalTimeout, other, quotaExhausted
    case rateLimited(retryAfter: Int?)
  }
  public let reason: Reason
  public init(_ message: String, reason: Reason = .other) {
    errorDescription = message
    self.reason = reason
  }
}
