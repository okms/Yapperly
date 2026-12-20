import Foundation

/// Incremental cleanup of long dictation: finished sentences are cleaned in the
/// background while the speaker keeps going, and the unfinished tail is cleaned in
/// one pass at the end. A retroactive edit of committed text diverges the state and
/// forces a full pass, so the final text is never stitched from stale segments.
public enum IncrementalCleanup: Sendable {
  /// One committed chunk of raw dictation and its background cleanup result, if any.
  public struct Segment: Sendable, Equatable {
    public let raw: String
    public var cleaned: String?

    public init(raw: String, cleaned: String? = nil) {
      self.raw = raw
      self.cleaned = cleaned
    }
  }

  /// Background work handed to the text provider for one segment.
  public struct PendingWork: Sendable, Equatable {
    public let index: Int
    public let raw: String

    public init(index: Int, raw: String) {
      self.index = index
      self.raw = raw
    }
  }

  /// How a finished dictation is assembled: reuse cleaned segments plus a tail-only
  /// pass, or redo the whole text when anything is missing or the text moved.
  public enum Finalization: Sendable, Equatable {
    case fullPass(String)
    case tailOnly(cleanedPrefix: String, remainingRawTail: String)
  }

  public struct State: Sendable, Equatable {
    public let minChunkCharacters: Int
    public let maxCachedSegments: Int
    public private(set) var segments: [Segment] = []
    public private(set) var diverged: Bool = false
    /// Verbatim committed text the segments were cut from. Any edit before it diverges.
    private var committedRawPrefix = ""

    public init(minChunkCharacters: Int = 80, maxCachedSegments: Int = 40) {
      self.minChunkCharacters = max(20, minChunkCharacters)
      self.maxCachedSegments = max(1, maxCachedSegments)
    }

    /// Consumes newly committed dictation and returns the background work for each
    /// completed chunk. Sentences still in progress stay in the tail. Once the text
    /// stops matching the committed prefix the state diverges and does nothing more.
    public mutating func ingest(committedText: String) -> [PendingWork] {
      guard !diverged else { return [] }
      guard committedText.hasPrefix(committedRawPrefix) else {
        diverged = true
        return []
      }
      let remainder = String(committedText.dropFirst(committedRawPrefix.count))
      var work: [PendingWork] = []
      var chunkStart = remainder.startIndex
      var search = remainder.startIndex
      while search < remainder.endIndex {
        let character = remainder[search]
        let next = remainder.index(after: search)
        // A terminator completes a sentence only when whitespace follows it; one at
        // the very end may still grow, so it stays in the tail.
        let isSentenceEnd =
          (".?!".contains(character) && next < remainder.endIndex && remainder[next].isWhitespace)
          || character.isNewline
        if isSentenceEnd {
          let slice = remainder[chunkStart...search]
          let raw = String(slice).trimmingCharacters(in: .whitespacesAndNewlines)
          if slice.count >= minChunkCharacters, !raw.isEmpty, segments.count < maxCachedSegments {
            segments.append(Segment(raw: raw, cleaned: nil))
            committedRawPrefix += String(slice)
            work.append(PendingWork(index: segments.count - 1, raw: raw))
            chunkStart = next
          }
        }
        search = next
      }
      return work
    }

    /// Stores one background result. Empty or failed results are ignored, leaving the
    /// segment uncleaned so finalization falls back to a full pass.
    public mutating func recordCleaned(_ cleaned: String, for index: Int) {
      guard !diverged, segments.indices.contains(index) else { return }
      let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return }
      segments[index].cleaned = trimmed
    }

    /// Decides how to finish the dictation.
    public func finalize(finalRaw: String) -> Finalization {
      guard !diverged, !segments.isEmpty else { return .fullPass(finalRaw) }
      guard segments.allSatisfy({ $0.cleaned != nil }) else { return .fullPass(finalRaw) }
      guard finalRaw.hasPrefix(committedRawPrefix) else { return .fullPass(finalRaw) }
      let cleanedPrefix = segments.compactMap(\.cleaned).joined(separator: " ")
      let remainingRawTail = String(finalRaw.dropFirst(committedRawPrefix.count))
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return .tailOnly(cleanedPrefix: cleanedPrefix, remainingRawTail: remainingRawTail)
    }

    /// Joins the cleaned prefix and the cleaned tail into one final text with a single
    /// space, or a newline when the prefix ended on a paragraph break.
    public static func stitch(cleanedPrefix: String, cleanedTail: String) -> String {
      let prefix = cleanedPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
      let tail = cleanedTail.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !prefix.isEmpty else { return tail }
      guard !tail.isEmpty else { return prefix }
      let separator = cleanedPrefix.hasSuffix("\n") ? "\n" : " "
      return prefix + separator + tail
    }
  }
}