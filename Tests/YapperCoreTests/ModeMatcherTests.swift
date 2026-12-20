import Foundation
import Testing
@testable import YapperCore

@Suite struct ModeMatcherTests {
  @Test func legacyPresetDecodes() throws {
    let json = #"{"id":"00000000-0000-0000-0000-000000000001","name":"Slack","instruction":"Short.","bundleID":"com.tinyspeck.slackmacgap"}"#
    let preset = try JSONDecoder().decode(WritingPreset.self, from: Data(json.utf8))
    #expect(preset.bundleIDs == ["com.tinyspeck.slackmacgap"])
    #expect(preset.bundleID == "com.tinyspeck.slackmacgap")
  }

  @Test func bundleIDSetterAndInit() {
    var p = WritingPreset(name: "X", instruction: "", bundleID: " com.example ")
    #expect(p.bundleIDs == ["com.example"])
    p.bundleID = "  "
    #expect(p.bundleIDs.isEmpty)
    #expect(p.bundleID == "")
    let multi = WritingPreset(name: "Y", instruction: "", bundleID: "ignored", bundleIDs: ["a", "b"])
    #expect(multi.bundleIDs == ["a", "b"])
    #expect(multi.bundleID == "a")
  }

  @Test func normalizedHostCases() {
    #expect(ModeMatcher.normalizedHost("https://sub.github.com/foo") == "sub.github.com")
    #expect(ModeMatcher.normalizedHost("GitHub.com/foo") == "github.com")
    #expect(ModeMatcher.normalizedHost("https://github.com:443/x") == "github.com")
    #expect(ModeMatcher.normalizedHost(" .GitHub.COM. ") == "github.com")
    #expect(ModeMatcher.normalizedHost("git hub.com") == nil)
    #expect(ModeMatcher.normalizedHost("") == nil)
    #expect(ModeMatcher.normalizedHost("github.com?next=https://evil.com") == "github.com")
    #expect(ModeMatcher.normalizedHost("mailto:user@github.com") == nil)
    #expect(ModeMatcher.host("www.github.com", matchesDomain: "github.com"))
    #expect(!ModeMatcher.host("notgithub.com", matchesDomain: "github.com"))
    #expect(!ModeMatcher.host("github.com.evil.com", matchesDomain: "github.com"))
  }

  func domainPresets() -> [WritingPreset] {
    [
      WritingPreset(name: "Google", instruction: "G", urlDomains: ["google.com"]),
      WritingPreset(name: "Mail", instruction: "M", urlDomains: ["mail.google.com"]),
      WritingPreset(name: "GitHub", instruction: "GH", urlDomains: ["github.com"]),
    ]
  }

  @Test func domainPriorityAndSubdomain() {
    let presets = domainPresets()
    #expect(ModeMatcher.match(presets: presets, activeID: nil, context: ModeContext(urlHost: "mail.google.com"))?.name == "Mail")
    #expect(ModeMatcher.match(presets: presets, activeID: nil, context: ModeContext(urlHost: "www.google.com"))?.name == "Google")
    #expect(ModeMatcher.match(presets: presets, activeID: nil, context: ModeContext(urlHost: "https://www.github.com/org/repo"))?.name == "GitHub")
  }

  @Test func browserScopedDomain() {
    let browser = WritingPreset(name: "ChromeGit", instruction: "C", bundleIDs: ["com.google.Chrome"], urlDomains: ["github.com"])
    let plain = WritingPreset(name: "GitHub", instruction: "GH", urlDomains: ["github.com"])
    let presets = [plain, browser]
    #expect(ModeMatcher.match(presets: presets, activeID: nil, context: ModeContext(bundleID: "com.google.Chrome", urlHost: "github.com"))?.name == "ChromeGit")
    #expect(ModeMatcher.match(presets: presets, activeID: nil, context: ModeContext(bundleID: "org.mozilla.firefox", urlHost: "github.com"))?.name == "GitHub")
    // Domain-scoped preset does not fire on unrelated tabs of same browser.
    #expect(ModeMatcher.match(presets: [browser], activeID: nil, context: ModeContext(bundleID: "com.google.Chrome", urlHost: "example.com")) == nil)
  }

  @Test func multiBundleAndActiveFallback() {
    let p = WritingPreset(name: "Multi", instruction: "X", bundleIDs: ["com.example.A", "COM.EXAMPLE.B"])
    let active = WritingPreset(name: "Active", instruction: "A")
    let presets = [p, active]
    #expect(ModeMatcher.match(presets: presets, activeID: active.id, context: ModeContext(bundleID: "com.example.b"))?.name == "Multi")
    #expect(ModeMatcher.match(presets: presets, activeID: active.id, context: ModeContext(bundleID: "other"))?.name == "Active")
    #expect(ModeMatcher.match(presets: presets, activeID: nil, context: ModeContext()) == nil)
    // Domain-scoped preset excluded from bundle step.
    let dom = WritingPreset(name: "Dom", instruction: "", bundleIDs: ["com.example.A"], urlDomains: ["example.com"])
    #expect(ModeMatcher.match(presets: [dom], activeID: nil, context: ModeContext(bundleID: "com.example.A")) == nil)
  }

  @Test func cyclerWrapAround() {
    let a = WritingPreset(name: "A", instruction: "")
    let b = WritingPreset(name: "B", instruction: "")
    let c = WritingPreset(name: "C", instruction: "")
    let presets = [a, b, c]
    #expect(ModeCycler.next(in: presets, after: nil)?.name == "A")
    #expect(ModeCycler.next(in: presets, after: a.id)?.name == "B")
    #expect(ModeCycler.next(in: presets, after: c.id)?.name == "A")
    #expect(ModeCycler.previous(in: presets, before: a.id)?.name == "C")
    #expect(ModeCycler.previous(in: presets, before: b.id)?.name == "A")
    #expect(ModeCycler.next(in: [], after: nil) == nil)
    #expect(ModeCycler.previous(in: [], before: nil) == nil)
  }

  @Test func configuredAppliesOverridesAndPrivacy() {
    var style = StudioStyle()
    let preset = WritingPreset(
      name: "Lang", instruction: "", languagesOverride: ["nb-NO", "en-US", "fr-FR"],
      enableCleanupOverride: true)
    style.presets = [preset]
    style.active = preset.id
    var options = Options()
    options.polish = false
    let unpolished = style.configured(options, for: ModeContext())
    #expect(unpolished.polish == false) // preset never enables cloud cleanup
    #expect(unpolished.languageChoices == ["nb-NO", "en-US"])
    options.polish = true
    let polished = style.configured(options, for: ModeContext())
    #expect(polished.polish == true)
    #expect(polished.instruction == options.instruction) // empty preset instruction keeps options
    #expect(polished.languageChoices == ["nb-NO", "en-US"])
    // Cleanup override false disables even when options.polish true.
    var style2 = StudioStyle()
    let off = WritingPreset(name: "Off", instruction: "Do it", enableCleanupOverride: false)
    style2.presets = [off]; style2.active = off.id
    #expect(style2.configured(options, for: ModeContext()).polish == false)
  }

  @Test func configuredViaStringStillWorks() {
    var style = StudioStyle()
    let p = WritingPreset(name: "Slack", instruction: "Short.", bundleID: "com.tinyspeck.slackmacgap")
    style.presets = [p]
    var options = Options(); options.polish = true
    let result = style.configured(options, for: "com.tinyspeck.slackmacgap")
    #expect(result.instruction == "Short.")
    #expect(result.polish == true)
  }

  @Test func keyboardCleanerRespectsEnableCleanupOverride() throws {
    let skipWithPrompt = WritingPreset(
      name: "Skip", instruction: "Polish this.", enableCleanupOverride: false)
    let forceDefault = WritingPreset(
      name: "ForceDefault", instruction: "", enableCleanupOverride: true)
    var style = StudioStyle()
    style.presets = [skipWithPrompt, forceDefault]
    var options = Options()
    options.polish = true
    let cleaner = try KeyboardCleaner(options, style: style, key: "test-key")
    #expect(cleaner.skipsCleanup(for: skipWithPrompt.id))
    #expect(!cleaner.skipsCleanup(for: forceDefault.id))
    #expect(cleaner.options(for: forceDefault.id).instruction == options.instruction)
  }
}
