import Foundation
import Testing

@testable import YapperCore

@Test func damerauLevenshteinCoversEditsAndTranspositions() {
  #expect(FuzzyVocabMatcher.damerauLevenshtein("Yapperly", "yapperly") == 0)
  #expect(FuzzyVocabMatcher.damerauLevenshtein("", "abc") == 3)
  #expect(FuzzyVocabMatcher.damerauLevenshtein("abc", "") == 3)
  #expect(FuzzyVocabMatcher.damerauLevenshtein("Yaperly", "Yapperly") == 1)
  #expect(FuzzyVocabMatcher.damerauLevenshtein("Yapperl", "Yapperly") == 1)
  #expect(FuzzyVocabMatcher.damerauLevenshtein("Yapeply", "Yapperly") == 2)
  // Adjacent transposition counts as 1 edit.
  #expect(FuzzyVocabMatcher.damerauLevenshtein("Yapprely", "Yapperly") == 1)
}

@Test func phoneticKeyGroupsSimilarSoundingSpellings() {
  #expect(FuzzyVocabMatcher.phoneticKey("Postgres") == FuzzyVocabMatcher.phoneticKey("Postgress"))
  #expect(
    FuzzyVocabMatcher.phoneticKey("Kubernetes") == FuzzyVocabMatcher.phoneticKey("Kubernetees"))
  #expect(FuzzyVocabMatcher.phoneticKey("Café") == FuzzyVocabMatcher.phoneticKey("Cafe"))
  #expect(FuzzyVocabMatcher.phoneticKey("GitHub") != FuzzyVocabMatcher.phoneticKey("Postgres"))
}

@Test func fuzzyVocabMatcherNormalizesCorrectsAndPreservesSafety() {
  let matcher = FuzzyVocabMatcher(
    terms: ["Yapperly", "GitHub", "Kubernetes", "Postgres", "cat", "API"])
  // Short terms (<4 chars) are excluded from the matcher.
  #expect(matcher.terms == ["Yapperly", "GitHub", "Kubernetes", "Postgres"])

  // Exact case-insensitive match normalizes casing.
  #expect(matcher.apply("Using yapperly today.") == "Using Yapperly today.")

  // 1-edit and 2-edit corrections preserve surrounding punctuation.
  #expect(
    matcher.apply("Try \"yaperly\", postgress, and kubernetees!")
      == "Try \"Yapperly\", Postgres, and Kubernetes!")

  // 2-word split join matches single-word canonical terms >= 6 chars.
  #expect(matcher.apply("Push it to git hub now.") == "Push it to GitHub now.")
  #expect(matcher.apply("Open yapper ly settings.") == "Open Yapperly settings.")

  // Short words and distant words remain untouched.
  #expect(matcher.apply("The cat sat on the mat.") == "The cat sat on the mat.")

  // Ambiguous ties at the same distance are left untouched.
  let ambiguous = FuzzyVocabMatcher(terms: ["Bandit", "Bandic"])
  #expect(ambiguous.apply("Bandix") == "Bandix")

  // Numeric and non-Latin tokens with empty phonetic keys must not falsely rewrite across edits.
  let nonLatinAndNumeric = FuzzyVocabMatcher(terms: ["2026", "вода"])
  #expect(nonLatinAndNumeric.apply("1026") == "1026")
  #expect(nonLatinAndNumeric.apply("сода") == "сода")

  // 1-edit 2-word joins require term >= 8, joined >= 7, first >= 3, second >= 2, and initial/phonetic match.
  let joinGuard = FuzzyVocabMatcher(terms: ["Webhook", "Linear", "Yapperly", "Postgres", "Kubernetes"])
  #expect(joinGuard.apply("we book") == "we book")
  #expect(joinGuard.apply("in ear") == "in ear")
  #expect(joinGuard.apply("yaper ly") == "Yapperly")
  // Never eat a trailing single-character word after an exact dictionary match.
  #expect(joinGuard.apply("Give Yapperly a try.") == "Give Yapperly a try.")
  #expect(joinGuard.apply("In Postgres I found it.") == "In Postgres I found it.")
  #expect(joinGuard.apply("Give Kubernetes a shot.") == "Give Kubernetes a shot.")

  // Never eat a 2-letter word when the first (or second) token is already within 1 edit of a plural/stem term.
  let pluralGuard = FuzzyVocabMatcher(terms: ["Webhook", "Webhooks", "Shortcuts", "MacBook", "MacBooks"])
  #expect(pluralGuard.apply("The webhook is failing.") == "The Webhook is failing.")
  #expect(pluralGuard.apply("My MacBook is charging.") == "My MacBook is charging.")
  #expect(pluralGuard.apply("My shortcut is broken.") == "My Shortcuts is broken.")

  // maxEditRatio == 0 allows exact case normalization only, never fuzzy rewrites.
  let exactOnly = FuzzyVocabMatcher(terms: ["Yapperly"], maxEditRatio: 0)
  #expect(exactOnly.apply("yapperly") == "Yapperly")
  #expect(exactOnly.apply("yaperly") == "yaperly")
}

@Test func vocabCSVParsesSingleAndTwoColumnRowsWithQuotingAndTSV() throws {
  let csv = #"""
    # comment line
    phrase,replacement

    Yapperly
    "New York, NY",NYC
    "say ""hi""",hello
    yapperly
    """#
  let parsed = try VocabCSV.parse(csv)
  #expect(parsed.vocabulary == ["Yapperly"])
  #expect(
    parsed.rules == [
      WritingRules.Entry(phrase: "New York, NY", replacement: "NYC"),
      WritingRules.Entry(phrase: #"say "hi""#, replacement: "hello"),
    ])

  let tsv = "\u{FEFF}term\nKubernetes\npost gres\tPostgres\n"
  let parsedTSV = try VocabCSV.parse(tsv)
  #expect(parsedTSV.vocabulary == ["Kubernetes"])
  #expect(parsedTSV.rules == [WritingRules.Entry(phrase: "post gres", replacement: "Postgres")])
}

@Test func vocabCSVRejectsMalformedAndOversizedInputs() {
  #expect(throws: Problem.self) {
    _ = try VocabCSV.parse("a,b,c")
  }
  #expect(throws: Problem.self) {
    _ = try VocabCSV.parse(#""a = b",equals"#)
  }
  #expect(throws: Problem.self) {
    _ = try VocabCSV.merge(
      existingVocabulary: "",
      existingRules: "",
      imported: VocabCSV.Parsed(
        vocabulary: [],
        rules: [WritingRules.Entry(phrase: "a = b", replacement: "equals")]))
  }
  let tooBig = String(repeating: "a", count: VocabCSV.maxBytes + 1)
  #expect(throws: Problem.self) {
    _ = try VocabCSV.parse(tooBig)
  }
  let tooMany = (0..<10).map { "Term\($0)" }.joined(separator: "\n")
  #expect(throws: Problem.self) {
    _ = try VocabCSV.parse(tooMany, maxEntries: 5)
  }
}

@Test func vocabCSVMergeDeduplicatesPreservingExistingEntries() throws {
  let imported = try VocabCSV.parse("yapperly\nPostgres\ngit hub,GitHub\npost gres,Postgres")
  let merged = try VocabCSV.merge(
    existingVocabulary: "Yapperly\nSwift",
    existingRules: "git hub = GitHub Inc.",
    imported: imported)
  #expect(merged.vocabulary == "Yapperly\nSwift\nPostgres")
  #expect(merged.rules == "git hub = GitHub Inc.\npost gres = Postgres")
}
