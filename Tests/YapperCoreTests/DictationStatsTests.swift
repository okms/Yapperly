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

@Test func statsPeriodTitlesAndBoundaries() throws {
  let calendar = utcCalendar()
  let now = utcDay(2026, 12, 16, hour: 12)
  #expect(StatsPeriod.allCases == [.week, .month, .allTime])
  #expect(StatsPeriod.week.title == "This week")
  #expect(StatsPeriod.month.title == "This month")
  #expect(StatsPeriod.allTime.title == "All time")

  let week = try #require(calendar.dateInterval(of: .weekOfYear, for: now))
  #expect(StatsPeriod.week.includes(week.start, now: now, calendar: calendar))
  let lastOfWeek = week.end.addingTimeInterval(-1)
  #expect(StatsPeriod.week.includes(lastOfWeek, now: lastOfWeek, calendar: calendar))
  #expect(!StatsPeriod.week.includes(week.end, now: now, calendar: calendar))
  #expect(
    !StatsPeriod.week.includes(
      week.start.addingTimeInterval(-1), now: now, calendar: calendar))

  let month = try #require(calendar.dateInterval(of: .month, for: now))
  #expect(StatsPeriod.month.includes(utcDay(2026, 12, 1, hour: 0), now: now, calendar: calendar))
  let lastOfMonth = utcDay(2027, 1, 1, hour: 0).addingTimeInterval(-1)
  #expect(StatsPeriod.month.includes(lastOfMonth, now: lastOfMonth, calendar: calendar))
  #expect(
    !StatsPeriod.month.includes(utcDay(2026, 11, 30, hour: 23), now: now, calendar: calendar))
  #expect(!StatsPeriod.month.includes(utcDay(2027, 1, 1, hour: 0), now: now, calendar: calendar))
  #expect(StatsPeriod.month.includes(month.start, now: now, calendar: calendar))

  #expect(StatsPeriod.allTime.includes(utcDay(1990, 1, 1), now: now, calendar: calendar))
  // Takes dated after today, for example after a clock change, count in no period.
  #expect(!StatsPeriod.allTime.includes(utcDay(2035, 6, 15), now: now, calendar: calendar))
  #expect(!StatsPeriod.week.includes(utcDay(2026, 12, 17, hour: 0), now: now, calendar: calendar))
  #expect(StatsPeriod.allTime.includes(utcDay(2026, 12, 16, hour: 23), now: now, calendar: calendar))
}

@Test func computeForPeriodFiltersTakesThenAppliesStatsRules() {
  let calendar = utcCalendar()
  let now = utcDay(2026, 12, 16, hour: 12)
  let takes = [
    Take(
      id: UUID(), date: utcDay(2026, 12, 16, hour: 9), text: "", hasAudio: false,
      durationSeconds: 60, wordCount: 120
    ),
    Take(
      id: UUID(), date: utcDay(2026, 12, 10, hour: 9), text: "", hasAudio: false,
      durationSeconds: 60, wordCount: 80
    ),
    Take(
      id: UUID(), date: utcDay(2026, 11, 20, hour: 9), text: "", hasAudio: false,
      durationSeconds: 60, wordCount: 50
    ),
    Take(id: UUID(), date: utcDay(2025, 1, 2, hour: 9), text: "", hasAudio: false, wordCount: 30),
  ]

  let week = DictationStats.compute(from: takes, period: .week, now: now, calendar: calendar)
  #expect(week.totalTakes == 1)
  #expect(week.totalWords == 120)
  #expect(week.averageWPM == 120)

  let month = DictationStats.compute(from: takes, period: .month, now: now, calendar: calendar)
  #expect(month.totalTakes == 2)
  #expect(month.totalWords == 200)
  #expect(month.averageWPM == 100)

  let allTime = DictationStats.compute(from: takes, period: .allTime, now: now, calendar: calendar)
  #expect(allTime == DictationStats.compute(from: takes, now: now, calendar: calendar))
  #expect(allTime.totalTakes == 4)
  #expect(allTime.totalWords == 280)

  let emptyWeek = DictationStats.compute(
    from: takes.filter { $0.date < utcDay(2026, 1, 1) }, period: .week, now: now, calendar: calendar)
  #expect(emptyWeek.totalTakes == 0)
  #expect(emptyWeek.averageWPM == nil)
}

@Test func mostUsedPresetCountsTrimmedNamesAndBreaksTiesByRecency() {
  #expect(DictationStats.mostUsedPreset(from: []) == nil)
  #expect(
    DictationStats.mostUsedPreset(from: [
      Take(id: UUID(), date: utcDay(2026, 12, 15), text: "", hasAudio: false, presetName: "   "),
      Take(id: UUID(), date: utcDay(2026, 12, 16), text: "", hasAudio: false, presetName: nil),
    ]) == nil)

  let frequent = [
    Take(id: UUID(), date: utcDay(2026, 12, 10), text: "", hasAudio: false, presetName: " Email "),
    Take(id: UUID(), date: utcDay(2026, 12, 11), text: "", hasAudio: false, presetName: "Email"),
    Take(id: UUID(), date: utcDay(2026, 12, 12), text: "", hasAudio: false, presetName: "Notes"),
  ]
  #expect(DictationStats.mostUsedPreset(from: frequent) == "Email")

  let tiedNewerWins = [
    Take(id: UUID(), date: utcDay(2026, 12, 10), text: "", hasAudio: false, presetName: "Email"),
    Take(id: UUID(), date: utcDay(2026, 12, 12), text: "", hasAudio: false, presetName: "Notes"),
    Take(id: UUID(), date: utcDay(2026, 12, 14), text: "", hasAudio: false, presetName: "Email"),
    Take(id: UUID(), date: utcDay(2026, 12, 15), text: "", hasAudio: false, presetName: "Notes"),
    Take(id: UUID(), date: utcDay(2026, 12, 16), text: "", hasAudio: false, presetName: "   "),
  ]
  #expect(DictationStats.mostUsedPreset(from: tiedNewerWins) == "Notes")
}

@Test func dailyWordsForPeriodMatchesThePeriodFilter() {
  var calendar = utcCalendar()
  calendar.firstWeekday = 2  // Monday
  let now = utcDay(2026, 12, 16, hour: 12)  // Wednesday
  let takes = [
    Take(id: UUID(), date: utcDay(2026, 12, 14, hour: 9), text: "", hasAudio: false, wordCount: 10),
    Take(id: UUID(), date: utcDay(2026, 12, 13, hour: 9), text: "", hasAudio: false, wordCount: 7),
    Take(id: UUID(), date: utcDay(2026, 12, 1, hour: 0), text: "", hasAudio: false, wordCount: 5),
    Take(id: UUID(), date: utcDay(2026, 10, 2, hour: 9), text: "", hasAudio: false, wordCount: 3),
  ]

  // A calendar week: Monday through Sunday, later days at zero, last week's takes excluded.
  let week = DictationStats.dailyWords(from: takes, period: .week, now: now, calendar: calendar)
  #expect(week.count == 7)
  #expect(week.first?.day == utcDay(2026, 12, 14, hour: 0))
  #expect(week.map(\.words) == [10, 0, 0, 0, 0, 0, 0])
  #expect(DictationStats.averageDailyWords(week, now: now, calendar: calendar) == 10.0 / 3)

  // Every day of the calendar month, including the first.
  let month = DictationStats.dailyWords(from: takes, period: .month, now: now, calendar: calendar)
  #expect(month.count == 31)
  #expect(month.first?.day == utcDay(2026, 12, 1, hour: 0))
  #expect(month.first?.words == 5)
  #expect(month.reduce(0) { $0 + $1.words } == 22)
  #expect(DictationStats.averageDailyWords(month, now: now, calendar: calendar) == 22.0 / 16)

  // All time charts at most the last 30 days, starting no earlier than the oldest take.
  let all = DictationStats.dailyWords(from: takes, period: .allTime, now: now, calendar: calendar)
  #expect(all.count == 30)
  #expect(all.first?.day == utcDay(2026, 11, 17, hour: 0))
  #expect(all.last?.day == utcDay(2026, 12, 16, hour: 0))
  #expect(all.reduce(0) { $0 + $1.words } == 22)
  let recent = [Take(id: UUID(), date: utcDay(2026, 12, 15, hour: 9), text: "", hasAudio: false, wordCount: 4)]
  let short = DictationStats.dailyWords(from: recent, period: .allTime, now: now, calendar: calendar)
  #expect(short.map(\.words) == [4, 0])
  #expect(DictationStats.dailyWords(from: [], period: .allTime, now: now, calendar: calendar).count == 1)
  // A corrupt, very old date never expands the chart.
  let ancient = [Take(id: UUID(), date: Date(timeIntervalSince1970: 0), text: "", hasAudio: false, wordCount: 1)]
  #expect(DictationStats.dailyWords(from: ancient, period: .allTime, now: now, calendar: calendar).count == 30)
  // A future-dated take is not charted or averaged.
  let future = [Take(id: UUID(), date: utcDay(2026, 12, 18, hour: 9), text: "", hasAudio: false, wordCount: 9)]
  let futureWeek = DictationStats.dailyWords(from: future, period: .week, now: now, calendar: calendar)
  #expect(futureWeek.allSatisfy { $0.words == 0 })
}

@Test func dailyWordsForPeriodFollowsDaylightSavingDays() {
  var oslo = Calendar(identifier: .gregorian)
  oslo.timeZone = TimeZone(identifier: "Europe/Oslo")!
  oslo.firstWeekday = 2
  // The week containing the spring-forward Sunday, 29 March 2026.
  let now = oslo.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 20))!
  let week = DictationStats.dailyWords(from: [], period: .week, now: now, calendar: oslo)
  #expect(week.count == 7)
  #expect(Set(week.map(\.day)).count == 7)
  #expect(week.last?.day == oslo.startOfDay(for: now))
}

@Test func dailyWordsHandlesMidnightDaylightSavingChanges() {
  var havana = Calendar(identifier: .gregorian)
  havana.timeZone = TimeZone(identifier: "America/Havana")!
  // Clocks jump from 00:00 to 01:00 on 8 March 2026 in Havana.
  let now = havana.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12))!
  let today = havana.startOfDay(for: now)
  let all = DictationStats.dailyWords(
    from: [Take(id: UUID(), date: now, text: "", hasAudio: false, wordCount: 3)],
    period: .allTime, now: now, calendar: havana)
  #expect(all.map(\.day) == [today])
  #expect(all.map(\.words) == [3])
}
