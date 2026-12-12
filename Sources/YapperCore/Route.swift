import Foundation

public enum Route: String, Codable, CaseIterable, Sendable {
    case live, batch, compatible
    public func resolve(_ name: String) throws -> String {
        var id = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if self != .compatible && id.hasPrefix("models/") { id.removeFirst(7) }
        guard !id.isEmpty, !id.contains(where: { $0.isWhitespace }) else {
            throw Problem("Enter a model identifier without spaces.")
        }
        if self == .compatible { return id }
        guard !id.contains("/") else { throw Problem("Use a bare Gemini ID or one models/ prefix.") }
        switch id.lowercased() {
        case "gemini-4-live":
            throw Problem("Conversational audio needs a different client. Select Gemini Transcribe Live 1.")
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
    public init(_ message: String) { errorDescription = message }
}
