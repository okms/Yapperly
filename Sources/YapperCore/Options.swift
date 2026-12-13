import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public struct Transcript: Sendable {
  public private(set) var draft = ""
  public private(set) var text = ""
  public init() {}

  /// Display only the newest part of each snapshot. A draft can be revised or withdrawn.
  static func preview(text: String, draft: String) -> String {
    let committed = text.suffix(256)
    let partial = draft.suffix(256)
    let space = committed.last?.isWhitespace == false && partial.first?.isWhitespace == false
      && partial.first?.isPunctuation == false
    return String((String(committed) + (space ? " " : "") + partial).suffix(256))
  }

  public mutating func accept(_ event: Event) {
    switch event {
    case .draft(let partial): draft = partial
    case .final(let whole):
      text = whole
      draft = ""
    default: break
    }
  }
}

public enum Editor: String, Codable, Sendable {
  case google, compatible
}

public struct Options: Codable, Sendable, Equatable {
  public var route: Route = .live
  public var liveID = "gemini-transcribe-live-1"
  public var batchID = "gemini-transcribe-1"
  public var compatibleID = "whisper-1"
  public var base = "https://api.openai.com/v1"
  // Legacy settings store a single locale or an empty string. Distinguish explicit Auto
  // from the old unset value so an upgrade picks up bilingual defaults only once.
  private var preferredLanguages: [String]?
  public var language = "" {
    didSet { preferredLanguages = language.isEmpty ? [] : nil }
  }
  public var languageChoices: [String] {
    get {
      if !language.isEmpty { return [language] }
      return preferredLanguages ?? ["nb-NO", "en-US"]
    }
    set {
      var choices: [String] = []
      for code in newValue where !code.isEmpty && !choices.contains(code) {
        choices.append(code)
        if choices.count == 2 { break }
      }
      language = choices.count == 1 ? choices[0] : ""
      if choices.count != 1 { preferredLanguages = choices }
    }
  }
  public var localLanguage: String { languageChoices.first ?? "" }
  public var polish = false
  public var editor: Editor = .google
  public var googleText = "gemini-flash-latest"
  public var otherText = "gpt-4o-mini"
  public var instruction = PromptTemplate.defaultCleanupTemplate
  public init() {}

  private var keyboardAccounts: [String: String]?
  private var customModels: [String: String]?
  private var cursorContextEnabled: Bool?
  private var appContextEnabled: Bool?
  private var vocabularyContextEnabled: Bool?
  private var speechContextHintEnabled: Bool?
  private var customUserPrompt: String?

  public var includeCursorContext: Bool {
    get { cursorContextEnabled ?? false }
    set { cursorContextEnabled = newValue ? true : nil }
  }
  public var includeAppContext: Bool {
    get { appContextEnabled ?? false }
    set { appContextEnabled = newValue ? true : nil }
  }
  public var includeVocabularyContext: Bool {
    get { vocabularyContextEnabled ?? false }
    set { vocabularyContextEnabled = newValue ? true : nil }
  }
  public var sendSpeechContextHint: Bool {
    get { speechContextHintEnabled ?? false }
    set { speechContextHintEnabled = newValue ? true : nil }
  }
  public var userPrompt: String {
    get { customUserPrompt ?? "" }
    set {
      let cleaned = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
      customUserPrompt = cleaned.isEmpty ? nil : newValue
    }
  }
  public var shouldSendSpeechContextHint: Bool {
    includeCursorContext && sendSpeechContextHint && route.supportsSpeechPromptHint
  }

  /// Filters captured context through the user's explicit opt-in switches before any network call.
  public func effectiveContext(from raw: DictationContext?) -> DictationContext {
    let prompt = userPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? (raw?.userPrompt ?? "")
      : userPrompt
    return DictationContext(
      beforeCursor: includeCursorContext ? (raw?.beforeCursor ?? "") : "",
      afterCursor: includeCursorContext ? (raw?.afterCursor ?? "") : "",
      appName: includeAppContext ? (raw?.appName ?? "") : "",
      appBundleID: includeAppContext ? (raw?.appBundleID ?? "") : "",
      vocabulary: includeVocabularyContext ? (raw?.vocabulary ?? []) : [],
      userPrompt: prompt
    )
  }
  public var model: String {
    get {
      switch route {
      case .live: liveID
      case .batch: batchID
      case .compatible: compatibleID
      default: customModels?[route.rawValue] ?? route.defaultModel
      }
    }
    set {
      switch route {
      case .live: liveID = newValue
      case .batch: batchID = newValue
      case .compatible: compatibleID = newValue
      default:
        if customModels == nil { customModels = [:] }
        customModels?[route.rawValue] = newValue
      }
    }
  }
  public var textModel: String {
    get { editor == .google ? googleText : otherText }
    set { if editor == .google { googleText = newValue } else { otherText = newValue } }
  }
  public var compatibleAccount: String { get throws { try Wire.endpoint(base).absoluteString } }
  public var account: String {
    get throws {
      switch route {
      case .compatible: try compatibleAccount
      case .openAILive, .openAIBatch: "https://api.openai.com/v1"
      case .apple: "on-device"
      default: route.provider.lowercased()
      }
    }
  }
  public var editorAccount: String {
    get throws { try editor == .compatible ? compatibleAccount : "google" }
  }

  public func cleanupRequest(_ text: String, context: DictationContext? = nil) throws -> URLRequest {
    let root = editor == .google ? "https://generativelanguage.googleapis.com/v1beta/openai" : base
    let url = try Wire.endpoint(root).appending(path: "chat/completions")
    let resolved = context ?? (userPrompt.isEmpty ? .empty : DictationContext(userPrompt: userPrompt))
    let systemPrompt = PromptTemplate.renderCleanupPrompt(template: instruction, context: resolved)
    let userMessage = resolved.isEmpty ? text : PromptTemplate.quoteTranscript(text)
    let messages = [
      ["role": "system", "content": systemPrompt], ["role": "user", "content": userMessage],
    ]
    return try Wire.post(
      url.absoluteString, ["model": try Route.compatible.resolve(textModel), "messages": messages])
  }
  public static func cleaned(_ data: Data) throws -> String {
    let obj = try JSONSerialization.jsonObject(with: data) as? Wire.Object
    let choices = obj?["choices"] as? [Wire.Object]
    let message = choices?.first?["message"] as? Wire.Object
    guard let result = message?["content"] as? String,
      !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      throw Problem("The text model returned no edit.")
    }
    return result
  }
}
extension Options {
  public func forStorage() throws -> Options {
    try validate()
    var safe = self
    if (try? compatibleAccount) == nil { safe.base = Options().base }
    return safe
  }

  public func validate() throws {
    _ = try route.resolve(model)
    if route == .compatible { _ = try compatibleAccount }
    guard userPrompt.utf8.count <= 16_000 else {
      throw Problem("Use at most 16 KB for your custom prompt.")
    }
    if polish { _ = try cleanupRequest("") }
  }
}

extension Options {
  public enum ConnectionCheck: Sendable { case localSpeech, live, batch, cleanup }

  public var connectionChecks: [ConnectionCheck] {
    var checks: [ConnectionCheck] = [route.isLocal ? .localSpeech : (route.isLive ? .live : .batch)]
    if polish { checks.append(.cleanup) }
    return checks
  }
}

/// Public keyboard menu metadata. Keys and endpoint URLs stay in the Keychain payload.
public struct KeyboardChoice: Codable, Equatable, Sendable {
  public let route: Route
  public let model: String

  public init(route: Route, model: String) {
    self.route = route
    self.model = model
  }
}

extension KeyboardProvider {
  public var choice: KeyboardChoice { KeyboardChoice(route: options.route, model: options.model) }
}

extension Options {
  /// Bind consent to both mode and credential scope, especially for a custom HTTPS base.
  public func hasKeyboardShortcut(_ route: Route) -> Bool {
    guard let saved = keyboardAccounts?[route.rawValue] else { return false }
    var settings = self
    settings.route = route
    return (try? settings.account) == saved
  }

  public mutating func setKeyboardShortcut(_ route: Route, enabled: Bool) {
    var settings = self
    settings.route = route
    var saved = keyboardAccounts ?? [:]
    saved[route.rawValue] = enabled && !route.isLocal ? try? settings.account : nil
    keyboardAccounts = saved.isEmpty ? nil : saved
  }

  public mutating func revokeKeyboardShortcuts(for account: String) {
    let saved = keyboardAccounts?.filter { $0.value != account }
    keyboardAccounts = saved?.isEmpty == false ? saved : nil
  }

  public var optionalKeyboardRoutes: [Route] {
    guard !route.isLocal else { return [] }
    return Route.allCases.filter { !$0.isLocal && $0.provider != route.provider }
  }

  /// A matching Live/batch pair shares both provider and account. A compatible
  /// server is always separate, even if its base happens to be OpenAI's.
  public func keyboardProfiles(key: (String) throws -> String) throws -> [KeyboardProvider] {
    let primary = try KeyboardProvider(self, key: route.isLocal ? "" : key(account))
    guard !route.isLocal else { return [primary] }
    var profiles = [primary]
    var credentials = [try account: primary.key]
    for candidate in Route.allCases where candidate != route && !candidate.isLocal {
      guard candidate.provider == route.provider || hasKeyboardShortcut(candidate) else { continue }
      var settings = self
      settings.route = candidate
      guard let account = try? settings.account, (try? candidate.resolve(settings.model)) != nil else {
        continue
      }
      if credentials[account] == nil { credentials[account] = try? key(account) }
      if let value = credentials[account], let profile = try? KeyboardProvider(settings, key: value) {
        profiles.append(profile)
      }
    }
    return profiles
  }
}

/// A new publication rotates the Keychain identifier. An idle switch changes only
/// the revision, so old menu actions and in-flight takes can detect the change.
public struct KeyboardMenu: Codable, Sendable {
  public let publication: UUID
  public let choices: [KeyboardChoice]
  public private(set) var revision: UUID
  public private(set) var route: Route

  public init(profiles: [KeyboardProvider]) throws {
    guard let first = profiles.first else { throw KeyboardNotice.setup }
    publication = UUID()
    revision = publication
    choices = profiles.map(\.choice)
    route = first.options.route
  }

  public mutating func select(_ route: Route, revision: UUID) throws {
    guard self.revision == revision, choices.contains(where: { $0.route == route }) else {
      throw KeyboardNotice.setup
    }
    guard self.route != route else { return }
    self.route = route
    self.revision = UUID()
  }

  public func provider(in profiles: [KeyboardProvider]) throws -> KeyboardProvider {
    guard profiles.map(\.choice) == choices,
      let provider = profiles.first(where: { $0.options.route == route })
    else { throw KeyboardNotice.setup }
    return provider
  }
}
