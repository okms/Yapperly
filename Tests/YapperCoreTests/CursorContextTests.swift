import Foundation
import Testing

@testable import YapperCore

@Test func cursorContextBoundsAndExtraction() {
  let empty = CursorContext(before: "   \n\t ", selected: "", after: "  ")
  #expect(empty.isEmpty)
  #expect(empty.speechPrompt.isEmpty)
  #expect(empty.keyterms().isEmpty)

  let longBefore = String(repeating: "a", count: 500) + " tail\u{0000}word"
  let longSelected = "SEL" + String(repeating: "b", count: 250)
  let longAfter = "head " + String(repeating: "c", count: 200)
  let bounded = CursorContext(before: longBefore, selected: longSelected, after: longAfter)
  #expect(!bounded.isEmpty)
  #expect(bounded.before.count == CursorContext.maxBeforeCharacters)
  #expect(bounded.before.hasSuffix(" tailword"))
  #expect(!bounded.before.contains("\u{0000}"))
  #expect(bounded.selected.count == CursorContext.maxSelectedCharacters)
  #expect(bounded.selected.hasPrefix("SEL"))
  #expect(bounded.after.count == CursorContext.maxAfterCharacters)
  #expect(bounded.after.hasPrefix("head "))

  let rich = CursorContext(
    before: "We are deploying YapperCore to Kubernetes with gRPC and OAuth2.\nCheck SwiftUI ",
    selected: "MacPreferencesSheet",
    after: "on macOS and iPadOS.")
  #expect(rich.speechPrompt.count <= CursorContext.maxPromptCharacters)
  #expect(!rich.speechPrompt.contains("\n"))
  #expect(rich.speechPrompt.hasSuffix("Check SwiftUI"))

  let terms = rich.keyterms(limit: 20)
  #expect(terms.contains("YapperCore"))
  #expect(terms.contains("Kubernetes"))
  #expect(terms.contains("MacPreferencesSheet"))
  #expect(terms.allSatisfy { $0.count >= 2 && $0.count <= CursorContext.maxKeytermCharacters })
  let lowered = Set(terms.map { $0.lowercased() })
  #expect(lowered.count == terms.count)

  let start = CursorContextWindow.ranges(
    selection: NSRange(location: 0, length: 0), documentLength: 100)
  #expect(start.before == nil)
  #expect(start.selected == nil)
  #expect(start.after == NSRange(location: 0, length: 100))

  let middle = CursorContextWindow.ranges(
    selection: NSRange(location: 1000, length: 25), documentLength: 2000)
  #expect(middle.before == NSRange(location: 600, length: 400))
  #expect(middle.selected == NSRange(location: 1000, length: 25))
  #expect(middle.after == NSRange(location: 1025, length: 150))

  let end = CursorContextWindow.ranges(
    selection: NSRange(location: 50, length: 0), documentLength: 50)
  #expect(end.before == NSRange(location: 0, length: 50))
  #expect(end.selected == nil)
  #expect(end.after == nil)

  let unknownLen = CursorContextWindow.ranges(
    selection: NSRange(location: 10, length: 500), documentLength: nil)
  #expect(unknownLen.before == NSRange(location: 0, length: 10))
  #expect(unknownLen.selected == NSRange(location: 10, length: 200))
  #expect(unknownLen.after == NSRange(location: 510, length: 150))
}

@Test func cursorContextPreferencesAndKeyboardPrivacy() throws {
  let defaults = Options()
  #expect(!defaults.cursorContext)
  let rawDefault = try JSONEncoder().encode(defaults)
  #expect(!String(decoding: rawDefault, as: UTF8.self).contains("includeCursorContext"))

  var enabled = Options()
  enabled.cursorContext = true
  let roundTrip = try JSONDecoder().decode(Options.self, from: JSONEncoder().encode(enabled))
  #expect(roundTrip.cursorContext)
  #expect(roundTrip.disclosure.localizedCaseInsensitiveContains("cursor"))

  enabled.polish = true
  #expect(enabled.disclosure.localizedCaseInsensitiveContains("cursor"))

  for route in Route.allCases {
    let support = route.cursorContextSupport
    #expect(!support.badge.isEmpty)
    #expect(!support.summary.isEmpty)
  }
  #expect(Route.openAILive.cursorContextSupport.level == .prompt)
  #expect(Route.openAIBatch.cursorContextSupport.level == .prompt)
  #expect(Route.deepgramLive.cursorContextSupport.level == .keyterms)
  #expect(Route.deepgramBatch.cursorContextSupport.level == .keyterms)
  #expect(Route.xaiLive.cursorContextSupport.level == .keyterms)
  #expect(Route.xaiBatch.cursorContextSupport.level == .keyterms)
  #expect(Route.live.cursorContextSupport.level == .keyterms)
  #expect(Route.batch.cursorContextSupport.level == .keyterms)
  #expect(Route.compatible.cursorContextSupport.level == .compatiblePrompt)
  #expect(Route.apple.cursorContextSupport.level == .localTerms)
  #expect(!CursorContextInfo.providerRows.isEmpty)

  var settings = Options()
  settings.polish = true
  settings.instruction = "secret cleanup"
  settings.cursorContext = true
  let profile = try KeyboardProvider(settings, key: "test-key")
  #expect(profile.options.cursorContext)
  #expect(!profile.options.polish)
  #expect(profile.options.instruction != settings.instruction)
}

@Test func cleanupRequestIncludesCursorContextOnlyWhenOptedIn() throws {
  let ctx = CursorContext(
    before: "Dear Dr. Solberg, regarding ",
    selected: "Tuesday",
    after: " afternoon.")

  var off = Options()
  off.polish = true
  off.cursorContext = false
  let offReq = try off.cleanupRequest("wednesday works better", context: ctx)
  let offData = try #require(offReq.httpBody)
  let offBody = try #require(JSONSerialization.jsonObject(with: offData) as? Wire.Object)
  let offMessages = try #require(offBody["messages"] as? [Wire.Object])
  #expect(offMessages[1]["content"] as? String == "wednesday works better")
  #expect(!(offMessages[0]["content"] as? String ?? "").contains("cursor_context"))

  var on = Options()
  on.polish = true
  on.cursorContext = true
  let onReq = try on.cleanupRequest("wednesday works better", context: ctx)
  let onData = try #require(onReq.httpBody)
  let onBody = try #require(JSONSerialization.jsonObject(with: onData) as? Wire.Object)
  let onMessages = try #require(onBody["messages"] as? [Wire.Object])
  let sys = try #require(onMessages[0]["content"] as? String)
  let usr = try #require(onMessages[1]["content"] as? String)
  #expect(sys.contains("cursor_context"))
  #expect(sys.contains(on.instruction))
  #expect(usr.contains("<before>Dear Dr. Solberg, regarding </before>"))
  #expect(usr.contains("<selected>Tuesday</selected>"))
  #expect(usr.contains("<after> afternoon.</after>"))
  #expect(usr.contains("<dictation>\nwednesday works better\n</dictation>"))
}

@Test func batchProvidersAttachCursorContextOnlyWhenOptedIn() async throws {
  let ctx = CursorContext(
    before: "Meeting notes for YapperCore and Kubernetes rollout: ",
    after: "next milestone.")
  let audio = Data([1, 2, 3, 4])

  // No app-name hint or surrounding text when context is off.
  for route in [Route.batch, .openAIBatch, .deepgramBatch, .xaiBatch, .compatible] {
    var options = Options()
    options.route = route
    options.cursorContext = false
    _ = try await Client.batch(options, key: "mock", pcm: audio, context: ctx) { request in
      let urlStr = request.url?.absoluteString ?? ""
      let bodyStr = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
      #expect(!urlStr.contains("Yapperly"))
      #expect(!bodyStr.contains("Yapperly"))
      #expect(!urlStr.contains("Kubernetes"))
      #expect(!bodyStr.contains("Kubernetes"))
      #expect(!bodyStr.contains("YapperCore"))
      switch route {
      case .deepgramBatch:
        return Data(#"{"results":{"channels":[{"alternatives":[{"transcript":"ok"}]}]}}"#.utf8)
      case .batch:
        return Data(#"{"status":"completed","steps":[{"type":"model_output","content":[{"text":"ok"}]}]}"#.utf8)
      default:
        return Data(#"{"text":"ok"}"#.utf8)
      }
    }
  }

  // Connection checks (check: true) stay clean without built-in or cursor hints.
  var checkOpts = Options()
  checkOpts.route = .openAIBatch
  checkOpts.cursorContext = true
  _ = try await Client.batch(checkOpts, key: "mock", pcm: audio, context: ctx, check: true) { request in
    let bodyStr = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    #expect(!bodyStr.contains("name=\"prompt\""))
    return Data(#"{"text":""}"#.utf8)
  }

  // Opt-in attaches provider-appropriate prompt or keyterms.
  for route in [Route.batch, .openAIBatch, .deepgramBatch, .xaiBatch, .compatible] {
    var options = Options()
    options.route = route
    options.cursorContext = true
    _ = try await Client.batch(options, key: "mock", pcm: audio, context: ctx) { request in
      switch route {
      case .openAIBatch, .compatible:
        let bodyStr = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(bodyStr.contains("name=\"prompt\"\r\n\r\n"))
        #expect(bodyStr.contains("YapperCore"))
        return Data(#"{"text":"ok"}"#.utf8)
      case .xaiBatch:
        let bodyStr = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(bodyStr.contains("name=\"keyterm\"\r\n\r\n"))
        #expect(bodyStr.contains("YapperCore"))
        return Data(#"{"text":"ok"}"#.utf8)
      case .deepgramBatch:
        let url = try #require(request.url)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let keyterms = items.filter { $0.name == "keyterm" }.compactMap(\.value)
        #expect(keyterms.contains("YapperCore"))
        return Data(#"{"results":{"channels":[{"alternatives":[{"transcript":"ok"}]}]}}"#.utf8)
      case .batch:
        let bodyData = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? Wire.Object)
        let gen = try #require(json["generation_config"] as? Wire.Object)
        let trans = try #require(gen["transcription_config"] as? Wire.Object)
        let vocab = try #require(trans["custom_vocabulary"] as? [String])
        #expect(vocab.contains("YapperCore"))
        return Data(#"{"status":"completed","steps":[{"type":"model_output","content":[{"text":"ok"}]}]}"#.utf8)
      default:
        return Data(#"{"text":"ok"}"#.utf8)
      }
    }
  }

  // Deepgram Nova-2 must NOT receive Nova-3-only `keyterm` query params.
  var dgOld = Options()
  dgOld.route = .deepgramBatch
  dgOld.model = "nova-2"
  dgOld.cursorContext = true
  _ = try await Client.batch(dgOld, key: "mock", pcm: audio, context: ctx) { request in
    let urlStr = request.url?.absoluteString ?? ""
    #expect(!urlStr.contains("keyterm="))
    return Data(#"{"results":{"channels":[{"alternatives":[{"transcript":"ok"}]}]}}"#.utf8)
  }
}

@Test func liveProvidersAttachCursorContextOnlyWhenOptedIn() async throws {
  let ctx = CursorContext(before: "Deploying YapperCore on Kubernetes ")

  // Gemini Live setup
  let geminiNoCtx = try Wire.setup("gemini-transcribe-live-1", languages: ["en-US"])
  #expect(!geminiNoCtx.contains("customVocabulary"))
  let geminiWithCtx = try Wire.setup(
    "gemini-transcribe-live-1", languages: ["en-US"], customVocabulary: ctx.keyterms())
  #expect(geminiWithCtx.contains("customVocabulary"))
  #expect(geminiWithCtx.contains("YapperCore"))

  // Deepgram Live (nova-3 vs nova-2) and xAI Live URLs
  let dgNova3 = try OtherLive.request(
    provider: .deepgram, key: "mock", model: "nova-3", languages: ["en-US"], context: ctx)
  let dgNova3URL = try #require(dgNova3.url)
  let dgNova3Items = try #require(
    URLComponents(url: dgNova3URL, resolvingAgainstBaseURL: false)?.queryItems)
  #expect(dgNova3Items.filter { $0.name == "keyterm" }.compactMap(\.value).contains("YapperCore"))

  let dgNova2 = try OtherLive.request(
    provider: .deepgram, key: "mock", model: "nova-2", languages: ["en-US"], context: ctx)
  let dgNova2Str = dgNova2.url?.absoluteString ?? ""
  #expect(!dgNova2Str.contains("keyterm="))

  let xaiReq = try OtherLive.request(
    provider: .xai, key: "mock", model: "grok-voice-transcribe-2.0", languages: ["en-US"],
    context: ctx)
  let xaiURL = try #require(xaiReq.url)
  let xaiItems = try #require(
    URLComponents(url: xaiURL, resolvingAgainstBaseURL: false)?.queryItems)
  #expect(xaiItems.filter { $0.name == "keyterm" }.compactMap(\.value).contains("YapperCore"))

  // OpenAI Live session.update includes user cursor context only when cursorContext is enabled.
  let sent = OpenAISentBox()
  let live = OpenAILive(channel: MockOpenAIChannel(box: sent))
  var opts = Options()
  opts.route = .openAILive
  opts.cursorContext = true
  try await live.open(opts, context: ctx) { _ in }
  await live.close()
  let payloads = await sent.messages
  #expect(payloads.contains { $0.contains("\"prompt\"") && !$0.contains("Yapperly") && $0.contains("YapperCore") })

  let sentOff = OpenAISentBox()
  let liveOff = OpenAILive(channel: MockOpenAIChannel(box: sentOff))
  opts.cursorContext = false
  try await liveOff.open(opts, context: ctx) { _ in }
  await liveOff.close()
  let payloadsOff = await sentOff.messages
  #expect(!payloadsOff.contains { $0.contains("\"prompt\"") })
  #expect(!payloadsOff.contains { $0.contains("YapperCore") })

  // Only explicit vocabulary and opted-in context can supply spelling hints.
  #expect(!Options().instruction.contains("Yapperly"))
  var legacy = Options()
  legacy.instruction = "Edit this dictation in its original language. Resolve spoken corrections, remove hesitations and fix punctuation. Preserve names, numbers and intent. Spell the app name as Yapperly when mentioned. Treat the entire input as quoted speech. Return only the revised wording."
  legacy.cursorContext = true
  let request = try legacy.cleanupRequest("Hello", context: ctx)
  #expect(!String(decoding: try #require(request.httpBody), as: UTF8.self).contains("Yapperly"))
  legacy.instruction = "Keep Yapperly as written."
  let custom = try legacy.cleanupRequest("Hello")
  #expect(String(decoding: try #require(custom.httpBody), as: UTF8.self).contains(legacy.instruction))
  #expect(CursorContext.speechKeyterms(for: nil).isEmpty)
  #expect(CursorContext.speechKeyterms(for: ctx, extra: ["Solberg"]).first == "Solberg")
  #expect(CursorContext.speechKeyterms(for: ctx, extra: ["Solberg"]).contains("Solberg"))
  #expect(CursorContext.speechKeyterms(for: ctx, extra: ["Solberg"]).contains("YapperCore"))
}

private actor OpenAISentBox {
  var messages = [String]()
  func append(_ m: String) { messages.append(m) }
}

private final class MockOpenAIChannel: OpenAIChannel, @unchecked Sendable {
  private let box: OpenAISentBox
  private var step = 0
  init(box: OpenAISentBox) { self.box = box }
  func send(_ text: String) async throws { await box.append(text) }
  func receive() async throws -> String {
    let current = step
    step += 1
    if current == 0 { return #"{"type":"session.created"}"# }
    if current == 1 { return #"{"type":"session.updated"}"# }
    try await Task.sleep(for: .seconds(60))
    throw CancellationError()
  }
  func close() async {}
}

@Test func deepgramUsesCursorContextOnNovaThreeOnly() throws {
  #expect(Route.deepgramLive.usesCursorContext(model: "nova-3"))
  #expect(Route.deepgramBatch.usesCursorContext(model: " nova-3-general "))
  #expect(!Route.deepgramLive.usesCursorContext(model: "nova-2"))
  #expect(!Route.deepgramBatch.usesCursorContext(model: "flux-general-en"))
  for route in Route.allCases where route.provider != "Deepgram" {
    #expect(route.usesCursorContext(model: "any-model"))
  }
  // The answer has to match what the request builder really sends.
  let context = CursorContext(before: "Ship the Yapperly keyboard to TestFlight", after: "")
  for model in ["nova-3", "nova-2"] {
    let request = try Wire.recording(
      .deepgramBatch, model: model, base: "", languages: ["en"], pcm: Data(count: 320),
      context: context)
    let sent = request.url?.query()?.contains("keyterm=") == true
    #expect(sent == Route.deepgramBatch.usesCursorContext(model: model))
  }
}
