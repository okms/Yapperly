import Foundation

public enum Retention: String, CaseIterable, Sendable {
  case off = "Off", text = "Text only", audio = "Text and audio"
}

public struct Take: Identifiable, Codable, Sendable {
  public let id: UUID
  public let date: Date
  public let text: String
  public let hasAudio: Bool
}

public struct TakeStore: Sendable {
  private let folder: URL
  private let limit: Int
  public init(folder: URL, limit: Int = 30) {
    self.folder = folder
    self.limit = max(1, limit)
  }
  private var index: URL { folder.appendingPathComponent("index.json") }
  private func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".pcm") }
  public func entries() throws -> [Take] {
    guard FileManager.default.fileExists(atPath: index.path) else { return [] }
    return try JSONDecoder().decode([Take].self, from: Data(contentsOf: index))
  }
  private func write(_ items: [Take]) throws {
    try JSONEncoder().encode(items).write(to: index, options: [.atomic, .completeFileProtection])
  }
  public func save(_ text: String, audio: Data, mode: Retention) throws {
    guard mode != .off else { return }
    var location = folder
    try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    #if canImport(Darwin)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try location.setResourceValues(values)
    #endif
    let take = Take(id: UUID(), date: Date(), text: text, hasAudio: mode == .audio)
    var items = try entries()
    items.insert(take, at: 0)
    if take.hasAudio {
      try audio.write(to: file(take.id), options: [.atomic, .completeFileProtection])
    }
    do { try write(Array(items.prefix(limit))) }
    catch {
      if take.hasAudio { try? FileManager.default.removeItem(at: file(take.id)) }
      throw error
    }
    for old in items.dropFirst(limit) where old.hasAudio {
      try FileManager.default.removeItem(at: file(old.id))
    }
  }
  public func audio(_ take: Take) throws -> Data { try Data(contentsOf: file(take.id)) }
  public func remove(_ take: Take) throws {
    if take.hasAudio, FileManager.default.fileExists(atPath: file(take.id).path) {
      try FileManager.default.removeItem(at: file(take.id))
    }
    try write(entries().filter { $0.id != take.id })
  }
  public func erase() throws {
    if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
  }
}
