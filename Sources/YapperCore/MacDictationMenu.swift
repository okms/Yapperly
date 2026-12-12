extension Route {
  public var dictationTitle: String {
    isLocal ? provider : provider + (isLive ? " · Live" : " · Batch")
  }
}

extension Options {
  /// The Mac menu stays in the app. Check only credential presence, once per account.
  public func macDictationChoices(hasKey: (String) -> Bool) -> [Options] {
    var saved = [String: Bool]()
    return Route.allCases.compactMap { route in
      macDictationChoice(route) { account in
        if saved[account] == nil { saved[account] = hasKey(account) }
        return saved[account] == true
      }
    }
  }

  /// A menu can outlive the selected model, custom endpoint or saved credential.
  public func selectingMacDictation(
    _ choice: Options, phase: Flow.Phase, hasKey: (String) -> Bool
  ) throws -> Options {
    guard phase == .idle else { throw Problem("Finish dictation before changing models.") }
    guard let current = macDictationChoice(choice.route, hasKey: hasKey), current == choice else {
      throw Problem("This model is no longer available. Check your settings and try again.")
    }
    return current
  }

  private func macDictationChoice(_ route: Route, hasKey: (String) -> Bool) -> Options? {
    var choice = self
    choice.route = route
    guard (try? route.resolve(choice.model)) != nil else { return nil }
    if route.isLocal { return choice }
    // Custom and native OpenAI may use the same account but have distinct models.
    guard let account = try? choice.account, hasKey(account) else { return nil }
    return choice
  }
}
