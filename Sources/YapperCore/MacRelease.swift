import Foundation

public struct MacRelease: Decodable {
    private struct Asset: Decodable {
        let name: String
        let state: String
    }

    private let tagName: String
    private let draft: Bool
    private let prerelease: Bool
    private let assets: [Asset]

    public static func available(in data: Data, current: String) throws -> String? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let release = try decoder.decode(Self.self, from: data)
        guard !release.draft, !release.prerelease, release.tagName.hasPrefix("v"),
              release.assets.contains(where: { $0.name == "Yapperly-macOS.zip" && $0.state == "uploaded" })
        else { return nil }
        let version = String(release.tagName.dropFirst())
        guard let local = components(current), let remote = components(version),
              local.lexicographicallyPrecedes(remote) else { return nil }
        return version
    }

    private static func components(_ version: String) -> [UInt]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { UInt($0) }
        guard numbers.count == 3, numbers.map(String.init).joined(separator: ".") == version else { return nil }
        return numbers
    }
}
