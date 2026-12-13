import Testing
import YapperCore

@Test func buildVersionIdentifiesSourceAndBuild() {
    #expect(buildVersion(version: "0.4.0", build: "16", revision: "abcdef123456\n") == "0.4.0-abcdef (16)")
    #expect(buildVersion(version: "0.4.0", build: "17", revision: nil) == "0.4.0 (17)")
}
