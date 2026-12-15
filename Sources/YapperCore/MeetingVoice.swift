import Foundation

/// A cluster from the whole system track. Its ID is local to this recording.
public struct MeetingVoice: Codable, Equatable, Sendable {
  public let id: String
  public let start: Double
  public let end: Double

  public init(id: String, start: Double, end: Double) {
    self.id = id
    self.start = start
    self.end = end
  }

  /// Preserve the original audio coverage. Divide gaps and overlaps at their midpoint so
  /// the same words are never uploaded twice. Ignore very short, unstable interjections.
  public static func assign(_ voices: [Self], to turns: [MeetingTurn], lead: Int) -> [MeetingTurn] {
    let sorted = voices.filter {
      !$0.id.isEmpty && $0.start >= 0 && $0.end <= 86_400 && $0.end - $0.start >= 0.4
    }.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    guard !sorted.isEmpty else { return turns }
    var numbers = [String: Int]()
    var result = [MeetingTurn]()
    var first = 0
    for turn in turns {
      guard turn.speaker == .them else {
        result.append(turn)
        continue
      }
      let frames = turn.frames
      while first < sorted.count, sorted[first].end * 10 <= Double(frames.lowerBound - lead) {
        first += 1
      }
      var lower = frames.lowerBound
      var lastEnd = lower
      var current: String?
      func append(until end: Int) {
        guard let current, end > lower else { return }
        if numbers[current] == nil { numbers[current] = numbers.count + 1 }
        result.append(MeetingTurn(speaker: .them, frames: lower..<end, voice: numbers[current]))
        lower = end
      }
      for segment in sorted[first...] {
        let start = max(frames.lowerBound, Int((segment.start * 10).rounded()) + lead)
        if start >= frames.upperBound { break }
        let end = min(frames.upperBound, Int((segment.end * 10).rounded()) + lead)
        guard end - start >= 4, end > lastEnd else { continue }
        if let current, current != segment.id {
          let boundary = (lastEnd + start) / 2
          guard boundary - lower >= 4, end - boundary >= 4 else { continue }
          append(until: boundary)
        }
        current = segment.id
        lastEnd = end
      }
      if current == nil { result.append(turn) } else { append(until: frames.upperBound) }
    }
    return result.sorted { $0.frames.lowerBound < $1.frames.lowerBound }
  }
}
