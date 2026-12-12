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
      try JSONEncoder().encode(job).write(to: file, options: [.atomic, .completeFileProtection])
      var url = file
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try url.setResourceValues(values)
    }
    static func clear() { if let file { try? FileManager.default.removeItem(at: file) } }
  }
#endif
