import Foundation

public struct Flow: Sendable {
  public enum Phase: Sendable {
    case idle, preparing, recording, finishing, translating, delivering
  }
  public private(set) var phase: Phase = .idle
  public private(set) var id: UUID?
  public init() {}
  public mutating func begin() throws -> UUID {
    guard phase == .idle else { throw Problem("A recording is already active.") }
    let new = UUID()
    id = new
    phase = .preparing
    return new
  }
  public mutating func started(_ token: UUID) -> Bool {
    guard phase == .preparing, id == token else { return false }
    phase = .recording
    return true
  }
  public mutating func stop() -> Bool {
    guard phase == .recording else { return false }
    phase = .finishing
    return true
  }
  /// Translating holds the same recording before committing to another app.
  public mutating func beginTranslation(_ token: UUID) -> Bool {
    guard phase == .finishing, id == token else { return false }
    phase = .translating
    return true
  }
  /// Committing to another app is irreversible. Keep ownership until verification finishes.
  public mutating func beginDelivery(_ token: UUID) -> Bool {
    guard phase == .finishing || phase == .translating, id == token else { return false }
    phase = .delivering
    return true
  }
  public var canCancel: Bool { phase != .idle && phase != .delivering }
  public func livePreview(route: Route, text: String, draft: String) -> String {
    guard route.isLive,
      phase == .recording || phase == .finishing || phase == .translating || phase == .delivering
    else { return "" }
    return Transcript.preview(text: text, draft: draft)
  }
  public func canExpire(_ token: UUID) -> Bool {
    (phase == .finishing || phase == .translating) && id == token
  }
  public mutating func complete(_ token: UUID) -> Bool {
    guard phase == .finishing || phase == .translating || phase == .delivering, id == token
    else { return false }
    phase = .idle
    id = nil
    return true
  }
  public mutating func cancel() {
    guard canCancel else { return }
    phase = .idle
    id = nil
  }
}

public struct Handoff: Codable, Sendable {
  public enum Action: String, Codable, Sendable {
    case recording, stop, waiting, deliver, cancel, failed
  }
  public let id: UUID
  public let stamp: Date
  public let action: Action
  public let text: String
  public init(id: UUID, stamp: Date = Date(), action: Action, text: String = "") {
    self.id = id
    self.stamp = stamp
    self.action = action
    self.text = text
  }
  public func valid(at now: Date = Date()) -> Bool {
    let age = now.timeIntervalSince(stamp)
    guard age.isFinite, (0..<120).contains(age), text.utf8.count <= 65_536 else { return false }
    switch action {
    case .deliver: return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    case .failed:
      return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= 512
    case .recording, .stop, .waiting, .cancel: return text.isEmpty
    }
  }
}
