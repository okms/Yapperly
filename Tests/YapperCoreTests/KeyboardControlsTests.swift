import Testing
import YapperCore

private struct BadgeCase: Sendable {
  let route: Route
  let icon: KeyboardBadge.ProviderIcon
  let mode: KeyboardBadge.Mode
  let provider: String
  let modeName: String
}

private let badgeCases: [BadgeCase] = [
  BadgeCase(route: .live, icon: .gemini, mode: .live, provider: "Google", modeName: "Live"),
  BadgeCase(route: .batch, icon: .gemini, mode: .batch, provider: "Google", modeName: "Batch"),
  BadgeCase(route: .openAILive, icon: .openAI, mode: .live, provider: "OpenAI", modeName: "Live"),
  BadgeCase(
    route: .openAIBatch, icon: .openAI, mode: .batch, provider: "OpenAI", modeName: "Batch"),
  BadgeCase(route: .xaiLive, icon: .grok, mode: .live, provider: "Grok", modeName: "Live"),
  BadgeCase(route: .xaiBatch, icon: .grok, mode: .batch, provider: "Grok", modeName: "Batch"),
  BadgeCase(
    route: .deepgramLive, icon: .deepgram, mode: .live, provider: "Deepgram", modeName: "Live"),
  BadgeCase(
    route: .deepgramBatch, icon: .deepgram, mode: .batch, provider: "Deepgram", modeName: "Batch"),
  BadgeCase(route: .compatible, icon: .custom, mode: .batch, provider: "Custom", modeName: "Batch"),
]

@Test(arguments: badgeCases) private func badgeDescribesEachCloudRoute(_ item: BadgeCase) {
  let badge = KeyboardBadge(route: item.route, model: "model-x")
  #expect(badge.providerIcon == item.icon)
  #expect(badge.mode == item.mode)
  #expect(badge.providerName == item.provider)
  #expect(badge.modeName == item.modeName)
  #expect(badge.compactLabel == "model-x")
  #expect(badge.pickerTitle == "\(item.provider) · \(item.modeName)")
  #expect(badge.accessibilityLabel == "\(item.provider), \(item.modeName), model-x")
}

@Test func badgeDescribesOnDeviceWithoutModel() {
  let badge = KeyboardBadge(route: .apple, model: "apple-speech")
  #expect(badge.providerIcon == .onDevice)
  #expect(badge.mode == .onDevice)
  #expect(badge.providerName == "On-device")
  #expect(badge.modeName == "On-device")
  #expect(badge.compactLabel == "On-device")
  #expect(badge.pickerTitle == "On-device")
  #expect(badge.accessibilityLabel == "On-device")
}

@Test func badgeCoversEveryRouteAndChoiceInitializerMatches() {
  for route in Route.allCases {
    let choice = KeyboardChoice(route: route, model: route.defaultModel)
    #expect(KeyboardBadge(choice: choice) == KeyboardBadge(route: route, model: route.defaultModel))
  }
  #expect(KeyboardBadge.ProviderIcon.allCases.count == 6)
  #expect(KeyboardBadge.Mode.allCases.count == 3)
}

@Test func trackpadTapInsideInsertsSpace() {
  var pad = KeyboardTrackpad()
  pad.beginTouch(at: 100)
  #expect(pad.move(to: 104) == .init(activated: false, characterOffset: 0))
  #expect(!pad.isActive)
  #expect(pad.endTouch(inside: true) == .insertSpace)
  pad.beginTouch(at: 100)
  #expect(pad.endTouch(inside: false) == .none)
}

@Test func trackpadActivatesAfterDragDistance() {
  var pad = KeyboardTrackpad()
  pad.beginTouch(at: 100)
  #expect(pad.move(to: 113).activated == false)
  let step = pad.move(to: 114)
  #expect(step == .init(activated: true, characterOffset: 0))
  #expect(pad.isActive)
  #expect(pad.endTouch(inside: true) == .none)
  #expect(!pad.isActive)

  pad.beginTouch(at: 100)
  #expect(pad.move(to: 86).activated)
}

@Test func trackpadHoldActivatesOnce() {
  var pad = KeyboardTrackpad()
  pad.beginTouch(at: 0)
  let first = pad.activateFromHold()
  #expect(first)
  #expect(pad.isActive)
  let second = pad.activateFromHold()
  #expect(!second)
  #expect(pad.endTouch(inside: true) == .none)
  #expect(KeyboardTrackpad.holdActivationDelay == .milliseconds(300))
}

@Test func trackpadMovesByCharactersAndKeepsResidual() {
  var pad = KeyboardTrackpad()
  pad.beginTouch(at: 0)
  _ = pad.activateFromHold()
  #expect(pad.move(to: 4).characterOffset == 0)
  #expect(pad.move(to: 9).characterOffset == 0)
  #expect(pad.move(to: 13).characterOffset == 1)
  #expect(pad.move(to: 33).characterOffset == 2)
  #expect(pad.move(to: 23).characterOffset == -1)
}

@Test func trackpadAcceleratesOnlyFastMoves() {
  var pad = KeyboardTrackpad()
  pad.beginTouch(at: 0)
  _ = pad.activateFromHold()
  #expect(pad.move(to: 10, velocity: 250).characterOffset == 1)
  #expect(pad.move(to: 20, velocity: -750).characterOffset == 2)
  #expect(pad.move(to: 30, velocity: 5000).characterOffset == 2)
  // The velocity multiplier caps at 2.5 and the 5 leftover points carry over: 5 + 25 = 30.
  #expect(pad.move(to: 40, velocity: -5000).characterOffset == 3)
}

@Test func trackpadReversalIsImmediateButIgnoresTremor() {
  var pad = KeyboardTrackpad()
  pad.beginTouch(at: 0)
  _ = pad.activateFromHold()
  #expect(pad.move(to: 8).characterOffset == 0)
  // A one-point wobble keeps the residual, so continuing forward still crosses a character.
  #expect(pad.move(to: 7).characterOffset == 0)
  #expect(pad.move(to: 10).characterOffset == 1)
  #expect(pad.move(to: 18).characterOffset == 0)
  // A deliberate reversal discards the forward residual.
  #expect(pad.move(to: 14).characterOffset == 0)
  #expect(pad.move(to: 4).characterOffset == -1)
}

@Test func trackpadCancelAndInvalidConfigurationReset() {
  var pad = KeyboardTrackpad(pointsPerCharacter: 0, activationDragDistance: -3)
  #expect(pad.pointsPerCharacter == 10)
  #expect(pad.activationDragDistance == 14)
  pad.beginTouch(at: 0)
  _ = pad.activateFromHold()
  pad.cancel()
  #expect(!pad.isActive)
  #expect(pad.endTouch(inside: true) == .none)

  let custom = KeyboardTrackpad(pointsPerCharacter: 5, activationDragDistance: 8)
  #expect(custom.pointsPerCharacter == 5)
  #expect(custom.activationDragDistance == 8)
}

@Test func trackpadStaleEndAfterCancelDoesNotInsertSpace() {
  var pad = KeyboardTrackpad()
  pad.beginTouch(at: 0)
  pad.cancel()
  #expect(pad.endTouch(inside: true) == .none)
}

@Test func trackpadEndWithoutBeginDoesNotInsertSpace() {
  var pad = KeyboardTrackpad()
  #expect(pad.endTouch(inside: true) == .none)
}

@Test func trackpadIgnoresHoldAndMoveWithoutActiveTouch() {
  var pad = KeyboardTrackpad()
  var held = pad.activateFromHold()
  #expect(!held)
  var moved = pad.move(to: 100)
  #expect(moved == .init(activated: false, characterOffset: 0))
  #expect(!pad.isActive)

  pad.beginTouch(at: 0)
  pad.cancel()
  held = pad.activateFromHold()
  #expect(!held)
  moved = pad.move(to: 100)
  #expect(moved == .init(activated: false, characterOffset: 0))
  #expect(!pad.isActive)

  pad.beginTouch(at: 0)
  _ = pad.endTouch(inside: true)
  held = pad.activateFromHold()
  #expect(!held)
  moved = pad.move(to: 100)
  #expect(moved == .init(activated: false, characterOffset: 0))
  #expect(!pad.isActive)
}

@Test func trackpadWorksAgainAfterCancel() {
  var pad = KeyboardTrackpad()
  pad.beginTouch(at: 0)
  pad.cancel()
  pad.beginTouch(at: 0)
  #expect(pad.endTouch(inside: true) == .insertSpace)
}

@Test func beginTouchResetsActiveState() {
  var pad = KeyboardTrackpad()
  pad.beginTouch(at: 0)
  _ = pad.activateFromHold()
  pad.beginTouch(at: 50)
  #expect(!pad.isActive)
  #expect(pad.move(to: 55) == .init(activated: false, characterOffset: 0))
}

@Test func repeatScheduleAcceleratesAfterTenRepeats() {
  #expect(KeyboardRepeatSchedule.initialDelay == .milliseconds(350))
  #expect(KeyboardRepeatSchedule.normalInterval == .milliseconds(90))
  #expect(KeyboardRepeatSchedule.fastInterval == .milliseconds(45))
  #expect(KeyboardRepeatSchedule.accelerationThreshold == 10)
  #expect(KeyboardRepeatSchedule.interval(forRepeat: 0) == .milliseconds(90))
  #expect(KeyboardRepeatSchedule.interval(forRepeat: 9) == .milliseconds(90))
  #expect(KeyboardRepeatSchedule.interval(forRepeat: 10) == .milliseconds(45))
  #expect(KeyboardRepeatSchedule.interval(forRepeat: 100) == .milliseconds(45))
}

@Test func keyActionsInsertExpectedText() {
  #expect(KeyboardKeyAction.comma.insertedText == ",")
  #expect(KeyboardKeyAction.period.insertedText == ".")
  #expect(KeyboardKeyAction.space.insertedText == " ")
  #expect(KeyboardKeyAction.backspace.insertedText == nil)
  #expect(KeyboardKeyAction.returnKey.insertedText == "\n")
  #expect(KeyboardKeyAction.allCases.count == 5)
}

@Test func returnStyleMatchesKeyboardIntent() {
  func style(_ kind: KeyboardReturnStyle.Kind) -> (String, String, Bool) {
    let value = KeyboardReturnStyle(kind: kind)
    return (value.symbolName, value.accessibilityLabel, value.isProminent)
  }
  #expect(style(.send) == ("paperplane.fill", "Send", true))
  #expect(style(.search) == ("magnifyingglass", "Search", true))
  #expect(style(.google) == ("magnifyingglass", "Search", true))
  #expect(style(.yahoo) == ("magnifyingglass", "Search", true))
  #expect(style(.go) == ("arrow.right", "Go", true))
  #expect(style(.next) == ("arrow.right", "Next", false))
  #expect(style(.done) == ("checkmark", "Done", true))
  #expect(style(.join) == ("return", "Join", true))
  #expect(style(.route) == ("return", "Route", true))
  #expect(style(.continueAction) == ("return", "Continue", false))
  #expect(style(.emergencyCall) == ("return", "Emergency Call", false))
  #expect(style(.standard) == ("return", "Return", false))
}

@Test func returnStyleMapsRawReturnKeyTypes() {
  #expect(KeyboardReturnStyle.Kind.allCases.map(\.rawValue) == Array(0...11))
  #expect(KeyboardReturnStyle(rawReturnKeyType: 7) == KeyboardReturnStyle(kind: .send))
  #expect(KeyboardReturnStyle(rawReturnKeyType: 6) == KeyboardReturnStyle(kind: .search))
  #expect(KeyboardReturnStyle(rawReturnKeyType: 11) == KeyboardReturnStyle(kind: .continueAction))
  #expect(KeyboardReturnStyle(rawReturnKeyType: 99) == KeyboardReturnStyle(kind: .standard))
  #expect(KeyboardReturnStyle(rawReturnKeyType: -1) == KeyboardReturnStyle(kind: .standard))
}

@Test func trackpadNonFiniteConfigurationFallsBackToDefaults() {
  var tiny = KeyboardTrackpad(pointsPerCharacter: Double.leastNonzeroMagnitude, activationDragDistance: .nan)
  #expect(tiny.pointsPerCharacter == 10)
  #expect(tiny.activationDragDistance == 14)
  tiny.beginTouch(at: 0)
  _ = tiny.activateFromHold()
  #expect(tiny.move(to: 25).characterOffset == 2)

  let infinite = KeyboardTrackpad(pointsPerCharacter: .infinity, activationDragDistance: .infinity)
  #expect(infinite.pointsPerCharacter == 10)
  #expect(infinite.activationDragDistance == 14)
}

@Test func trackpadNonFiniteInputProducesZeroOffset() {
  var pad = KeyboardTrackpad()
  pad.beginTouch(at: .nan)
  #expect(pad.move(to: 5) == KeyboardTrackpad.Step(activated: false, characterOffset: 0))

  pad.beginTouch(at: 0)
  _ = pad.activateFromHold()
  #expect(pad.move(to: .nan, velocity: .infinity) == KeyboardTrackpad.Step(activated: false, characterOffset: 0))
  #expect(pad.move(to: 10, velocity: .infinity).characterOffset == 1)
  #expect(pad.move(to: .infinity).characterOffset == 0)
  #expect(pad.move(to: 20).characterOffset == 1)
}
