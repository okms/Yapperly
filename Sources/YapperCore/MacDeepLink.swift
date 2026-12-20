import Foundation

/// Deep links the macOS app registers with LaunchServices for external control.
public enum MacDeepLink: Sendable, Equatable {
  case keyboard
  case recordStart
  case recordStop
  case recordToggle
  case recordCancel
  case settings

  public init?(url: URL) {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    guard components.scheme?.lowercased() == "yapperly" else { return nil }
    guard components.user == nil, components.password == nil,
      components.port == nil,
      components.query == nil, components.fragment == nil
    else { return nil }
    let segments = components.path.split(separator: "/").map { $0.lowercased() }
    switch components.host?.lowercased() {
    case "keyboard":
      guard segments.isEmpty else { return nil }
      self = .keyboard
    case "settings":
      guard segments.isEmpty else { return nil }
      self = .settings
    case "record":
      switch segments {
      case [], ["toggle"]:
        self = .recordToggle
      case ["start"]:
        self = .recordStart
      case ["stop"]:
        self = .recordStop
      case ["cancel"]:
        self = .recordCancel
      default:
        return nil
      }
    default:
      return nil
    }
  }
}