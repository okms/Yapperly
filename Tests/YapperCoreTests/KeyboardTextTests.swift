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

@Test func keyboardLayoutsIncludeNorwegianVariantsAndHideUnusedKeys() {
  #expect(KeyboardLayout.identifier(for: "nb-NO") == "nb")
  #expect(KeyboardLayout.identifier(for: "nn-NO") == "nn")
  #expect(KeyboardLayout.keyTitles(language: "en", mode: .letters).filter { !$0.isEmpty }.count == 26)
  #expect(KeyboardLayout.keyTitles(language: "es", mode: .letters).filter { !$0.isEmpty }.count == 27)
  #expect(KeyboardLayout.keyTitles(language: "nb", mode: .letters).count == 31)
  #expect(KeyboardLayout.keyTitles(language: "nb", mode: .letters).filter { !$0.isEmpty }.count == 29)
}

@Test func norwegianLayoutsPlaceAllLanguageLettersInKeyboardRows() {
  #expect(KeyboardLayout.identifier(for: "no-NO") == "nb")
  #expect(KeyboardLayout.rows(for: "nb") == ["qwertyuiopå", "asdfghjkløæ", "zxcvbnm"])
  #expect(KeyboardLayout.rows(for: "nn") == ["qwertyuiopå", "asdfghjkløæ", "zxcvbnm"])
  #expect(KeyboardLayout.keyTitles(language: "nb", mode: .letters).filter { !$0.isEmpty }.count == 29)
}

@Test func keyboardUndoRequiresWholeInsertionAndUnchangedCursorContext() {
  var undo = KeyboardUndoState()
  undo.record(inserted: " replacement phrase", restore: " ", beforeContext: "A ", afterContext: "tail", replacingTrailing: 1)
  let action = undo.take(before: "A replacement phrase", after: "tail")
  #expect(action?.deleteCount == 19)
  #expect(action?.restore == " ")

  undo.record(inserted: "a very long dictation result", beforeContext: "prefix ", afterContext: "after")
  #expect(undo.take(before: "other a very long dictation result", after: "after") == nil)
  undo.record(inserted: "word", beforeContext: "prefix ", afterContext: "after")
  #expect(undo.take(before: "prefix word", after: "moved") == nil)
}

@Test func undoRejectsRepeatedTextAtDifferentShortBoundaries() {
  var undo = KeyboardUndoState()
  undo.record(inserted: "go", beforeContext: "", afterContext: "")
  #expect(undo.take(before: "go go", after: "") == nil)
  undo.record(inserted: "go", beforeContext: "a ", afterContext: "!")
  #expect(undo.take(before: "a go", after: "! more") == nil)
}

@Test func punctuationKeepsParagraphBreaks() {
  #expect(KeyboardText.punctuation(".", before: "line\n  ").remove == 2)
  #expect(KeyboardText.punctuation(",", before: "line\n").remove == 0)
}
