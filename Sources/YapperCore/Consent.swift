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

  public enum ShortcutRoute: Sendable, Equatable { case setup, start }

  /// Only a missing provider key needs the Studio setup screen. Microphone requests,
  /// denials, restrictions and ready takes all go through the normal recording start path.
  public var shortcutRoute: ShortcutRoute {
    next == .provider ? .setup : .start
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
    if polish {
      detail +=
        " \(editor == .google ? "Google" : host) receives your transcript and cleanup instructions."
      // Only Mac cursor dictation knows which app the text goes into.
      #if os(macOS)
        if appContext {
          detail +=
            " In cursor dictation it also receives the name and identifier of the app you dictate into."
        }
      #endif
    }
    if translate {
      #if os(macOS)
        detail +=
          " \(editor == .google ? "Google" : host) receives your transcript when you choose translation."
      #else
        detail +=
          " \(editor == .google ? "Google" : host) receives your transcript when you choose translation on the keyboard."
      #endif
    }
    if cursorContext {
      if route.isLocal && !polish {
        detail += " Cursor context stays on this device."
      } else {
        detail += " Surrounding text around your cursor is included where supported."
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
