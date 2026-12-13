public func buildVersion(version: String, build: String, revision: String?) -> String {
    let prefix = (revision ?? "").prefix(6)
    let suffix = prefix.count == 6 && prefix.allSatisfy(\.isHexDigit) ? "-\(prefix)" : ""
    return "\(version)\(suffix) (\(build))"
}
