import Testing
import YapperCore

@Test func dictatedTextAddsSentenceSpacingAndCapitalization() {
  #expect(KeyboardText.dictation("hello", before: nil) == "Hello")
  #expect(KeyboardText.dictation("hello", before: "previous") == " hello")
  #expect(KeyboardText.dictation("hello", before: "Done. ") == "Hello")
  #expect(KeyboardText.dictation("hello", before: "(") == "hello")
}
