import Testing
import YapperCore

@Test func dictatedTextAddsSentenceSpacingAndCapitalization() {
  #expect(KeyboardText.dictation("hello", before: nil) == "Hello")
  #expect(KeyboardText.dictation("hello", before: "previous") == " hello")
  #expect(KeyboardText.dictation("hello", before: "Done. ") == "Hello")
  #expect(KeyboardText.dictation("hello", before: "(") == "hello")
}

@Test func punctuationNormalizesTrailingSpaces() {
  #expect(KeyboardText.punctuation(".", before: "hello   ").remove == 3)
  #expect(KeyboardText.punctuation(".", before: "hello").insert == ". ")
  #expect(KeyboardText.punctuation("?", before: nil).insert == "? ")
}
