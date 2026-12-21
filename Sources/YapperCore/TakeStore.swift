import Foundation

public enum Retention: String, CaseIterable, Sendable {
  case off = "Off", text = "Text only", audio = "Text and audio"
}

public struct Take: Identifiable, Codable, Sendable, Equatable {
  public let id: UUID
  public let date: Date
  public let text: String
  public let hasAudio: Bool
  public let durationSeconds: Int?
  public let routeName: String?
  public let modelName: String?
  public let presetName: String?
  public let wordCount: Int

  public init(
    id: UUID,
    date: Date,
    text: String,
    hasAudio: Bool,
    durationSeconds: Int? = nil,
    routeName: String? = nil,
    modelName: String? = nil,
    presetName: String? = nil,
    wordCount: Int? = nil
  ) {
    self.id = id
    self.date = date
    self.text = text
    self.hasAudio = hasAudio
    if let durationSeconds, durationSeconds >= 0 {
      self.durationSeconds = durationSeconds
    } else {
      self.durationSeconds = nil
    }
    self.routeName = routeName
    self.modelName = modelName
    self.presetName = presetName
    self.wordCount = wordCount ?? Self.countWords(in: text)
  }

  /// Counts runs of non-whitespace, as splitting on whitespace characters would, without
  /// building the pieces. The live preview recounts on every update, so this stays cheap: ASCII
  /// is tested directly and other scalars by their Unicode whitespace property.
  public static func countWords(in text: String) -> Int {
    var count = 0
    var inWord = false
    for scalar in text.unicodeScalars {
      let value = scalar.value
      let space =
        value < 0x80
        ? value == 0x20 || (0x09...0x0D).contains(value)
        : scalar.properties.isWhitespace
      if space {
        inWord = false
      } else if !inWord {
        inWord = true
        count += 1
      }
    }
    return count
  }

  private enum CodingKeys: String, CodingKey {
    case id, date, text, hasAudio, durationSeconds, routeName, modelName, presetName, wordCount
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let id = try container.decode(UUID.self, forKey: .id)
    let date = try container.decode(Date.self, forKey: .date)
    let text = try container.decode(String.self, forKey: .text)
    let hasAudio = try container.decode(Bool.self, forKey: .hasAudio)
    let durationSeconds = try container.decodeIfPresent(Int.self, forKey: .durationSeconds)
    let routeName = try container.decodeIfPresent(String.self, forKey: .routeName)
    let modelName = try container.decodeIfPresent(String.self, forKey: .modelName)
    let presetName = try container.decodeIfPresent(String.self, forKey: .presetName)
    let wordCount = try container.decodeIfPresent(Int.self, forKey: .wordCount)
    self.init(
      id: id,
      date: date,
      text: text,
      hasAudio: hasAudio,
      durationSeconds: durationSeconds,
      routeName: routeName,
      modelName: modelName,
      presetName: presetName,
      wordCount: wordCount
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(date, forKey: .date)
    try container.encode(text, forKey: .text)
    try container.encode(hasAudio, forKey: .hasAudio)
    try container.encodeIfPresent(durationSeconds, forKey: .durationSeconds)
    try container.encodeIfPresent(routeName, forKey: .routeName)
    try container.encodeIfPresent(modelName, forKey: .modelName)
    try container.encodeIfPresent(presetName, forKey: .presetName)
    try container.encode(wordCount, forKey: .wordCount)
  }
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
  public func save(
    _ text: String,
    audio: Data,
    mode: Retention,
    durationSeconds: Int? = nil,
    routeName: String? = nil,
    modelName: String? = nil,
    presetName: String? = nil
  ) throws {
    guard mode != .off else { return }
    var location = folder
    try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    #if canImport(Darwin)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try location.setResourceValues(values)
    #endif
    let take = Take(
      id: UUID(),
      date: Date(),
      text: text,
      hasAudio: mode == .audio,
      durationSeconds: durationSeconds,
      routeName: routeName,
      modelName: modelName,
      presetName: presetName
    )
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
  public func updateText(id: UUID, text: String, presetName: String? = nil) throws -> Take? {
    var items = try entries()
    guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
    let existing = items[index]
    let updated = Take(
      id: existing.id,
      date: existing.date,
      text: text,
      hasAudio: existing.hasAudio,
      durationSeconds: existing.durationSeconds,
      routeName: existing.routeName,
      modelName: existing.modelName,
      presetName: presetName ?? existing.presetName
    )
    items[index] = updated
    try write(items)
    return updated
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
