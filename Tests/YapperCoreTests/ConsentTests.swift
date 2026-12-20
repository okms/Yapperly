import Testing

@testable import YapperCore

@Test func consentFromLaunchThroughRecording() {
  let new = Consent(hasKey: false, microphone: .unknown)
  #expect(new.showWelcome(previouslySeen: false, savedOptions: false))
  #expect(!new.showWelcome(previouslySeen: true, savedOptions: false))
  #expect(!new.showWelcome(previouslySeen: false, savedOptions: true))
  #expect(new.next == .provider)
  #expect(Consent(hasKey: false, microphone: .allowed).next == .provider)

  for state in [MicAccess.unknown, .denied, .restricted, .allowed] {
    let access = Consent(hasKey: true, microphone: state)
    #expect(!access.showWelcome(previouslySeen: false, savedOptions: true))
    switch state {
    case .unknown: #expect(access.next == .request)
    case .denied: #expect(access.next == .settings)
    case .restricted: #expect(access.next == .restricted)
    case .allowed: #expect(access.next == .record)
    }
  }
}

@Test func shortcutStartsThroughRecorderUntilProviderIsMissing() {
  let first = Consent(hasKey: true, microphone: .unknown)
  #expect(first.next == .request)
  #expect(first.shortcutRoute == .start)
  #expect(Consent(hasKey: true, microphone: .allowed).shortcutRoute == .start)
  #expect(Consent(hasKey: true, microphone: .denied).shortcutRoute == .start)
  #expect(Consent(hasKey: true, microphone: .restricted).shortcutRoute == .start)
  #expect(Consent(hasKey: false, microphone: .unknown).shortcutRoute == .setup)
  #expect(Consent(hasKey: false, microphone: .allowed).shortcutRoute == .setup)
}

@Test func destinationChangesProtectSecretsAndRequireDisclosure() throws {
  var o = Options()
  #expect(o.disclosure.contains("Google") && o.disclosure.contains("as you speak"))
  o.route = .batch
  #expect(o.disclosure.contains("finish"))
  o.route = .compatible
  o.base = "https://voice.example/v1"
  #expect(o.disclosure.contains("voice.example") && !o.disclosure.contains("Google"))
  o.polish = true
  #expect(o.disclosure.contains("Google") && o.disclosure.contains("transcript"))
  o.base = "https://user:secret@example.com/api?key=secret"
  #expect(!o.disclosure.contains("secret"))
  o.route = .apple
  o.polish = false
  #expect(try o.account == "on-device")
  #expect(o.disclosure.contains("on this device") && o.disclosure.contains("not uploaded"))
  o.polish = true
  #expect(o.disclosure.contains("Google") && o.disclosure.contains("cleanup instructions"))

  var draft = ProviderDraft()
  draft.secret = "fixture"
  draft.route = .batch
  #expect(draft.secret == "fixture")
  draft.route = .compatible
  #expect(draft.secret.isEmpty)
  draft.secret = "other"
  draft.base = "https://example.org/v1"
  #expect(draft.secret.isEmpty)
  #expect(throws: Problem.self) { try draft.credential() }
  draft.secret = "   "
  #expect(throws: Problem.self) { try draft.credential() }
  draft.secret = " example\n"
  #expect(try draft.credential() == "example")
  draft.route = .live
  #expect(draft.secret.isEmpty)

  var options = Options()
  options.route = .apple
  #expect(options.connectionChecks == [.localSpeech])
  options.polish = true
  #expect(options.connectionChecks == [.localSpeech, .cleanup])
  options.route = .live
  #expect(options.connectionChecks == [.live, .cleanup])
  options.route = .batch
  #expect(options.connectionChecks == [.batch, .cleanup])
}
