import Foundation
import Testing
@testable import YapperCore

private let protectedFilesWritable: Bool = {
  let probe = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: probe) }
  return (try? Data([0]).write(to: probe, options: [.atomic, .completeFileProtection])) != nil
}()

private func utcDay(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(secondsFromGMT: 0)!
  return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}

private func utcCalendar() -> Calendar {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(secondsFromGMT: 0)!
  return calendar
}

@Test func legacyTakeJSONDecodingComputesWordCountAndLeavesMetadataNil() throws {
  let id = UUID()
  let date = Date(timeIntervalSinceReferenceDate: 750_000_000)
  let json = """
  {"id":"\(id.uuidString)","date":\(date.timeIntervalSinceReferenceDate),"text":"Hello   world\\nagain","hasAudio":true}
  """
  let take = try JSONDecoder().decode(Take.self, from: Data(json.utf8))
  #expect(take.id == id)
  #expect(take.date == date)
  #expect(take.text == "Hello   world\nagain")
  #expect(take.hasAudio)
  #expect(take.durationSeconds == nil)
  #expect(take.routeName == nil)
  #expect(take.modelName == nil)
  #expect(take.presetName == nil)
  #expect(take.wordCount == 3)
  #expect(Take.countWords(in: "  one\ttwo\nthree  ") == 3)
  #expect(Take.countWords(in: "   ") == 0)

  let negativeDuration = Take(
    id: UUID(), date: Date(), text: "one two", hasAudio: false, durationSeconds: -1
  )
  #expect(negativeDuration.durationSeconds == nil)
  #expect(negativeDuration.wordCount == 2)

  let roundTrip = try JSONDecoder().decode(Take.self, from: JSONEncoder().encode(take))
  #expect(roundTrip == take)
}

@Test(.enabled(if: protectedFilesWritable))
func saveWithMetadataAndUpdateTextPersistsFields() throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let store = TakeStore(folder: directory)

  try store.save(
    "one two three",
    audio: Data([1, 2, 3]),
    mode: .audio,
    durationSeconds: 12,
    routeName: "batch",
    modelName: "whisper",
    presetName: "Notes"
  )
  let saved = try #require(store.entries().first)
  #expect(saved.wordCount == 3)
  #expect(saved.durationSeconds == 12)
  #expect(saved.routeName == "batch")
  #expect(saved.modelName == "whisper")
  #expect(saved.presetName == "Notes")
  #expect(saved.hasAudio)

  let updated = try #require(try store.updateText(id: saved.id, text: "one two three four five"))
  #expect(updated.id == saved.id)
  #expect(updated.date == saved.date)
  #expect(updated.text == "one two three four five")
  #expect(updated.wordCount == 5)
  #expect(updated.hasAudio == saved.hasAudio)
  #expect(updated.durationSeconds == saved.durationSeconds)
  #expect(updated.routeName == saved.routeName)
  #expect(updated.modelName == saved.modelName)
  #expect(updated.presetName == saved.presetName)
  #expect(try store.audio(updated) == Data([1, 2, 3]))
  #expect(try store.entries().first == updated)

  let withPreset = try #require(
    try store.updateText(id: saved.id, text: "fresh words", presetName: "Email")
  )
  #expect(withPreset.presetName == "Email")
  #expect(withPreset.wordCount == 2)

  #expect(try store.updateText(id: UUID(), text: "missing") == nil)
}

@Test func emptyStatsHaveZeroValuesAndEmptySummary() {
  let stats = DictationStats.compute(from: [])
  #expect(stats.totalTakes == 0)
  #expect(stats.totalWords == 0)
  #expect(stats.totalSpeakingSeconds == 0)
  #expect(stats.averageWPM == nil)
  #expect(stats.estimatedMinutesSaved == 0)
  #expect(stats.currentStreakDays == 0)
  #expect(stats.summaryLine == "No saved dictations yet")
}

@Test func timedTakesComputeAverageWPMAndTimeSaved() {
  let calendar = utcCalendar()
  let now = utcDay(2026, 12, 20)
  let takes = [
    Take(
      id: UUID(), date: utcDay(2026, 12, 20, hour: 9), text: "", hasAudio: false,
      durationSeconds: 60, wordCount: 120
    ),
    Take(
      id: UUID(), date: utcDay(2026, 12, 20, hour: 10), text: "", hasAudio: false,
      durationSeconds: 60, wordCount: 80
    ),
  ]
  let stats = DictationStats.compute(from: takes, now: now, calendar: calendar)
  #expect(stats.totalTakes == 2)
  #expect(stats.totalWords == 200)
  #expect(stats.totalSpeakingSeconds == 120)
  #expect(stats.averageWPM == 100)
  #expect(stats.estimatedMinutesSaved == 3.0)
  #expect(stats.currentStreakDays == 1)
  #expect(stats.summaryLine == "200 words · 100 WPM · ~3 min saved")
}

@Test func mixedTimedAndLegacyTakesUseTimedTakesForWPM() {
  let calendar = utcCalendar()
  let now = utcDay(2026, 12, 20)
  let takes = [
    Take(
      id: UUID(), date: utcDay(2026, 12, 20, hour: 9), text: "", hasAudio: false,
      durationSeconds: 60, wordCount: 100
    ),
    Take(
      id: UUID(), date: utcDay(2026, 12, 18, hour: 9), text: "", hasAudio: false,
      wordCount: 130
    ),
    Take(
      id: UUID(), date: utcDay(2026, 12, 17, hour: 9), text: "", hasAudio: false,
      durationSeconds: 0, wordCount: 130
    ),
  ]
  let stats = DictationStats.compute(from: takes, now: now, calendar: calendar)
  #expect(stats.totalTakes == 3)
  #expect(stats.totalWords == 360)
  #expect(stats.totalSpeakingSeconds == 60)
  // Only the timed take contributes to WPM: 100 words / 1 minute.
  #expect(stats.averageWPM == 100)
  // Timed: 100/40 - 60/60 = 1.5. Each legacy take: 130/40 - 130/130 = 2.25.
  #expect(stats.estimatedMinutesSaved == 6.0)
  #expect(stats.currentStreakDays == 1)
  #expect(stats.summaryLine == "360 words · 100 WPM · ~6 min saved")
}

@Test func streakCountsConsecutiveDaysEndingToday() {
  let calendar = utcCalendar()
  let now = utcDay(2026, 12, 20, hour: 15)
  let takes = [
    Take(id: UUID(), date: utcDay(2026, 12, 20, hour: 8), text: "one two", hasAudio: false),
    Take(id: UUID(), date: utcDay(2026, 12, 19, hour: 20), text: "one two", hasAudio: false),
    Take(id: UUID(), date: utcDay(2026, 12, 18, hour: 12), text: "one two", hasAudio: false),
  ]
  let stats = DictationStats.compute(from: takes, now: now, calendar: calendar)
  #expect(stats.currentStreakDays == 3)
  #expect(stats.summaryLine.contains("3-day streak"))
}

@Test func streakAllowsMostRecentTakeYesterday() {
  let calendar = utcCalendar()
  let now = utcDay(2026, 12, 20, hour: 15)
  let takes = [
    Take(id: UUID(), date: utcDay(2026, 12, 19, hour: 20), text: "one two", hasAudio: false),
    Take(id: UUID(), date: utcDay(2026, 12, 18, hour: 12), text: "one two", hasAudio: false),
  ]
  let stats = DictationStats.compute(from: takes, now: now, calendar: calendar)
  #expect(stats.currentStreakDays == 2)
  #expect(stats.summaryLine.contains("2-day streak"))
}

@Test func streakResetsWhenMostRecentTakeIsOlderThanYesterday() {
  let calendar = utcCalendar()
  let now = utcDay(2026, 12, 20, hour: 15)
  let takes = [
    Take(id: UUID(), date: utcDay(2026, 12, 18, hour: 20), text: "one two", hasAudio: false),
    Take(id: UUID(), date: utcDay(2026, 12, 17, hour: 12), text: "one two", hasAudio: false),
  ]
  let stats = DictationStats.compute(from: takes, now: now, calendar: calendar)
  #expect(stats.currentStreakDays == 0)
  #expect(!stats.summaryLine.contains("streak"))
}

@Test func multipleTakesOnSameDayCountAsOneStreakDay() {
  let calendar = utcCalendar()
  let now = utcDay(2026, 12, 20, hour: 15)
  let takes = [
    Take(id: UUID(), date: utcDay(2026, 12, 20, hour: 8), text: "one two", hasAudio: false),
    Take(id: UUID(), date: utcDay(2026, 12, 20, hour: 11), text: "one two", hasAudio: false),
    Take(id: UUID(), date: utcDay(2026, 12, 20, hour: 14), text: "one two", hasAudio: false),
    Take(id: UUID(), date: utcDay(2026, 12, 19, hour: 12), text: "one two", hasAudio: false),
  ]
  let stats = DictationStats.compute(from: takes, now: now, calendar: calendar)
  #expect(stats.currentStreakDays == 2)
  #expect(stats.totalTakes == 4)
}

@Test func streakCrossesDaylightSavingTransition() throws {
  // Europe/Oslo springs forward on 2026-03-29; verify consecutive days across the boundary.
  var oslo = Calendar(identifier: .gregorian)
  oslo.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
  let d1 = try #require(oslo.date(from: DateComponents(year: 2026, month: 3, day: 28, hour: 15)))
  let d2 = try #require(oslo.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 15)))
  let d3 = try #require(oslo.date(from: DateComponents(year: 2026, month: 3, day: 30, hour: 15)))
  let takes = [
    Take(id: UUID(), date: d3, text: "one two", hasAudio: false),
    Take(id: UUID(), date: d2, text: "one two", hasAudio: false),
    Take(id: UUID(), date: d1, text: "one two", hasAudio: false),
  ]
  let stats = DictationStats.compute(from: takes, now: d3, calendar: oslo)
  #expect(stats.currentStreakDays == 3)
}

/// The live word count runs on every preview update, so it walks the text instead of splitting
/// it. It must count exactly as splitting on whitespace characters does.
@Test func wordCountMatchesSplittingOnWhitespace() {
  let samples = [
    "", " ", "one", " one ", "one two", "one\ttwo\nthree\r\nfour", "a\u{00A0}b", "a\u{2003}b\u{3000}c",
    "blåbærsyltetøy og æøå", "emoji 🙂 👩‍👩‍👧 end", "e\u{301} combining", "tab\t\t\tgap",
    "line\u{2028}separator\u{2029}paragraph", "zero\u{200B}width", "dash — dash",
    String(repeating: "word ", count: 500),
  ]
  for text in samples {
    #expect(
      Take.countWords(in: text) == text.split(whereSeparator: { $0.isWhitespace }).count,
      "\(text.debugDescription)")
  }
}
