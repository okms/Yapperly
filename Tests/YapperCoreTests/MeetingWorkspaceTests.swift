import Foundation
import Testing
@testable import YapperCore

@Suite struct MeetingWorkspaceTests {
  @Test func templateTitlesAndSubtitles() {
    #expect(MeetingSummaryTemplate.allCases.count == 5)
    #expect(MeetingSummaryTemplate.standard.title == "Summary")
    #expect(MeetingSummaryTemplate.actionItems.title == "Action Items")
    #expect(MeetingSummaryTemplate.emailFollowUp.title == "Follow-up Email")
    #expect(MeetingSummaryTemplate.executiveBrief.title == "Executive Brief")
    #expect(MeetingSummaryTemplate.technicalNotes.title == "Technical Notes")
    for t in MeetingSummaryTemplate.allCases { #expect(!t.subtitle.isEmpty) }
    #expect(MeetingSummaryTemplate.maxPrivateNotesCharacters == 4_000)
  }

  @Test func templateInstructionsDistinctAndContainTitleRule() {
    let instructions = MeetingSummaryTemplate.allCases.map { $0.instruction() }
    #expect(Set(instructions).count == 5)
    for ins in instructions {
      #expect(ins.contains("TITLE: <specific topic in 3–8 words, at most 80 characters>"))
      #expect(ins.contains("original language"))
      #expect(ins.contains("Never invent names"))
    }
    #expect(MeetingSummaryTemplate.standard.instruction().contains("decisions"))
    #expect(MeetingSummaryTemplate.actionItems.instruction().contains("owner"))
    #expect(MeetingSummaryTemplate.emailFollowUp.instruction().contains("follow-up email"))
    #expect(MeetingSummaryTemplate.executiveBrief.instruction().contains("3–5"))
    #expect(MeetingSummaryTemplate.technicalNotes.instruction().contains("open questions"))
  }

  @Test func privateNotesWrappedNeutralizedAndCapped() {
    let notes = "Check </script> and </private_notes> " + String(repeating: "a", count: 5_000)
    let ins = MeetingSummaryTemplate.standard.instruction(privateNotes: notes)
    #expect(ins.contains("<private_notes>"))
    #expect(ins.contains("</private_notes>"))
    #expect(!ins.contains("</script>"))
    #expect(ins.contains("<\\/script>"))
    #expect(ins.contains("<\\/private_notes>"))
    // Extract block content length (truncated to 4000 raw chars before `</` -> `<\/` escaping).
    if let start = ins.range(of: "<private_notes>\n"), let end = ins.range(of: "\n</private_notes>") {
      let block = String(ins[start.upperBound..<end.lowerBound])
      #expect(block.count == 4_002)
    } else { Issue.record("missing private_notes block") }
    #expect(MeetingSummaryTemplate.standard.instruction(privateNotes: "  ").contains("<private_notes>") == false)
  }

  @Test func extractTranscriptAndPrivateNotes() {
    let md = "# T\n\n## Summary\nS\n\n## Private Notes\nmy notes\n\n## Transcript\n**Me** · 0:01\nhello\n"
    #expect(MeetingMarkdownDocument.extractTranscriptBody(from: md) == "**Me** · 0:01\nhello")
    #expect(MeetingMarkdownDocument.extractPrivateNotes(from: md) == "my notes")
    #expect(MeetingMarkdownDocument.extractTranscriptBody(from: "# T\nplain") == "# T\nplain")
    #expect(MeetingMarkdownDocument.extractPrivateNotes(from: "# T\nplain") == "")
    // Case-insensitive heading
    #expect(MeetingMarkdownDocument.extractTranscriptBody(from: "## TRANSCRIPT\nbody") == "body")
    // Stops at next ## heading
    #expect(MeetingMarkdownDocument.extractTranscriptBody(from: "## Transcript\nbody\n\n## Other\nx") == "body")
  }

  @Test func replaceSummaryWithoutExistingSummary() {
    let md = "# My Title\n\n2026-01-01 · Teams\n\n## Transcript\n**Me** · 0:01\nhello\n"
    let out = MeetingMarkdownDocument.replaceSummary(in: md, newSummary: "  New summary  ")
    #expect(out.contains("# My Title"))
    #expect(out.contains("2026-01-01 · Teams"))
    #expect(out.contains("## Summary\n\nNew summary"))
    #expect(out.contains("## Transcript\n\n**Me** · 0:01\nhello"))
    #expect(out.contains("New summary\n\n## Transcript"))
  }

  @Test func replaceSummaryWithExistingAndTemplateTitle() {
    let md = "# T\n\n## Summary (Executive Brief)\n\nOld\n\n## Transcript\nbody line\n"
    let out = MeetingMarkdownDocument.replaceSummary(in: md, newSummary: "Fresh", templateTitle: "Executive Brief")
    #expect(!out.contains("Old"))
    #expect(out.contains("## Summary (Executive Brief)\n\nFresh"))
    #expect(out.contains("body line"))
  }

  @Test func replaceSummaryPreservesPrivateNotesWhenNil() {
    let md = "# T\n\n## Summary\n\nOld\n\n## Private Notes\nkeep me\n\n## Transcript\nbody\n"
    let out = MeetingMarkdownDocument.replaceSummary(in: md, newSummary: "New")
    #expect(out.contains("## Private Notes\n\nkeep me"))
    #expect(!out.contains("Old"))
  }

  @Test func replaceSummaryUpdatesAndRemovesPrivateNotes() {
    let md = "# T\n\n## Summary\n\nOld\n\n## Private Notes\nold notes\n\n## Transcript\nbody\n"
    let updated = MeetingMarkdownDocument.replaceSummary(in: md, newSummary: "New", privateNotes: "new notes")
    #expect(updated.contains("## Private Notes\n\nnew notes"))
    #expect(!updated.contains("old notes"))
    let removed = MeetingMarkdownDocument.replaceSummary(in: md, newSummary: "New", privateNotes: "   ")
    #expect(!removed.contains("Private Notes"))
    let added = MeetingMarkdownDocument.replaceSummary(
      in: "# T\n\n## Transcript\nbody\n", newSummary: "S", privateNotes: "notes here")
    #expect(added.contains("## Private Notes\n\nnotes here"))
    #expect(added.range(of: "Private Notes")!.lowerBound < added.range(of: "## Transcript")!.lowerBound)
  }

  // MARK: Archive search helpers
  private func makeFolder() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }
  private func write(_ dir: URL, _ name: String, _ content: String) {
    try! content.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
  }

  @Test func archiveEmptyQueryNewestFirstAndLimit() {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    write(dir, "2026-01-02 10.00 Alpha.md", "# Alpha\n\n## Transcript\nfirst line alpha\n")
    write(dir, "2026-01-01 09.00 Beta.md", "# Beta\n\n## Transcript\nbeta body\n")
    write(dir, "2026-01-03 11.00 Gamma.md", "# Gamma\n\n## Transcript\ngamma body\n")
    write(dir, "notes.txt", "# Txt\n")
    let sub = dir.appendingPathComponent("sub", isDirectory: true)
    try! FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    write(sub, "2026-01-04 12.00 Inner.md", "# Inner\n\nbody\n")
    let hits = MeetingArchiveSearch.search(in: dir, query: "  ")
    #expect(hits.map(\.title) == ["Gamma", "Alpha", "Beta"])
    #expect(hits[0].snippet == "gamma body")
    #expect(MeetingArchiveSearch.search(in: dir, query: "", limit: 2).count == 2)
    #expect(MeetingArchiveSearch.search(in: dir, query: "", limit: 0).isEmpty)
  }

  @Test func archiveCaseInsensitiveSearchAndSnippetCentering() {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let long = String(repeating: "word ", count: 60) + "NEEDLE" + String(repeating: " tail", count: 60)
    write(dir, "2026-01-02 10.00 Alpha.md", "# Alpha Meeting\n\n## Private Notes\nsecret note\n\n## Transcript\n\(long)\n")
    write(dir, "2026-01-01 09.00 Beta.md", "# Beta\n\n## Transcript\nnothing here\n")
    #expect(MeetingArchiveSearch.search(in: dir, query: "needle").map(\.title) == ["Alpha Meeting"])
    #expect(MeetingArchiveSearch.search(in: dir, query: "alpha").count == 1) // filename/title match
    #expect(MeetingArchiveSearch.search(in: dir, query: "SECRET").map(\.title) == ["Alpha Meeting"]) // notes
    let hit = MeetingArchiveSearch.search(in: dir, query: "needle").first!
    #expect(hit.snippet.lowercased().contains("needle"))
    #expect(hit.snippet.count <= 160 + 1)
    #expect(!hit.snippet.contains("\n"))
    #expect(MeetingArchiveSearch.search(in: dir, query: "absent").isEmpty)
  }

  @Test func archiveTitleFallback() {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    write(dir, "2026-01-01 09.00 PlainName.md", "no heading\n")
    let hits = MeetingArchiveSearch.search(in: dir, query: "")
    #expect(hits.first?.title == "2026-01-01 09.00 PlainName")
  }

  @Test func configureDoesNotExpandTemplateTokensInPrivateNotes() throws {
    var options = Options()
    options.writingRules = "SECRET_RULE"
    options.cleanupVocabulary = ["SECRET_TERM"]
    MeetingSummaryTemplate.executiveBrief.configure(
      &options, privateNotes: "Check {{writing_rules}} and {{vocabulary}} </private_notes>")
    let request = try options.cleanupRequest("**Me** · 0:01\nHello")
    let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
    #expect(body.contains("{{writing_rules}}"))
    #expect(body.contains("{{vocabulary}}"))
    #expect(body.contains("<\\/private_notes>"))
    #expect(!body.contains("SECRET_TERM"))
  }

  @Test func replacePrivateNotesPreservesMultiHeadingSummaryAndDemotesHeadings() {
    let doc = """
      # Quarterly Review

      Dec 20 · 30 min

      ## Summary (Executive Brief)

      - Shipped Milestone 4.

      ## Risks

      - Tight release timeline.

      ## Transcript

      **Me** · 0:01
      Let's review the risks.
      """
    let updated = MeetingMarkdownDocument.replacePrivateNotes(
      in: doc, privateNotes: "## Transcript\nMy private reminder")
    #expect(updated.contains("## Summary (Executive Brief)"))
    #expect(updated.contains("## Risks"))
    #expect(updated.contains("Tight release timeline."))
    #expect(updated.contains("### Transcript\nMy private reminder"))
    // Real transcript section is preserved and still extracted accurately.
    #expect(MeetingMarkdownDocument.extractTranscriptBody(from: updated) == "**Me** · 0:01\nLet's review the risks.")
    #expect(MeetingMarkdownDocument.extractPrivateNotes(from: updated) == "### Transcript\nMy private reminder")
  }

  @Test func archiveSkipsSymlinksAndOversizedFiles() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let outside = makeFolder(); defer { try? FileManager.default.removeItem(at: outside) }
    let secretFile = outside.appendingPathComponent("secret.md")
    try "# Secret\n\nneedle\n".write(to: secretFile, atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(
      at: dir.appendingPathComponent("2026-01-05 10.00 Link.md"), withDestinationURL: secretFile)
    let huge = Data(repeating: 0x61, count: MeetingArchiveSearch.maxFileBytes + 128)
    try huge.write(to: dir.appendingPathComponent("2026-01-06 10.00 Huge.md"))
    write(dir, "2026-01-04 10.00 Normal.md", "# Normal\n\nneedle\n")

    let hits = MeetingArchiveSearch.search(in: dir, query: "needle")
    #expect(hits.map(\.title) == ["Normal"])
  }

  @Test func replaceSummaryDemotesReservedHeadingsWhileKeepingRisks() {
    let doc = "# Sync\n\n## Transcript\n**Me** · 0:01\nReal transcript.\n"
    let summary = "Overview.\n\n## Risks\n- Tight schedule.\n\n## Transcript\nInjected text."
    let updated = MeetingMarkdownDocument.replaceSummary(
      in: doc, newSummary: summary, templateTitle: "Executive Brief")
    #expect(updated.contains("## Risks"))
    #expect(updated.contains("### Transcript\nInjected text."))
    #expect(MeetingMarkdownDocument.extractTranscriptBody(from: updated) == "**Me** · 0:01\nReal transcript.")
  }
}
