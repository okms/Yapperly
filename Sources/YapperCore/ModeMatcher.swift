import Foundation

public struct ModeContext: Sendable, Equatable {
  public var bundleID: String?
  public var urlHost: String?
  public init(bundleID: String? = nil, urlHost: String? = nil) {
    self.bundleID = bundleID
    self.urlHost = urlHost
  }
}

public enum ModeMatcher: Sendable {
  public static func normalizedHost(_ raw: String) -> String? {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty else { return nil }
    let firstDelimiter = s.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" })
    if let schemeRange = s.range(of: "://"),
      firstDelimiter == nil || schemeRange.lowerBound < firstDelimiter!
    {
      let scheme = s[..<schemeRange.lowerBound]
      guard !scheme.isEmpty,
        scheme.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." })
      else { return nil }
      s = String(s[schemeRange.upperBound...])
    } else if let colon = s.firstIndex(of: ":"),
      firstDelimiter == nil || colon < firstDelimiter!
    {
      // Allow host:port (numeric port), reject schemed non-hierarchical URIs such as mailto:user@host.
      let afterColon = s[s.index(after: colon)...]
      let portPart = afterColon.prefix(while: { $0 != "/" && $0 != "?" && $0 != "#" })
      if portPart.isEmpty || !portPart.allSatisfy(\.isNumber) {
        return nil
      }
    }
    // Cut at first path/query/fragment delimiter.
    if let idx = s.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
      s = String(s[..<idx])
    }
    // Strip userinfo.
    if let at = s.lastIndex(of: "@") {
      s = String(s[s.index(after: at)...])
    }
    // Strip port (not for bracketed IPv6 literal handling beyond bracket close).
    if s.hasPrefix("[") {
      if let close = s.firstIndex(of: "]") {
        s = String(s[..<s.index(after: close)])
      }
    } else if let colon = s.firstIndex(of: ":") {
      s = String(s[..<colon])
    }
    s = s.trimmingCharacters(in: .whitespacesAndNewlines)
    // Strip leading/trailing dots.
    while s.hasPrefix(".") { s.removeFirst() }
    while s.hasSuffix(".") { s.removeLast() }
    guard !s.isEmpty, !s.contains(where: \.isWhitespace) else { return nil }
    return s.lowercased()
  }

  public static func host(_ host: String, matchesDomain pattern: String) -> Bool {
    guard let h = normalizedHost(host), let d = normalizedHost(pattern) else { return false }
    return h == d || h.hasSuffix("." + d)
  }

  static func bundleMatches(_ contextBundle: String?, preset: WritingPreset) -> Bool {
    guard let b = contextBundle?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty
    else { return false }
    return preset.bundleIDs.contains {
      $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == b.lowercased()
    }
  }

  public static func match(presets: [WritingPreset], activeID: UUID?, context: ModeContext) -> WritingPreset? {
    // 1. Domain match.
    if let rawHost = context.urlHost, let host = normalizedHost(rawHost) {
      var best: (preset: WritingPreset, domainLength: Int, scoped: Bool)? = nil
      for preset in presets where !preset.urlDomains.isEmpty {
        let scoped = !preset.bundleIDs.isEmpty
        if scoped, !bundleMatches(context.bundleID, preset: preset) {
          continue
        }
        var longest: Int? = nil
        for domain in preset.urlDomains {
          guard let normalized = normalizedHost(domain),
            host == normalized || host.hasSuffix("." + normalized)
          else { continue }
          longest = max(longest ?? 0, normalized.count)
        }
        if let longest {
          if let current = best {
            if longest > current.domainLength
              || (longest == current.domainLength && scoped && !current.scoped)
            {
              best = (preset, longest, scoped)
            }
          } else {
            best = (preset, longest, scoped)
          }
        }
      }
      if let best { return best.preset }
    }
    // 2. Bundle ID match (only presets with empty urlDomains).
    if let b = context.bundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty {
      if let match = presets.first(where: { $0.urlDomains.isEmpty && $0.bundleIDs.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == b.lowercased() } }) {
        return match
      }
    }
    // 3. Active preset.
    return presets.first { $0.id == activeID }
  }
}

public enum ModeCycler: Sendable {
  public static func next(in presets: [WritingPreset], after currentID: UUID?) -> WritingPreset? {
    guard !presets.isEmpty else { return nil }
    guard let currentID, let idx = presets.firstIndex(where: { $0.id == currentID }) else {
      return presets.first
    }
    return presets[(idx + 1) % presets.count]
  }

  public static func previous(in presets: [WritingPreset], before currentID: UUID?) -> WritingPreset? {
    guard !presets.isEmpty else { return nil }
    guard let currentID, let idx = presets.firstIndex(where: { $0.id == currentID }) else {
      return presets.last
    }
    return presets[(idx - 1 + presets.count) % presets.count]
  }
}
