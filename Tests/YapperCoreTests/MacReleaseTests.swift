import Foundation
import Testing
import YapperCore

@Test func onlyNewerPublishedMacDownloadsQualify() throws {
    func update(_ tag: String, asset: String = "Yapperly-macOS.zip", draft: Bool = false, prerelease: Bool = false) throws -> String? {
        let json = """
        {"tag_name":"\(tag)","draft":\(draft),"prerelease":\(prerelease),"assets":[{"name":"\(asset)","state":"uploaded"}]}
        """
        return try MacRelease.available(in: Data(json.utf8), current: "0.4.9")
    }
    #expect(try update("v0.4.10") == "0.4.10")
    #expect(try update("v1.0.0") == "1.0.0")
    #expect(try update("v0.4.9") == nil)
    #expect(try update("v0.3.12") == nil)
    #expect(try update("v0.5.0-rc1") == nil)
    #expect(try update("v0.5.0", draft: true) == nil)
    #expect(try update("v0.5.0", prerelease: true) == nil)
    #expect(try update("v0.5.0", asset: "SHA256SUMS") == nil)
}
