import Testing
import YapperCore

@Test func buildVersionIdentifiesSourceAndChannel() {
    func label(_ channel: String?, _ revision: String? = "abcdef123456\n") -> String {
        buildVersion(version: "0.4.0", build: "34", revision: revision, channel: channel)
    }
    #expect(label(nil) == "0.4.0-abcdef (Dev)")
    #expect(label("development", "abcdef123456*\n") == "0.4.0-abcdef* (Dev)")
    #expect(label("testflight") == "0.4.0-abcdef (34)")
    #expect(label("public") == "0.4.0-abcdef")
    #expect(label("testflight", nil) == "0.4.0 (34)")
    #expect(label(nil, nil) == "0.4.0 (Dev)")
}
