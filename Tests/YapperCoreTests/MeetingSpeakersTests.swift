import Testing
@testable import YapperCore

@Test func meetingSpeakerEditsAndSplitsPreservingTranscriptHeading() throws {
  let source = "# Planning\n\n2026-12-15 · 20 min\n\n## Transcript\n\n**Others** · 00:10\nOne person speaks. Another answers.\n\n**Alex** · 00:30\nLet's begin.\n"
  var doc = try #require(MeetingSpeakers.parse(source))
  doc.passages[1].speaker = "Jordan"
  try doc.split(0, into: "Sam: One person speaks.\nRiley: Another answers.")
  #expect(doc.passages.map(\.speaker) == ["Sam", "Riley", "Jordan"])
  #expect(doc.passages[0].timestamp == "00:10")
  #expect(doc.markdown() == "# Planning\n\n2026-12-15 · 20 min\n\n## Transcript\n\n**Sam** · 00:10\nOne person speaks.\n\n**Riley** · 00:10\nAnother answers.\n\n**Jordan** · 00:30\nLet's begin.\n")
  #expect(doc.plainText().contains("Riley · 00:10"))
}

@Test func meetingSpeakerParserRejectsUnknownTranscriptMarkup() {
  #expect(MeetingSpeakers.parse("# Title\n\n## Transcript\n\nUnrecognized body\n") == nil)
}

@Test func meetingSpeakerParserKeepsNamesHourTimesAndParagraphs() throws {
  let source = "# Title\n\n## Summary\nA useful summary.\n\n## Transcript\n\n**Jordan Lee** · 1:02:10\nFirst paragraph.\n\nSecond paragraph.\n"
  let document = try #require(MeetingSpeakers.parse(source))
  #expect(document.passages.first?.speaker == "Jordan Lee")
  #expect(document.passages.first?.timestamp == "1:02:10")
  #expect(document.passages.first?.text == "First paragraph.\n\nSecond paragraph.")
  #expect(document.plainText().contains("A useful summary."))
}

@Test func renameNumberedVoiceKeepsOtherAndCorrectedPassages() throws {
  let source = "# Test\n\n## Transcript\n\n**Speaker 1** · 00:01\nA\n\n**Speaker 2** · 00:03\nB\n\n**Speaker 1** · 00:06\nC\n"
  var doc = try #require(MeetingSpeakers.parse(source))
  doc.rename("Speaker 1", to: " Jordan ")
  #expect(doc.passages.map(\.speaker) == ["Jordan", "Speaker 2", "Jordan"])
  doc.rename("Speaker 2", to: " ")
  #expect(doc.passages[1].speaker == "Speaker 2")
}
