import Foundation
import Testing
@testable import YapperCore

@Suite struct OfflineTransformTests {
    @Test func passthroughWhenInactive() {
        let config = OfflineTransform.Config()
        #expect(!config.isActive)
        #expect(OfflineTransform.apply("hello period world", config: config) == "hello period world")
        #expect(OfflineTransform.apply("  spaced   out  ", config: config) == "  spaced   out  ")
    }

    @Test func spokenPunctuation() {
        let config = OfflineTransform.Config(spokenFormatting: true)
        #expect(OfflineTransform.apply("Hello period world comma test", config: config) == "Hello. World, test")
        #expect(OfflineTransform.apply("Is it ready question mark", config: config) == "Is it ready?")
        #expect(OfflineTransform.apply("Great exclamation mark", config: config) == "Great!")
        #expect(OfflineTransform.apply("Time colon five", config: config) == "Time: five")
        #expect(OfflineTransform.apply("One semicolon two", config: config) == "One; two")
        #expect(OfflineTransform.apply("Say open quote hello close quote period", config: config) == "Say \"hello\".")
        #expect(OfflineTransform.apply("Hello dash world", config: config) == "Hello — world")
    }

    @Test func structuralFormattingAndCapitalization() {
        let config = OfflineTransform.Config(spokenFormatting: true)
        #expect(OfflineTransform.apply("first new line second", config: config) == "First\nSecond")
        #expect(OfflineTransform.apply("first new paragraph second", config: config) == "First\n\nSecond")
        #expect(OfflineTransform.apply("bullet point apple bullet point banana", config: config) == "- Apple\n- Banana")
        #expect(OfflineTransform.apply("hello period world", config: config) == "Hello. World")
    }

    @Test func wordBoundarySafety() {
        let config = OfflineTransform.Config(spokenFormatting: true)
        #expect(OfflineTransform.apply("periodically the commander dashboard colonial", config: config) == "Periodically the commander dashboard colonial")
        #expect(OfflineTransform.apply("the time period", config: config) == "The time period")
        #expect(OfflineTransform.apply("the time period is over period", config: config) == "The time period is over.")
    }

    @Test func scratchThat() {
        let config = OfflineTransform.Config(selfCorrections: true)
        #expect(OfflineTransform.apply("First sentence. Wrong thing, scratch that", config: config) == "First sentence.")
        #expect(OfflineTransform.apply("Wrong thing scratch that", config: config) == "")
        #expect(OfflineTransform.apply("Keep this. Drop this scratch that. Next.", config: config) == "Keep this. Next.")
    }

    @Test func selfCorrectionsTrailingAndWholeClause() {
        let config = OfflineTransform.Config(selfCorrections: true)
        #expect(OfflineTransform.apply("Meet at three no wait four", config: config) == "Meet at four")
        #expect(OfflineTransform.apply("Meet at three thirty, no wait four fifteen", config: config) == "Meet at four fifteen")
        #expect(OfflineTransform.apply("Send an email to Bob. Actually make that Alice.", config: config) == "Send an email to Alice.")
        #expect(OfflineTransform.apply("Call Bob, actually make that send him a text message", config: config) == "Send him a text message")
        #expect(OfflineTransform.apply("Send to Bob, actually make that Alice", config: config) == "Send to Alice")
    }

    @Test func combinedFormattingAndCorrections() {
        let config = OfflineTransform.Config(spokenFormatting: true, selfCorrections: true)
        #expect(OfflineTransform.apply("Meet at three no wait four period", config: config) == "Meet at four.")
        #expect(OfflineTransform.apply("Wrong thing scratch that hello period world", config: config) == "Hello. World")
        #expect(OfflineTransform.apply("first new line bullet point apple", config: config) == "First\n- Apple")
        #expect(OfflineTransform.apply("That's what I mean. Meet at three, I mean four.", config: config) == "That's what I mean. Meet at four.")
        #expect(OfflineTransform.apply("That's what I mean\nNext line.", config: config) == "That's what I mean\nNext line.")
        #expect(OfflineTransform.apply("Meet at three, I mean four\r\nNext line.", config: config) == "Meet at four\nNext line.")
        #expect(OfflineTransform.apply("hello\r new line world", config: config) == "Hello\nWorld")
        #expect(OfflineTransform.apply("hello\r new line", config: config) == "Hello\n")
        #expect(OfflineTransform.apply("iPhone is ready", config: config) == "iPhone is ready")
        #expect(OfflineTransform.apply("  - indented item", config: config) == "  - Indented item")
    }

    @Test func studioStyleLegacyJSONDefaultsOfflineTogglesOffAndOmitsFalseKeys() throws {
        let legacyJSON = #"{"presets":[],"rules":"","vocabulary":""}"#
        let decoded = try JSONDecoder().decode(StudioStyle.self, from: Data(legacyJSON.utf8))
        #expect(!decoded.spokenFormatting)
        #expect(!decoded.selfCorrections)
        #expect(!decoded.fuzzyVocabulary)

        let encoded = try JSONEncoder().encode(decoded)
        let text = String(decoding: encoded, as: UTF8.self)
        #expect(!text.contains("spokenFormatting"))
        #expect(!text.contains("selfCorrections"))
        #expect(!text.contains("fuzzyVocabulary"))
    }
}
