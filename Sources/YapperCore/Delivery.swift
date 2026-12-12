/// The destination may change while the provider is finishing.
public enum Delivery: Sendable {
  case insert, pasteRequested, clipboard, review
  public static func choose(sameApp: Bool, sameField: Bool, secure: Bool, canInsert: Bool)
    -> Delivery
  {
    guard sameApp && !secure else { return .review }
    guard canInsert else { return .clipboard }
    return sameField ? .insert : .review
  }
  public func perform(allowPaste: Bool, insert: () -> Bool, paste: () -> Bool) -> Delivery {
    guard self == .insert else { return self }
    if insert() { return .insert }
    guard allowPaste else { return .clipboard }
    // An aborted paste can mean focus or the clipboard changed. Leave both alone.
    return paste() ? .pasteRequested : .review
  }
}
