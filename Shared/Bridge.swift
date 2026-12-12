#if os(iOS)
  import Foundation
  import Security
  import YapperCore

  enum Bridge {
    private static var preferences: UserDefaults? {
      guard let group = Bundle.main.object(forInfoDictionaryKey: "SharedGroup") as? String else {
        return nil
      }
      return UserDefaults(suiteName: group)
    }
    static var microphoneAllowed: Bool? {
      get { preferences?.object(forKey: "microphoneAllowed") as? Bool }
      set { preferences?.set(newValue, forKey: "microphoneAllowed") }
    }
    // The app publishes labels only. Keep the keyboard override separate so a
    // delayed tap can never overwrite a newer catalog or restore a revoked key.
    static var keyboardMenu: KeyboardMenu? {
      guard let preferences, let data = preferences.data(forKey: "keyboardSelection"),
        let menu = try? JSONDecoder().decode(KeyboardMenu.self, from: data) else { return nil }
      guard let override = preferences.data(forKey: "keyboardOverride"),
        let picked = try? JSONDecoder().decode(KeyboardMenu.self, from: override),
        picked.publication == menu.publication, picked.choices == menu.choices else { return menu }
      return picked
    }
    static var keyboardRoute: Route? { keyboardMenu?.route }
    static var keyboardRevision: UUID? { keyboardMenu?.revision }
    static var keyboardChoices: [KeyboardChoice] { keyboardMenu?.choices ?? [] }
    static var hasPublishedKeyboard: Bool { preferences?.data(forKey: "keyboardSelection") != nil }

    static func selectKeyboard(_ route: Route, revision: UUID) throws {
      guard let preferences, var menu = keyboardMenu else { throw KeyboardNotice.setup }
      try menu.select(route, revision: revision)
      preferences.set(try JSONEncoder().encode(menu), forKey: "keyboardOverride")
      keyboardNotice = nil
    }

    private static func providerQuery() throws -> [String: Any] {
      guard let group = Bundle.main.object(forInfoDictionaryKey: "SharedGroup") as? String else {
        throw KeyboardNotice.setup
      }
      return [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrAccessGroup as String: group,
        kSecAttrService as String: group + ".keyboard.speech"
      ]
    }

    private static func profiles(for menu: KeyboardMenu) throws -> [KeyboardProvider] {
      var query = try providerQuery()
      query[kSecAttrAccount as String] = menu.publication.uuidString
      query[kSecReturnData as String] = true
      var value: CFTypeRef?
      guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
        let data = value as? Data,
        let profiles = try? JSONDecoder().decode([KeyboardProvider].self, from: data)
      else { throw KeyboardNotice.setup }
      return profiles
    }

    static func keyboardProvider() throws -> KeyboardProvider {
      guard let menu = keyboardMenu else { throw KeyboardNotice.setup }
      return try menu.provider(in: profiles(for: menu))
    }

    static func clearProvider() throws {
      let query = try providerQuery()
      let result = SecItemDelete(query as CFDictionary)
      guard result == errSecSuccess || result == errSecItemNotFound else { throw KeyboardNotice.setup }
      preferences?.removeObject(forKey: "keyboardSelection")
      preferences?.removeObject(forKey: "keyboardOverride")
    }

    static func publish(_ providers: [KeyboardProvider]) throws {
      guard let preferences else { throw KeyboardNotice.setup }
      if let menu = keyboardMenu, menu.choices == providers.map(\.choice),
        (try? profiles(for: menu)) == providers { return }
      let menu = try KeyboardMenu(profiles: providers)
      try clearProvider()
      var query = try providerQuery()
      query[kSecAttrAccount as String] = menu.publication.uuidString
      query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      query[kSecValueData as String] = try JSONEncoder().encode(providers)
      guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw KeyboardNotice.setup }
      preferences.set(try JSONEncoder().encode(menu), forKey: "keyboardSelection")
      keyboardNotice = nil
    }

    static var file: URL? {
      guard let group = Bundle.main.object(forInfoDictionaryKey: "SharedGroup") as? String else {
        return nil
      }
      return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
        .appending(path: "handoff.json")
    }
    static var keyboardNotice: KeyboardNotice? {
      get {
        guard let url = file?.deletingLastPathComponent().appending(path: "keyboard-status") else { return nil }
        return KeyboardNotice.read(url)
      }
      set {
        guard let url = file?.deletingLastPathComponent().appending(path: "keyboard-status") else { return }
        KeyboardNotice.save(newValue, to: url)
      }
    }
    private static var previewFile: URL? {
      file?.deletingLastPathComponent().appending(path: "preview.json")
    }
    private struct Preview: Codable {
      let id: UUID
      let stamp: Date
      let text: String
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
    static func preview(_ id: UUID, text: String) {
      guard let previewFile, text.utf8.count <= 4096 else { return }
      let value = Preview(id: id, stamp: Date(), text: text)
      guard let data = try? JSONEncoder().encode(value) else { return }
      try? data.write(to: previewFile, options: [.atomic, .completeFileProtection])
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      var location = previewFile
      try? location.setResourceValues(values)
    }
    static func invalidatePreview(_ id: UUID) {
      guard let previewFile, let data = try? Data(contentsOf: previewFile),
        let value = try? JSONDecoder().decode(Preview.self, from: data), value.id == id
      else { return }
      try? FileManager.default.removeItem(at: previewFile)
    }
    static func readPreview(_ id: UUID) -> String? {
      guard let previewFile, let data = try? Data(contentsOf: previewFile),
        let value = try? JSONDecoder().decode(Preview.self, from: data),
        value.id == id, (0..<30).contains(Date().timeIntervalSince(value.stamp))
      else { return nil }
      return value.text
    }
    static func invalidateDelivery(_ id: UUID) {
      guard let file else { return }
      let claim = file.deletingLastPathComponent().appending(
        path: "invalidate-\(id.uuidString).json")
      do { try FileManager.default.moveItem(at: file, to: claim) } catch { return }
      defer { try? FileManager.default.removeItem(at: claim) }
      guard let data = try? Data(contentsOf: claim),
        let current = try? JSONDecoder().decode(Handoff.self, from: data), current.id == id
      else {
        if !FileManager.default.fileExists(atPath: file.path) {
          try? FileManager.default.moveItem(at: claim, to: file)
        }
        return
      }
      invalidatePreview(id)
      guard current.action == .deliver else {
        if !FileManager.default.fileExists(atPath: file.path) {
          try? FileManager.default.moveItem(at: claim, to: file)
        }
        return
      }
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
      if let previewFile { try? FileManager.default.removeItem(at: previewFile) }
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
