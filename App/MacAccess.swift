#if os(macOS)
  import AppKit
  import AudioToolbox
  import Carbon
  import QuartzCore
  import ServiceManagement
  import YapperCore

  enum DictationKey: String, CaseIterable {
    case command = "Right Command"
    case option = "Right Option"
    case control = "Right Control"
    case shift = "Right Shift"
    case fn = "Fn / Globe"
    case space = "⌃⌥Space"
    case optionSpace = "⌥Space"
    case f13 = "F13"
    case f14 = "F14"
    case f15 = "F15"

    var modifier: (Int, NSEvent.ModifierFlags)? {
      switch self {
      case .command: (kVK_RightCommand, .command)
      case .option: (kVK_RightOption, .option)
      case .control: (kVK_RightControl, .control)
      case .shift: (kVK_RightShift, .shift)
      case .fn: (kVK_Function, .function)
      default: nil
      }
    }
    var chord: (Int, Int)? {
      switch self {
      case .space: (kVK_Space, controlKey | optionKey)
      case .optionSpace: (kVK_Space, optionKey)
      case .f13: (kVK_F13, 0)
      case .f14: (kVK_F14, 0)
      case .f15: (kVK_F15, 0)
      default: nil
      }
    }
  }

  @MainActor
  enum MacAccess {
    private static var hotKey: EventHotKeyRef?
    private static var translationHotKey: EventHotKeyRef?
    private static var handler: EventHandlerRef?
    private static var local: Any?
    private static var global: Any?
    private static var timer: Task<Void, Never>?
    private static var translationTimer: Task<Void, Never>?
    private static var gesture = DictationGesture()
    private static var translationGesture = DictationGesture()
    private static var callback: ((DictationGesture.Action) -> Void)?
    private static var translationCallback: ((DictationGesture.Action) -> Void)?
    private static var mode = DictationMode.both
    private static var translationMode = DictationMode.both
    private static var selected: DictationKey?
    private static var translationSelected: DictationKey?
    private static var generation: UInt32 = 0
    private static var translationGeneration: UInt32 = 0
    private static let translationHotKeyBit: UInt32 = 0x8000_0000
    private static var soundIDs: [String: SystemSoundID] = [:]
    private static var sendCommandLatched = false
    private static var translateCommandLatched = false
    private static var selectedModifierDown = false
    private static var translationModifierDown = false
    /// Enables Control + Shift + Right Command while dictating to finish and translate. Off until enabled.
    static var translationChordEnabled = false

    static var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }
    static var panelStyle: MacPanelStyle {
      MacPanelStyle(storedRawValue: UserDefaults.standard.string(forKey: MacPanelStyle.storageKey))
    }
    static var pasteFallback: Bool {
      UserDefaults.standard.object(forKey: "pasteFallback") as? Bool ?? Delivery.defaultPasteFallback
    }

    static func setLaunchAtLogin(_ enabled: Bool) throws {
      if enabled {
        guard SMAppService.mainApp.status != .enabled else {
          UserDefaults.standard.set(true, forKey: "launchAtLoginEnabled")
          return
        }
        try SMAppService.mainApp.register()
        UserDefaults.standard.set(true, forKey: "launchAtLoginEnabled")
      } else {
        if SMAppService.mainApp.status == .enabled {
          try SMAppService.mainApp.unregister()
        }
        UserDefaults.standard.set(false, forKey: "launchAtLoginEnabled")
      }
    }

    static func requestAccessibility() {
      _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static func preloadSounds() {
      let names = ["Pop", "Tink"].filter { soundIDs[$0] == nil }
      guard !names.isEmpty else { return }
      DispatchQueue.global(qos: .utility).async {
        var loaded: [(String, SystemSoundID)] = []
        for resource in names {
          let url = URL(fileURLWithPath: "/System/Library/Sounds/\(resource).aiff")
          var soundID: SystemSoundID = 0
          if AudioServicesCreateSystemSoundID(url as CFURL, &soundID) == kAudioServicesNoError {
            loaded.append((resource, soundID))
          }
        }
        guard !loaded.isEmpty else { return }
        let sounds = loaded
        Task { @MainActor in
          for (resource, soundID) in sounds {
            if soundIDs[resource] == nil {
              soundIDs[resource] = soundID
            } else {
              AudioServicesDisposeSystemSoundID(soundID)
            }
          }
        }
      }
    }

    static func play(_ resource: String) {
      guard UserDefaults.standard.object(forKey: "playSoundEffects") as? Bool ?? true else {
        return
      }
      if let cached = soundIDs[resource] {
        AudioServicesPlaySystemSound(cached)
        return
      }
      let url = URL(fileURLWithPath: "/System/Library/Sounds/\(resource).aiff")
      var soundID: SystemSoundID = 0
      guard AudioServicesCreateSystemSoundID(url as CFURL, &soundID) == kAudioServicesNoError else {
        return
      }
      soundIDs[resource] = soundID
      AudioServicesPlaySystemSound(soundID)
    }

    static func register(
      _ key: DictationKey, mode: DictationMode, action: @escaping (DictationGesture.Action) -> Void
    ) -> Bool {
      callback = action
      return configure(key, mode: mode)
    }

    /// Register a replacement before removing a working shortcut.
    static func configure(_ key: DictationKey, mode newMode: DictationMode) -> Bool {
      if key == translationSelected { return false }
      if selected == key {
        event(.interrupt)
        mode = newMode
        return true
      }
      var replacement: EventHotKeyRef?
      if let (code, flags) = key.chord {
        let nextGen = (generation &+ 1) & ~translationHotKeyBit
        guard installHandler(),
          RegisterEventHotKey(
            UInt32(code), UInt32(flags),
            EventHotKeyID(signature: 0x5941_5050, id: nextGen),
            GetApplicationEventTarget(), 0, &replacement) == noErr
        else { return false }
      }
      event(.interrupt)
      generation = (generation &+ 1) & ~translationHotKeyBit
      if let hotKey { UnregisterEventHotKey(hotKey) }
      hotKey = replacement
      mode = newMode
      selected = key
      sendCommandLatched = false
      translateCommandLatched = false
      selectedModifierDown = false
      syncModifierMonitors()
      return true
    }

    static func registerTranslation(
      _ key: DictationKey?, mode: DictationMode,
      action: @escaping (DictationGesture.Action) -> Void
    ) -> Bool {
      translationCallback = action
      return configureTranslation(key, mode: mode)
    }

    static func configureTranslation(_ key: DictationKey?, mode newMode: DictationMode) -> Bool {
      guard let key else {
        clearTranslationShortcut()
        return true
      }
      if key == selected { return false }
      if translationSelected == key {
        translationEvent(.interrupt)
        translationMode = newMode
        return true
      }
      var replacement: EventHotKeyRef?
      let nextGen = (translationGeneration &+ 1) & ~translationHotKeyBit
      if let (code, flags) = key.chord {
        guard installHandler(),
          RegisterEventHotKey(
            UInt32(code), UInt32(flags),
            EventHotKeyID(signature: 0x5941_5050, id: nextGen | translationHotKeyBit),
            GetApplicationEventTarget(), 0, &replacement) == noErr
        else { return false }
      }
      translationEvent(.interrupt)
      translationGeneration = nextGen
      if let translationHotKey { UnregisterEventHotKey(translationHotKey) }
      translationHotKey = replacement
      translationMode = newMode
      translationSelected = key
      translationModifierDown = false
      syncModifierMonitors()
      return true
    }

    static func clearTranslationShortcut() {
      translationEvent(.interrupt)
      translationGeneration = (translationGeneration &+ 1) & ~translationHotKeyBit
      if let translationHotKey { UnregisterEventHotKey(translationHotKey) }
      translationHotKey = nil
      translationSelected = nil
      translationModifierDown = false
      syncModifierMonitors()
    }

    private static func syncModifierMonitors() {
      let needsMonitors = selected?.modifier != nil || translationSelected?.modifier != nil
      if needsMonitors {
        let mask: NSEvent.EventTypeMask = [
          .flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown,
        ]
        if local == nil {
          local = NSEvent.addLocalMonitorForEvents(matching: mask) { input in
            MainActor.assumeIsolated {
              observe(input)
              observeTranslation(input)
            }
            return input
          }
        }
        if global == nil {
          global = NSEvent.addGlobalMonitorForEvents(matching: mask) { input in
            MainActor.assumeIsolated {
              // Without trust a partial event stream could mistake a chord for a tap.
              if AXIsProcessTrusted() {
                observe(input)
                observeTranslation(input)
              }
            }
          }
        }
      } else {
        if let local { NSEvent.removeMonitor(local) }
        if let global { NSEvent.removeMonitor(global) }
        local = nil
        global = nil
      }
    }

    private static func observe(_ input: NSEvent) {
      guard let (code, flag) = selected?.modifier else { return }
      guard input.type == .flagsChanged else {
        event(.interrupt)
        return
      }
      let flags = input.modifierFlags.intersection([.command, .option, .control, .shift, .function])
      let isSelectedModifier = input.keyCode == UInt16(code)

      if sendCommandLatched || translateCommandLatched {
        if isSelectedModifier {
          sendCommandLatched = false
          translateCommandLatched = false
          selectedModifierDown = flags.contains(flag)
        }
        return
      }

      if isSelectedModifier {
        selectedModifierDown = flags.contains(flag)
      }

      if translationChordEnabled, selected == .command, selectedModifierDown,
        flags == [.command, .shift, .control]
      {
        translateCommandLatched = true
        event(.translate)
        return
      }

      // Holding Right Command and pressing Control first on the way to Control + Shift + Right Command
      // should not cancel the hold before Shift lands.
      if translationChordEnabled, selected == .command, selectedModifierDown,
        flags == [.command, .control]
      {
        return
      }

      if selected == .command, selectedModifierDown, flags == [.command, .shift] {
        sendCommandLatched = true
        event(.send)
        return
      }

      guard isSelectedModifier else {
        event(.interrupt)
        return
      }
      if flags == flag {
        event(.down)
      } else if flags.isEmpty {
        event(.up)
      } else {
        event(.interrupt)
      }
    }

    private static func observeTranslation(_ input: NSEvent) {
      guard let (code, flag) = translationSelected?.modifier else { return }
      guard input.type == .flagsChanged else {
        translationEvent(.interrupt)
        return
      }
      let flags = input.modifierFlags.intersection([.command, .option, .control, .shift, .function])
      let isSelectedModifier = input.keyCode == UInt16(code)
      if isSelectedModifier {
        translationModifierDown = flags.contains(flag)
      }
      guard isSelectedModifier else {
        translationEvent(.interrupt)
        return
      }
      if flags == flag {
        translationEvent(.down)
      } else if flags.isEmpty {
        translationEvent(.up)
      } else {
        translationEvent(.interrupt)
      }
    }

    private static func event(_ input: DictationGesture.Input) {
      if input == .up || input == .interrupt || input == .send || input == .translate {
        timer?.cancel()
        timer = nil
      }
      let action = gesture.handle(input, mode: mode)
      switch action {
      case .none: break
      case .arm:
        timer = Task {
          do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
          event(.threshold)
        }
      default: callback?(action)
      }
    }

    private static func translationEvent(_ input: DictationGesture.Input) {
      if input == .up || input == .interrupt {
        translationTimer?.cancel()
        translationTimer = nil
      }
      let action = translationGesture.handle(input, mode: translationMode)
      switch action {
      case .none: break
      case .arm:
        translationTimer = Task {
          do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
          translationEvent(.threshold)
        }
      default: translationCallback?(action)
      }
    }

    private static func installHandler() -> Bool {
      if handler != nil { return true }
      var specs = [kEventHotKeyPressed, kEventHotKeyReleased].map {
        EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
      }
      return InstallEventHandler(
        GetApplicationEventTarget(),
        { _, event, _ in
          var key = EventHotKeyID()
          guard
            GetEventParameter(
              event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
              nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
            key.signature == 0x5941_5050
          else { return OSStatus(eventNotHandledErr) }
          let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
          let id = key.id
          MainActor.assumeIsolated {
            if (id & MacAccess.translationHotKeyBit) != 0 {
              if (id & ~MacAccess.translationHotKeyBit) == MacAccess.translationGeneration {
                MacAccess.translationEvent(pressed ? .down : .up)
              }
            } else if id == MacAccess.generation {
              MacAccess.event(pressed ? .down : .up)
            }
          }
          return noErr
        }, 2, &specs, nil, &handler) == noErr
    }
  }

  private struct SendableAXElement: @unchecked Sendable {
    let element: AXUIElement
  }

  @MainActor
  final class MacTarget: CursorDestination {
    private static var electronCache: [String: Bool] = [:]
    private static let initialAttributes: CFArray =
      [
        kAXSubroleAttribute as CFString,
        kAXRoleAttribute as CFString,
        kAXSelectedTextRangeAttribute as CFString,
        kAXNumberOfCharactersAttribute as CFString,
      ] as CFArray
    private static let stateAttributes: CFArray =
      [
        kAXSelectedTextRangeAttribute as CFString,
        kAXNumberOfCharactersAttribute as CFString,
      ] as CFArray
    private static let verifyAttributes: CFArray =
      [
        kAXSubroleAttribute as CFString,
        kAXSelectedTextRangeAttribute as CFString,
        kAXNumberOfCharactersAttribute as CFString,
      ] as CFArray

    let bundleID: String?
    let appName: String?
    private let bundlesElectron: Bool
    private let isPasteableRole: Bool
    private let pid: pid_t?
    private let field: AXUIElement?
    private let board: NSPasteboard
    private let before: CursorState?
    private let contextTask: Task<CursorContext?, Never>?
    private let ancestorRolesTask: Task<[String], Never>?
    private var originalCount = 0
    private var writtenCount: Int?
    private var previous: [NSPasteboardItem]?
    private var insertionAttempted = false

    // A shortcut with no external target still needs a panel and clipboard delivery.
    init(board: NSPasteboard = .general, captureContext: Bool = false) {
      self.board = board
      let front = NSWorkspace.shared.frontmostApplication
      let app = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
      // Electron editors may acknowledge AXSelectedText without updating their document.
      if let bundleURL = app?.bundleURL {
        let path = bundleURL.path
        if let cached = Self.electronCache[path] {
          bundlesElectron = cached
        } else {
          let isElectron = FileManager.default.fileExists(
            atPath: bundleURL.appendingPathComponent(
              "Contents/Frameworks/Electron Framework.framework"
            ).path)
          Self.electronCache[path] = isElectron
          bundlesElectron = isElectron
        }
      } else {
        bundlesElectron = false
      }
      bundleID = app?.bundleIdentifier
      appName = app?.localizedName
      pid = app?.processIdentifier
      if let pid, let focus = Self.focused(pid) {
        let snapshot = Self.readInitial(of: focus)
        if !snapshot.isSecure {
          field = focus
          before = snapshot.state
          isPasteableRole = snapshot.isPasteableRole
          let boxed = SendableAXElement(element: focus)
          if captureContext, snapshot.isPasteableRole, let selection = snapshot.state.selection {
            let documentLength = snapshot.state.count
            contextTask = Task.detached(priority: .userInitiated) {
              Self.readContext(
                of: boxed.element, selection: selection, documentLength: documentLength)
            }
          } else {
            contextTask = nil
          }
          if !bundlesElectron && snapshot.isPasteableRole {
            ancestorRolesTask = Task.detached(priority: .utility) {
              Self.walkAncestorRoles(of: boxed.element)
            }
          } else {
            ancestorRolesTask = nil
          }
        } else {
          field = nil
          before = nil
          isPasteableRole = false
          contextTask = nil
          ancestorRolesTask = nil
        }
      } else {
        field = nil
        before = nil
        isPasteableRole = false
        contextTask = nil
        ancestorRolesTask = nil
      }
    }

    /// Bounded surrounding text, prefetched off `@MainActor` only when opted in. Never persisted.
    func resolvedCursorContext() async -> CursorContext? {
      await contextTask?.value
    }

    /// Reads only the bounded windows around the selection. Any range an editor refuses is
    /// skipped so partially supported apps still contribute what they expose.
    private nonisolated static func readContext(
      of field: AXUIElement, selection: NSRange, documentLength: Int?
    ) -> CursorContext? {
      let ranges = CursorContextWindow.ranges(selection: selection, documentLength: documentLength)
      let context = CursorContext(
        before: string(in: ranges.before, of: field) ?? "",
        selected: string(in: ranges.selected, of: field) ?? "",
        after: string(in: ranges.after, of: field) ?? "")
      return context.isEmpty ? nil : context
    }

    private nonisolated static func string(in range: NSRange?, of field: AXUIElement) -> String? {
      guard let range, range.length > 0 else { return nil }
      var cfRange = CFRange(location: range.location, length: range.length)
      guard let value = AXValueCreate(.cfRange, &cfRange) else { return nil }
      var result: CFTypeRef?
      guard
        AXUIElementCopyParameterizedAttributeValue(
          field, kAXStringForRangeParameterizedAttribute as CFString, value, &result) == .success
      else { return nil }
      return result as? String
    }

    private nonisolated static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
      var value: CFTypeRef?
      guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success
      else { return nil }
      return value
    }

    private static func focused(_ pid: pid_t) -> AXUIElement? {
      guard AXIsProcessTrusted() else { return nil }
      let app = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(app, 0.25)
      let item =
        attribute(kAXFocusedUIElementAttribute, of: app)
        ?? attribute(kAXFocusedUIElementAttribute, of: AXUIElementCreateSystemWide())
      guard let item, CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
      let focus = item as! AXUIElement
      var owner: pid_t = 0
      guard AXUIElementGetPid(focus, &owner) == .success, owner == pid else { return nil }
      AXUIElementSetMessagingTimeout(focus, 0.25)
      return focus
    }

    private static func parseSelection(_ raw: AnyObject?) -> NSRange? {
      guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
      let axValue = raw as! AXValue
      guard AXValueGetType(axValue) == .cfRange else { return nil }
      var range = CFRange()
      if AXValueGetValue(axValue, .cfRange, &range),
        range.location >= 0, range.location != NSNotFound, range.length >= 0
      {
        return NSRange(location: range.location, length: range.length)
      }
      return nil
    }

    private static func parseCount(_ raw: AnyObject?) -> Int? {
      guard let number = raw as? Int, number >= 0 else { return nil }
      return number
    }

    private static func readInitial(
      of element: AXUIElement
    ) -> (isSecure: Bool, isPasteableRole: Bool, state: CursorState) {
      var valuesRef: CFArray?
      guard
        AXUIElementCopyMultipleAttributeValues(element, initialAttributes, [], &valuesRef)
          == .success,
        let values = valuesRef as? [AnyObject], values.count == 4
      else {
        let secure = (attribute(kAXSubroleAttribute, of: element) as? String) == kAXSecureTextFieldSubrole
        let role = attribute(kAXRoleAttribute, of: element) as? String
        let pasteable =
          role.map { [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains($0) } ?? false
        return (secure, pasteable, state(of: element))
      }
      let isSecure = (values[0] as? String) == kAXSecureTextFieldSubrole
      let role = values[1] as? String
      let pasteable =
        role.map { [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains($0) } ?? false
      let selection = parseSelection(values[2])
      let count = parseCount(values[3])
      return (isSecure, pasteable, CursorState(selection: selection, count: count))
    }

    private static func state(of field: AXUIElement) -> CursorState {
      var valuesRef: CFArray?
      if AXUIElementCopyMultipleAttributeValues(field, stateAttributes, [], &valuesRef) == .success,
        let values = valuesRef as? [AnyObject], values.count == 2
      {
        return CursorState(selection: parseSelection(values[0]), count: parseCount(values[1]))
      }
      let selection = parseSelection(attribute(kAXSelectedTextRangeAttribute, of: field))
      let count = parseCount(attribute(kAXNumberOfCharactersAttribute, of: field))
      return CursorState(selection: selection, count: count)
    }

    private static func readSecureAndState(of field: AXUIElement) -> (isSecure: Bool, state: CursorState) {
      var valuesRef: CFArray?
      if AXUIElementCopyMultipleAttributeValues(field, verifyAttributes, [], &valuesRef) == .success,
        let values = valuesRef as? [AnyObject], values.count == 3
      {
        let secure = (values[0] as? String) == kAXSecureTextFieldSubrole
        return (secure, CursorState(selection: parseSelection(values[1]), count: parseCount(values[2])))
      }
      let secure = (attribute(kAXSubroleAttribute, of: field) as? String) == kAXSecureTextFieldSubrole
      return (secure, state(of: field))
    }

    /// AX uses a top-left origin on the primary display. AppKit uses the bottom left.
    var screen: NSScreen? {
      guard let field, let primary = NSScreen.screens.first,
        let position = Self.attribute(kAXPositionAttribute, of: field),
        CFGetTypeID(position) == AXValueGetTypeID()
      else { return nil }
      var point = CGPoint.zero
      guard AXValueGetValue(position as! AXValue, .cgPoint, &point) else { return nil }
      point.y = primary.frame.maxY - point.y
      return NSScreen.screens.first { $0.frame.contains(point) }
    }

    private var matchingFieldAndState: (field: AXUIElement, state: CursorState)? {
      guard let pid, let field, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
        let current = Self.focused(pid), CFEqual(current, field)
      else { return nil }
      let check = Self.readSecureAndState(of: current)
      guard !check.isSecure else { return nil }
      return (current, check.state)
    }

    private var destination: Delivery {
      let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
      let sameApp = pid != nil && front == pid
      guard sameApp, let pid, let field, let current = Self.focused(pid) else { return .clipboard }
      let sameField = CFEqual(field, current)
      guard sameField else {
        return Delivery.choose(
          sameApp: sameApp, sameField: false, secure: false, original: before, current: nil)
      }
      let check = Self.readSecureAndState(of: current)
      return Delivery.choose(
        sameApp: sameApp, sameField: true, secure: check.isSecure, original: before,
        current: check.isSecure ? nil : check.state)
    }

    /// Roles above the field, nearest first, ending at the first web area or window.
    private nonisolated static func walkAncestorRoles(of start: AXUIElement) -> [String] {
      var element = start
      var roles: [String] = []
      // Web editors can sit dozens of groups below their web area.
      for _ in 0..<64 {
        guard let parent = Self.attribute(kAXParentAttribute, of: element),
          CFGetTypeID(parent) == AXUIElementGetTypeID()
        else { break }
        element = parent as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.25)
        guard let role = Self.attribute(kAXRoleAttribute, of: element) as? String else { break }
        roles.append(role)
        if [Delivery.webAreaRole, kAXWindowRole, kAXApplicationRole].contains(role) { break }
      }
      return roles
    }

    private func resolvedAncestorRoles() async -> [String] {
      if bundlesElectron { return [] }
      if let ancestorRolesTask { return await ancestorRolesTask.value }
      guard let field else { return [] }
      return Self.walkAncestorRoles(of: field)
    }

    func deliver(_ text: String) async -> Delivery {
      originalCount = board.changeCount
      insertionAttempted = false
      let verdict = destination
      // Skip the ancestor walk unless a paste could follow.
      let roles =
        (verdict == .insert && isPasteableRole && MacAccess.pasteFallback && !bundlesElectron)
        ? await resolvedAncestorRoles() : []
      let preferPaste =
        verdict == .insert && isPasteableRole && MacAccess.pasteFallback
        && Delivery.prefersPaste(electron: bundlesElectron, ancestorRoles: roles)
      return await verdict.perform(
        text, to: self, allowPaste: MacAccess.pasteFallback, preferPaste: preferPaste)
    }

    /// Replaces the just-inserted wording in the same field only while the text before the caret
    /// still matches verbatim. Never touches a changed, unfocused, or unverified field.
    func replaceInsertion(using swap: MacCursorSwap) async -> Bool {
      guard let (activeField, state) = matchingFieldAndState,
        let candidateRange = state.transcriptRange(for: swap.pair.activeText)
      else { return false }
      let textBefore = Self.string(in: candidateRange, of: activeField)
      guard let verifiedRange = swap.replacementRange(in: state, textBeforeCaret: textBefore)
      else { return false }
      var cfRange = CFRange(location: verifiedRange.location, length: verifiedRange.length)
      guard let rangeValue = AXValueCreate(.cfRange, &cfRange),
        AXUIElementSetAttributeValue(
          activeField, kAXSelectedTextRangeAttribute as CFString, rangeValue) == .success
      else { return false }

      let replacement = swap.pair.alternateText
      let selectionState = CursorState(selection: verifiedRange, count: state.count)
      let roles =
        (isPasteableRole && MacAccess.pasteFallback && !bundlesElectron)
        ? await resolvedAncestorRoles() : []
      let preferPaste =
        isPasteableRole && MacAccess.pasteFallback
        && Delivery.prefersPaste(electron: bundlesElectron, ancestorRoles: roles)
      let sentEdit = !preferPaste && requestInsertion(replacement)
      if sentEdit {
        // An acknowledged or timed-out AX write may still land later. Never paste a second copy.
        return await confirmReplacement(replacement, from: selectionState)
      }
      guard MacAccess.pasteFallback, isPasteableRole else { return false }
      originalCount = board.changeCount
      insertionAttempted = false
      guard copy(replacement, forPaste: true) else { return false }
      let pasted = ownsCopy(replacement) && requestPaste(replacement)
      if pasted, await confirmReplacement(replacement, from: selectionState) {
        if ownsCopy(replacement) { _ = finishPasteRestore(replacement) }
        return true
      }
      if ownsCopy(replacement) { restoreClipboard() }
      return false
    }

    private func confirmReplacement(_ text: String, from baseline: CursorState) async -> Bool {
      let delays = [4, 8, 12, 20, 35, 60, 100, 140, 121]
      for delay in delays {
        do { try await Task.sleep(for: .milliseconds(delay)) } catch { return false }
        guard let (activeField, after) = matchingFieldAndState else { return false }
        guard after != baseline else { continue }
        let inserted = Self.string(in: after.transcriptRange(for: text), of: activeField)
        if baseline.confirms(text, after: after, inserted: inserted) { return true }
      }
      return false
    }

    func requestInsertion(_ text: String) -> Bool {
      insertionAttempted = true
      guard let pid, let field,
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
      else { return false }
      var writable: DarwinBoolean = false
      let selected = kAXSelectedTextAttribute as CFString
      let check = AXUIElementIsAttributeSettable(field, selected, &writable)
      if check == .success && !writable.boolValue { return false }
      let result = AXUIElementSetAttributeValue(field, selected, text as CFString)
      // A timed-out editor may still complete the write. Do not send a second edit.
      return result == .success || result == .cannotComplete
    }

    func confirmInsertion(_ text: String) async -> Bool {
      await confirmInsertion(text, afterPaste: false)
    }

    func confirmInsertion(_ text: String, afterPaste: Bool) async -> Bool {
      guard let before, before.selection != nil || before.count != nil else { return false }
      // Tight geometric backoff (500 ms total) avoids stalling on fast editors while waiting for slow ones.
      let delays =
        afterPaste
        ? [4, 8, 12, 20, 35, 60, 100, 140, 121]
        : [0, 4, 8, 12, 20, 35, 60, 100, 140, 121]
      for delay in delays {
        if delay > 0 {
          do { try await Task.sleep(for: .milliseconds(delay)) } catch { return false }
        }
        guard let (field, after) = matchingFieldAndState else { return false }
        guard after != before else { continue }
        let inserted = Self.string(in: after.transcriptRange(for: text), of: field)
        if before.confirms(text, after: after, inserted: inserted) { return true }
      }
      return false
    }

    func copy(_ text: String, forPaste: Bool) -> Bool {
      guard board.changeCount == originalCount else { return false }
      if forPaste && isPasteableRole { previous = snapshot() }
      guard board.changeCount == originalCount else { return false }
      let cleared = board.clearContents()
      guard board.changeCount == cleared else { return false }
      let wrote: Bool
      if forPaste {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType(PasteboardMarker.transientType))
        item.setData(
          Data(), forType: NSPasteboard.PasteboardType(PasteboardMarker.autoGeneratedType))
        wrote = board.writeObjects([item])
      } else {
        wrote = board.setString(text, forType: .string)
      }
      guard wrote else {
        if board.changeCount == cleared { restoreClipboard() }
        return false
      }
      writtenCount = board.changeCount
      return ownsCopy(text)
    }

    func ownsCopy(_ text: String) -> Bool {
      board.changeCount == writtenCount && board.string(forType: .string) == text
        && board.changeCount == writtenCount
    }

    func requestPaste(_ text: String) -> Bool {
      guard isPasteableRole, let pid,
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
        let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
        let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
      else { return false }
      if insertionAttempted {
        guard destination == .insert else { return false }
      }
      down.flags = .maskCommand
      up.flags = .maskCommand
      guard ownsCopy(text) else { return false }
      down.postToPid(pid)
      up.postToPid(pid)
      return true
    }

    func pressReturn() -> Bool {
      guard let pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
        let down = CGEvent(
          keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: true),
        let up = CGEvent(
          keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: false)
      else { return false }
      down.postToPid(pid)
      up.postToPid(pid)
      return true
    }

    private var canReadClipboard: Bool {
      // Never put up a clipboard-read prompt in front of the destination.
      if #available(macOS 15.4, *) { return board.accessBehavior == .alwaysAllow }
      return true
    }

    private func snapshot() -> [NSPasteboardItem]? {
      let formats = ClipboardSnapshot.readable(allowRead: canReadClipboard) {
        board.pasteboardItems?.map { item in item.types.map { ($0, item.data(forType: $0)) } }
      }
      return formats?.map { item in
        let saved = NSPasteboardItem()
        for (type, data) in item { saved.setData(data, forType: type) }
        return saved
      }
    }

    func restoreClipboard() {
      guard let previous, writtenCount == nil || writtenCount == board.changeCount else { return }
      let cleared = board.clearContents()
      if !previous.isEmpty, board.changeCount == cleared { board.writeObjects(previous) }
    }

    func finishPasteRestore(_ text: String) -> Bool {
      guard let savedPrevious = previous, let expectedCount = writtenCount else { return false }
      self.previous = nil
      let pasteboard = board
      // Delay clipboard restore briefly so asynchronous editors finish reading the pasteboard
      // without delaying panel dismissal.
      Task { @MainActor in
        try? await Task.sleep(for: PasteboardMarker.pasteRestoreDelay)
        guard pasteboard.changeCount == expectedCount,
          pasteboard.string(forType: .string) == text,
          pasteboard.changeCount == expectedCount
        else { return }
        let cleared = pasteboard.clearContents()
        if !savedPrevious.isEmpty, pasteboard.changeCount == cleared {
          pasteboard.writeObjects(savedPrevious)
        }
      }
      return true
    }
  }

  /// A nonactivating panel leaves the destination app and its insertion point alone.
  @MainActor
  enum CapturePanel {
    private static let panel: NSPanel = {
      let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
      panel.colorSpace = .sRGB
      panel.displaysWhenScreenProfileChanges = false
      panel.hidesOnDeactivate = false
      panel.becomesKeyOnlyIfNeeded = true
      panel.isOpaque = false
      panel.backgroundColor = MacTheme.clear
      panel.hasShadow = true
      panel.level = .floating
      panel.collectionBehavior = [
        .canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle,
      ]
      return panel
    }()
    private static var dismiss: Task<Void, Never>?
    private static var currentStyle = MacPanelStyle.defaultStyle
    private static var currentMetrics: MacScreenMetrics?
    private static weak var activeRecorder: Recorder?

    private static func metrics(for screen: NSScreen) -> MacScreenMetrics {
      let frame = screen.frame
      let visible = screen.visibleFrame
      let safeTop = Double(screen.safeAreaInsets.top)
      let notchW = MacScreenMetrics.notchWidth(
        screenWidth: Double(frame.width),
        auxLeftWidth: Double(screen.auxiliaryTopLeftArea?.width ?? 0),
        auxRightWidth: Double(screen.auxiliaryTopRightArea?.width ?? 0),
        safeTopInset: safeTop)
      return MacScreenMetrics(
        screenFrame: MacRect(
          x: Double(frame.origin.x), y: Double(frame.origin.y),
          width: Double(frame.width), height: Double(frame.height)),
        visibleFrame: MacRect(
          x: Double(visible.origin.x), y: Double(visible.origin.y),
          width: Double(visible.width), height: Double(visible.height)),
        safeTopInset: safeTop,
        notchWidth: notchW)
    }

    static func show(_ recorder: Recorder, on target: NSScreen?) {
      dismiss?.cancel()
      dismiss = nil
      let pointer = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
      guard let screen = target ?? pointer ?? NSScreen.main, let session = recorder.flow.id
      else { return }
      let style = MacAccess.panelStyle
      let screenMetrics = metrics(for: screen)
      let usesNotch = MacPanelGeometry.usesHardwareNotch(style: style, metrics: screenMetrics)
      let width = CGFloat(MacPanelGeometry.panelWidth(for: style, metrics: screenMetrics))
      panel.colorSpace = .sRGB
      panel.level =
        usesNotch
        ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1) : .floating
      currentStyle = style
      currentMetrics = screenMetrics
      activeRecorder = recorder
      let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      // A zero-duration animator write replaces any fade still in flight, so it cannot land
      // on the new strip afterwards.
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0
        panel.animator().alphaValue = reduceMotion ? 1 : 0
      }
      panel.alphaValue = reduceMotion ? 1 : 0
      (panel.contentView as? CaptureStripView)?.detach()
      // The strip measures itself without resizing; the old strip stays put until replaced.
      let strip = CaptureStripView(
        recorder: recorder, session: session, width: width, style: style, metrics: screenMetrics)
      panel.contentView = strip
      let initialHeight = strip.preferredHeight
      let rect = MacPanelGeometry.initialFrame(
        style: style, metrics: screenMetrics, height: Double(initialHeight))
      panel.setFrame(
        NSRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height), display: true)
      panel.invalidateShadow()
      panel.orderFrontRegardless()
      if !reduceMotion {
        NSAnimationContext.runAnimationGroup { ctx in
          ctx.duration = 0.14
          ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
          panel.animator().alphaValue = 1
        }
      }
    }

    static func resize(height: CGFloat) {
      let rounded = ceil(height)
      guard rounded > 0, panel.frame.height != rounded else { return }
      if let metrics = currentMetrics {
        let current = MacRect(
          x: Double(panel.frame.origin.x), y: Double(panel.frame.origin.y),
          width: Double(panel.frame.width), height: Double(panel.frame.height))
        let next = MacPanelGeometry.resizedFrame(
          current: current, newHeight: Double(rounded), style: currentStyle, metrics: metrics)
        panel.setFrame(
          NSRect(x: next.x, y: next.y, width: next.width, height: next.height), display: true)
      } else {
        var frame = panel.frame
        frame.size.height = rounded
        panel.setFrame(frame, display: true)
      }
      panel.invalidateShadow()
    }

    static func finish(immediately: Bool = false) {
      dismiss?.cancel()
      dismiss = nil
      if immediately {
        // A zero-duration animator write replaces any fade still in flight.
        NSAnimationContext.runAnimationGroup { ctx in
          ctx.duration = 0
          panel.animator().alphaValue = 1
        }
        (panel.contentView as? CaptureStripView)?.detach()
        panel.orderOut(nil)
        panel.contentView = nil
        panel.alphaValue = 1
        activeRecorder?.clearCursorSwap()
        activeRecorder = nil
        MacMemory.relievePressure()
        return
      }
      dismiss = Task {
        do { try await Task.sleep(for: .seconds(4)) } catch { return }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
          NSAnimationContext.runAnimationGroup(
            { ctx in
              ctx.duration = 0.18
              ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
              panel.animator().alphaValue = 0
            }, completionHandler: nil)
          do { try await Task.sleep(for: .milliseconds(190)) } catch { return }
          // A new `show()` cancels this task, so it never orders out a freshly shown panel.
          guard !Task.isCancelled else { return }
        }
        panel.orderOut(nil)
        (panel.contentView as? CaptureStripView)?.detach()
        panel.contentView = nil
        panel.alphaValue = 1
        activeRecorder?.clearCursorSwap()
        activeRecorder = nil
        MacMemory.relievePressure()
      }
    }
  }

  /// Pure AppKit floating dictation strip (zero SwiftUI / AttributeGraph): adaptive Liquid Glass
  /// (or a black hardware-notch extension), a monochrome songbird and a neutral waveform.
  @MainActor
  private final class CaptureStripView: NSView {
    private enum Layout { case panel, capsule, notch }

    private let recorder: Recorder
    private let session: UUID
    private let stripWidth: CGFloat
    private let style: MacPanelStyle
    private let metrics: MacScreenMetrics
    private let usesHardwareNotch: Bool
    private let layoutKind: Layout
    private var stateToken: UUID?
    private var waveformToken: UUID?

    // Geometry
    private let horizontalPadding: CGFloat
    private let topPadding: CGFloat
    private let bottomPadding: CGFloat
    private var cornerRadius: CGFloat
    private var contentWidth: CGFloat { max(0, stripWidth - horizontalPadding * 2) }
    private var notchRowHeight: CGFloat { max(34, CGFloat(metrics.safeTopInset)) }

    // Surface
    private var surfaceView = NSView()
    /// `NSGlassEffectView` on macOS 26+, kept untyped so the stored property needs no availability.
    private var glassView: NSView?
    private var effectView: NSVisualEffectView?
    private let innerView = NSView()

    // Content
    private let stack = NSStackView()
    private let previewContainer = NSView()
    private let previewLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 14, weight: .medium), wrapping: true)
    private let divider = NSView()
    private let waveform = MacWaveformView()
    private let songbird = MacSongbirdGlyphView()
    private let songbirdBadge = NSView()
    private let recordingDot = NSView()
    private let statusLabel: NSTextField
    private let compactStatusLabel = makeMacLabel(
      "", font: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold))
    private let timerLabel = makeMacLabel(
      "", font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
    private let badgeContainer = NSView()
    private let badgeLabel = makeMacLabel("", font: .systemFont(ofSize: 10.5, weight: .semibold))
    private let modelLabel = makeMacLabel("", font: .systemFont(ofSize: 11.5))
    private var translateButton: MacClickButton?
    private var translateWidthConstraint: NSLayoutConstraint?
    private var swapButton: MacClickButton?
    private var swapWidthConstraint: NSLayoutConstraint?
    private var finishButton: MacClickButton?
    private var cancelButton: MacClickButton?
    private let translationTarget: TranslationTarget?
    /// False until every subview exists, so an early appearance change never touches them.
    private var isConfigured = false
    private var previewHeightConstraint: NSLayoutConstraint?

    init(
      recorder: Recorder, session: UUID, width: CGFloat, style: MacPanelStyle,
      metrics: MacScreenMetrics
    ) {
      self.recorder = recorder
      self.session = session
      self.stripWidth = width
      self.style = style
      self.metrics = metrics
      self.translationTarget = recorder.options.macTranslationTarget(hasKey: Vault.contains)
      let notch = MacPanelGeometry.usesHardwareNotch(style: style, metrics: metrics)
      self.usesHardwareNotch = notch
      let kind: Layout = notch ? .notch : (style == .bottomCapsule ? .capsule : .panel)
      self.layoutKind = kind
      switch kind {
      case .panel:
        horizontalPadding = 14
        topPadding = 11
        bottomPadding = 11
        cornerRadius = 20
      case .capsule:
        horizontalPadding = 12
        topPadding = 7
        bottomPadding = 7
        cornerRadius = 22
      case .notch:
        horizontalPadding = 14
        topPadding = 0
        bottomPadding = 10
        cornerRadius = 18
      }
      switch kind {
      case .capsule:
        statusLabel = makeMacLabel("", font: .systemFont(ofSize: 13, weight: .medium))
      case .panel:
        statusLabel = makeMacLabel(
          "", font: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold), wrapping: true)
      case .notch:
        statusLabel = makeMacLabel(
          "", font: .systemFont(ofSize: 12.5, weight: .medium), wrapping: true)
      }
      super.init(frame: NSRect(x: 0, y: 0, width: width, height: 56))
      setupViews()
      // Only after setup: setting the appearance fires `viewDidChangeEffectiveAppearance()`.
      if usesHardwareNotch { appearance = NSAppearance(named: .darkAqua) }
      applyColors()
      stateToken = recorder.addStateObserver { [weak self] in self?.refresh() }
      waveformToken = recorder.addWaveformObserver { [weak self] in self?.refreshWaveform() }
      // `CapturePanel.show()` sizes the panel once this strip is installed; resizing here
      // would move whichever strip is still onscreen.
      refresh(resizeWindow: false)
      refreshWaveform()
    }

    private func setupViews() {
      setupSurface()
      setupSharedViews()
      switch layoutKind {
      case .panel: setupPanelLayout()
      case .capsule: setupCapsuleLayout()
      case .notch: setupNotchLayout()
      }
      isConfigured = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func detach() {
      if let stateToken { recorder.removeStateObserver(stateToken) }
      if let waveformToken { recorder.removeWaveformObserver(waveformToken) }
      stateToken = nil
      waveformToken = nil
    }

    deinit {
      let st = stateToken
      let wt = waveformToken
      let rec = recorder
      if st != nil || wt != nil {
        Task { @MainActor in
          if let st { rec.removeStateObserver(st) }
          if let wt { rec.removeWaveformObserver(wt) }
        }
      }
    }

    // MARK: Surface

    private func setupSurface() {
      wantsLayer = true
      innerView.translatesAutoresizingMaskIntoConstraints = false
      if usesHardwareNotch {
        // Black extension of the camera housing: flush top edge, rounded bottom corners only.
        // An unflipped NSView's layer is not geometry-flipped, so minY is the bottom edge.
        let notch = NSView()
        notch.wantsLayer = true
        notch.layer?.backgroundColor = MacTheme.notchFillCG
        notch.layer?.borderColor = MacTheme.notchBorderCG
        notch.layer?.borderWidth = 0.5
        notch.layer?.cornerRadius = cornerRadius
        notch.layer?.cornerCurve = .continuous
        notch.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        notch.layer?.masksToBounds = true
        notch.addSubview(innerView)
        pin(innerView, to: notch)
        surfaceView = notch
      } else if #available(macOS 26.0, *) {
        let glass = NSGlassEffectView()
        glass.style = .regular
        glass.cornerRadius = cornerRadius
        // Content goes in `contentView`; NSGlassEffectView doesn't order arbitrary subviews.
        glass.contentView = innerView
        pin(innerView, to: glass)
        glassView = glass
        surfaceView = glass
      } else {
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = cornerRadius
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.5
        effect.addSubview(innerView)
        pin(innerView, to: effect)
        effectView = effect
        surfaceView = effect
      }
      surfaceView.translatesAutoresizingMaskIntoConstraints = false
      addSubview(surfaceView)
      pin(surfaceView, to: self)

      stack.orientation = .vertical
      stack.alignment = .leading
      stack.translatesAutoresizingMaskIntoConstraints = false
      innerView.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: innerView.leadingAnchor, constant: horizontalPadding),
        stack.trailingAnchor.constraint(
          equalTo: innerView.trailingAnchor, constant: -horizontalPadding),
        stack.topAnchor.constraint(equalTo: innerView.topAnchor, constant: topPadding),
        stack.bottomAnchor.constraint(equalTo: innerView.bottomAnchor, constant: -bottomPadding),
      ])
    }

    private func pin(_ view: NSView, to container: NSView) {
      NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        view.topAnchor.constraint(equalTo: container.topAnchor),
        view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      ])
    }

    private func setCornerRadius(_ radius: CGFloat) {
      guard radius != cornerRadius else { return }
      cornerRadius = radius
      if #available(macOS 26.0, *), let glass = glassView as? NSGlassEffectView {
        glass.cornerRadius = radius
      }
      effectView?.layer?.cornerRadius = radius
    }

    // MARK: Shared views

    private func setupSharedViews() {
      // Live preview clips to three lines and anchors the newest text at the bottom.
      previewContainer.translatesAutoresizingMaskIntoConstraints = false
      previewContainer.wantsLayer = true
      previewContainer.layer?.masksToBounds = true
      previewLabel.setAccessibilityIdentifier("livePreview")
      if layoutKind != .panel { previewLabel.font = .systemFont(ofSize: 13, weight: .medium) }
      previewLabel.preferredMaxLayoutWidth = contentWidth
      previewContainer.addSubview(previewLabel)
      let previewHeight = previewContainer.heightAnchor.constraint(equalToConstant: 18)
      previewHeightConstraint = previewHeight
      NSLayoutConstraint.activate([
        previewLabel.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
        previewLabel.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
        previewLabel.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),
        previewHeight,
        previewContainer.widthAnchor.constraint(equalToConstant: contentWidth),
      ])

      divider.wantsLayer = true
      divider.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        divider.heightAnchor.constraint(equalToConstant: 1),
        divider.widthAnchor.constraint(equalToConstant: contentWidth),
      ])

      waveform.translatesAutoresizingMaskIntoConstraints = false
      songbird.translatesAutoresizingMaskIntoConstraints = false
      songbird.forceDark = usesHardwareNotch

      recordingDot.wantsLayer = true
      recordingDot.layer?.cornerRadius = 3
      recordingDot.translatesAutoresizingMaskIntoConstraints = false
      recordingDot.setAccessibilityElement(false)
      NSLayoutConstraint.activate([
        recordingDot.widthAnchor.constraint(equalToConstant: 6),
        recordingDot.heightAnchor.constraint(equalToConstant: 6),
      ])

      for label in [compactStatusLabel, timerLabel, modelLabel, badgeLabel] {
        label.maximumNumberOfLines = 1
      }
      compactStatusLabel.lineBreakMode = .byTruncatingTail
      timerLabel.setContentHuggingPriority(.required, for: .horizontal)
      timerLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
      modelLabel.lineBreakMode = .byTruncatingMiddle
      badgeLabel.lineBreakMode = .byTruncatingTail

      let finishSize: CGFloat
      let cancelSize: CGFloat
      switch layoutKind {
      case .panel: (finishSize, cancelSize) = (28, 24)
      case .capsule: (finishSize, cancelSize) = (26, 22)
      case .notch: (finishSize, cancelSize) = (24, 20)
      }
      let forced = usesHardwareNotch
      if let target = translationTarget {
        let fontSize: CGFloat = layoutKind == .notch ? 10.5 : 11.5
        let hPad: CGFloat = layoutKind == .notch ? 6 : 8
        let button = MacClickButton(
          title: target.compactLabel,
          font: .systemFont(ofSize: fontSize, weight: .semibold),
          textColor: { dark, _ in MacTheme.hudTranslateForeground(dark: dark || forced) },
          fill: { dark, active in MacTheme.hudTranslateTintFillCG(dark: dark || forced, active: active) },
          cornerRadius: finishSize / 2,
          horizontalPadding: hPad,
          verticalPadding: 0,
          useAutoLayout: true,
          onClick: { [weak self] in self?.translatePressed() })
        button.toolTip = "Finish and translate to \(target.name)"
        button.accessibilityText = "Finish and translate to \(target.name)"
        let widthConstraint = button.widthAnchor.constraint(
          equalToConstant: ceil(button.measuredSize().width))
        translateWidthConstraint = widthConstraint
        NSLayoutConstraint.activate([
          widthConstraint,
          button.heightAnchor.constraint(equalToConstant: finishSize),
        ])
        self.translateButton = button
      }

      let swapHeight: CGFloat = layoutKind == .notch ? 22 : 24
      let swapBtn = MacClickButton(
        title: "Original",
        font: .systemFont(ofSize: 11.5, weight: .semibold),
        textColor: { dark, _ in MacTheme.hudTranslateForeground(dark: dark || forced) },
        fill: { dark, active in MacTheme.hudTranslateTintFillCG(dark: dark || forced, active: active) },
        cornerRadius: swapHeight / 2,
        horizontalPadding: 9,
        verticalPadding: 0,
        useAutoLayout: true,
        onClick: { [weak self] in self?.swapPressed() })
      swapBtn.toolTip = "Swap translation and original"
      swapBtn.isHidden = true
      let swapWidth = swapBtn.widthAnchor.constraint(
        equalToConstant: ceil(swapBtn.measuredSize().width))
      swapWidthConstraint = swapWidth
      NSLayoutConstraint.activate([
        swapWidth,
        swapBtn.heightAnchor.constraint(equalToConstant: swapHeight),
      ])
      self.swapButton = swapBtn

      let stopSize = round(finishSize * 0.4)
      // Pre-render both appearances once so hover never redraws glyph bitmaps.
      let stopLight = MacAssets.glyphStopSquareCG(
        size: stopSize, color: MacTheme.hudRecordingDotCG(dark: false))
      let stopDark = MacAssets.glyphStopSquareCG(
        size: stopSize, color: MacTheme.hudRecordingDotCG(dark: true))
      let finishButton = MacClickButton(
        fill: { dark, active in MacTheme.hudStopTintFillCG(dark: dark || forced, active: active) },
        cornerRadius: finishSize / 2,
        iconPointSize: stopSize,
        iconResolver: { dark in dark || forced ? stopDark : stopLight },
        useAutoLayout: true,
        onClick: { [weak self] in self?.finishPressed() })
      finishButton.toolTip = "Finish dictation"
      finishButton.accessibilityText = "Finish dictation"
      NSLayoutConstraint.activate([
        finishButton.widthAnchor.constraint(equalToConstant: finishSize),
        finishButton.heightAnchor.constraint(equalToConstant: finishSize),
      ])
      self.finishButton = finishButton

      let xLight = MacAssets.glyphCircleXCG(
        size: cancelSize, fill: MacTheme.hudControlFillCG(dark: false, active: false),
        stroke: MacTheme.hudSecondaryCG(dark: false))
      let xDark = MacAssets.glyphCircleXCG(
        size: cancelSize, fill: MacTheme.hudControlFillCG(dark: true, active: false),
        stroke: MacTheme.hudSecondaryCG(dark: true))
      let cancelButton = MacClickButton(
        fill: { dark, active in
          active ? MacTheme.hudControlFillCG(dark: dark || forced, active: false) : MacTheme.clearCG
        },
        cornerRadius: cancelSize / 2,
        iconPointSize: cancelSize,
        iconResolver: { dark in dark || forced ? xDark : xLight },
        useAutoLayout: true,
        onClick: { [weak self] in self?.cancelPressed() })
      cancelButton.toolTip = "Cancel recording"
      cancelButton.accessibilityText = "Cancel recording"
      NSLayoutConstraint.activate([
        cancelButton.widthAnchor.constraint(equalToConstant: cancelSize),
        cancelButton.heightAnchor.constraint(equalToConstant: cancelSize),
      ])
      self.cancelButton = cancelButton
    }

    private func horizontalRow(spacing: CGFloat) -> NSStackView {
      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .centerY
      row.distribution = .fill
      row.spacing = spacing
      row.translatesAutoresizingMaskIntoConstraints = false
      return row
    }

    // MARK: A. Panel (bottom panel, top center, notch on displays without one)

    private func setupPanelLayout() {
      stack.spacing = 8

      waveform.heightAnchor.constraint(equalToConstant: 20).isActive = true
      waveform.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

      songbirdBadge.wantsLayer = true
      songbirdBadge.layer?.cornerRadius = 15
      songbirdBadge.translatesAutoresizingMaskIntoConstraints = false
      songbirdBadge.addSubview(songbird)
      songbirdBadge.addSubview(recordingDot)
      NSLayoutConstraint.activate([
        songbirdBadge.widthAnchor.constraint(equalToConstant: 30),
        songbirdBadge.heightAnchor.constraint(equalToConstant: 30),
        songbird.widthAnchor.constraint(equalToConstant: 18),
        songbird.heightAnchor.constraint(equalToConstant: 18),
        songbird.centerXAnchor.constraint(equalTo: songbirdBadge.centerXAnchor),
        songbird.centerYAnchor.constraint(equalTo: songbirdBadge.centerYAnchor),
        recordingDot.topAnchor.constraint(equalTo: songbirdBadge.topAnchor, constant: 2),
        recordingDot.trailingAnchor.constraint(equalTo: songbirdBadge.trailingAnchor, constant: -2),
      ])

      statusLabel.maximumNumberOfLines = 2
      statusLabel.lineBreakMode = .byWordWrapping

      badgeContainer.wantsLayer = true
      badgeContainer.layer?.cornerRadius = 8
      badgeContainer.translatesAutoresizingMaskIntoConstraints = false
      badgeContainer.addSubview(badgeLabel)
      NSLayoutConstraint.activate([
        badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 7),
        badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -7),
        badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 2),
        badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -2),
      ])
      badgeContainer.setContentHuggingPriority(.required, for: .horizontal)
      badgeContainer.setContentCompressionResistancePriority(.required, for: .horizontal)

      let titleRow = horizontalRow(spacing: 8)
      titleRow.addArrangedSubview(statusLabel)
      titleRow.addArrangedSubview(badgeContainer)

      let textStack = NSStackView()
      textStack.orientation = .vertical
      textStack.alignment = .leading
      textStack.spacing = 2
      textStack.translatesAutoresizingMaskIntoConstraints = false
      textStack.addArrangedSubview(titleRow)
      textStack.addArrangedSubview(modelLabel)
      textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

      let controlRow = horizontalRow(spacing: 10)
      controlRow.addArrangedSubview(songbirdBadge)
      controlRow.addArrangedSubview(textStack)
      if let swapButton {
        controlRow.addArrangedSubview(swapButton)
      }
      if let translateButton {
        controlRow.addArrangedSubview(translateButton)
        controlRow.setCustomSpacing(6, after: translateButton)
      }
      if let finishButton, let cancelButton {
        controlRow.addArrangedSubview(finishButton)
        controlRow.addArrangedSubview(cancelButton)
        controlRow.setCustomSpacing(6, after: finishButton)
      }
      controlRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

      // The control row stays put at the anchored edge; live text grows away from it.
      let sections: [NSView] =
        style.anchorsAtTop
        ? [controlRow, waveform, divider, previewContainer]
        : [previewContainer, divider, waveform, controlRow]
      for section in sections { stack.addArrangedSubview(section) }
    }

    // MARK: B. Capsule (bottom pill)

    private func setupCapsuleLayout() {
      stack.spacing = 7

      waveform.heightScale = style.waveformLevel
      waveform.heightAnchor.constraint(equalToConstant: MacPanelStyle.capsuleWaveformHeight)
        .isActive = true
      waveform.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
      waveform.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

      statusLabel.maximumNumberOfLines = 1
      statusLabel.lineBreakMode = .byTruncatingTail
      statusLabel.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
      statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

      NSLayoutConstraint.activate([
        songbird.widthAnchor.constraint(equalToConstant: 18),
        songbird.heightAnchor.constraint(equalToConstant: 18),
      ])

      let capsuleRow = horizontalRow(spacing: 8)
      capsuleRow.addArrangedSubview(songbird)
      capsuleRow.addArrangedSubview(recordingDot)
      capsuleRow.addArrangedSubview(waveform)
      capsuleRow.addArrangedSubview(timerLabel)
      capsuleRow.addArrangedSubview(statusLabel)
      if let swapButton {
        capsuleRow.addArrangedSubview(swapButton)
      }
      if let translateButton {
        capsuleRow.addArrangedSubview(translateButton)
        capsuleRow.setCustomSpacing(6, after: translateButton)
      }
      if let finishButton, let cancelButton {
        capsuleRow.addArrangedSubview(finishButton)
        capsuleRow.addArrangedSubview(cancelButton)
        capsuleRow.setCustomSpacing(6, after: finishButton)
      }
      capsuleRow.setCustomSpacing(5, after: songbird)
      capsuleRow.setCustomSpacing(10, after: recordingDot)
      NSLayoutConstraint.activate([
        capsuleRow.heightAnchor.constraint(equalToConstant: 30),
        capsuleRow.widthAnchor.constraint(equalToConstant: contentWidth),
      ])

      // Only live text grows the pill, upward from the stationary row.
      stack.addArrangedSubview(previewContainer)
      stack.addArrangedSubview(divider)
      stack.addArrangedSubview(capsuleRow)
    }

    // MARK: C. Hardware notch

    private func setupNotchLayout() {
      stack.spacing = 6
      let wingWidth = CGFloat(
        MacPanelGeometry.wingWidth(
          totalWidth: Double(stripWidth), notchWidth: metrics.notchWidth,
          horizontalInset: Double(horizontalPadding)))

      NSLayoutConstraint.activate([
        songbird.widthAnchor.constraint(equalToConstant: 16),
        songbird.heightAnchor.constraint(equalToConstant: 16),
      ])
      compactStatusLabel.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
      compactStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

      let leftWing = horizontalRow(spacing: 6)
      leftWing.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 8)
      leftWing.addArrangedSubview(songbird)
      leftWing.addArrangedSubview(recordingDot)
      leftWing.addArrangedSubview(compactStatusLabel)
      leftWing.setCustomSpacing(5, after: songbird)

      // Physical camera housing: transparent clearance, nothing drawn under it.
      let notchSpacer = NSView()
      notchSpacer.translatesAutoresizingMaskIntoConstraints = false

      let flexSpacer = NSView()
      flexSpacer.translatesAutoresizingMaskIntoConstraints = false
      flexSpacer.setContentHuggingPriority(NSLayoutConstraint.Priority(2), for: .horizontal)
      flexSpacer.setContentCompressionResistancePriority(
        NSLayoutConstraint.Priority(1), for: .horizontal)
      waveform.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
      waveform.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      NSLayoutConstraint.activate([
        waveform.heightAnchor.constraint(equalToConstant: 16),
        waveform.widthAnchor.constraint(lessThanOrEqualToConstant: 96),
      ])

      let rightWing = horizontalRow(spacing: 6)
      rightWing.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 0)
      rightWing.addArrangedSubview(flexSpacer)
      rightWing.addArrangedSubview(waveform)
      if let translateButton {
        rightWing.addArrangedSubview(translateButton)
      }
      if let finishButton, let cancelButton {
        rightWing.addArrangedSubview(finishButton)
        rightWing.addArrangedSubview(cancelButton)
      }
      rightWing.setCustomSpacing(0, after: flexSpacer)

      let wingRow = horizontalRow(spacing: 0)
      wingRow.addArrangedSubview(leftWing)
      wingRow.addArrangedSubview(notchSpacer)
      wingRow.addArrangedSubview(rightWing)
      NSLayoutConstraint.activate([
        leftWing.widthAnchor.constraint(equalToConstant: wingWidth),
        leftWing.heightAnchor.constraint(equalToConstant: notchRowHeight),
        notchSpacer.widthAnchor.constraint(equalToConstant: CGFloat(metrics.notchWidth)),
        notchSpacer.heightAnchor.constraint(equalToConstant: notchRowHeight),
        rightWing.widthAnchor.constraint(equalToConstant: wingWidth),
        rightWing.heightAnchor.constraint(equalToConstant: notchRowHeight),
        wingRow.heightAnchor.constraint(equalToConstant: notchRowHeight),
      ])

      // Below-notch drawer: live text, or the completion message + optional swap pill once dictation ends.
      statusLabel.maximumNumberOfLines = 3
      statusLabel.lineBreakMode = .byWordWrapping
      statusLabel.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
      statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

      let notchResultRow = horizontalRow(spacing: 8)
      notchResultRow.addArrangedSubview(statusLabel)
      if let swapButton { notchResultRow.addArrangedSubview(swapButton) }
      notchResultRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

      stack.addArrangedSubview(wingRow)
      stack.addArrangedSubview(divider)
      stack.addArrangedSubview(previewContainer)
      stack.addArrangedSubview(notchResultRow)
    }

    // MARK: Appearance

    private var darkSurface: Bool {
      usesHardwareNotch || MacTheme.isDark(effectiveAppearance)
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      guard isConfigured else { return }
      applyColors()
    }

    private func applyColors() {
      let dark = darkSurface
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      previewLabel.textColor = MacTheme.hudPrimary(dark: dark)
      statusLabel.textColor = MacTheme.hudPrimary(dark: dark)
      compactStatusLabel.textColor = MacTheme.hudPrimary(dark: true)
      timerLabel.textColor = MacTheme.hudSecondary(dark: dark)
      modelLabel.textColor = MacTheme.hudSecondary(dark: dark)
      badgeLabel.textColor = MacTheme.hudSecondary(dark: dark)
      badgeContainer.layer?.backgroundColor = MacTheme.hudControlFillCG(dark: dark, active: false)
      songbirdBadge.layer?.backgroundColor = MacTheme.hudControlFillCG(dark: dark, active: false)
      divider.layer?.backgroundColor = MacTheme.separatorCG(dark: dark)
      recordingDot.layer?.backgroundColor = MacTheme.hudRecordingDotCG(dark: dark)
      waveform.barColor = MacTheme.hudWaveformCG(dark: dark)
      songbird.forceDark = usesHardwareNotch
      songbird.needsDisplay = true
      effectView?.layer?.borderColor = MacTheme.windowBorderCG(dark: dark)
      if usesHardwareNotch {
        surfaceView.layer?.backgroundColor = MacTheme.notchFillCG
        surfaceView.layer?.borderColor = MacTheme.notchBorderCG
      }
      CATransaction.commit()
      translateButton?.updateVisuals()
      swapButton?.updateVisuals()
      finishButton?.updateVisuals()
      cancelButton?.updateVisuals()
    }

    // MARK: State

    private var phase: Flow.Phase {
      recorder.flow.id == session ? recorder.flow.phase : .idle
    }

    var preferredHeight: CGFloat {
      layoutSubtreeIfNeeded()
      let fitted = ceil(stack.fittingSize.height + topPadding + bottomPadding)
      let minimum: CGFloat =
        switch layoutKind {
        case .panel: 44
        case .capsule: 44
        case .notch: notchRowHeight + bottomPadding
        }
      return max(minimum, fitted)
    }

    private func refreshWaveform() {
      if phase == .recording {
        waveform.history = recorder.microphoneHistory
      }
    }

    private static func clock(_ seconds: Int) -> String {
      let s = max(0, seconds)
      return "\(s / 60):" + (s % 60 < 10 ? "0" : "") + "\(s % 60)"
    }

    private func refresh(resizeWindow: Bool = true) {
      let currentPhase = phase
      let recording = currentPhase == .recording
      let result = recorder.shortcutResult
      let livePreview = recorder.flow.livePreview(
        route: recorder.options.route, text: recorder.text, draft: recorder.draft)
      let preview =
        currentPhase == .translating && livePreview.isEmpty && !recorder.original.isEmpty
        ? String(recorder.original.suffix(256))
        : livePreview
      let showPreview = currentPhase != .idle && !preview.isEmpty
      previewContainer.isHidden = !showPreview
      previewLabel.alphaValue = currentPhase == .translating ? 0.5 : 1.0
      if showPreview {
        previewLabel.stringValue = preview
        let font = previewLabel.font ?? NSFont.systemFont(ofSize: 14, weight: .medium)
        let measured = (preview as NSString).boundingRect(
          with: NSSize(width: contentWidth, height: 1000),
          options: [.usesLineFragmentOrigin, .usesFontLeading],
          attributes: [.font: font]
        ).height
        let line = ceil(font.ascender - font.descender + font.leading)
        previewHeightConstraint?.constant = min(line * 3 + 2, max(line, ceil(measured + 2)))
      }
      recordingDot.isHidden = !recording
      let showsFinish = recording
      let showsTranslate = recording && translateButton != nil
      let showsCancel = currentPhase != .idle && recorder.flow.canCancel
      let swapTitle = currentPhase == .idle ? recorder.cursorSwapTitle : nil
      translateButton?.isHidden = !showsTranslate
      finishButton?.isHidden = !showsFinish
      cancelButton?.isHidden = !showsCancel
      if let swapButton {
        swapButton.isHidden = swapTitle == nil
        swapButton.isEnabled = !recorder.swappingCursor
        if let swapTitle {
          if swapButton.title != swapTitle {
            swapButton.title = swapTitle
            swapWidthConstraint?.constant = ceil(swapButton.measuredSize().width)
          }
          swapButton.accessibilityText = "Switch to \(swapTitle)"
        }
      }

      let translatingStatus: String =
        if let target = recorder.activeTranslationTarget {
          "Translating to \(target.name)…"
        } else {
          "Translating…"
        }

      let statusText: String =
        switch currentPhase {
        case .preparing: "Connecting…"
        case .recording: "Listening · " + Self.clock(recorder.seconds)
        case .finishing: "Finishing…"
        case .translating: translatingStatus
        case .delivering: "Inserting…"
        case .idle: result
        }

      switch layoutKind {
      case .panel:
        divider.isHidden = !showPreview
        waveform.isHidden = !recording
        statusLabel.stringValue = statusText
        badgeContainer.isHidden = currentPhase == .idle
        modelLabel.isHidden = currentPhase == .idle
        if currentPhase != .idle {
          badgeLabel.stringValue = recorder.options.route.dictationTitle
          modelLabel.stringValue = recorder.options.modelTitle
        }
        var available = contentWidth - 30 - 10
        if showsTranslate, let tw = translateWidthConstraint?.constant { available -= tw + 6 }
        if swapTitle != nil, let sw = swapWidthConstraint?.constant { available -= sw + 10 }
        if showsFinish { available -= 28 + 6 }
        if showsCancel { available -= 24 + 10 }
        if !badgeContainer.isHidden { available -= badgeContainer.fittingSize.width + 8 }
        statusLabel.preferredMaxLayoutWidth = max(60, available)
      case .capsule:
        divider.isHidden = !showPreview
        waveform.isHidden = !recording
        timerLabel.isHidden = !recording
        statusLabel.isHidden = recording
        timerLabel.stringValue = Self.clock(recorder.seconds)
        statusLabel.stringValue = recording ? "" : statusText
        setCornerRadius(showPreview ? 18 : 22)
      case .notch:
        waveform.isHidden = !recording
        let succeeded =
          result.isEmpty || result.hasPrefix("Inserted") || result.hasPrefix("Copied")
          || result.hasPrefix("Translated") || result.hasPrefix("Restored")
        compactStatusLabel.stringValue =
          switch currentPhase {
          case .preparing: "Connecting…"
          case .recording: Self.clock(recorder.seconds)
          case .finishing: "Finishing…"
          case .translating: "Translating…"
          case .delivering: "Inserting…"
          case .idle: succeeded ? "Done" : ""
          }
        let showResult = currentPhase == .idle && !result.isEmpty
        statusLabel.isHidden = !showResult
        statusLabel.superview?.isHidden = !(showResult || swapTitle != nil)
        let sw = swapTitle != nil ? (swapWidthConstraint?.constant ?? 0) + 8 : 0
        statusLabel.preferredMaxLayoutWidth = max(60, contentWidth - sw)
        if showResult {
          statusLabel.stringValue = result
        }
        divider.isHidden = !(showPreview || showResult || swapTitle != nil)
      }

      if resizeWindow { CapturePanel.resize(height: preferredHeight) }
    }

    @objc private func translatePressed() {
      recorder.stop(translate: true)
    }

    @objc private func swapPressed() {
      recorder.swapCursorTranslation()
    }

    @objc private func finishPressed() {
      recorder.stop()
    }

    @objc private func cancelPressed() {
      recorder.cancel()
    }
  }
#endif
