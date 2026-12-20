import Foundation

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
