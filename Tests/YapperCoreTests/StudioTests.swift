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
@Test func writingRuleSemanticsAndEmptyState() throws {
  let rules = try WritingRules("ann = Anne\nAnne = Annette\na.b = $3\nnew york = NYC")
  #expect(rules.apply("Ann, ANN! Joanne Anna. Anne a.b axb New York") == "Anne, Anne! Joanne Anna. Annette $3 axb NYC")
  #expect(throws: Problem.self) { try WritingRules("bad rule") }
  #expect(throws: Problem.self) { try WritingRules("a=b\nA=c") }

  func assertSendable<T: Sendable>(_: T) {}
  let empty = try WritingRules("")
  let active = try WritingRules("foo = bar")
  assertSendable(empty)
  assertSendable(active)
  #expect(empty.isEmpty)
  #expect(!active.isEmpty)
  #expect(active.apply("foo") == "bar")
}
@Test func profileSelectionAndPresetValidation() throws {
  var style = StudioStyle()
  style.presets = [WritingPreset(name: "Notes", instruction: "Use bullets.", bundleID: "com.apple.Notes")]
  #expect(style.selected(for: "com.apple.Notes")?.name == "Notes")
  #expect(style.selected(for: nil) == nil)
  #expect(style.selected(for: "com.apple.Mail") == nil)

  do {
    var style = StudioStyle()
    let limit = String(repeating: "ø", count: 8000)
    style.presets = [WritingPreset(name: limit, instruction: limit, bundleID: limit)]
    style.active = style.presets[0].id
    #expect(try style.validated() == style)
    style.presets[0].name += "!"
    #expect(throws: Problem.self) { try style.validated() }
    style.presets[0].name = "Work"
    style.presets[0].bundleID += "!"
    #expect(throws: Problem.self) { try style.validated() }
    style.presets[0].bundleID = ""
    style.active = UUID()
    #expect(throws: Problem.self) { try style.validated() }
  }
}

// A Mac refuses files that ask for complete protection while its screen is locked or in a
// session without the login keychain, as on a build host overnight. The store cannot be
// exercised there, so the test is skipped instead of failing.
private let protectedFilesWritable: Bool = {
  let probe = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: probe) }
  return (try? Data([0]).write(to: probe, options: [.atomic, .completeFileProtection])) != nil
}()

@Test(.enabled(if: protectedFilesWritable))
func historyDefaultsToOffAndBoundsStorage() throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let store = TakeStore(folder: directory, limit: 2)
  try store.save("Private", audio: Data([1,2]), mode: .off)
  #expect(!FileManager.default.fileExists(atPath: directory.path))
  try store.save("First", audio: Data([1,2]), mode: .audio)
  let first = try #require(store.entries().first)
  #expect(try store.audio(first) == Data([1,2]))
  try store.save("Next", audio: Data([1,2]), mode: .text)
  try store.save("Last", audio: Data([1,2]), mode: .text)
  #expect(try store.entries().map(\.text) == ["Last","Next"])
  #expect(try store.entries().allSatisfy { !$0.hasAudio })
  #expect(throws: (any Error).self) { try store.audio(first) }
  try store.erase()
  #expect(try store.entries().isEmpty)
}

@Test func inputChoiceSkipsDisconnectedDevices() {
  #expect(InputPriority.first(["usb", "wired", "builtin"], available: ["wired", "builtin"]) == "wired")
  #expect(InputPriority.first(["usb"], available: ["builtin"]) == nil)
  #expect(InputPriority.first([], available: ["builtin"]) == nil)
}

@Test func audioSegmentationAtQuietBoundaries() {
  var signal = Data(repeating: 127, count: 32000 * 50 + 2)
  signal.replaceSubrange(32000 * 41..<32000 * 42, with: Data(repeating: 0, count: 32000))
  let ranges = AudioSegments.ranges(in: signal, seconds: 45)
  #expect(ranges.count == 2)
  #expect(ranges[0].upperBound >= 32000 * 41)
  #expect(ranges[0].upperBound <= 32000 * 42)
  #expect(ranges.reduce(into: Data()) { $0.append(signal[$1]) } == signal)
  #expect(AudioSegments.ranges(in: Data(), seconds: 45).isEmpty)

  do {
    var signal = Data(repeating: 127, count: 32000 * 6 + 6400)
    // Quiet 50 ms (1600 B) window at exact byte offset 32000 * 4 - 3200 ..< 32000 * 4 - 1600
    let quietStart = 32000 * 4 - 3200
    signal.replaceSubrange(quietStart..<(quietStart + 1600), with: Data(repeating: 0, count: 1600))
    // Test on a slice with non-zero startIndex
    let padded = Data(repeating: 55, count: 16) + signal
    let slice = padded.dropFirst(16)
    let ranges = AudioSegments.ranges(in: slice, seconds: 4)
    #expect(ranges.count == 2)
    #expect(ranges[0] == 16..<(16 + quietStart + 1600))
    #expect(ranges[1] == (16 + quietStart + 1600)..<padded.endIndex)
    #expect(ranges.reduce(into: Data()) { $0.append(padded[$1]) } == signal)
  }
}
