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
  public var seconds: Int { audio.count / 32_000 }
  public var atLimit: Bool { audio.count == Self.maximumBytes }
  public static let maximumBytes = 600 * 32_000
  public init() {}

  public mutating func start(document: UUID, fullAccess: Bool, hostBusy: Bool) throws -> UUID {
    guard fullAccess else { throw Problem("Enable Allow Full Access in Settings.") }
    guard phase == .idle, !hostBusy else { throw Problem("Finish the current dictation first.") }
    let token = UUID()
    self.document = document
    id = token
    phase = .starting
    return token
  }

  public mutating func append(_ frame: Data, id: UUID) throws {
    guard self.id == id, phase == .starting || phase == .listening else { return }
    guard !frame.isEmpty, frame.count.isMultiple(of: 2),
      frame.count <= Self.maximumBytes - audio.count else { throw Problem("Invalid or oversized recording.") }
    audio.append(frame)
    phase = .listening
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
