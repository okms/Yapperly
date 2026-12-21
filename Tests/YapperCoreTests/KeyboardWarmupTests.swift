import Foundation
import Testing
import YapperCore

/// The keyboard warms the hosts a take will call while the user is still speaking, the same
/// credential-free way the app does, so stop-to-text does not pay a fresh TLS handshake.
@Suite struct KeyboardWarmupTests {
  private func provider(_ route: Route) throws -> KeyboardProvider {
    var settings = Options()
    settings.route = route
    return try KeyboardProvider(settings, key: "test-key")
  }

  private func cleaner(_ editor: Editor, base: String = "", style: StudioStyle = StudioStyle())
    throws -> KeyboardCleaner
  {
    var settings = Options()
    settings.editor = editor
    settings.base = base
    settings.polish = true
    return try KeyboardCleaner(settings, style: style, key: "text-key")
  }

  @Test func batchTakeWarmsTheSpeechHost() throws {
    let urls = KeyboardWarmup.urls(provider: try provider(.openAIBatch), cleaner: nil, presetID: nil)
    #expect(urls.map { $0.host() } == ["api.openai.com"])
  }

  @Test func streamedAndOnDeviceTakesWarmNoSpeechHost() throws {
    // A Live take opens its socket at the tap, and an on-device take makes no request.
    #expect(KeyboardWarmup.urls(provider: try provider(.live), cleaner: nil, presetID: nil).isEmpty)
    #expect(KeyboardWarmup.urls(provider: try provider(.apple), cleaner: nil, presetID: nil).isEmpty)
  }

  @Test func cleanupHostIsWarmedBesideTheSpeechHost() throws {
    let urls = KeyboardWarmup.urls(
      provider: try provider(.deepgramBatch), cleaner: try cleaner(.google), presetID: nil)
    #expect(urls.map { $0.host() } == ["api.deepgram.com", "generativelanguage.googleapis.com"])
    // A Live take still needs its cleanup host after it stops.
    let live = KeyboardWarmup.urls(
      provider: try provider(.deepgramLive), cleaner: try cleaner(.google), presetID: nil)
    #expect(live.map { $0.host() } == ["generativelanguage.googleapis.com"])
  }

  @Test func sharedHostIsWarmedOnce() throws {
    let urls = KeyboardWarmup.urls(
      provider: try provider(.batch), cleaner: try cleaner(.google), presetID: nil)
    #expect(urls.map { $0.host() } == ["generativelanguage.googleapis.com"])
  }

  @Test func sameOriginSpelledDifferentlyIsWarmedOnce() throws {
    for base in ["https://API.OPENAI.COM/v1", "https://api.openai.com:443/v1"] {
      let urls = KeyboardWarmup.urls(
        provider: try provider(.openAIBatch), cleaner: try cleaner(.compatible, base: base),
        presetID: nil)
      #expect(urls.count == 1, "\(base)")
    }
    // Another port is another origin.
    let other = KeyboardWarmup.urls(
      provider: try provider(.openAIBatch),
      cleaner: try cleaner(.compatible, base: "https://api.openai.com:8443/v1"), presetID: nil)
    #expect(other.count == 2)
  }

  @Test func onDeviceSpeechStillWarmsItsCloudCleanupHost() throws {
    let urls = KeyboardWarmup.urls(
      provider: try provider(.apple), cleaner: try cleaner(.google), presetID: nil)
    #expect(urls.map { $0.host() } == ["generativelanguage.googleapis.com"])
  }

  @Test func presetThatSkipsCleanupWarmsNoTextHost() throws {
    let verbatim = WritingPreset(name: "Verbatim", instruction: "", enableCleanupOverride: false)
    var style = StudioStyle()
    style.presets = [verbatim]
    let textCleaner = try cleaner(.google, style: style)
    let urls = KeyboardWarmup.urls(
      provider: try provider(.openAIBatch), cleaner: textCleaner, presetID: verbatim.id)
    #expect(urls.map { $0.host() } == ["api.openai.com"])
  }

  @Test func translatorHostIsWarmedWhenTranslationIsAsked() throws {
    var settings = Options()
    settings.editor = .compatible
    settings.base = "https://text.example/v1"
    settings.translate = true
    let translator = try KeyboardTranslator(settings, key: "text-key")
    let urls = KeyboardWarmup.urls(
      provider: try provider(.openAIBatch), cleaner: nil, translator: translator, presetID: nil)
    #expect(urls.map { $0.host() } == ["api.openai.com", "text.example"])
    #expect(KeyboardWarmup.url(for: translator)?.host() == "text.example")
    // Nothing but HTTPS origins: no path, query or credentials leave the device.
    #expect(urls.allSatisfy { $0.scheme == "https" && ($0.path().isEmpty || $0.path() == "/") })
  }
}
