import Foundation

public enum StatsPeriod: String, CaseIterable, Sendable {
  case week, month, allTime

  public var title: String {
    switch self {
    case .week: return "This week"
    case .month: return "This month"
    case .allTime: return "All time"
    }
  }

  /// The first instant after today. Takes dated later, such as after a clock change, count in
  /// no period, so totals, chart and average always agree.
  static func endOfToday(_ now: Date, calendar: Calendar) -> Date {
    let today = calendar.startOfDay(for: now)
    guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return now }
    return calendar.startOfDay(for: tomorrow)
  }

  public func includes(_ date: Date, now: Date, calendar: Calendar) -> Bool {
    guard date < Self.endOfToday(now, calendar: calendar) else { return false }
    switch self {
    case .allTime:
      return true
    case .week, .month:
      let unit: Calendar.Component = self == .week ? .weekOfYear : .month
      guard let interval = calendar.dateInterval(of: unit, for: now) else { return false }
      // DateInterval.contains includes the end, which is the first instant of the next period.
      return date >= interval.start && date < interval.end
    }
  }
}

public struct DailyWords: Sendable, Equatable {
  public let day: Date
  public let words: Int

  public init(day: Date, words: Int) {
    self.day = day
    self.words = words
  }
}

public struct DictationStats: Sendable, Equatable {
  public let totalTakes: Int
  public let totalWords: Int
  public let totalSpeakingSeconds: Int
  public let averageWPM: Int?
  public let estimatedMinutesSaved: Double
  public let currentStreakDays: Int

  public init(
    totalTakes: Int,
    totalWords: Int,
    totalSpeakingSeconds: Int,
    averageWPM: Int?,
    estimatedMinutesSaved: Double,
    currentStreakDays: Int
  ) {
    self.totalTakes = totalTakes
    self.totalWords = totalWords
    self.totalSpeakingSeconds = totalSpeakingSeconds
    self.averageWPM = averageWPM
    self.estimatedMinutesSaved = estimatedMinutesSaved
    self.currentStreakDays = currentStreakDays
  }

  public static func compute(
    from takes: [Take],
    baselineTypingWPM: Double = 40,
    now: Date = Date(),
    calendar: Calendar = .current
  ) -> DictationStats {
    let totalTakes = takes.count
    let totalWords = takes.reduce(0) { $0 + $1.wordCount }
    let totalSpeakingSeconds = takes.reduce(0) { $0 + max(0, $1.durationSeconds ?? 0) }
    let timedTakes = takes.filter { ($0.durationSeconds ?? 0) > 0 }
    let timedWords = timedTakes.reduce(0) { $0 + $1.wordCount }

    let averageWPM: Int?
    if totalSpeakingSeconds >= 5 && timedWords > 0 {
      averageWPM = Int((Double(timedWords) / (Double(totalSpeakingSeconds) / 60.0)).rounded())
    } else {
      averageWPM = nil
    }

    let baseline = max(10.0, baselineTypingWPM)
    var estimatedMinutesSaved = 0.0
    for take in takes {
      let words = Double(take.wordCount)
      if let seconds = take.durationSeconds, seconds > 0 {
        let typingMinutes = words / baseline
        let speakingMinutes = Double(seconds) / 60.0
        estimatedMinutesSaved += max(0, typingMinutes - speakingMinutes)
      } else {
        estimatedMinutesSaved += max(0, words / baseline - words / 130.0)
      }
    }

    let days = Set(takes.map { calendar.startOfDay(for: $0.date) })
    var currentStreakDays = 0
    if !days.isEmpty {
      let today = calendar.startOfDay(for: now)
      var cursor: Date?
      if days.contains(today) {
        cursor = today
      } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        .map({ calendar.startOfDay(for: $0) }),
        days.contains(yesterday)
      {
        cursor = yesterday
      }
      while let day = cursor, days.contains(day) {
        currentStreakDays += 1
        cursor = calendar.date(byAdding: .day, value: -1, to: day)
          .map { calendar.startOfDay(for: $0) }
      }
    }

    return DictationStats(
      totalTakes: totalTakes,
      totalWords: totalWords,
      totalSpeakingSeconds: totalSpeakingSeconds,
      averageWPM: averageWPM,
      estimatedMinutesSaved: estimatedMinutesSaved,
      currentStreakDays: currentStreakDays
    )
  }

  public static func compute(
    from takes: [Take],
    period: StatsPeriod,
    baselineTypingWPM: Double = 40,
    now: Date = Date(),
    calendar: Calendar = .current
  ) -> DictationStats {
    let filtered = takes.filter { period.includes($0.date, now: now, calendar: calendar) }
    return compute(
      from: filtered, baselineTypingWPM: baselineTypingWPM, now: now, calendar: calendar)
  }

  /// Days an all-time chart covers at most, ending today.
  public static let allTimeChartDays = 30

  /// Words per day across the days the period covers: the calendar week, every day of the
  /// calendar month, or for all time the last 30 days from the oldest take's day at the
  /// earliest. Oldest first, zero where empty.
  public static func dailyWords(
    from takes: [Take], period: StatsPeriod, now: Date, calendar: Calendar
  ) -> [DailyWords] {
    let today = calendar.startOfDay(for: now)
    let first: Date
    let end: Date
    switch period {
    case .week, .month:
      let unit: Calendar.Component = period == .week ? .weekOfYear : .month
      guard let interval = calendar.dateInterval(of: unit, for: now) else { return [] }
      first = calendar.startOfDay(for: interval.start)
      end = interval.end
    case .allTime:
      let window = calendar.date(byAdding: .day, value: 1 - allTimeChartDays, to: today)
        .map { calendar.startOfDay(for: $0) } ?? today
      let oldest = takes.map { calendar.startOfDay(for: $0.date) }.filter { $0 <= today }.min()
      first = max(window, oldest ?? today)
      end = StatsPeriod.endOfToday(now, calendar: calendar)
    }
    var totals: [Date: Int] = [:]
    for take in takes where period.includes(take.date, now: now, calendar: calendar) {
      totals[calendar.startOfDay(for: take.date), default: 0] += take.wordCount
    }
    var days: [DailyWords] = []
    var day = first
    // Step by calendar day, so a daylight-saving change never repeats or skips a day.
    while day < end {
      days.append(DailyWords(day: day, words: totals[day] ?? 0))
      guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
      day = calendar.startOfDay(for: next)
    }
    return days
  }

  /// Average words per day over the days that have begun, so future days in the current week
  /// or month do not pull the average down.
  public static func averageDailyWords(_ days: [DailyWords], now: Date, calendar: Calendar)
    -> Double
  {
    let today = calendar.startOfDay(for: now)
    let elapsed = days.filter { $0.day <= today }
    guard !elapsed.isEmpty else { return 0 }
    return Double(elapsed.reduce(0) { $0 + $1.words }) / Double(elapsed.count)
  }

  public static func mostUsedPreset(from takes: [Take]) -> String? {
    var counts: [String: Int] = [:]
    var latest: [String: Date] = [:]
    for take in takes {
      guard let raw = take.presetName else { continue }
      let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty else { continue }
      counts[name, default: 0] += 1
      if let existing = latest[name] {
        if take.date > existing { latest[name] = take.date }
      } else {
        latest[name] = take.date
      }
    }
    return counts.keys.max { a, b in
      let countA = counts[a] ?? 0
      let countB = counts[b] ?? 0
      if countA != countB { return countA < countB }
      let latestA = latest[a] ?? .distantPast
      let latestB = latest[b] ?? .distantPast
      if latestA != latestB { return latestA < latestB }
      return a > b
    }
  }

  public var summaryLine: String {
    guard totalTakes > 0 else { return "No saved dictations yet" }
    var parts = ["\(totalWords) words"]
    if let wpm = averageWPM {
      parts.append("\(wpm) WPM")
    }
    if estimatedMinutesSaved >= 0.5 {
      parts.append("~\(Int(estimatedMinutesSaved.rounded())) min saved")
    }
    if currentStreakDays >= 2 {
      parts.append("\(currentStreakDays)-day streak")
    }
    return parts.joined(separator: " · ")
  }
}
