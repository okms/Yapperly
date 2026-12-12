/// The destination may change while the provider is finishing.
public enum Delivery: Sendable {
  case insert, pasteRequested, clipboard, review
  public static func choose(sameApp: Bool, sameField: Bool, secure: Bool, canInsert: Bool)
    -> Delivery
  {
    sameApp && sameField && !secure && canInsert ? .insert : .clipboard
  }
  public func perform(allowPaste: Bool, insert: () -> Bool, paste: () -> Bool) -> Delivery {
    guard self == .insert else { return self }
    if insert() { return .insert }
    guard allowPaste else { return .clipboard }
    return paste() ? .pasteRequested : .clipboard
  }
}
