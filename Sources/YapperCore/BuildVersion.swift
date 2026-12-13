public func buildVersion(version: String, build: String, revision: String?, channel: String?) -> String {
    var label = version
    if let revision {
        let hash = revision.prefix(6)
        if hash.count == 6 && hash.allSatisfy(\.isHexDigit) {
            label += "-\(hash)"
            if revision.contains("*") { label += "*" }
        }
    }
    switch channel {
    case "testflight": return "\(label) (\(build))"
    case "public": return label
    default: return "\(label) (Dev)"
    }
}
