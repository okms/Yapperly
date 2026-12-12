import Foundation

public enum KeyboardText {
  public static func dictation(_ text: String, before: String?) -> String {
    guard !text.isEmpty else { return text }
    let leading = text.first?.isWhitespace == true
    let tail = before?.last
    let significant = before?.reversed().first { !$0.isWhitespace }
    let needsSpace = !leading && tail.map { !$0.isWhitespace && !"([{\"'“‘/".contains($0) } == true
    var value = text
    if before == nil || significant.map({ ".!?…\n".contains($0) }) == true {
      if let first = value.first, first.isLetter {
        value.replaceSubrange(value.startIndex...value.startIndex, with: String(first).uppercased())
      }
    }
    return (needsSpace ? " " : "") + value
  }

  public static func punctuation(_ mark: String, before: String?) -> (remove: Int, insert: String) {
    guard let before else {
      return (0, mark + (mark == "," || mark == "." || mark == "?" || mark == "!" ? " " : ""))
    }
    let spaces = before.reversed().prefix(while: \.isWhitespace).count
    let automaticSpace = [",", ".", "?", "!", ":", ";"].contains(mark) ? " " : ""
    return (spaces, mark + automaticSpace)
  }
}
