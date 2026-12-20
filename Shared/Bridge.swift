#if os(iOS)
  import Foundation
  import Security
  import YapperCore

  enum Bridge {
    private static let sharedGroup: String? =
      Bundle.main.object(forInfoDictionaryKey: "SharedGroup") as? String
    private nonisolated(unsafe) static let preferences: UserDefaults? =
      sharedGroup.flatMap { UserDefaults(suiteName: $0) }
    private static let containerURL: URL? =
      sharedGroup.flatMap {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
      }
    private static let handoffNotification: CFNotificationName? =
      sharedGroup.map { CFNotificationName(($0 + ".handoff") as CFString) }

    /// Lightweight cross-process observer for App Group handoff updates (zero payload).
    final class HandoffObserver: @unchecked Sendable {
      private let onChange: @Sendable () -> Void
      private let active: Bool

      init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        if let name = Bridge.handoffNotification {
          active = true
          let center = CFNotificationCenterGetDarwinNotifyCenter()
          CFNotificationCenterAddObserver(
            center,
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
              guard let observer else { return }
              let box = Unmanaged<HandoffObserver>.fromOpaque(observer).takeUnretainedValue()
              box.onChange()
            },
            name.rawValue,
            nil,
            .deliverImmediately
          )
        } else {
          active = false
        }
      }

      deinit {
        guard active else { return }
        CFNotificationCenterRemoveObserver(
          CFNotificationCenterGetDarwinNotifyCenter(),
          Unmanaged.passUnretained(self).toOpaque(),
          nil,
          nil
        )
      }
    }

    private final class MenuCache: @unchecked Sendable {
      private let lock = NSLock()
      private var selectionBytes: Data?
      private var overrideBytes: Data?
      private var decoded: KeyboardMenu?

      func menu(selection: Data, override: Data?) -> KeyboardMenu? {
        lock.lock()
        if selectionBytes == selection && overrideBytes == override {
          let cached = decoded
          lock.unlock()
          return cached
        }
        lock.unlock()

        let decoder = JSONDecoder()
        guard let base = try? decoder.decode(KeyboardMenu.self, from: selection) else {
          return nil
        }
        let resolved: KeyboardMenu
        if let override,
          let picked = try? decoder.decode(KeyboardMenu.self, from: override),
          picked.publication == base.publication, picked.choices == base.choices,
          picked.cleans == base.cleans,
          picked.presets == base.presets
        {
          resolved = picked
        } else {
          resolved = base
        }

        lock.lock()
        selectionBytes = selection
        overrideBytes = override
        decoded = resolved
        lock.unlock()
        return resolved
      }

      func invalidate() {
        lock.lock()
        selectionBytes = nil
        overrideBytes = nil
        decoded = nil
        lock.unlock()
      }
    }

    private static let menuCache = MenuCache()

    static func notifyHandoff() {
      guard let name = handoffNotification else { return }
      CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(), name, nil, nil, true)
    }

    static var microphoneAllowed: Bool? {
      get { preferences?.object(forKey: "microphoneAllowed") as? Bool }
      set {
        if preferences?.object(forKey: "microphoneAllowed") as? Bool == newValue { return }
        preferences?.set(newValue, forKey: "microphoneAllowed")
      }
    }

    static var holdSpacebarToDictate: Bool {
      get { preferences?.bool(forKey: "holdSpacebarToDictate") ?? false }
      set {
        if preferences?.bool(forKey: "holdSpacebarToDictate") == newValue { return }
        preferences?.set(newValue, forKey: "holdSpacebarToDictate")
      }
    }

    static var autoInsertHandoff: Bool {
      get { preferences?.bool(forKey: "autoInsertHandoff") ?? false }
      set {
        if preferences?.bool(forKey: "autoInsertHandoff") == newValue { return }
        preferences?.set(newValue, forKey: "autoInsertHandoff")
      }
    }

    // The app publishes labels only. Keep the keyboard override separate so a
    // delayed tap can never overwrite a newer catalog or restore a revoked key.
    static var keyboardMenu: KeyboardMenu? {
      guard let preferences, let data = preferences.data(forKey: "keyboardSelection") else {
        return nil
      }
      return menuCache.menu(selection: data, override: preferences.data(forKey: "keyboardOverride"))
    }
    static var keyboardRoute: Route? { keyboardMenu?.route }
    static var keyboardRevision: UUID? { keyboardMenu?.revision }
    static var keyboardChoices: [KeyboardChoice] { keyboardMenu?.choices ?? [] }
    static var hasPublishedKeyboard: Bool { preferences?.data(forKey: "keyboardSelection") != nil }

    static func selectKeyboard(_ route: Route, revision: UUID) throws {
      guard let preferences, var menu = keyboardMenu else { throw KeyboardNotice.setup }
      try menu.select(route, revision: revision)
      preferences.set(try JSONEncoder().encode(menu), forKey: "keyboardOverride")
      menuCache.invalidate()
      keyboardNotice = nil
    }

    static func selectKeyboardPreset(_ presetID: UUID?, revision: UUID) throws {
      guard let preferences, var menu = keyboardMenu else { throw KeyboardNotice.setup }
      try menu.selectPreset(presetID, revision: revision)
      preferences.set(try JSONEncoder().encode(menu), forKey: "keyboardOverride")
      menuCache.invalidate()
      keyboardNotice = nil
    }

    private static func providerQuery() throws -> [String: Any] {
      guard let group = sharedGroup else {
        throw KeyboardNotice.setup
      }
      return [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrAccessGroup as String: group,
        kSecAttrService as String: group + ".keyboard.speech",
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

    // The text provider lives in its own item beside the speech profiles, so profiles
    // published before translation existed still decode. `clearProvider` removes both.
    private static func translatorAccount(_ menu: KeyboardMenu) -> String {
      menu.publication.uuidString + ".text"
    }

    private static func cleanerAccount(_ menu: KeyboardMenu) -> String {
      menu.publication.uuidString + ".cleaner"
    }

    private static func storedTranslator(for menu: KeyboardMenu) -> KeyboardTranslator? {
      guard menu.translation != nil, var query = try? providerQuery() else { return nil }
      query[kSecAttrAccount as String] = translatorAccount(menu)
      query[kSecReturnData as String] = true
      var value: CFTypeRef?
      guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
        let data = value as? Data,
        let translator = try? JSONDecoder().decode(KeyboardTranslator.self, from: data),
        translator.target == menu.translation
      else { return nil }
      return translator
    }

    private static func storedCleaner(for menu: KeyboardMenu) -> KeyboardCleaner? {
      guard var query = try? providerQuery() else { return nil }
      query[kSecAttrAccount as String] = cleanerAccount(menu)
      query[kSecReturnData as String] = true
      var value: CFTypeRef?
      guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
        let data = value as? Data,
        let cleaner = try? JSONDecoder().decode(KeyboardCleaner.self, from: data)
      else { return nil }
      return cleaner
    }

    static func keyboardTranslator() throws -> KeyboardTranslator {
      guard let menu = keyboardMenu, let translator = storedTranslator(for: menu) else {
        throw KeyboardNotice.setup
      }
      return translator
    }

    static func keyboardCleaner() -> KeyboardCleaner? {
      guard let menu = keyboardMenu else { return nil }
      return storedCleaner(for: menu)
    }

    static func clearProvider() throws {
      let query = try providerQuery()
      let result = SecItemDelete(query as CFDictionary)
      guard result == errSecSuccess || result == errSecItemNotFound else { throw KeyboardNotice.setup }
      preferences?.removeObject(forKey: "keyboardSelection")
      preferences?.removeObject(forKey: "keyboardOverride")
      menuCache.invalidate()
    }

    static func publish(
      _ providers: [KeyboardProvider], translator: KeyboardTranslator? = nil,
      cleaner: KeyboardCleaner? = nil, presets: [KeyboardPresetChoice] = [],
      selectedPresetID: UUID? = nil
    ) throws {
      guard let preferences else { throw KeyboardNotice.setup }
      let resolvedPreset =
        selectedPresetID.flatMap { id in presets.contains(where: { $0.id == id }) ? id : nil }
      if let data = preferences.data(forKey: "keyboardSelection"),
        let baseMenu = try? JSONDecoder().decode(KeyboardMenu.self, from: data),
        baseMenu.choices == providers.map(\.choice),
        baseMenu.translation == translator?.target,
        baseMenu.cleans == (cleaner != nil),
        baseMenu.presets == presets,
        baseMenu.selectedPresetID == resolvedPreset,
        (try? profiles(for: baseMenu)) == providers,
        storedTranslator(for: baseMenu) == translator,
        storedCleaner(for: baseMenu) == cleaner
      {
        return
      }
      let menu = try KeyboardMenu(
        profiles: providers, translation: translator?.target,
        cleans: cleaner != nil,
        presets: presets, selectedPresetID: resolvedPreset)
      try clearProvider()
      var query = try providerQuery()
      query[kSecAttrAccount as String] = menu.publication.uuidString
      query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      query[kSecValueData as String] = try JSONEncoder().encode(providers)
      guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw KeyboardNotice.setup }
      if let translator {
        query[kSecAttrAccount as String] = translatorAccount(menu)
        query[kSecValueData as String] = try JSONEncoder().encode(translator)
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else {
          try? clearProvider()
          throw KeyboardNotice.setup
        }
      }
      if let cleaner {
        query[kSecAttrAccount as String] = cleanerAccount(menu)
        query[kSecValueData as String] = try JSONEncoder().encode(cleaner)
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else {
          try? clearProvider()
          throw KeyboardNotice.setup
        }
      }
      preferences.set(try JSONEncoder().encode(menu), forKey: "keyboardSelection")
      menuCache.invalidate()
      keyboardNotice = nil
    }

    static let file: URL? = containerURL?.appending(path: "handoff.json")
    private static let statusFile: URL? = containerURL?.appending(path: "keyboard-status")
    private static let previewFile: URL? = containerURL?.appending(path: "preview.json")

    static var hasHandoffFile: Bool {
      guard let file else { return false }
      return FileManager.default.fileExists(atPath: file.path)
    }

    static var keyboardNotice: KeyboardNotice? {
      get {
        guard let statusFile else { return nil }
        return KeyboardNotice.read(statusFile)
      }
      set {
        guard let statusFile else { return }
        KeyboardNotice.save(newValue, to: statusFile)
      }
    }

    private struct Preview: Codable {
      let id: UUID
      let stamp: Date
      let text: String
    }

    private static func claimFile(_ id: UUID) -> URL? {
      containerURL?.appending(path: "claim-\(id.uuidString).json")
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
      notifyHandoff()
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
      notifyHandoff()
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
      guard let file, let containerURL else { return }
      let claim = containerURL.appending(path: "invalidate-\(id.uuidString).json")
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
      notifyHandoff()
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
      guard let file, let directory = containerURL else { return }
      var changed = false
      if FileManager.default.fileExists(atPath: file.path) {
        try? FileManager.default.removeItem(at: file)
        changed = true
      }
      if let previewFile, FileManager.default.fileExists(atPath: previewFile.path) {
        try? FileManager.default.removeItem(at: previewFile)
        changed = true
      }
      for claim
        in (try? FileManager.default.contentsOfDirectory(
          at: directory, includingPropertiesForKeys: nil)) ?? []
      where claim.lastPathComponent.hasPrefix("claim-") && claim.pathExtension == "json" {
        try? FileManager.default.removeItem(at: claim)
        changed = true
      }
      if changed { notifyHandoff() }
    }
  }
#endif
