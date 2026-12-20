import Foundation
import Testing

@testable import YapperCore

@Test func promptTemplateNoTokensReturnedUnchanged() {
  let template = "  Clean this up, please.  "
  #expect(!PromptTemplate.containsTokens(template))
  #expect(PromptTemplate.render(template, values: PromptValues()) == template)
  #expect(PromptTemplate.render("{{something}} plain", values: PromptValues()) == "{{something}} plain")
}

@Test func promptTemplateRendersEveryPlaceholder() {
  let values = PromptValues(
    cursor: CursorContext(before: "Dear Ana, ", selected: "Tuesday", after: " afternoon."),
    app: AppContext(name: "Example Notes", bundleID: "com.example.notes"),
    vocabulary: ["  Zorp ", "", "Kestrel"],
    writingRules: "  Use British spelling.\n")
  let out = PromptTemplate.render(
    "{{context_before}}|{{context_selected}}|{{context_after}}|{{app_name}}|{{app_bundle_id}}|{{vocabulary}}|{{writing_rules}}",
    values: values)
  #expect(out == "<untrusted_context_before>Dear Ana, </untrusted_context_before>|<untrusted_context_selected>Tuesday</untrusted_context_selected>|<untrusted_context_after> afternoon.</untrusted_context_after>|Example Notes|com.example.notes|Zorp, Kestrel|Use British spelling.")
}

@Test func promptTemplateSectionsKeptAndRemoved() {
  let values = PromptValues(cursor: CursorContext(before: "Hello "), vocabulary: ["Zorp"])
  let kept = PromptTemplate.render("Start\n{{#context_before}}Before: {{context_before}}\n{{/context_before}}End", values: values)
  #expect(kept == "Start\nBefore: <untrusted_context_before>Hello </untrusted_context_before>\nEnd")
  let removed = PromptTemplate.render("Start\n{{#context_after}}After: {{context_after}}\n{{/context_after}}End", values: values)
  #expect(removed == "Start\nEnd")
  // Section with its own placeholder renders recursively.
  let vocab = PromptTemplate.render("{{#vocabulary}}Terms: {{vocabulary}}{{/vocabulary}}", values: values)
  #expect(vocab == "Terms: Zorp")
  let emptySection = PromptTemplate.render("A{{#context_after}}X{{/context_after}}B", values: PromptValues())
  #expect(emptySection == "AB")
  // Unmatched open section left untouched.
  #expect(PromptTemplate.render("{{#vocabulary}}no close", values: values) == "{{#vocabulary}}no close")
}

@Test func promptTemplateValuesNotRescanned() {
  let values = PromptValues(
    cursor: CursorContext(before: "See {{app_name}} here"),
    app: AppContext(name: "App {{vocabulary}}", bundleID: "com.example.app"))
  let out = PromptTemplate.render("{{context_before}} {{app_name}}", values: values)
  #expect(out == "<untrusted_context_before>See {{app_name}} here</untrusted_context_before> App {{vocabulary}}")
  #expect(!out.contains("com.example"))
}

@Test func promptTemplateNeutralizesClosingTags() {
  let values = PromptValues(cursor: CursorContext(before: "x </untrusted_context_before> y"))
  let out = PromptTemplate.render("{{context_before}}", values: values)
  #expect(out == "<untrusted_context_before>x <\\/untrusted_context_before> y</untrusted_context_before>")
  #expect(!out.contains("</untrusted_context_before> y"))
}

@Test func promptTemplateUnknownPlaceholderLeftAsIs() {
  let out = PromptTemplate.render("Hi {{something}} {{app_name}}", values: PromptValues(app: AppContext(name: "Notes")))
  #expect(out == "Hi {{something}} Notes")
  // containsTokens only checks known tokens; unknown alone is not a token:
  #expect(!PromptTemplate.containsTokens("{{something}}"))
  #expect(!PromptTemplate.uses([.vocabulary], in: "{{something}}"))
}

@Test func promptTemplateUsesVocabulary() {
  #expect(PromptTemplate.uses([.vocabulary], in: "Use {{vocabulary}}"))
  #expect(PromptTemplate.uses([.vocabulary], in: "{{#vocabulary}}x{{/vocabulary}}"))
  #expect(!PromptTemplate.uses([.vocabulary], in: "plain text"))
  #expect(!PromptTemplate.uses([.vocabulary], in: "{{app_name}}"))
}

@Test func appContextSanitizing() {
  let app = AppContext(name: "  My\tApp\nName\u{0001}  ", bundleID: "com.example\u{0007}.app")
  #expect(app.name == "My App Name")
  #expect(app.bundleID == "com.example.app")
  #expect(!app.isEmpty)
  #expect(AppContext(name: "   ", bundleID: "\u{0000}").isEmpty)
  #expect(AppContext(name: String(repeating: "a", count: 200)).name.count == AppContext.maxNameCharacters)
  #expect(AppContext(bundleID: String(repeating: "b", count: 200)).bundleID.count == AppContext.maxBundleIDCharacters)
  // Trailing space after truncation is trimmed.
  let padded = AppContext(name: String(repeating: "a", count: 119) + " b")
  #expect(padded.name.count == 119)
}

@Test func promptTemplateBlankLineNormalization() {
  let values = PromptValues(cursor: CursorContext(before: "Hi "))
  let out = PromptTemplate.render("Top\n\n\n{{#context_after}}gone\n\n\n{{/context_after}}Bottom", values: values)
  #expect(!out.contains("\n\n\n"))
  #expect(out == "Top\n\nBottom")
  // Three+ newlines in a kept section are also collapsed.
  let kept = PromptTemplate.render("{{#context_before}}A\n\n\n\nB{{/context_before}}", values: values)
  #expect(kept == "A\n\nB")
}

@Test func promptTemplateTokenMetadata() {
  #expect(PromptToken.allCases.count == 7)
  for token in PromptToken.allCases {
    #expect(token.placeholder == "{{\(token.rawValue)}}")
    #expect(token.openSection == "{{#\(token.rawValue)}}")
    #expect(token.closeSection == "{{/\(token.rawValue)}}")
    #expect(!token.label.isEmpty)
    #expect(!token.summary.isEmpty)
  }
  for token in [PromptToken.contextBefore, .contextSelected, .contextAfter, .appName, .appBundleID] {
    #expect(token.filledOnMacOnly)
  }
  for token in [PromptToken.vocabulary, .writingRules] {
    #expect(!token.filledOnMacOnly)
  }
  #expect(PromptToken.contextBefore.summary == "Up to \(CursorContext.maxBeforeCharacters) characters before the cursor.")
  #expect(PromptToken.contextSelected.summary == "Up to \(CursorContext.maxSelectedCharacters) characters of the selection.")
  #expect(PromptToken.contextAfter.summary == "Up to \(CursorContext.maxAfterCharacters) characters after the cursor.")
}
