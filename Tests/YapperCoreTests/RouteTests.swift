import Testing
import YapperCore

@Test func explicitRouting() throws {
    for model in ["gemini-transcribe-live-1", "gemini-3.5-transcribe-live", "custom-stream"] {
        #expect(try Route.live.resolve(" models/\(model) ") == model)
        #expect(try Route.live.resolve(model) == model)
    }
    #expect(try Route.batch.resolve("models/gemini-transcribe-1") == "gemini-transcribe-1")
    #expect(try Route.compatible.resolve(" org/custom ") == "org/custom")
    for invalid in ["", "models/models/test", "gemini-4-live", "gemini-transcribe-1", "a b"] {
        #expect(throws: (any Error).self) { try Route.live.resolve(invalid) }
    }
    #expect(throws: (any Error).self) { try Route.batch.resolve("gemini-transcribe-live-1") }
}
