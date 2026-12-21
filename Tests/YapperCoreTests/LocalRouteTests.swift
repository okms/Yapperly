import Foundation
import Testing
@testable import YapperCore

@Test func appleRouteResolvesCatalogModels() throws {
  #expect(try Route.apple.resolve(" klang-pianissimo-no ") == "klang-pianissimo-no")
  #expect(try Route.apple.resolve("apple-speech") == "apple-speech")
  #expect(throws: Problem.self) { try Route.apple.resolve("cloud-model") }
  #expect(throws: Problem.self) { try Route.apple.resolve("") }
  #expect(try Route.batch.resolve("gemini-transcribe-1") == "gemini-transcribe-1")
}

@Test func appleSpeechDefaultsAndCatalogModel() throws {
  var options = Options()
  options.route = .apple
  #expect(options.model == "apple-speech")
  #expect(options.localModel == nil)
  #expect(options.usesAppleSpeech)
  #expect(options.segmentSeconds == 45)
  #expect(options.modelTitle == "apple-speech")

  options.model = "klang-pianissimo-no"
  #expect(options.localModel?.id == "klang-pianissimo-no")
  #expect(!options.usesAppleSpeech)
  #expect(options.segmentSeconds == 300)
  #expect(options.modelTitle == "Pianissimo Norwegian")
  try options.validate()
}

@Test func localModelSurvivesCloudDetour() {
  var options = Options()
  options.route = .apple
  options.model = "klang-pianissimo-no"
  options.route = .batch
  #expect(options.localModel == nil)
  #expect(!options.usesAppleSpeech)
  #expect(options.segmentSeconds == 300)
  options.route = .apple
  #expect(options.model == "klang-pianissimo-no")
}

@Test func localModelSurvivesStorageRoundTrip() throws {
  var options = Options()
  options.route = .apple
  options.model = "klang-pianissimo-no"
  let data = try JSONEncoder().encode(try options.forStorage())
  let decoded = try JSONDecoder().decode(Options.self, from: data)
  #expect(decoded.route == .apple)
  #expect(decoded.model == "klang-pianissimo-no")
  #expect(decoded.localModel?.id == "klang-pianissimo-no")
}

@Test func localModelLanguageNote() {
  var speech = Options()
  speech.route = .apple
  #expect(speech.localModelLanguageNote == nil)

  var covered = Options()
  covered.route = .apple
  covered.model = "klang-pianissimo-no"
  covered.languageChoices = ["nb-NO", "en-US"]
  #expect(covered.localModelLanguageNote == nil)

  var uncovered = Options()
  uncovered.route = .apple
  uncovered.model = "klang-pianissimo-da"
  uncovered.languageChoices = ["nb-NO", "en-US"]
  let note = uncovered.localModelLanguageNote
  #expect(note?.hasPrefix("Pianissimo Danish does not cover ") == true)
  #expect(note?.contains(" or ") == true)

  var swedish = Options()
  swedish.route = .apple
  swedish.model = "klang-pianissimo-no"
  swedish.languageChoices = ["sv-SE"]
  #expect(swedish.localModelLanguageNote != nil)
}
/// The keyboard extension does not link the model runtime. Until it does, the profile the app
/// publishes for it says Apple speech, so the keyboard's badge and its recognizer agree.
@Test func keyboardProfileFallsBackToAppleSpeech() throws {
  var options = Options()
  options.route = .apple
  options.model = "klang-pianissimo-no"
  let profiles = try options.keyboardProfiles { _ in "" }
  #expect(profiles.count == 1)
  #expect(profiles[0].options.route == .apple)
  #expect(profiles[0].options.model == LocalModels.appleSpeech)
  #expect(profiles[0].choice == KeyboardChoice(route: .apple, model: LocalModels.appleSpeech))
  #expect(profiles[0].requiresSpeechAssets)
  // The app's own setting is untouched.
  #expect(options.model == "klang-pianissimo-no")
  #expect(options.keyboardUsesAppleSpeechInstead)

  options.model = LocalModels.appleSpeech
  #expect(!options.keyboardUsesAppleSpeechInstead)
  options.route = .batch
  #expect(!options.keyboardUsesAppleSpeechInstead)
}

/// Measured with FluidAudio 0.18.7: twenty or more bias terms appended a stray fragment of one
/// term to a Norwegian transcript. Downloaded models therefore get no dictionary hints, and
/// settings must not claim otherwise.
@Test func downloadedModelsTakeNoDictionaryHints() {
  var options = Options()
  options.route = .apple
  #expect(options.speechHintSupport == Route.apple.speechHintSupport)
  options.model = "klang-pianissimo-no"
  #expect(options.speechHintSupport == "A downloaded model does not use dictionary terms as hints.")
  options.route = .batch
  #expect(options.speechHintSupport == Route.batch.speechHintSupport)
}

@Test func cloudModelTitleIsItsIdentifier() {
  var options = Options()
  options.route = .batch
  options.model = "gemini-transcribe-1"
  #expect(options.modelTitle == "gemini-transcribe-1")
}

/// Notes that name the recognizer or describe hints must follow the selected on-device model.
@Test func onDeviceNotesFollowTheSelectedRecognizer() {
  var options = Options()
  options.route = .apple
  #expect(options.localRecognizerName == "Apple Speech")
  #expect(options.cursorContextSupport == Route.apple.cursorContextSupport)

  options.model = "klang-pianissimo-no"
  #expect(options.localRecognizerName == "Pianissimo Norwegian")
  #expect(options.cursorContextSupport.level == .unused)
  #expect(options.cursorContextSupport.badge == "Cursor context: not used by this model")
  #expect(
    options.cursorContextSupport.summary
      == "A downloaded model takes no hints, so cursor context changes nothing for speech.")

  options.route = .openAIBatch
  #expect(options.cursorContextSupport == Route.openAIBatch.cursorContextSupport)
}

/// Setup and the settings check must describe the recognizer that will run. A downloaded model
/// needs no Speech Recognition permission, and its privacy note speaks only for the audio:
/// cleanup, translation and summaries can still send the text.
@Test func onDeviceSetupAndCheckNotesFollowTheSelectedRecognizer() {
  var options = Options()
  options.route = .apple
  #expect(options.localCheckNote == "Checks Speech Recognition access and on-device language support.")
  #expect(
    options.localSetupNote
      == "No API key is needed. Speech Recognition permission is requested when you start. Audio stays on this device.")
  #expect(options.accessPromptNote == "We’ll ask for microphone and Speech Recognition access when you start.")
  #expect(options.localAudioNote == nil)

  options.model = "klang-pianissimo-no"
  #expect(options.localCheckNote == "Loads Pianissimo Norwegian to check that it runs on this device.")
  #expect(
    options.localSetupNote
      == "No API key is needed. Pianissimo Norwegian recognizes speech on this device. Audio stays on this device.")
  #expect(options.accessPromptNote == "We’ll ask for microphone access when you start dictating.")
  #expect(
    options.localAudioNote == "Pianissimo Norwegian recognizes speech on this device. Audio is not uploaded.")

  options.route = .openAIBatch
  #expect(options.accessPromptNote == "We’ll ask for microphone access when you start dictating.")
  #expect(options.localAudioNote == nil)
}

@Test func downloadedModelLanguageFollowsTheDeviceOnAuto() {
  var options = Options()
  options.route = .apple
  options.model = "klang-pianissimo-no"
  options.languageChoices = ["nn-NO"]
  #expect(options.modelLanguage(device: ["nb-NO"]) == "nn-NO")

  // Auto: the language screen says it uses the device language.
  options.languageChoices = []
  #expect(options.modelLanguage(device: ["nn-NO", "en-US"]) == "nn-NO")
  #expect(options.modelLanguage(device: []) == "")
}

@Test func downloadedModelLanguageOnAutoPrefersALanguageTheModelWrites() {
  var options = Options()
  options.route = .apple
  options.model = "klang-pianissimo-no"
  options.languageChoices = []
  // English first, Nynorsk second: the Norwegian model is asked for Nynorsk, not left on its default.
  #expect(options.modelLanguage(device: ["en-US", "nn-NO"]) == "nn-NO")
  #expect(options.modelLanguage(device: ["en-US", "nb-NO", "nn-NO"]) == "nb-NO")
  // Nothing the model covers: the first language stands.
  #expect(options.modelLanguage(device: ["en-US", "de-DE"]) == "en-US")
}

@Test func keyboardPreparationFollowsLocalSpeechOnly() {
  var options = Options()
  options.route = .apple
  options.model = "klang-pianissimo-no"
  options.languageChoices = ["nb-NO"]
  #expect(options.keyboardPreparationLocale == Locale(identifier: "nb-NO"))
  options.model = LocalModels.appleSpeech
  options.languageChoices = []
  #expect(options.keyboardPreparationLocale == Locale.current)
  options.route = .batch
  #expect(options.keyboardPreparationLocale == nil)
}

@Test func missingKeyboardLanguageRetriesOnOpen() {
  #expect(KeyboardNotice.missingLanguage.localizedDescription.hasPrefix("Open Yapperly"))
}
