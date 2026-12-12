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
}
