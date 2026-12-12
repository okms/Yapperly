import Foundation

/// A retry never follows a settings change or crosses a provider boundary.
public struct FailedTake: Sendable, Identifiable {
  public let id = UUID()
  public let pcm: Data
  public let options: Options
  private let stamp: Date
  public init(pcm: Data, options: Options, now: Date = Date()) {
    self.pcm = pcm
    self.options = options
    stamp = now
  }
  public func permits(_ current: Options, at now: Date = Date()) -> Bool {
    !pcm.isEmpty && options == current && (0..<300).contains(now.timeIntervalSince(stamp))
  }
}

public struct WritingPreset: Identifiable, Codable, Sendable, Equatable {
  public var id = UUID()
  public var name: String
  public var instruction: String
  public var bundleID: String
  public init(name: String, instruction: String, bundleID: String = "") {
    self.name = name
    self.instruction = instruction
    self.bundleID = bundleID
  }
}

public struct StudioStyle: Codable, Sendable, Equatable {
  public var presets = [
    WritingPreset(name: "Verbatim", instruction: ""),
    WritingPreset(name: "Polished", instruction: Options().instruction)
  ]
  public var active: UUID?
  public var rules = ""
  public var vocabulary = ""
  public init() {}
  public func selected(for app: String?) -> WritingPreset? {
    if let app, !app.isEmpty, let match = presets.first(where: { $0.bundleID == app }) { return match }
    return presets.first { $0.id == active }
  }
  public func configured(_ options: Options, for app: String? = nil) -> Options {
    guard let preset = selected(for: app) else { return options }
    var result = options
    // A preset never enables a new network destination implicitly.
    result.polish = options.polish && !preset.instruction.isEmpty
    result.instruction = preset.instruction
    return result
  }
  public func validated() throws -> Self {
    guard presets.count <= 50, presets.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.instruction.utf8.count <= 16000 }),
      Set(presets.map(\.id)).count == presets.count, vocabulary.utf8.count <= 16000
    else { throw Problem("Give each preset a name and use at most 50 presets and 16 KB per field.") }
    _ = try WritingRules(rules)
    return self
  }
}

public struct WritingRules {
  private let expression: NSRegularExpression?
  private let replacements: [String: String]
  public init(_ source: String) throws {
    var pairs: [String:String] = [:]
    guard source.utf8.count <= 32768 else { throw Problem("Use at most 32 KB of replacements.") }
    for line in source.split(whereSeparator: \.isNewline) {
      if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
      let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      let word = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
      guard parts.count == 2, !word.isEmpty, pairs[word] == nil, pairs.count < 250 else {
        throw Problem("Use one unique phrase = replacement per line, up to 250 rules.")
      }
      pairs[word] = parts[1].trimmingCharacters(in: .whitespaces)
    }
    replacements = pairs
    let alternatives = pairs.keys.sorted { $0.count > $1.count }
      .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
    expression = pairs.isEmpty ? nil : try NSRegularExpression(
      pattern: #"(?<!\w)(?:"# + alternatives + #")(?!\w)"#, options: .caseInsensitive)
  }
  public func apply(_ input: String) -> String {
    guard let expression else { return input }
    let result = NSMutableString(string: input)
    for match in expression.matches(in: input, range: NSRange(input.startIndex..., in: input)).reversed() {
      if let value = replacements[result.substring(with: match.range).lowercased()] {
        result.replaceCharacters(in: match.range, with: value)
      }
    }
    return result as String
  }
}
