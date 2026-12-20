import Foundation
import Testing

@testable import YapperCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func vocabularyTermsAndReplacementTargetsIntegrateCleanly() throws {
  var style = StudioStyle()
  style.vocabulary = """
      Yapperly
    kubernetes
    YAPPERLY

    T3 Code
    """
  style.rules = """
    yaperly = Yapperly
    kube = Kubernetes
    swift ui = SwiftUI
    filler =
    longsnippet = This replacement text is intentionally longer than fifty characters so it is not sent as a speech term
    """
  #expect(style.vocabularyTerms == ["Yapperly", "kubernetes", "T3 Code"])
  #expect(style.replacementSpellingTerms == ["Yapperly", "Kubernetes", "SwiftUI"])
  // First-seen casing from vocabulary wins over duplicate replacement targets.
  #expect(style.spellingTerms == ["Yapperly", "kubernetes", "T3 Code", "SwiftUI"])
  #expect(style.vocabularyHint(limit: 2, maxCharacters: 100) == "Yapperly, kubernetes")
  // Never slices a term in half when hitting maxCharacters.
  #expect(style.vocabularyHint(limit: 10, maxCharacters: 22) == "Yapperly, kubernetes")
  #expect(style.vocabularyHint(limit: 10, maxCharacters: 4).isEmpty)
}

@Test func modelInstructionsValidateNormalizeAndDecodeLegacyStyle() throws {
  let legacyJSON = Data(#"{"presets":[],"rules":"","vocabulary":"Yapperly"}"#.utf8)
  let decoded = try JSONDecoder().decode(StudioStyle.self, from: legacyJSON)
  #expect(decoded.vocabulary == "Yapperly")
  #expect(decoded.modelInstructions.isEmpty)

  var style = StudioStyle()
  style.setModelInstruction("Prefer Norwegian Bokmål spelling.", for: "models/gemini-flash-latest", role: .cleanup)
  style.setModelInstruction("Focus on Swift API names.", for: "GPT-Transcribe", role: .speech)
  #expect(style.modelInstruction(for: "gemini-flash-latest", role: .cleanup) == "Prefer Norwegian Bokmål spelling.")
  #expect(style.modelInstruction(for: "gpt-transcribe", role: .speech) == "Focus on Swift API names.")
  #expect(style.modelInstruction(for: "gpt-transcribe", role: .cleanup) == nil)
  #expect(try style.validated() == style)

  // Updating replaces in place; blank removes.
  style.setModelInstruction("Updated guidance.", for: "gpt-transcribe", role: .speech)
  #expect(style.modelInstructions.count == 2)
  #expect(style.modelInstruction(for: "gpt-transcribe", role: .speech) == "Updated guidance.")
  style.setModelInstruction("   ", for: "gpt-transcribe", role: .speech)
  #expect(style.modelInstructions.count == 1)

  // Duplicate normalized (role, model) is rejected by validated().
  style.modelInstructions.append(
    ModelInstruction(role: .cleanup, model: "GEMINI-FLASH-LATEST", instruction: "Duplicate"))
  #expect(throws: Problem.self) { try style.validated() }

  // Whitespace in model ID or oversized instruction is rejected.
  style.modelInstructions = [ModelInstruction(role: .speech, model: "bad model", instruction: "ok")]
  #expect(throws: Problem.self) { try style.validated() }

  style.modelInstructions = [
    ModelInstruction(role: .speech, model: "gpt-transcribe", instruction: String(repeating: "a", count: 4001))
  ]
  #expect(throws: Problem.self) { try style.validated() }
}

@Test func studioStyleConfiguredWiresSpeechAndCleanupWithoutExpandingConsent() throws {
  var style = StudioStyle()
  style.vocabulary = "Yapperly\nT3 Code"
  style.sharesVocabulary = true
  style.rules = "k8s = Kubernetes"
  style.setModelInstruction("Dictation about Apple platforms.", for: "gpt-transcribe", role: .speech)
  style.setModelInstruction("Use concise technical prose.", for: "gemini-flash-latest", role: .cleanup)

  // Cleanup disabled: speech hints still apply, polish remains false, cleanup instruction untouched.
  var raw = Options()
  raw.route = .openAIBatch
  raw.model = "gpt-transcribe"
  raw.polish = false
  let speechOnly = style.configured(raw)
  #expect(!speechOnly.polish)
  #expect(speechOnly.instruction == raw.instruction)
  #expect(speechOnly.vocabularyHints == ["Yapperly", "T3 Code", "Kubernetes"])
  #expect(speechOnly.speechPrompt == "Dictation about Apple platforms.")

  // Cleanup enabled with no active preset: base instruction gets cleanup model guidance + preferred spellings.
  raw.polish = true
  let polished = style.configured(raw)
  #expect(polished.polish)
  #expect(polished.instruction.contains(raw.instruction))
  #expect(polished.instruction.contains("Use concise technical prose."))
  #expect(polished.instruction.contains("Yapperly, T3 Code, Kubernetes"))

  // Cleanup request carries the composed system prompt.
  let cleanupReq = try polished.cleanupRequest("hello yapperly")
  let body = try #require(cleanupReq.httpBody)
  let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
  let messages = try #require(json["messages"] as? [[String: String]])
  #expect(messages[0]["role"] == "system")
  #expect(messages[0]["content"]?.contains("Use concise technical prose.") == true)
  #expect(messages[0]["content"]?.contains("Yapperly, T3 Code, Kubernetes") == true)

  // Verbatim preset disables cleanup while preserving speech hints.
  style.active = style.presets.first { $0.name == "Verbatim" }?.id
  let verbatim = style.configured(raw)
  #expect(!verbatim.polish)
  #expect(verbatim.instruction.isEmpty)
  #expect(verbatim.vocabularyHints == ["Yapperly", "T3 Code", "Kubernetes"])
  #expect(verbatim.speechPrompt == "Dictation about Apple platforms.")

  // forStorage clears transient hints so saved Options stays minimal.
  let saved = try polished.forStorage()
  #expect(saved.vocabularyHints.isEmpty)
  #expect(saved.speechPrompt.isEmpty)
}

@Test func openAIBatchAndCompatibleSendBoundedPromptAndSkipDiarize() throws {
  let pcm = Data([1, 2, 3, 4])
  let req = try Wire.recording(
    .openAIBatch, model: "gpt-transcribe", base: "", languages: ["en-US"], pcm: pcm,
    vocabulary: ["Yapperly", "Kubernetes"], prompt: "Software architecture notes.",
    encode: { _ in nil })
  let body = String(decoding: try #require(req.httpBody), as: UTF8.self)
  #expect(body.contains("name=\"prompt\"\r\n\r\nSoftware architecture notes.\nVocabulary: Yapperly, Kubernetes\r\n"))

  // Compatible endpoint with whisper-1 obeys the 800-character budget without splitting terms.
  let manyTerms = (0..<120).map { "TermNumber\($0)" }
  let whisperPrompt = Wire.speechPrompt(model: "whisper-1", prompt: "", vocabulary: manyTerms)
  #expect(whisperPrompt.count <= 800)
  #expect(whisperPrompt.hasPrefix("TermNumber0, TermNumber1"))
  #expect(!whisperPrompt.hasSuffix(","))

  let compat = try Wire.recording(
    .compatible, model: "whisper-1", base: "https://example.org/v1", languages: [], pcm: pcm,
    vocabulary: ["Yapperly"], prompt: "")
  let compatBody = String(decoding: try #require(compat.httpBody), as: UTF8.self)
  #expect(compatBody.contains("name=\"prompt\"\r\n\r\nYapperly\r\n"))

  // gpt-4o-transcribe-diarize does not support prompt.
  let diarize = try Wire.recording(
    .openAIBatch, model: "gpt-4o-transcribe-diarize", base: "", languages: [], pcm: pcm,
    vocabulary: ["Yapperly"], prompt: "Should be omitted", encode: { _ in nil })
  let diarizeBody = String(decoding: try #require(diarize.httpBody), as: UTF8.self)
  #expect(!diarizeBody.contains("name=\"prompt\""))
}

@Test func openAILiveSendsTranscriptionPromptInSessionUpdate() async throws {
  actor CaptureChannel: OpenAIChannel {
    var incoming = [#"{"type":"session.created"}"#, #"{"type":"session.updated"}"#]
    private(set) var sent: [String] = []
    func send(_ text: String) { sent.append(text) }
    func receive() async throws -> String {
      if !incoming.isEmpty { return incoming.removeFirst() }
      try await Task.sleep(for: .seconds(60))
      throw CancellationError()
    }
    func close() {}
  }

  let channel = CaptureChannel()
  let live = OpenAILive(channel: channel)
  var options = Options()
  options.route = .openAILive
  options.model = "gpt-live-transcribe"
  options.vocabularyHints = ["Yapperly", "T3 Code"]
  options.speechPrompt = "Technical dictation."
  try await live.open(options)
  await live.close()

  let sent = await channel.sent
  let frame = try #require(JSONSerialization.jsonObject(with: Data(sent[0].utf8)) as? [String: Any])
  let session = try #require(frame["session"] as? [String: Any])
  let audio = try #require(session["audio"] as? [String: Any])
  let input = try #require(audio["input"] as? [String: Any])
  let transcription = try #require(input["transcription"] as? [String: Any])
  #expect(transcription["prompt"] as? String == "Technical dictation.\nVocabulary: Yapperly, T3 Code")
}

@Test func geminiBatchAndLiveSendCustomVocabularyWithinLimit() async throws {
  let oversized = (0..<1200).map { "Term\($0)" }
  let batchReq = try Wire.recording(
    .batch, model: "gemini-transcribe-1", base: "", languages: [], pcm: Data([1, 2]),
    vocabulary: oversized)
  let batchBody = try #require(batchReq.httpBody)
  let batchJSON = try #require(
    JSONSerialization.jsonObject(with: batchBody) as? [String: Any])
  let genConfig = try #require(batchJSON["generation_config"] as? [String: Any])
  let transConfig = try #require(genConfig["transcription_config"] as? [String: Any])
  let batchVocab = try #require(transConfig["custom_vocabulary"] as? [String])
  #expect(batchVocab.count == 1000)
  #expect(batchVocab.first == "Term0")
  #expect(batchVocab.last == "Term999")
  #expect(transConfig["language_codes"] == nil)

  let setupText = try Wire.setup("gemini-transcribe-live-1", languages: ["en-US"], vocabulary: ["Yapperly", "yapperly", "T3 Code"])
  let setupJSON = try #require(JSONSerialization.jsonObject(with: Data(setupText.utf8)) as? [String: Any])
  let setup = try #require(setupJSON["setup"] as? [String: Any])
  let inputConfig = try #require(setup["inputAudioTranscription"] as? [String: Any])
  #expect(inputConfig["customVocabulary"] as? [String] == ["Yapperly", "T3 Code"])
  #expect(inputConfig["languageCodes"] as? [String] == ["en-US"])
}

@Test func deepgramBatchAndLiveUseKeytermForNova3AndSingleWordKeywordsForNova2() throws {
  let terms = ["Yapperly", "T3 Code", "Kubernetes", "bad:weight"]

  let nova3Batch = try Wire.recording(
    .deepgramBatch, model: "nova-3", base: "", languages: ["en-US"], pcm: Data([1, 2]),
    vocabulary: terms)
  let nova3URL = try #require(nova3Batch.url)
  let nova3Query = try #require(
    URLComponents(url: nova3URL, resolvingAgainstBaseURL: false)?.queryItems)
  let nova3Keyterms = nova3Query.filter { $0.name == "keyterm" }.compactMap(\.value)
  #expect(nova3Keyterms == terms)
  #expect(nova3Query.filter { $0.name == "keywords" }.isEmpty)

  let nova3Live = try OtherLive.request(
    provider: .deepgram, key: "mock", model: "nova-3-general", languages: ["en-US"],
    vocabulary: terms)
  let nova3LiveURL = try #require(nova3Live.url)
  let nova3LiveQuery = try #require(
    URLComponents(url: nova3LiveURL, resolvingAgainstBaseURL: false)?.queryItems)
  #expect(nova3LiveQuery.filter { $0.name == "keyterm" }.compactMap(\.value) == terms)

  // Nova-2 uses legacy `keywords` and skips multi-word phrases and colon syntax.
  let nova2Live = try OtherLive.request(
    provider: .deepgram, key: "mock", model: "nova-2", languages: ["en-US"], vocabulary: terms)
  let nova2URL = try #require(nova2Live.url)
  let nova2Query = try #require(
    URLComponents(url: nova2URL, resolvingAgainstBaseURL: false)?.queryItems)
  #expect(nova2Query.filter { $0.name == "keywords" }.compactMap(\.value) == ["Yapperly", "Kubernetes"])
  #expect(nova2Query.filter { $0.name == "keyterm" }.isEmpty)

  // Unknown Deepgram models like whisper-large omit vocabulary params.
  let whisperDG = try Wire.recording(
    .deepgramBatch, model: "whisper-large", base: "", languages: ["en-US"], pcm: Data([1, 2]),
    vocabulary: terms)
  let whisperURL = try #require(whisperDG.url)
  let whisperQuery = try #require(
    URLComponents(url: whisperURL, resolvingAgainstBaseURL: false)?.queryItems)
  #expect(whisperQuery.filter { $0.name == "keyterm" || $0.name == "keywords" }.isEmpty)
}

@Test func xaiBatchAndLiveSendBoundedKeyterms() throws {
  let tooLong = String(repeating: "x", count: 51)
  let terms = ["Yapperly", tooLong, "T3 Code"] + (0..<120).map { "Term\($0)" }

  let batch = try Wire.recording(
    .xaiBatch, model: "grok-voice-transcribe-2.0", base: "", languages: ["en-US"], pcm: Data([1, 2]),
    vocabulary: terms)
  let body = String(decoding: try #require(batch.httpBody), as: UTF8.self)
  #expect(body.contains("name=\"keyterm\"\r\n\r\nYapperly\r\n"))
  #expect(body.contains("name=\"keyterm\"\r\n\r\nT3 Code\r\n"))
  #expect(!body.contains(tooLong))

  let live = try OtherLive.request(
    provider: .xai, key: "mock", model: "grok-voice-transcribe-2.0", languages: ["en-US"],
    vocabulary: terms)
  let liveURL = try #require(live.url)
  let query = try #require(
    URLComponents(url: liveURL, resolvingAgainstBaseURL: false)?.queryItems)
  let keyterms = query.filter { $0.name == "keyterm" }.compactMap(\.value)
  #expect(keyterms.count == 100)
  #expect(keyterms.first == "Yapperly")
  #expect(!keyterms.contains(tooLong))
  #expect(keyterms.allSatisfy { $0.count <= 50 })
}

@Test func keyboardProfilesCarrySpeechHintsAndLocalRulesWithoutCleanup() throws {
  var style = StudioStyle()
  style.vocabulary = "Yapperly"
  style.sharesVocabulary = true
  style.rules = "yaperly = Yapperly"
  style.setModelInstruction("Use Swift capitalization.", for: "gpt-live-transcribe", role: .speech)
  style.setModelInstruction("Cleanup-only note.", for: "gemini-flash-latest", role: .cleanup)

  var options = Options()
  options.route = .openAILive
  options.polish = true
  options.instruction = "Private cleanup instruction"

  let profiles = try options.keyboardProfiles(style: style) { _ in "fixture" }
  let live = try #require(profiles.first { $0.options.route == .openAILive })
  let batch = try #require(profiles.first { $0.options.route == .openAIBatch })

  #expect(live.options.vocabularyHints == ["Yapperly"])
  #expect(live.options.speechPrompt == "Use Swift capitalization.")
  #expect(live.rules == "yaperly = Yapperly")
  #expect(!live.options.polish)
  #expect(live.options.instruction != options.instruction)

  #expect(batch.options.vocabularyHints == ["Yapperly"])
  #expect(batch.options.speechPrompt.isEmpty)
  #expect(batch.rules == "yaperly = Yapperly")
}
