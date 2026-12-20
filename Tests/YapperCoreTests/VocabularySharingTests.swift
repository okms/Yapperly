import Foundation
import Testing

@testable import YapperCore

private func body(_ request: URLRequest) throws -> String {
  String(decoding: try #require(request.httpBody), as: UTF8.self)
}

@Test func dictionaryStaysOnTheDeviceUntilSharingIsOn() throws {
  var style = StudioStyle()
  style.vocabulary = "Zorp\nKestrel"
  style.rules = "zorb = Zorb Labs"
  #expect(!style.sharesVocabulary)

  var cloud = Options()
  cloud.route = .openAIBatch
  cloud.polish = true
  cloud.instruction = "Tidy this. {{vocabulary}}"

  // Off: a cloud speech provider and the text model get no term, however the instruction asks.
  let kept = style.configured(cloud)
  #expect(kept.vocabularyHints.isEmpty)
  #expect(kept.cleanupVocabulary.isEmpty)
  let keptCleanup = try body(kept.cleanupRequest("zorp"))
  #expect(!keptCleanup.contains("Zorp") && !keptCleanup.contains("Kestrel"))
  #expect(!keptCleanup.contains("Zorb Labs") && !keptCleanup.contains("Preferred spellings"))
  let keptSpeech = try Wire.recording(
    kept.route, model: kept.model, base: kept.base, languages: kept.languageChoices,
    pcm: Data([0, 0]), vocabulary: kept.vocabularyHints, prompt: kept.speechPrompt)
  #expect(!String(decoding: try #require(keptSpeech.httpBody), as: UTF8.self).contains("Zorp"))
  let keptProfiles = try cloud.keyboardProfiles(style: style) { _ in "fixture" }
  #expect(keptProfiles.allSatisfy { $0.options.vocabularyHints.isEmpty })

  // On-device speech always uses the dictionary, and still gives the text model nothing.
  var local = cloud
  local.route = .apple
  let onDevice = style.configured(local)
  #expect(onDevice.vocabularyHints == ["Zorp", "Kestrel", "Zorb Labs"])
  #expect(onDevice.cleanupVocabulary.isEmpty)
  #expect(!(try body(onDevice.cleanupRequest("zorp"))).contains("Zorp"))

  // On: both receive the terms.
  style.sharesVocabulary = true
  let shared = style.configured(cloud)
  #expect(shared.vocabularyHints == ["Zorp", "Kestrel", "Zorb Labs"])
  #expect(try body(shared.cleanupRequest("zorp")).contains("Tidy this. Zorp, Kestrel, Zorb Labs"))
  cloud.instruction = "Tidy this."
  #expect(try body(style.configured(cloud).cleanupRequest("zorp")).contains("Preferred spellings"))
  let sharedProfiles = try cloud.keyboardProfiles(style: style) { _ in "fixture" }
  #expect(sharedProfiles.allSatisfy { !$0.options.vocabularyHints.isEmpty })

  // Configuring again with sharing off or cleanup off leaves no terms from the earlier pass.
  var unshared = style
  unshared.sharesVocabulary = false
  #expect(unshared.configured(shared).cleanupVocabulary.isEmpty)
  var unpolished = shared
  unpolished.polish = false
  #expect(style.configured(unpolished).cleanupVocabulary.isEmpty)

  // The terms are for one take and are never saved with the settings.
  #expect(try shared.forStorage().cleanupVocabulary.isEmpty)
}

@Test func sharingChoiceIsSavedButNeverTakenFromAnotherDevice() throws {
  var style = StudioStyle()
  let plain = try JSONEncoder().encode(style)
  #expect(!String(decoding: plain, as: UTF8.self).contains("sharesVocabulary"))
  #expect(!(try JSONDecoder().decode(StudioStyle.self, from: plain)).sharesVocabulary)

  style.sharesVocabulary = true
  let saved = try JSONDecoder().decode(StudioStyle.self, from: JSONEncoder().encode(style))
  #expect(saved.sharesVocabulary)

  // Writing settings received from a nearby device replace the dictionary, not this choice.
  var received = StudioStyle()
  received.vocabulary = "Kestrel"
  received.sharesVocabulary = true
  let here = StudioStyle()
  let accepted = received.keepingSharingChoice(of: here)
  #expect(accepted.vocabulary == "Kestrel")
  #expect(!accepted.sharesVocabulary)
  #expect(StudioStyle().keepingSharingChoice(of: style).sharesVocabulary)
}
