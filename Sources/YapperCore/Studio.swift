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
  public var bundleIDs: [String] = []
  public var urlDomains: [String] = []
  public var languagesOverride: [String] = []
  public var enableCleanupOverride: Bool? = nil

  public var bundleID: String {
    get { bundleIDs.first ?? "" }
    set {
      let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
      bundleIDs = trimmed.isEmpty ? [] : [trimmed]
    }
  }

  /// True when this preset leaves the transcript untouched by cloud cleanup (either because
  /// `enableCleanupOverride == false`, or because no override is set and `instruction` is empty).
  public var skipsCleanup: Bool {
    !(enableCleanupOverride ?? !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
  }

  public init(
    name: String, instruction: String, bundleID: String = "",
    bundleIDs: [String]? = nil, urlDomains: [String] = [], languagesOverride: [String] = [],
    enableCleanupOverride: Bool? = nil
  ) {
    self.name = name
    self.instruction = instruction
    if let bundleIDs {
      self.bundleIDs = bundleIDs
    } else {
      let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
      self.bundleIDs = trimmed.isEmpty ? [] : [trimmed]
    }
    self.urlDomains = urlDomains
    self.languagesOverride = languagesOverride
    self.enableCleanupOverride = enableCleanupOverride
  }

  private enum CodingKeys: String, CodingKey {
    case id, name, instruction, bundleID, bundleIDs, urlDomains, languagesOverride,
      enableCleanupOverride
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
    name = try container.decode(String.self, forKey: .name)
    instruction = try container.decode(String.self, forKey: .instruction)
    if let decoded = try container.decodeIfPresent([String].self, forKey: .bundleIDs) {
      bundleIDs = decoded
    } else if let legacy = try container.decodeIfPresent(String.self, forKey: .bundleID) {
      let trimmed = legacy.trimmingCharacters(in: .whitespacesAndNewlines)
      bundleIDs = trimmed.isEmpty ? [] : [trimmed]
    } else {
      bundleIDs = []
    }
    urlDomains = try container.decodeIfPresent([String].self, forKey: .urlDomains) ?? []
    languagesOverride = try container.decodeIfPresent([String].self, forKey: .languagesOverride) ?? []
    enableCleanupOverride = try container.decodeIfPresent(Bool.self, forKey: .enableCleanupOverride)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(name, forKey: .name)
    try container.encode(instruction, forKey: .instruction)
    try container.encode(bundleID, forKey: .bundleID)
    if !bundleIDs.isEmpty {
      try container.encode(bundleIDs, forKey: .bundleIDs)
    }
    if !urlDomains.isEmpty { try container.encode(urlDomains, forKey: .urlDomains) }
    if !languagesOverride.isEmpty { try container.encode(languagesOverride, forKey: .languagesOverride) }
    try container.encodeIfPresent(enableCleanupOverride, forKey: .enableCleanupOverride)
  }
}

public struct ModelInstruction: Identifiable, Codable, Sendable, Equatable {
  public enum Role: String, Codable, CaseIterable, Sendable {
    case speech
    case cleanup

    public var label: String {
      switch self {
      case .speech: "Speech"
      case .cleanup: "Cleanup"
      }
    }
  }

  public var id = UUID()
  public var role: Role
  public var model: String
  public var instruction: String

  public init(id: UUID = UUID(), role: Role = .speech, model: String, instruction: String) {
    self.id = id
    self.role = role
    self.model = model
    self.instruction = instruction
  }

  public static func normalizedModel(_ name: String) -> String {
    var id = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if id.lowercased().hasPrefix("models/") { id.removeFirst(7) }
    return id.lowercased()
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
  public var modelInstructions: [ModelInstruction] = []
  /// Send dictionary terms and short replacement spellings to cloud speech providers and to
  /// cleanup. Off unless chosen: the dictionary was typed to stay on the device.
  public var sharesVocabulary = false
  /// Apply deterministic offline spoken formatting commands ("new line", "period", "bullet point", etc.).
  public var spokenFormatting = false
  /// Apply deterministic offline spoken self-corrections ("scratch that", "no wait", "actually make that").
  public var selfCorrections = false
  /// Match near-miss words offline against the local dictionary using edit distance and phonetics.
  public var fuzzyVocabulary = false
  public init() {}

  public var offlineTransformConfig: OfflineTransform.Config {
    OfflineTransform.Config(spokenFormatting: spokenFormatting, selfCorrections: selfCorrections)
  }

  private enum CodingKeys: String, CodingKey {
    case presets, active, rules, vocabulary, modelInstructions, sharesVocabulary,
      spokenFormatting, selfCorrections, fuzzyVocabulary
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    presets = try container.decodeIfPresent([WritingPreset].self, forKey: .presets) ?? [
      WritingPreset(name: "Verbatim", instruction: ""),
      WritingPreset(name: "Polished", instruction: Options().instruction),
    ]
    active = try container.decodeIfPresent(UUID.self, forKey: .active)
    rules = try container.decodeIfPresent(String.self, forKey: .rules) ?? ""
    vocabulary = try container.decodeIfPresent(String.self, forKey: .vocabulary) ?? ""
    modelInstructions =
      try container.decodeIfPresent([ModelInstruction].self, forKey: .modelInstructions) ?? []
    sharesVocabulary = try container.decodeIfPresent(Bool.self, forKey: .sharesVocabulary) ?? false
    spokenFormatting = try container.decodeIfPresent(Bool.self, forKey: .spokenFormatting) ?? false
    selfCorrections = try container.decodeIfPresent(Bool.self, forKey: .selfCorrections) ?? false
    fuzzyVocabulary = try container.decodeIfPresent(Bool.self, forKey: .fuzzyVocabulary) ?? false
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(presets, forKey: .presets)
    try container.encodeIfPresent(active, forKey: .active)
    try container.encode(rules, forKey: .rules)
    try container.encode(vocabulary, forKey: .vocabulary)
    if !modelInstructions.isEmpty {
      try container.encode(modelInstructions, forKey: .modelInstructions)
    }
    if sharesVocabulary { try container.encode(true, forKey: .sharesVocabulary) }
    if spokenFormatting { try container.encode(true, forKey: .spokenFormatting) }
    if selfCorrections { try container.encode(true, forKey: .selfCorrections) }
    if fuzzyVocabulary { try container.encode(true, forKey: .fuzzyVocabulary) }
  }

  /// Writing settings received from another device replace the dictionary. Whether it may leave
  /// this device stays this device's choice.
  public func keepingSharingChoice(of current: StudioStyle) -> StudioStyle {
    var result = self
    result.sharesVocabulary = current.sharesVocabulary
    return result
  }

  /// Trimmed, deduplicated dictionary terms from `vocabulary`, preserving first-seen order and casing.
  public var vocabularyTerms: [String] {
    var seen = Set<String>()
    var result: [String] = []
    for raw in vocabulary.split(whereSeparator: \.isNewline) {
      let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !term.isEmpty else { continue }
      let key = term.lowercased()
      if seen.insert(key).inserted { result.append(term) }
    }
    return result
  }

  /// Concise non-empty replacement targets (up to 50 characters) from `rules`.
  public var replacementSpellingTerms: [String] {
    guard let parsed = try? WritingRules.parse(rules) else { return [] }
    var seen = Set<String>()
    var result: [String] = []
    for entry in parsed {
      let target = entry.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !target.isEmpty, target.count <= 50 else { continue }
      let key = target.lowercased()
      if seen.insert(key).inserted { result.append(target) }
    }
    return result
  }

  /// Combined spelling terms: explicit dictionary terms followed by concise replacement targets.
  public var spellingTerms: [String] {
    var seen = Set<String>()
    var result: [String] = []
    for term in vocabularyTerms + replacementSpellingTerms {
      let key = term.lowercased()
      if seen.insert(key).inserted { result.append(term) }
    }
    return result
  }

  /// Comma-separated spelling hint bounded by term count and character budget without splitting terms.
  public func vocabularyHint(limit: Int = 100, maxCharacters: Int = 1200) -> String {
    Self.joinTerms(spellingTerms, limit: limit, maxCharacters: maxCharacters)
  }

  static func joinTerms(_ terms: [String], limit: Int, maxCharacters: Int) -> String {
    guard limit > 0, maxCharacters > 0 else { return "" }
    var output = ""
    var count = 0
    for term in terms {
      guard count < limit else { break }
      let addition = output.isEmpty ? term : ", " + term
      if output.count + addition.count > maxCharacters { break }
      output += addition
      count += 1
    }
    return output
  }

  public func modelInstruction(for model: String, role: ModelInstruction.Role) -> String? {
    let key = ModelInstruction.normalizedModel(model)
    guard !key.isEmpty else { return nil }
    for item in modelInstructions where item.role == role {
      if ModelInstruction.normalizedModel(item.model) == key {
        let trimmed = item.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
      }
    }
    return nil
  }

  public mutating func setModelInstruction(
    _ instruction: String, for model: String, role: ModelInstruction.Role
  ) {
    let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
    let key = ModelInstruction.normalizedModel(trimmedModel)
    guard !key.isEmpty else { return }
    let trimmedInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
    if let idx = modelInstructions.firstIndex(where: {
      $0.role == role && ModelInstruction.normalizedModel($0.model) == key
    }) {
      if trimmedInstruction.isEmpty {
        modelInstructions.remove(at: idx)
      } else {
        modelInstructions[idx].model = trimmedModel
        modelInstructions[idx].instruction = trimmedInstruction
      }
    } else if !trimmedInstruction.isEmpty {
      modelInstructions.append(
        ModelInstruction(role: role, model: trimmedModel, instruction: trimmedInstruction))
    }
  }

  /// Optional cleanup guidance combining per-model cleanup instruction and preferred spellings.
  public func cleanupGuidance(
    for model: String, maxCharacters: Int = 2000, spellings: Bool = true
  ) -> String {
    var sections: [String] = []
    var remaining = maxCharacters
    if let custom = modelInstruction(for: model, role: .cleanup) {
      let header = "Model-specific instructions:\n"
      if remaining > header.count {
        let clipped = String(custom.prefix(remaining - header.count))
        let block = header + clipped
        sections.append(block)
        remaining -= block.count
      }
    }
    let spellingHeader = "Preferred spellings (preserve exact spelling when mentioned): "
    let separatorBudget = sections.isEmpty ? 0 : 2
    let available = remaining - separatorBudget - spellingHeader.count
    if spellings, available > 0 {
      let list = vocabularyHint(limit: 200, maxCharacters: available)
      if !list.isEmpty {
        sections.append(spellingHeader + list)
      }
    }
    return sections.joined(separator: "\n\n")
  }

  public func selected(for app: String?) -> WritingPreset? {
    selected(for: ModeContext(bundleID: app))
  }

  public func selected(for context: ModeContext) -> WritingPreset? {
    ModeMatcher.match(presets: presets, activeID: active, context: context)
  }

  /// Applies only speech-time dictionary hints and per-model speech instructions.
  public func configuredSpeech(_ options: Options) -> Options {
    var result = options
    // On-device speech always gets the dictionary. A cloud provider gets it only when shared.
    result.vocabularyHints = options.route.isLocal || sharesVocabulary ? spellingTerms : []
    result.speechPrompt = modelInstruction(for: options.model, role: .speech) ?? ""
    return result
  }

  public func configured(_ options: Options, for app: String? = nil) -> Options {
    configured(options, for: ModeContext(bundleID: app))
  }

  public func configured(_ options: Options, for context: ModeContext) -> Options {
    var result = configuredSpeech(options)
    if let preset = selected(for: context) {
      // A preset never enables a new network destination implicitly.
      let wantsCleanup = !preset.skipsCleanup
      result.polish = options.polish && wantsCleanup
      if !preset.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !wantsCleanup {
        result.instruction = preset.instruction
      }
      if !preset.languagesOverride.isEmpty {
        let codes = preset.languagesOverride
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
          .filter { !$0.isEmpty }
        if !codes.isEmpty { result.languageChoices = Array(codes.prefix(2)) }
      }
    }
    // Set either way, so settings configured twice never keep terms from an earlier pass.
    result.cleanupVocabulary = sharesVocabulary && result.polish ? spellingTerms : []
    if result.polish {
      // Compare with the former default before anything is appended to it.
      result.instruction = result.currentInstruction
      // An instruction that places the vocabulary itself does not get the list a second time.
      let guidance = cleanupGuidance(
        for: result.textModel,
        spellings: sharesVocabulary
          && !PromptTemplate.uses([.vocabulary], in: result.instruction))
      if !guidance.isEmpty {
        let base = result.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        result.instruction = base.isEmpty ? guidance : base + "\n\n" + guidance
      }
    }
    return result
  }

  public func validated() throws -> Self {
    guard presets.count <= 50, presets.allSatisfy({
      $0.name.utf8.count <= 16000 && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && $0.instruction.utf8.count <= 16000 && $0.bundleID.utf8.count <= 16000
        && $0.bundleIDs.count <= 20 && $0.urlDomains.count <= 20
        && $0.languagesOverride.count <= 2
        && $0.bundleIDs.reduce(0) { $0 + $1.utf8.count } <= 16000
        && $0.urlDomains.reduce(0) { $0 + $1.utf8.count } <= 16000
        && $0.languagesOverride.reduce(0) { $0 + $1.utf8.count } <= 16000
    }),
      Set(presets.map(\.id)).count == presets.count, vocabulary.utf8.count <= 16000
    else { throw Problem("Give each preset a name and use at most 50 presets and 16 KB per field.") }
    if let active, !presets.contains(where: { $0.id == active }) {
      throw Problem("Select an existing writing preset.")
    }
    guard modelInstructions.count <= 50,
      Set(modelInstructions.map(\.id)).count == modelInstructions.count
    else {
      throw Problem("Use at most 50 per-model instructions with unique identifiers.")
    }
    var seenModels = Set<String>()
    for entry in modelInstructions {
      let trimmedModel = entry.model.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmedModel.isEmpty, trimmedModel.utf8.count <= 256,
        !trimmedModel.contains(where: \.isWhitespace)
      else {
        throw Problem("Enter a valid model identifier without spaces for each model instruction.")
      }
      guard entry.instruction.utf8.count <= 4000 else {
        throw Problem("Use at most 4 KB per model instruction.")
      }
      let key = entry.role.rawValue + ":" + ModelInstruction.normalizedModel(trimmedModel)
      guard seenModels.insert(key).inserted else {
        throw Problem("Use at most one custom instruction per model and role.")
      }
    }
    _ = try WritingRules(rules)
    return self
  }
}

public struct WritingRules: @unchecked Sendable {
  public struct Entry: Sendable, Equatable {
    public let phrase: String
    public let replacement: String
    public init(phrase: String, replacement: String) {
      self.phrase = phrase
      self.replacement = replacement
    }
  }

  private let expression: NSRegularExpression?
  private let replacements: [String: String]
  public var isEmpty: Bool { expression == nil }

  public static func parse(_ source: String) throws -> [Entry] {
    guard source.utf8.count <= 32768 else { throw Problem("Use at most 32 KB of replacements.") }
    var seen = Set<String>()
    var entries: [Entry] = []
    for line in source.split(whereSeparator: \.isNewline) {
      if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
      let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      let rawPhrase = parts[0].trimmingCharacters(in: .whitespaces)
      let key = rawPhrase.lowercased()
      guard parts.count == 2, !key.isEmpty, seen.insert(key).inserted, entries.count < 250 else {
        throw Problem("Use one unique phrase = replacement per line, up to 250 rules.")
      }
      entries.append(
        Entry(phrase: rawPhrase, replacement: parts[1].trimmingCharacters(in: .whitespaces)))
    }
    return entries
  }

  public init(_ source: String) throws {
    let parsed = try Self.parse(source)
    var pairs: [String: String] = [:]
    pairs.reserveCapacity(parsed.count)
    for entry in parsed {
      pairs[entry.phrase.lowercased()] = entry.replacement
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

public enum InputPriority {
  public static func first(_ order: [String], available: Set<String>) -> String? {
    order.first { available.contains($0) }
  }
}

/// Signed little-endian mono PCM at 16 kHz. Prefer a quiet 50 ms window near each cut.
public enum AudioSegments {
  /// Like `ranges(in:seconds:)`, except that a last piece shorter than `tail` seconds joins the
  /// piece before it, so no piece is too short to recognize. A piece can then be up to
  /// `seconds + tail` long.
  public static func ranges(in data: Data, seconds: Int, absorbingTailUnder tail: Int)
    -> [Range<Int>]
  {
    var result = ranges(in: data, seconds: seconds)
    if result.count > 1, let last = result.last, last.count < tail * 32_000 {
      result.removeLast()
      let before = result.removeLast()
      result.append(before.lowerBound..<last.upperBound)
    }
    return result
  }

  public static func ranges(in data: Data, seconds: Int) -> [Range<Int>] {
    let maximum = min(max(seconds, 1), 7200) * 32_000
    let count = data.count
    guard count > 0 else { return [] }
    let baseIndex = data.startIndex
    var result = [Range<Int>]()
    data.withUnsafeBytes { bytes in
      var start = 0
      while count - start > maximum {
        let limit = start + maximum
        var cut = limit
        var quietest = Int.max
        let floor = limit - min(maximum / 2, 5 * 32_000)
        var end = limit
        while end >= floor {
          var energy = 0
          var i = end - 1600
          while i < end {
            let value = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: Int16.self))
            energy &+= abs(Int(value))
            i &+= 8
          }
          if energy < quietest {
            quietest = energy
            cut = end
          }
          if energy == 0 { break }
          end -= 1600
        }
        result.append((baseIndex + start)..<(baseIndex + cut))
        start = cut
      }
      if start < count { result.append((baseIndex + start)..<(baseIndex + count)) }
    }
    return result
  }
}
