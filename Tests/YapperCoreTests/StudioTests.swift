import Foundation
import Testing
@testable import YapperCore

@Test func recoveryBoundToOriginalDestination() {
  let now = Date()
  var options = Options()
  options.route = .compatible
  let retry = FailedTake(pcm: Data([1,2]), options: options, now: now)
  #expect(retry.permits(options, at: now))
  #expect(!retry.permits(options, at: now.addingTimeInterval(300)))
  options.base = "https://example.com/v1"
  #expect(!retry.permits(options, at: now))
  options.route = .live
  #expect(!retry.permits(options, at: now))
}
@Test func literalRulesDoNotCascadeOrSplitNames() throws {
  let rules = try WritingRules("ann = Anne\nAnne = Annette\na.b = $3\nnew york = NYC")
  #expect(rules.apply("Ann, ANN! Joanne Anna. Anne a.b axb New York") == "Anne, Anne! Joanne Anna. Annette $3 axb NYC")
  #expect(throws: Problem.self) { try WritingRules("bad rule") }
  #expect(throws: Problem.self) { try WritingRules("a=b\nA=c") }
}
@Test func chooseProfileByAppOnlyWhenExplicit() {
  var style = StudioStyle()
  style.presets = [WritingPreset(name: "Notes", instruction: "Use bullets.", bundleID: "com.apple.Notes")]
  #expect(style.selected(for: "com.apple.Notes")?.name == "Notes")
  #expect(style.selected(for: nil) == nil)
  #expect(style.selected(for: "com.apple.Mail") == nil)
}
