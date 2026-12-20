import Foundation

/// Greedy decoding for a token-and-duration transducer, the decoder family of Parakeet TDT. The
/// model runs elsewhere; this is only the loop that walks the encoder frames.
public enum Transducer {
  /// Walks `frames` encoder frames and returns the emitted tokens.
  ///
  /// `joint` reads one frame together with the prediction state and answers with a token and how
  /// many frames to move on. `advance` feeds an emitted token to the prediction network. `start`
  /// is the state after the prediction network has seen `blank` once.
  public static func decode<State>(
    frames: Int, blank: Int, maxTokensPerFrame: Int = 10, start: State,
    advance: (_ token: Int, _ state: State) throws -> State,
    joint: (_ frame: Int, _ state: State) throws -> (token: Int, duration: Int)
  ) throws -> [Int] {
    var tokens = [Int]()
    var state = start
    var frame = 0
    var onThisFrame = 0
    while frame < frames {
      try Task.checkCancellation()
      let step = try joint(frame, state)
      var move = max(step.duration, 0)
      if step.token == blank {
        // A blank that stays would be asked the same question forever.
        move = max(move, 1)
      } else {
        tokens.append(step.token)
        state = try advance(step.token, state)
        onThisFrame += 1
        // So would a model that keeps emitting without moving.
        if move == 0, onThisFrame >= maxTokensPerFrame { move = 1 }
      }
      if move > 0 {
        frame += move
        onThisFrame = 0
      }
    }
    return tokens
  }

  /// The text of a token sequence. A piece that starts with the word marker begins a new word.
  /// Tokens without a piece, and the unknown piece, are skipped.
  public static func text(of tokens: [Int], vocabulary: [Int: String]) -> String {
    tokens
      .compactMap { vocabulary[$0] }
      .filter { $0 != "<unk>" }
      .joined()
      .replacingOccurrences(of: "▁", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
