import Foundation

public enum MicAccess: Sendable { case unknown, allowed, denied, restricted }

/// This policy never requests access. Only a user-initiated recording may do so.
public struct Consent: Sendable {
  public enum Action: Sendable { case provider, request, record, settings, restricted }
  public let hasKey: Bool
  public let microphone: MicAccess

  public init(hasKey: Bool, microphone: MicAccess) {
    self.hasKey = hasKey
    self.microphone = microphone
  }
  public func showWelcome(previouslySeen: Bool, savedOptions: Bool) -> Bool {
    !previouslySeen && !savedOptions && !hasKey
  }
  public var next: Action {
    guard hasKey else { return .provider }
    switch microphone {
    case .unknown: return .request
    case .allowed: return .record
    case .denied: return .settings
    case .restricted: return .restricted
    }
  }
}

extension Options {
  public var disclosure: String {
    let host = (try? Wire.endpoint(base).host()) ?? "your server"
    let destination = route == .compatible ? host : route.provider
    var detail: String
    if route.isLocal {
      detail = "Audio is transcribed on this device and is not uploaded."
    } else {
      detail =
        route.isLive
        ? "Audio streams to \(destination) as you speak."
        : "Audio goes to \(destination) when you finish."
    }
    if !route.isLocal && shouldSendSpeechContextHint {
      detail += " A brief snippet before the cursor is also sent to \(destination) for continuity."
    }
    if polish {
      let editorName = editor == .google ? "Google" : host
      var extras: [String] = []
      if includeCursorContext { extras.append("bounded cursor text") }
      if includeAppContext { extras.append("the active app name") }
      if includeVocabularyContext { extras.append("dictionary terms") }
      if extras.isEmpty {
        detail += " \(editorName) receives your transcript and cleanup instructions."
      } else {
        detail +=
          " \(editorName) receives your transcript, cleanup instructions, and \(extras.joined(separator: ", "))."
      }
    }
    return detail
  }
}

/// Keep typed secrets separate from the Codable settings object.
public struct ProviderDraft {
  public private(set) var options: Options
  public var secret = ""
  public init(_ options: Options = Options()) { self.options = options }

  public var languageChoices: [String] {
    get { options.languageChoices }
    set { options.languageChoices = newValue }
  }
  public var route: Route {
    get { options.route }
    set {
      if options.route.provider != newValue.provider { secret = "" }
      options.route = newValue
    }
  }
  public var base: String {
    get { options.base }
    set {
      if newValue != options.base { secret = "" }
      options.base = newValue
    }
  }
  public var model: String {
    get { options.model }
    set { options.model = newValue }
  }
  public func credential() throws -> String {
    let key = secret.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty, !key.contains(where: { $0.isWhitespace }) else {
      throw Problem("Enter an API key without spaces.")
    }
    return key
  }
}
