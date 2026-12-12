#if os(iOS)
  import Foundation
  import YapperCore

  enum Bridge {
    static var file: URL? {
      guard let group = Bundle.main.object(forInfoDictionaryKey: "SharedGroup") as? String else {
        return nil
      }
      return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
        .appending(path: "handoff.json")
    }
    private static func claimFile(_ id: UUID) -> URL? {
      file?.deletingLastPathComponent().appending(path: "claim-\(id.uuidString).json")
    }
    static func read() -> Handoff? {
      guard let file, let data = try? Data(contentsOf: file),
        let job = try? JSONDecoder().decode(Handoff.self, from: data)
      else { return nil }
      guard job.valid() else {
        clear()
        return nil
      }
      return job
    }
    static func send(_ job: Handoff) throws {
      guard let file else { throw Problem("Enable the shared app group to use keyboard mode.") }
      guard job.valid() else { throw Problem("This keyboard request is invalid or expired.") }
      try JSONEncoder().encode(job).write(to: file, options: [.atomic, .completeFileProtection])
      var url = file
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try? url.setResourceValues(values)
    }
    // Moving the shared file is a single-winner operation across the app and extension processes.
    // Delete the claim before insertion so a retry cannot insert the same transcript twice.
    static func claimDelivery(_ id: UUID) -> Handoff? {
      guard let file, let claim = claimFile(id), let request = read(),
        request.id == id, request.action == .deliver
      else { return nil }
      do { try FileManager.default.moveItem(at: file, to: claim) } catch { return nil }
      defer { try? FileManager.default.removeItem(at: claim) }
      guard let data = try? Data(contentsOf: claim),
        let claimed = try? JSONDecoder().decode(Handoff.self, from: data),
        claimed.id == id, claimed.action == .deliver, claimed.valid()
      else { return nil }
      return claimed
    }
    static func clear() {
      guard let file else { return }
      try? FileManager.default.removeItem(at: file)
      let directory = file.deletingLastPathComponent()
      for claim
        in (try? FileManager.default.contentsOfDirectory(
          at: directory, includingPropertiesForKeys: nil)) ?? []
      where claim.lastPathComponent.hasPrefix("claim-") && claim.pathExtension == "json" {
        try? FileManager.default.removeItem(at: claim)
      }
    }
  }
#endif
