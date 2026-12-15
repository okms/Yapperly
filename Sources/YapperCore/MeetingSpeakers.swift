import Foundation

/// Editable speaker attribution for the timestamped passages in a saved meeting transcript.
public enum MeetingSpeakers {
  public struct Passage: Equatable, Sendable {
    public var speaker: String
    public var timestamp: String
    public var text: String

    public init(speaker: String, timestamp: String, text: String) {
      self.speaker = speaker
      self.timestamp = timestamp
      self.text = text
    }
  }

  public struct Document: Equatable, Sendable {
    public var prefix: String
    public var passages: [Passage]

    public mutating func rename(_ original: String, to newName: String) {
      let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, !name.contains(where: { $0.isNewline }) else { return }
      for index in passages.indices where passages[index].speaker == original {
        passages[index].speaker = name
      }
    }

    public func markdown() -> String {
      let body = passages.map { "**\($0.speaker)** · \($0.timestamp)\n\($0.text)" }
        .joined(separator: "\n\n")
      return prefix + body + (body.isEmpty ? "" : "\n")
    }

    public func plainText() -> String {
      let metadata = prefix.components(separatedBy: "## Transcript").first ?? ""
      let metadataText = metadata
        .replacingOccurrences(of: #"(?m)^#+\s*"#, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let transcript = passages.map { "\($0.speaker) · \($0.timestamp)\n\($0.text)" }
        .joined(separator: "\n\n")
      return [metadataText, transcript].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Replaces one passage with explicitly attributed `Name: words` lines.
    public mutating func split(_ index: Int, into lines: String) throws {
      guard passages.indices.contains(index) else { throw Error.invalidPassage }
      let pieces = lines.split(whereSeparator: \.isNewline).compactMap { line -> Passage? in
        guard let separator = line.firstIndex(of: ":") else { return nil }
        let name = line[..<separator].trimmingCharacters(in: .whitespaces)
        let words = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !words.isEmpty else { return nil }
        return Passage(speaker: name, timestamp: passages[index].timestamp, text: words)
      }
      guard !pieces.isEmpty,
        lines.split(whereSeparator: \.isNewline).count == pieces.count
      else { throw Error.invalidSplit }
      passages.replaceSubrange(index...index, with: pieces)
    }
  }

  public enum Error: Swift.Error { case invalidPassage, invalidSplit }

  public static func parse(_ markdown: String) -> Document? {
    guard let marker = markdown.range(of: "## Transcript\n\n") else { return nil }
    let prefix = String(markdown[..<marker.upperBound])
    let content = String(markdown[marker.upperBound...])
    let pattern = #"(?m)^\*\*(.+)\*\* · (\d{1,}:\d{2}(?::\d{2})?)\n([\s\S]*?)(?=^\*\*.+\*\* · \d{1,}:\d{2}(?::\d{2})?\n|\z)"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    let nsContent = content as NSString
    let matches = regex.matches(in: content, range: NSRange(location: 0, length: nsContent.length))
    var passages = [Passage]()
    for match in matches {
      guard match.numberOfRanges == 4 else { return nil }
      let speaker = nsContent.substring(with: match.range(at: 1))
      let timestamp = nsContent.substring(with: match.range(at: 2))
      let text = nsContent.substring(with: match.range(at: 3)).trimmingCharacters(in: .newlines)
      guard !text.isEmpty else { return nil }
      passages.append(Passage(speaker: speaker, timestamp: timestamp, text: text))
    }
    guard content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || matches.map({ $0.range.location }).first == 0
    else { return nil }
    guard !passages.isEmpty else { return nil }
    return Document(prefix: prefix, passages: passages)
  }
}
