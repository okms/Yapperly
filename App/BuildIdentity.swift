import Foundation
import YapperCore

enum BuildIdentity {
    static let label: String = {
        let app = Bundle.main
        let revision = app.url(forResource: "Revision", withExtension: "txt").flatMap {
            try? String(contentsOf: $0, encoding: .utf8)
        }
        return buildVersion(
            version: app.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?",
            build: app.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?",
            revision: revision,
            channel: app.object(forInfoDictionaryKey: "YapperBuildChannel") as? String
        )
    }()
}
