#if os(macOS)
  import AppKit
  import AudioToolbox
  import Carbon
  import CoreAudio
  import IOKit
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
    case mouse4 = "Mouse Button 4"
    case mouse5 = "Mouse Button 5"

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
    var mouseButtonNumber: Int? {
      switch self {
      case .mouse4: 3
      case .mouse5: 4
      default: nil
      }
    }
    var keycapLabel: String {
      switch self {
      case .command: "Right ⌘"
      case .option: "Right ⌥"
      case .control: "Right ⌃"
      case .shift: "Right ⇧"
      case .fn: "Fn"
      case .space: "⌃⌥Space"
      case .optionSpace: "⌥Space"
      case .f13: "F13"
      case .f14: "F14"
      case .f15: "F15"
      case .mouse4: "Mouse 4"
      case .mouse5: "Mouse 5"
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
    private static var doubleTap = DoubleTapDetector()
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
    static var alwaysShowMiniCapsule: Bool {
      UserDefaults.standard.bool(forKey: MacPanelStyle.alwaysShowMiniKey)
    }
    static var clickMenuBarToRecord: Bool {
      UserDefaults.standard.bool(forKey: MacPanelStyle.clickMenuBarToRecordKey)
    }
    static let mediaDuckingKey = "mediaDuckingMode"
    static var mediaDuckingMode: MediaDuckingMode {
      MediaDuckingMode(rawValue: UserDefaults.standard.string(forKey: mediaDuckingKey) ?? "")
        ?? .off
    }
    static var selectedTextCommands: Bool {
      UserDefaults.standard.bool(forKey: SelectedTextCommand.preferenceKey)
    }
    static var isLidClosed: Bool {
      let service = IOServiceGetMatchingService(
        kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
      guard service != 0 else { return false }
      defer { IOObjectRelease(service) }
      guard let prop = IORegistryEntryCreateCFProperty(
        service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0
      ) else { return false }
      return (prop.takeRetainedValue() as? Bool) ?? false
    }
    static var activeKeycapLabel: String {
      (selected ?? DictationKey(rawValue: UserDefaults.standard.string(forKey: "dictationKey") ?? "")
        ?? .command).keycapLabel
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
      let needsMonitors =
        selected?.modifier != nil || translationSelected?.modifier != nil
        || selected?.mouseButtonNumber != nil || translationSelected?.mouseButtonNumber != nil
      if needsMonitors {
        var mask: NSEvent.EventTypeMask = [
          .flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown,
        ]
        if selected?.mouseButtonNumber != nil || translationSelected?.mouseButtonNumber != nil {
          mask.insert([.otherMouseDown, .otherMouseUp])
        }
        if let local { NSEvent.removeMonitor(local) }
        if let global { NSEvent.removeMonitor(global) }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { input in
          MainActor.assumeIsolated {
            observe(input)
            observeTranslation(input)
          }
          return input
        }
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { input in
          MainActor.assumeIsolated {
            // Without trust a partial event stream could mistake a chord for a tap.
            if AXIsProcessTrusted() {
              observe(input)
              observeTranslation(input)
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
      if let button = selected?.mouseButtonNumber {
        if input.type == .otherMouseDown, input.buttonNumber == button {
          event(.down)
        } else if input.type == .otherMouseUp, input.buttonNumber == button {
          event(.up)
        }
        return
      }
      guard let (code, flag) = selected?.modifier else { return }
      guard input.type == .flagsChanged else {
        doubleTap.reset()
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
        doubleTap.reset()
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
        doubleTap.reset()
        sendCommandLatched = true
        event(.send)
        return
      }

      guard isSelectedModifier else {
        doubleTap.reset()
        event(.interrupt)
        return
      }
      if flags == flag {
        _ = doubleTap.handle(.down)
        event(.down)
      } else if flags.isEmpty {
        let tapEvent = doubleTap.handle(.up)
        if mode == .push && tapEvent == .doubleTap {
          // Double-tap in push-to-talk locks hands-free dictation without holding.
          event(.interrupt)
          callback?(.toggle)
        } else {
          event(.up)
        }
      } else {
        doubleTap.reset()
        event(.interrupt)
      }
    }

    private static func observeTranslation(_ input: NSEvent) {
      if let button = translationSelected?.mouseButtonNumber {
        if input.type == .otherMouseDown, input.buttonNumber == button {
          translationEvent(.down)
        } else if input.type == .otherMouseUp, input.buttonNumber == button {
          translationEvent(.up)
        }
        return
      }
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

  /// Lowers system output volume while dictating when opted in, restoring it cleanly afterwards
  /// unless the user adjusted system volume in the meantime. Uses public CoreAudio APIs only.
  @MainActor
  final class MacMediaDucker {
    static let shared = MacMediaDucker()
    private var savedDevice: AudioDeviceID?
    private var originalVolume: Float?
    private var duckedVolume: Float?

    private init() {}

    private func defaultOutputDevice() -> AudioDeviceID? {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      var device = AudioDeviceID(0)
      var size = UInt32(MemoryLayout<AudioDeviceID>.size)
      guard AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
      ) == noErr, device != kAudioObjectUnknown else {
        return nil
      }
      return device
    }

    private func volumeAddress() -> AudioObjectPropertyAddress {
      AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)
    }

    private func readVolume(on device: AudioDeviceID) -> Float? {
      var address = volumeAddress()
      guard AudioObjectHasProperty(device, &address) else { return nil }
      var value: Float32 = 0
      var size = UInt32(MemoryLayout<Float32>.size)
      guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else {
        return nil
      }
      return value
    }

    @discardableResult
    private func writeVolume(_ value: Float, on device: AudioDeviceID) -> Bool {
      var address = volumeAddress()
      var settable: DarwinBoolean = false
      guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue
      else { return false }
      var scalar = Float32(value)
      return AudioObjectSetPropertyData(
        device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &scalar) == noErr
    }

    func duckIfEnabled() {
      let mode = MacAccess.mediaDuckingMode
      guard mode != .off, savedDevice == nil,
        let device = defaultOutputDevice(),
        let current = readVolume(on: device),
        let target = MediaDuckingCalculator.targetVolume(current: current, mode: mode)
      else { return }
      if writeVolume(target, on: device) {
        savedDevice = device
        originalVolume = current
        duckedVolume = readVolume(on: device) ?? target
      }
    }

    func restoreIfDucked() {
      guard let device = savedDevice, let original = originalVolume, let expected = duckedVolume
      else { return }
      savedDevice = nil
      originalVolume = nil
      duckedVolume = nil
      guard let current = readVolume(on: device),
        MediaDuckingCalculator.shouldRestore(current: current, expectedDucked: expected)
      else { return }
      _ = writeVolume(original, on: device)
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
    let urlHost: String?
    let rawSelectedText: String?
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
    init(
      board: NSPasteboard = .general, captureContext: Bool = false,
      captureURLHost: Bool = false, captureSelectedText: Bool = false
    ) {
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
      if captureURLHost, let pid {
        urlHost = Self.readWindowURLHost(pid: pid)
      } else {
        urlHost = nil
      }
      if let pid, let focus = Self.focused(pid) {
        let snapshot = Self.readInitial(of: focus)
        if !snapshot.isSecure {
          field = focus
          before = snapshot.state
          isPasteableRole = snapshot.isPasteableRole
          if captureSelectedText, snapshot.isPasteableRole,
            snapshot.state.selection?.length != 0,
            let raw = Self.attribute(kAXSelectedTextAttribute, of: focus) as? String,
            raw.count <= SelectedTextCommand.maxSelectionCharacters,
            !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          {
            rawSelectedText = raw
          } else {
            rawSelectedText = nil
          }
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
          rawSelectedText = nil
          contextTask = nil
          ancestorRolesTask = nil
        }
      } else {
        field = nil
        before = nil
        isPasteableRole = false
        rawSelectedText = nil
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

    private static func readWindowURLHost(pid: pid_t) -> String? {
      guard AXIsProcessTrusted() else { return nil }
      let app = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(app, 0.15)
      guard let rawWindow = attribute(kAXFocusedWindowAttribute, of: app),
        CFGetTypeID(rawWindow) == AXUIElementGetTypeID()
      else { return nil }
      let window = rawWindow as! AXUIElement
      AXUIElementSetMessagingTimeout(window, 0.15)
      for attr in [kAXDocumentAttribute, "AXURL"] {
        if let raw = attribute(attr, of: window) {
          let parsedURL: URL?
          if let url = raw as? URL {
            parsedURL = url
          } else if let str = raw as? String {
            parsedURL = URL(string: str)
          } else {
            parsedURL = nil
          }
          if let url = parsedURL,
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = url.host,
            let normalized = ModeMatcher.normalizedHost(host)
          {
            return normalized
          }
        }
      }
      return nil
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

    /// Replaces currently selected text only if the original app, non-secure field, and verbatim
    /// selected text still match. Otherwise copies the rewritten text to the clipboard cleanly.
    func replaceSelectedText(expected original: String, with replacement: String) async -> Delivery {
      guard let (activeField, _) = matchingFieldAndState,
        let current = Self.attribute(kAXSelectedTextAttribute, of: activeField) as? String,
        SelectedTextCommand.canReplaceInPlace(originalSelection: original, currentSelection: current)
      else {
        originalCount = board.changeCount
        insertionAttempted = false
        return copy(replacement, forPaste: false) ? .clipboard : .review
      }
      return await deliver(replacement)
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

  /// Tracks whether previously granted Accessibility trust has broken (e.g., after an unsigned rebuild).
  @MainActor
  enum AccessibilityHealthMonitor {
    private static let previouslyGrantedKey = "macAccessibilityPreviouslyGranted"
    static var trustBroken: Bool {
      let trusted = AXIsProcessTrusted()
      if trusted {
        if !UserDefaults.standard.bool(forKey: previouslyGrantedKey) {
          UserDefaults.standard.set(true, forKey: previouslyGrantedKey)
        }
        return false
      }
      return UserDefaults.standard.bool(forKey: previouslyGrantedKey)
    }

    static func recordCurrentTrust() {
      if AXIsProcessTrusted() {
        UserDefaults.standard.set(true, forKey: previouslyGrantedKey)
      }
    }
  }

  /// Drag-source app icon that lets users drag Yapperly straight into System Settings → Accessibility.
  @MainActor
  private final class DraggableAppIconView: NSView, NSDraggingSource {
    private let iconImage = MacAssets.songbird(pointSize: 56)

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      wantsLayer = true
      layer?.cornerRadius = 14
      layer?.masksToBounds = true
      toolTip = "Drag Yapperly into the Accessibility list"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
      iconImage.draw(in: bounds)
    }

    override func mouseDown(with event: NSEvent) {
      let appURL = Bundle.main.bundleURL as NSURL
      let item = NSDraggingItem(pasteboardWriter: appURL)
      item.setDraggingFrame(bounds, contents: iconImage)
      beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(
      _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
      context == .outsideApplication ? .copy : []
    }
  }

  /// Floating nonactivating helper panel for dragging Yapperly into Privacy & Security → Accessibility.
  @MainActor
  enum AccessibilityDragHelperPanel {
    private static var panel: NSPanel?
    private static var pollTask: Task<Void, Never>?

    static func show() {
      if AXIsProcessTrusted() {
        AccessibilityHealthMonitor.recordCurrentTrust()
        dismiss()
        return
      }
      if let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
      {
        NSWorkspace.shared.open(url)
      }
      if let existing = panel {
        existing.orderFrontRegardless()
        startPolling()
        return
      }
      let p = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 256, height: 156),
        styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
        backing: .buffered, defer: false)
      p.title = "Enable Accessibility"
      p.isReleasedWhenClosed = false
      p.delegate = HelperTarget.shared
      p.level = .floating
      p.isFloatingPanel = true
      p.hidesOnDeactivate = false
      p.colorSpace = .sRGB
      p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

      let content = NSView(frame: p.contentRect(forFrameRect: p.frame))
      content.wantsLayer = true
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .centerX
      stack.spacing = 10
      stack.translatesAutoresizingMaskIntoConstraints = false

      let dragIcon = DraggableAppIconView()
      dragIcon.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        dragIcon.widthAnchor.constraint(equalToConstant: 56),
        dragIcon.heightAnchor.constraint(equalToConstant: 56),
      ])

      let label = makeMacLabel(
        "Drag Yapperly into the Accessibility list in System Settings.",
        font: .systemFont(ofSize: 12.5, weight: .medium),
        color: .labelColor, wrapping: true)
      label.alignment = .center
      label.preferredMaxLayoutWidth = 220

      let doneButton = NSButton(title: "Done", target: nil, action: nil)
      doneButton.bezelStyle = .rounded
      doneButton.target = HelperTarget.shared
      doneButton.action = #selector(HelperTarget.closeClicked)

      stack.addArrangedSubview(dragIcon)
      stack.addArrangedSubview(label)
      stack.addArrangedSubview(doneButton)
      content.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
        stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
        stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
      ])
      p.contentView = content
      if let screen = NSScreen.main {
        let vis = screen.visibleFrame
        p.setFrameOrigin(NSPoint(x: vis.maxX - 280, y: vis.midY - 78))
      }
      p.orderFrontRegardless()
      panel = p
      startPolling()
    }

    static func dismiss() {
      pollTask?.cancel()
      pollTask = nil
      panel?.delegate = nil
      panel?.orderOut(nil)
      panel = nil
    }

    private static func startPolling() {
      pollTask?.cancel()
      pollTask = Task { @MainActor in
        while !Task.isCancelled {
          if AXIsProcessTrusted() {
            AccessibilityHealthMonitor.recordCurrentTrust()
            dismiss()
            return
          }
          do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        }
      }
    }

    @MainActor
    private final class HelperTarget: NSObject, NSWindowDelegate {
      static let shared = HelperTarget()
      @objc func closeClicked() { AccessibilityDragHelperPanel.dismiss() }
      func windowWillClose(_ notification: Notification) { AccessibilityDragHelperPanel.dismiss() }
    }
  }

  /// Drives critically damped 2D spring settles on the HUD panel via `CADisplayLink`.
  @MainActor
  private final class PanelSpringDriver: NSObject {
    private weak var window: NSWindow?
    private var spring: MacSpring2D
    private let target: CGPoint
    private var lastTimestamp: CFTimeInterval = 0
    nonisolated(unsafe) private var link: CADisplayLink?
    private let onComplete: () -> Void

    init?(window: NSWindow, target: CGPoint, onComplete: @escaping () -> Void) {
      self.window = window
      self.spring = MacSpring2D(x: Double(window.frame.origin.x), y: Double(window.frame.origin.y))
      self.target = target
      self.onComplete = onComplete
      super.init()
      if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        window.setFrameOrigin(target)
        onComplete()
        return nil
      }
      let dl = window.displayLink(target: self, selector: #selector(step(_:)))
      dl.add(to: .main, forMode: .common)
      link = dl
    }

    func cancel() {
      link?.invalidate()
      link = nil
    }

    deinit {
      link?.invalidate()
    }

    @objc private func step(_ sender: CADisplayLink) {
      guard let window else {
        cancel()
        return
      }
      let dt = lastTimestamp > 0 ? sender.timestamp - lastTimestamp : 1.0 / 60.0
      lastTimestamp = sender.timestamp
      spring.step(toward: Double(target.x), targetY: Double(target.y), dt: dt)
      if spring.isSettled(targetX: Double(target.x), targetY: Double(target.y)) {
        window.setFrameOrigin(target)
        cancel()
        onComplete()
      } else {
        window.setFrameOrigin(NSPoint(x: spring.x, y: spring.y))
      }
    }
  }

  /// A nonactivating panel leaves the destination app and its insertion point alone.
  @MainActor
  enum CapturePanel {
    static var onOpenStudio: (@MainActor () -> Void)?
    static var onOpenSettings: (@MainActor () -> Void)?
    static var onStartDictation: (@MainActor () -> Void)?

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

    private static let snapIndicator: NSPanel = {
      let p = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
      p.colorSpace = .sRGB
      p.isOpaque = false
      p.backgroundColor = MacTheme.clear
      p.ignoresMouseEvents = true
      p.hasShadow = false
      p.level = .floating
      p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
      let view = NSView()
      view.wantsLayer = true
      view.layer?.cornerRadius = 22
      view.layer?.cornerCurve = .continuous
      view.layer?.borderWidth = 2
      view.layer?.borderColor = MacTheme.song.withAlphaComponent(0.75).cgColor
      view.layer?.backgroundColor = MacTheme.song.withAlphaComponent(0.14).cgColor
      p.contentView = view
      return p
    }()

    private static var dismiss: Task<Void, Never>?
    private static var springDriver: PanelSpringDriver?
    private static var currentStyle = MacPanelStyle.defaultStyle
    private static var currentAnchor: MacSnapAnchor?
    private static var currentMetrics: MacScreenMetrics?
    private static var currentScreenID: String?
    private static weak var activeRecorder: Recorder?
    private static var escapeLocal: Any?
    private static var escapeGlobal: Any?
    private static var isShowingIdleMini = false

    private static func screenID(for screen: NSScreen) -> String {
      if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
        return number.stringValue
      }
      return "\(Int(screen.frame.width))x\(Int(screen.frame.height))"
    }

    static func savedAnchor(for screen: NSScreen) -> MacSnapAnchor? {
      let key = MacPanelSnap.storageKeyPrefix + screenID(for: screen)
      guard let raw = UserDefaults.standard.string(forKey: key) else { return nil }
      return MacSnapAnchor(rawValue: raw)
    }

    static func saveAnchor(_ anchor: MacSnapAnchor?, for screenID: String?) {
      guard let screenID else { return }
      let key = MacPanelSnap.storageKeyPrefix + screenID
      if let anchor {
        UserDefaults.standard.set(anchor.rawValue, forKey: key)
      } else {
        UserDefaults.standard.removeObject(forKey: key)
      }
    }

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

    static func syncPersistentMini(_ recorder: Recorder, forceIdle: Bool = false) {
      let style = MacAccess.panelStyle
      guard MacAccess.alwaysShowMiniCapsule, !style.isHidden else {
        if isShowingIdleMini {
          hideCompletely()
        }
        return
      }
      if !forceIdle {
        // Never overwrite an active take strip or a pending 4-second result/swap/error strip.
        guard !recorder.busy, !recorder.showingSetup, dismiss == nil,
          isShowingIdleMini || panel.contentView == nil
        else { return }
        if isShowingIdleMini && panel.isVisible {
          (panel.contentView as? CaptureStripView)?.refreshIdleKeycap()
          return
        }
      }
      let pointer = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
      guard let screen = (forceIdle ? panel.screen : nil) ?? pointer ?? NSScreen.main else {
        return
      }
      showStrip(recorder, session: nil, on: screen, idleMini: true)
    }

    static func show(_ recorder: Recorder, on target: NSScreen?) {
      let style = MacAccess.panelStyle
      guard !style.isHidden else {
        hideCompletely()
        return
      }
      dismiss?.cancel()
      dismiss = nil
      let pointer = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
      guard let screen = target ?? pointer ?? NSScreen.main, let session = recorder.flow.id
      else { return }
      showStrip(recorder, session: session, on: screen, idleMini: false)
    }

    private static func showStrip(
      _ recorder: Recorder, session: UUID?, on screen: NSScreen, idleMini: Bool
    ) {
      springDriver?.cancel()
      springDriver = nil
      snapIndicator.orderOut(nil)
      let baseStyle = MacAccess.panelStyle
      let effectiveStyle: MacPanelStyle = idleMini ? .bottomCapsule : baseStyle
      let screenMetrics = metrics(for: screen)
      let sid = screenID(for: screen)
      let hardwareNotch =
        !idleMini && MacPanelGeometry.usesHardwareNotch(style: effectiveStyle, metrics: screenMetrics)
      let saved = hardwareNotch ? nil : savedAnchor(for: screen)
      let usesNotch = hardwareNotch && saved == nil
      let width = CGFloat(
        idleMini
          ? min(210, MacPanelGeometry.panelWidth(for: .bottomCapsule, metrics: screenMetrics))
          : MacPanelGeometry.panelWidth(for: effectiveStyle, metrics: screenMetrics))
      panel.colorSpace = .sRGB
      panel.level =
        usesNotch
        ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1) : .floating
      currentStyle = effectiveStyle
      currentAnchor = saved
      currentMetrics = screenMetrics
      currentScreenID = sid
      activeRecorder = recorder
      isShowingIdleMini = idleMini
      if !idleMini { installEscapeMonitor() } else { removeEscapeMonitor() }

      let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      let wasVisible = panel.isVisible
      if !wasVisible {
        NSAnimationContext.runAnimationGroup { ctx in
          ctx.duration = 0
          panel.animator().alphaValue = reduceMotion ? 1 : 0
        }
        panel.alphaValue = reduceMotion ? 1 : 0
      } else {
        panel.alphaValue = 1
      }
      (panel.contentView as? CaptureStripView)?.detach()
      let strip = CaptureStripView(
        recorder: recorder, session: session, width: width, style: effectiveStyle,
        metrics: screenMetrics, anchor: saved, idleMini: idleMini)
      panel.contentView = strip
      let initialHeight = strip.preferredHeight
      let rect: MacRect
      if let saved, !usesNotch {
        rect = MacPanelSnap.anchoredFrame(
          for: saved, width: Double(width), height: Double(initialHeight), metrics: screenMetrics)
      } else {
        let base = MacPanelGeometry.initialFrame(
          style: effectiveStyle, metrics: screenMetrics, height: Double(initialHeight))
        rect = MacRect(
          x: base.midX - Double(width) / 2, y: base.y, width: Double(width),
          height: Double(initialHeight))
      }
      panel.setFrame(
        NSRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height), display: true)
      panel.invalidateShadow()
      panel.orderFrontRegardless()
      if !wasVisible && !reduceMotion {
        if effectiveStyle == .bottomPanel {
          let entrance = CAKeyframeAnimation(keyPath: "transform.scale.x")
          entrance.values = [0.991, 1.005, 1]
          entrance.duration = 0.175
          strip.layer?.add(entrance, forKey: "classic.enter")
        }
        NSAnimationContext.runAnimationGroup { ctx in
          ctx.duration = 0.175
          ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
          panel.animator().alphaValue = 1
        }
      }
    }

    static func resize(height: CGFloat) {
      let rounded = ceil(height)
      guard rounded > 0, panel.frame.height != rounded else { return }
      springDriver?.cancel()
      springDriver = nil
      if let metrics = currentMetrics {
        let current = MacRect(
          x: Double(panel.frame.origin.x), y: Double(panel.frame.origin.y),
          width: Double(panel.frame.width), height: Double(panel.frame.height))
        let next: MacRect
        if let anchor = currentAnchor {
          next = MacPanelSnap.resizedSnappedFrame(
            current: current, newHeight: Double(rounded), anchor: anchor, metrics: metrics)
        } else {
          next = MacPanelGeometry.resizedFrame(
            current: current, newHeight: Double(rounded), style: currentStyle, metrics: metrics)
        }
        panel.setFrame(
          NSRect(x: next.x, y: next.y, width: next.width, height: next.height), display: true)
      } else {
        var frame = panel.frame
        frame.size.height = rounded
        panel.setFrame(frame, display: true)
      }
      panel.invalidateShadow()
    }

    static func updateDrag(to origin: NSPoint) {
      guard !((panel.contentView as? CaptureStripView)?.isHardwareNotch ?? false) else { return }
      springDriver?.cancel()
      springDriver = nil
      var frame = panel.frame
      frame.origin = origin
      panel.setFrame(frame, display: true)
      let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        ?? NSScreen.main
      guard let screen else { return }
      let m = metrics(for: screen)
      currentMetrics = m
      currentScreenID = screenID(for: screen)
      let targets = MacPanelSnap.targets(
        width: Double(frame.width), height: Double(frame.height), metrics: m)
      let currentRect = MacRect(
        x: Double(frame.origin.x), y: Double(frame.origin.y),
        width: Double(frame.width), height: Double(frame.height))
      if let nearest = MacPanelSnap.nearestTarget(for: currentRect, in: targets) {
        let r = nearest.frame
        snapIndicator.setFrame(
          NSRect(x: r.x, y: r.y, width: r.width, height: r.height), display: true)
        if !snapIndicator.isVisible {
          snapIndicator.order(.below, relativeTo: panel.windowNumber)
        }
      }
    }

    static func endDrag() {
      snapIndicator.orderOut(nil)
      guard !((panel.contentView as? CaptureStripView)?.isHardwareNotch ?? false) else { return }
      let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        ?? NSScreen.main
      guard let screen else { return }
      let m = metrics(for: screen)
      let sid = screenID(for: screen)
      currentMetrics = m
      currentScreenID = sid
      let frame = panel.frame
      let targets = MacPanelSnap.targets(
        width: Double(frame.width), height: Double(frame.height), metrics: m)
      let currentRect = MacRect(
        x: Double(frame.origin.x), y: Double(frame.origin.y),
        width: Double(frame.width), height: Double(frame.height))
      guard let nearest = MacPanelSnap.nearestTarget(for: currentRect, in: targets) else { return }
      currentAnchor = nearest.anchor
      saveAnchor(nearest.anchor, for: sid)
      (panel.contentView as? CaptureStripView)?.updateSnapAnchor(nearest.anchor)
      let targetOrigin = CGPoint(x: nearest.frame.x, y: nearest.frame.y)
      springDriver = PanelSpringDriver(window: panel, target: targetOrigin) {
        springDriver = nil
        panel.invalidateShadow()
      }
    }

    static func snapToAnchor(_ anchor: MacSnapAnchor?) {
      snapIndicator.orderOut(nil)
      guard !((panel.contentView as? CaptureStripView)?.isHardwareNotch ?? false) else { return }
      guard let metrics = currentMetrics else { return }
      currentAnchor = anchor
      saveAnchor(anchor, for: currentScreenID)
      (panel.contentView as? CaptureStripView)?.updateSnapAnchor(anchor)
      let frame = panel.frame
      let target: MacRect
      if let anchor {
        target = MacPanelSnap.anchoredFrame(
          for: anchor, width: Double(frame.width), height: Double(frame.height), metrics: metrics)
      } else {
        let base = MacPanelGeometry.initialFrame(
          style: currentStyle, metrics: metrics, height: Double(frame.height))
        target = MacRect(
          x: base.midX - Double(frame.width) / 2, y: base.y, width: Double(frame.width),
          height: Double(frame.height))
      }
      springDriver?.cancel()
      springDriver = PanelSpringDriver(
        window: panel, target: CGPoint(x: target.x, y: target.y)
      ) {
        springDriver = nil
        panel.invalidateShadow()
      }
    }

    static func toggleCompactStyle() {
      let next: MacPanelStyle =
        MacAccess.panelStyle == .bottomCapsule ? .bottomPanel : .bottomCapsule
      UserDefaults.standard.set(next.rawValue, forKey: MacPanelStyle.storageKey)
      if let rec = activeRecorder {
        if rec.busy {
          show(rec, on: panel.screen)
        } else {
          syncPersistentMini(rec)
        }
      }
    }

    static func requestCancelFromKeyboard() -> Bool {
      guard let strip = panel.contentView as? CaptureStripView else { return false }
      return strip.handleCancelRequest()
    }

    private static func isPlainEscape(_ event: NSEvent) -> Bool {
      event.keyCode == UInt16(kVK_Escape)
        && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    }

    private static func installEscapeMonitor() {
      guard escapeLocal == nil else { return }
      escapeLocal = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        if isPlainEscape(event) {
          let handled = MainActor.assumeIsolated { CapturePanel.requestCancelFromKeyboard() }
          return handled ? nil : event
        }
        return event
      }
      escapeGlobal = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
        if isPlainEscape(event) {
          MainActor.assumeIsolated { _ = CapturePanel.requestCancelFromKeyboard() }
        }
      }
    }

    private static func removeEscapeMonitor() {
      if let escapeLocal { NSEvent.removeMonitor(escapeLocal) }
      if let escapeGlobal { NSEvent.removeMonitor(escapeGlobal) }
      escapeLocal = nil
      escapeGlobal = nil
    }

    private static func hideCompletely() {
      dismiss?.cancel()
      dismiss = nil
      springDriver?.cancel()
      springDriver = nil
      snapIndicator.orderOut(nil)
      removeEscapeMonitor()
      isShowingIdleMini = false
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
    }

    static func finish(immediately: Bool = false) {
      dismiss?.cancel()
      dismiss = nil
      removeEscapeMonitor()
      let recorder = activeRecorder
      if immediately {
        if let recorder, MacAccess.alwaysShowMiniCapsule, !MacAccess.panelStyle.isHidden {
          activeRecorder?.clearCursorSwap()
          syncPersistentMini(recorder, forceIdle: true)
          return
        }
      }
      dismiss = Task {
        if !immediately {
          do { try await Task.sleep(for: .seconds(4)) } catch { return }
        }
        guard !Task.isCancelled else { return }
        if let recorder, MacAccess.alwaysShowMiniCapsule, !MacAccess.panelStyle.isHidden {
          recorder.clearCursorSwap()
          syncPersistentMini(recorder, forceIdle: true)
          return
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
          NSAnimationContext.runAnimationGroup(
            { ctx in
              ctx.duration = 0.26
              ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.08, 0.85, 0.15, 1)
              panel.animator().alphaValue = 0
            }, completionHandler: nil)
          do { try await Task.sleep(for: .milliseconds(270)) } catch { return }
          // A new `show()` cancels this task, so it never orders out a freshly shown panel.
          guard !Task.isCancelled else { return }
        }
        hideCompletely()
      }
    }
  }

  /// Pure AppKit floating dictation strip (zero SwiftUI / AttributeGraph): adaptive Liquid Glass
  /// (or a black hardware-notch extension), draggable edge snapping, hover-reveal controls,
  /// cancel guard, silent-mic switcher, monochrome songbird and gliding waveform.
  @MainActor
  private final class CaptureStripView: NSView {
    private enum Layout { case panel, capsule, notch }

    /// Geometry and motion for the Mini presentation (the bottom capsule layout).
    private var miniWidth: NSLayoutConstraint?
    private static let miniHoverRevealDuration: TimeInterval = 0.4
    private static let miniHoverCollapseDuration: TimeInterval = 0.28

    private let recorder: Recorder
    private let session: UUID?
    private let stripWidth: CGFloat
    private let style: MacPanelStyle
    private let metrics: MacScreenMetrics
    private var snapAnchor: MacSnapAnchor?
    private let idleMini: Bool
    private let usesHardwareNotch: Bool
    var isHardwareNotch: Bool { usesHardwareNotch }
    private let layoutKind: Layout
    private let classicStage = NSView()
    private var capsuleControlRow: NSStackView?
    private var stateToken: UUID?
    private var waveformToken: UUID?

    // Interaction & presentation state
    private var isHovered = false
    private var hoverCollapseTask: Task<Void, Never>?
    private var miniIsExpanded = false
    private var confirmingCancel = false
    private var dragStartScreen: NSPoint?
    private var dragStartOrigin: NSPoint?
    private var dragDetached = false
    private var trackingArea: NSTrackingArea?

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
    private let previewFadeMask = CAGradientLayer()
    private let previewLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 14, weight: .medium), wrapping: true)
    private let equalizerCursor = MacEqualizerCursorView()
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
    private let keycapContainer = NSView()
    private let keycapLabel = makeMacLabel("", font: .systemFont(ofSize: 10.5, weight: .semibold))

    // Guard / Silent-mic inline banners
    private let cancelGuardRow = NSStackView()
    private let cancelGuardLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 12, weight: .semibold))
    private var discardConfirmButton: MacClickButton?
    private var resumeButton: MacClickButton?

    private let silentMicRow = NSStackView()
    private let silentMicLabel = makeMacLabel(
      "No audio detected", font: .systemFont(ofSize: 11.5, weight: .medium))
    private var micPickerButton: MacClickButton?

    private var recordMiniButton: MacClickButton?
    private var sendButton: MacClickButton?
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
      recorder: Recorder, session: UUID?, width: CGFloat, style: MacPanelStyle,
      metrics: MacScreenMetrics, anchor: MacSnapAnchor? = nil, idleMini: Bool = false
    ) {
      self.recorder = recorder
      self.session = session
      self.stripWidth = width
      self.style = style
      self.metrics = metrics
      self.snapAnchor = anchor
      self.idleMini = idleMini
      self.translationTarget = recorder.options.macTranslationTarget(
        hasKey: { account in Vault.cachedContains(account) ?? Vault.contains(account) })
      let notch = !idleMini && anchor == nil
        && MacPanelGeometry.usesHardwareNotch(style: style, metrics: metrics)
      self.usesHardwareNotch = notch
      let kind: Layout = notch ? .notch : (style == .bottomCapsule || idleMini ? .capsule : .panel)
      self.layoutKind = kind
      switch kind {
      case .panel:
        horizontalPadding = 18
        topPadding = 11
        bottomPadding = 11
        cornerRadius = 24
      case .capsule:
        // 13 pt side pads leave an 18 pt glyph centered in a 44 pt collapsed pill.
        horizontalPadding = 13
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
      if usesHardwareNotch { appearance = NSAppearance(named: .darkAqua) }
      applyColors()
      stateToken = recorder.addStateObserver { [weak self] in self?.refresh() }
      waveformToken = recorder.addWaveformObserver { [weak self] in self?.refreshWaveform() }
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
      hoverCollapseTask?.cancel()
      hoverCollapseTask = nil
      equalizerCursor.isAnimating = false
      waveform.resetSmoothing()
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

    // MARK: Hover & Drag

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let trackingArea { removeTrackingArea(trackingArea) }
      let area = NSTrackingArea(
        rect: bounds,
        options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
        owner: self, userInfo: nil)
      addTrackingArea(area)
      trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
      hoverCollapseTask?.cancel()
      hoverCollapseTask = nil
      guard layoutKind == .capsule else {
        if !isHovered {
          isHovered = true
          refresh()
        }
        return
      }
      if isHovered && miniIsExpanded { return }
      let wasCollapsing = isHovered && !miniIsExpanded
      let previouslyVisible = Set(miniVisibleControls().map { ObjectIdentifier($0) })
      if !isHovered {
        isHovered = true
        refresh()
      } else if wasCollapsing {
        refresh()
      }
      let visible = miniVisibleControls()
      let revealed =
        wasCollapsing
        ? visible
        : visible.filter { !previouslyVisible.contains(ObjectIdentifier($0)) }
      animateMiniHover(expanded: true, controls: revealed)
    }

    override func mouseExited(with event: NSEvent) {
      hoverCollapseTask?.cancel()
      hoverCollapseTask = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        guard let self else { return }
        guard self.layoutKind == .capsule else {
          self.isHovered = false
          self.refresh()
          return
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
          self.finishMiniCollapse()
          return
        }
        let targets = self.miniCollapseControls()
        self.animateMiniHover(expanded: false, controls: targets)
        do {
          try await Task.sleep(
            for: .milliseconds(Int(CaptureStripView.miniHoverCollapseDuration * 1000)))
        } catch { return }
        guard !Task.isCancelled else { return }
        self.finishMiniCollapse()
      }
    }

    // MARK: Mini hover motion

    private func miniVisibleControls() -> [NSView] {
      guard let row = capsuleControlRow else { return [] }
      return [recordMiniButton, swapButton, sendButton, translateButton, finishButton, cancelButton]
        .compactMap { $0 }
        .filter { !$0.isHidden && $0.superview === row }
    }

    private func miniCollapseControls() -> [NSView] {
      // The swap action is a persistent idle control, not a hover-only reveal.
      miniVisibleControls().filter { $0 !== swapButton }
    }

    private func finishMiniCollapse() {
      guard layoutKind == .capsule else { return }
      isHovered = false
      refresh()
      clearMiniHoverAnimations()
    }

    private func clearMiniHoverAnimations() {
      guard layoutKind == .capsule, let row = capsuleControlRow else { return }
      row.layer?.removeAnimation(forKey: "mini.hover.row")
      for subview in row.arrangedSubviews {
        subview.layer?.removeAnimation(forKey: "mini.hover.control")
      }
    }

    private func miniTransform(
      scale: CGFloat, translationX: CGFloat, for view: NSView
    ) -> CATransform3D {
      // Scale around the view center regardless of whether the backing layer uses a
      // zero or centered anchor point, then slide by the outward translation.
      let bounds = view.bounds
      let anchor = view.layer?.anchorPoint ?? CGPoint(x: 0.5, y: 0.5)
      let pivotX = bounds.minX + bounds.width * (0.5 - anchor.x)
      let pivotY = bounds.minY + bounds.height * (0.5 - anchor.y)
      var transform = CATransform3DIdentity
      transform = CATransform3DTranslate(transform, pivotX + translationX, pivotY, 0)
      transform = CATransform3DScale(transform, scale, scale, 1)
      transform = CATransform3DTranslate(transform, -pivotX, -pivotY, 0)
      return transform
    }

    private func animateMiniHover(expanded: Bool, controls: [NSView]) {
      guard layoutKind == .capsule, let row = capsuleControlRow else { return }
      clearMiniHoverAnimations()
      miniIsExpanded = expanded
      guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
      layoutSubtreeIfNeeded()
      let duration = expanded
        ? CaptureStripView.miniHoverRevealDuration
        : CaptureStripView.miniHoverCollapseDuration
      let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1.0)
      let rowCenter = row.bounds.midX

      let rowAnimation = CABasicAnimation(keyPath: "transform")
      rowAnimation.fromValue =
        expanded
        ? miniTransform(scale: 0.96, translationX: 0, for: row)
        : CATransform3DIdentity
      rowAnimation.toValue =
        expanded
        ? CATransform3DIdentity
        : miniTransform(scale: 0.96, translationX: 0, for: row)
      rowAnimation.duration = duration
      rowAnimation.timingFunction = timing
      if !expanded {
        rowAnimation.fillMode = .forwards
        rowAnimation.isRemovedOnCompletion = false
      }
      row.wantsLayer = true
      row.layer?.add(rowAnimation, forKey: "mini.hover.row")

      for control in controls where !control.isHidden {
        control.wantsLayer = true
        let midX = control.convert(
          NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: row
        ).x
        let offset = midX - rowCenter
        let direction: CGFloat = abs(offset) < 1 ? 0 : (offset > 0 ? 1 : -1)
        let inward = miniTransform(scale: 0.36, translationX: -direction * min(abs(offset), 44), for: control)

        let transform = CABasicAnimation(keyPath: "transform")
        transform.fromValue = expanded ? inward : CATransform3DIdentity
        transform.toValue = expanded ? CATransform3DIdentity : inward
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = expanded ? 0 : 1
        opacity.toValue = expanded ? 1 : 0
        let group = CAAnimationGroup()
        group.animations = [transform, opacity]
        group.duration = duration
        group.timingFunction = timing
        if !expanded {
          group.fillMode = .forwards
          group.isRemovedOnCompletion = false
        }
        control.layer?.add(group, forKey: "mini.hover.control")
      }
    }

    override func mouseDown(with event: NSEvent) {
      let local = convert(event.locationInWindow, from: nil)
      if let hit = hitTest(local), hit is MacClickButton || hit.superview is MacClickButton {
        super.mouseDown(with: event)
        return
      }
      guard !usesHardwareNotch else { return }
      dragStartScreen = NSEvent.mouseLocation
      dragStartOrigin = window?.frame.origin
      dragDetached = false
    }

    override func mouseDragged(with event: NSEvent) {
      guard let startScreen = dragStartScreen, let startOrigin = dragStartOrigin else { return }
      let now = NSEvent.mouseLocation
      let dx = Double(now.x - startScreen.x)
      let dy = Double(now.y - startScreen.y)
      if !dragDetached {
        guard MacPanelSnap.shouldBreakFree(dx: dx, dy: dy) else { return }
        dragDetached = true
      }
      CapturePanel.updateDrag(
        to: NSPoint(x: startOrigin.x + CGFloat(dx), y: startOrigin.y + CGFloat(dy)))
    }

    override func mouseUp(with event: NSEvent) {
      let wasDragged = dragDetached
      dragStartScreen = nil
      dragStartOrigin = nil
      dragDetached = false
      if wasDragged {
        CapturePanel.endDrag()
      } else if idleMini {
        CapturePanel.onStartDictation?()
      }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      buildContextMenu()
    }

    // MARK: Context Menu & In-HUD Switchers

    private func buildContextMenu() -> NSMenu {
      let menu = NSMenu()
      menu.autoenablesItems = false

      if !recorder.busy {
        let dictate = NSMenuItem(
          title: "Start dictation", action: #selector(contextStartDictation), keyEquivalent: "")
        dictate.target = self
        menu.addItem(dictate)
      } else if phase == .recording {
        let stop = NSMenuItem(
          title: "Finish dictation", action: #selector(finishPressed), keyEquivalent: "")
        stop.target = self
        menu.addItem(stop)
        let send = NSMenuItem(
          title: "Finish & Send (Enter)", action: #selector(sendPressed), keyEquivalent: "")
        send.target = self
        menu.addItem(send)
        let cancel = NSMenuItem(
          title: "Cancel recording", action: #selector(cancelPressed), keyEquivalent: "")
        cancel.target = self
        menu.addItem(cancel)
      }
      menu.addItem(.separator())

      // Speech model switcher (idle only)
      let modelMenuItem = NSMenuItem(title: "Speech model", action: nil, keyEquivalent: "")
      let modelSubmenu = NSMenu()
      modelSubmenu.autoenablesItems = false
      let choices = recorder.options.macDictationChoices(
        hasKey: { Vault.cachedContains($0) ?? Vault.contains($0) })
      for choice in choices {
        let item = NSMenuItem(
          title: choice.menuTitle, action: #selector(contextSelectModel(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = choice
        item.state = choice.route == recorder.options.route ? .on : .off
        item.isEnabled = canConfigure
        modelSubmenu.addItem(item)
      }
      modelMenuItem.submenu = modelSubmenu
      menu.addItem(modelMenuItem)

      // Writing mode switcher (idle only)
      if !recorder.style.presets.isEmpty {
        let modeMenuItem = NSMenuItem(title: "Writing mode", action: nil, keyEquivalent: "")
        let modeSubmenu = NSMenu()
        modeSubmenu.autoenablesItems = false
        let defaultItem = NSMenuItem(
          title: "Provider settings", action: #selector(contextSelectMode(_:)), keyEquivalent: "")
        defaultItem.target = self
        defaultItem.representedObject = nil
        defaultItem.state = recorder.style.active == nil ? .on : .off
        defaultItem.isEnabled = canConfigure
        modeSubmenu.addItem(defaultItem)
        for preset in recorder.style.presets {
          let item = NSMenuItem(
            title: preset.name, action: #selector(contextSelectMode(_:)), keyEquivalent: "")
          item.target = self
          item.representedObject = preset.id
          item.state = recorder.style.active == preset.id ? .on : .off
          item.isEnabled = canConfigure
          modeSubmenu.addItem(item)
        }
        modeSubmenu.addItem(.separator())
        let nextItem = NSMenuItem(
          title: "Next mode", action: #selector(contextCycleMode), keyEquivalent: "")
        nextItem.target = self
        nextItem.isEnabled = canConfigure
        modeSubmenu.addItem(nextItem)
        modeMenuItem.submenu = modeSubmenu
        menu.addItem(modeMenuItem)
      }

      // Microphone switcher
      let micMenuItem = NSMenuItem(title: "Microphone", action: nil, keyEquivalent: "")
      micMenuItem.submenu = buildMicSubmenu()
      menu.addItem(micMenuItem)

      // Expand / Compact toggle
      let toggleStyleTitle =
        MacAccess.panelStyle == .bottomCapsule ? "Expand to Classic" : "Switch to Mini"
      let toggleStyle = NSMenuItem(
        title: toggleStyleTitle, action: #selector(contextToggleCompact), keyEquivalent: "")
      toggleStyle.target = self
      menu.addItem(toggleStyle)

      // Snap position submenu (disabled when locked to the hardware notch bezel)
      if !usesHardwareNotch {
        let snapItem = NSMenuItem(title: "Snap Position", action: nil, keyEquivalent: "")
        let snapMenu = NSMenu()
        for anchor in MacSnapAnchor.allCases {
          let item = NSMenuItem(
            title: anchor.label, action: #selector(contextSnapAnchor(_:)), keyEquivalent: "")
          item.target = self
          item.representedObject = anchor.rawValue
          item.state = snapAnchor == anchor ? .on : .off
          snapMenu.addItem(item)
        }
        snapMenu.addItem(.separator())
        let resetSnap = NSMenuItem(
          title: "Reset Default Position", action: #selector(contextResetSnap), keyEquivalent: "")
        resetSnap.target = self
        snapMenu.addItem(resetSnap)
        snapItem.submenu = snapMenu
        menu.addItem(snapItem)
      }

      menu.addItem(.separator())
      if MacAccess.alwaysShowMiniCapsule {
        let hideMini = NSMenuItem(
          title: "Hide Idle Mini Capsule", action: #selector(contextHideIdleMini), keyEquivalent: "")
        hideMini.target = self
        menu.addItem(hideMini)
      }
      let openStudio = NSMenuItem(
        title: "Open Yapperly", action: #selector(contextOpenStudio), keyEquivalent: "")
      openStudio.target = self
      menu.addItem(openStudio)
      let openSettings = NSMenuItem(
        title: "Settings…", action: #selector(contextOpenSettings), keyEquivalent: "")
      openSettings.target = self
      menu.addItem(openSettings)
      return menu
    }

    private func buildMicSubmenu() -> NSMenu {
      let submenu = NSMenu()
      let inputs = AudioInput.list()
      let preferred = AudioInput.preferredUID()
      if inputs.isEmpty {
        let none = NSMenuItem(title: "No microphones found", action: nil, keyEquivalent: "")
        none.isEnabled = false
        submenu.addItem(none)
      } else {
        for input in inputs {
          let item = NSMenuItem(
            title: input.name, action: #selector(contextSelectMic(_:)), keyEquivalent: "")
          item.target = self
          item.representedObject = input.id
          item.state = input.id == preferred ? .on : .off
          submenu.addItem(item)
        }
      }
      return submenu
    }

    @objc private func contextStartDictation() { CapturePanel.onStartDictation?() }
    @objc private func contextToggleCompact() { CapturePanel.toggleCompactStyle() }
    @objc private func contextOpenStudio() { CapturePanel.onOpenStudio?() }
    @objc private func contextOpenSettings() { CapturePanel.onOpenSettings?() }

    @objc private func contextHideIdleMini() {
      UserDefaults.standard.set(false, forKey: MacPanelStyle.alwaysShowMiniKey)
      CapturePanel.syncPersistentMini(recorder)
    }

    @objc private func contextSnapAnchor(_ sender: NSMenuItem) {
      guard let raw = sender.representedObject as? String, let anchor = MacSnapAnchor(rawValue: raw)
      else { return }
      CapturePanel.snapToAnchor(anchor)
    }

    @objc private func contextResetSnap() {
      CapturePanel.snapToAnchor(nil)
    }

    private var canConfigure: Bool {
      !recorder.busy && !recorder.modal && !recorder.showingSetup && !recorder.showingExtras
    }

    @objc private func contextSelectModel(_ sender: NSMenuItem) {
      guard canConfigure, let choice = sender.representedObject as? Options else { return }
      do {
        let validated = try recorder.options.selectingMacDictation(
          choice, phase: recorder.flow.phase, hasKey: Vault.contains)
        try recorder.save(validated)
      } catch {
        recorder.notice = error.localizedDescription
      }
    }

    @objc private func contextSelectMode(_ sender: NSMenuItem) {
      guard canConfigure else { return }
      var updated = recorder.style
      updated.active = sender.representedObject as? UUID
      do {
        try recorder.saveStyle(updated)
      } catch {
        recorder.notice = error.localizedDescription
      }
    }

    @objc private func contextCycleMode() {
      guard canConfigure,
        let next = ModeCycler.next(in: recorder.style.presets, after: recorder.style.active)
      else { return }
      var updated = recorder.style
      updated.active = next.id
      do {
        try recorder.saveStyle(updated)
      } catch {
        recorder.notice = error.localizedDescription
      }
    }

    @objc private func contextSelectMic(_ sender: NSMenuItem) {
      guard let uid = sender.representedObject as? String else { return }
      var order = AudioInput.order.filter { $0 != uid }
      order.insert(uid, at: 0)
      UserDefaults.standard.set(order, forKey: "microphoneOrder")
      recorder.notice = "Preferred microphone updated for next take."
    }

    @objc private func showMicPickerMenu() {
      guard let button = micPickerButton else { return }
      let menu = buildMicSubmenu()
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    // MARK: Surface

    private func setupSurface() {
      wantsLayer = true
      innerView.translatesAutoresizingMaskIntoConstraints = false
      if usesHardwareNotch {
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
      if layoutKind == .capsule {
        let width = surfaceView.widthAnchor.constraint(equalToConstant: stripWidth)
        miniWidth = width
        NSLayoutConstraint.activate([
          width, surfaceView.centerXAnchor.constraint(equalTo: centerXAnchor),
          surfaceView.topAnchor.constraint(equalTo: topAnchor),
          surfaceView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
      } else {
        pin(surfaceView, to: self)
      }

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
      // Live preview clips to three lines with a subtle top fade mask and trailing equalizer cursor.
      previewContainer.translatesAutoresizingMaskIntoConstraints = false
      previewContainer.wantsLayer = true
      previewContainer.layer?.masksToBounds = true
      previewFadeMask.colors = [
        NSColor.black.withAlphaComponent(0.0).cgColor,
        NSColor.black.cgColor,
        NSColor.black.cgColor,
      ]
      previewFadeMask.locations = [0.0, 0.24, 1.0]
      previewFadeMask.startPoint = CGPoint(x: 0.5, y: 1.0)
      previewFadeMask.endPoint = CGPoint(x: 0.5, y: 0.0)
      previewLabel.setAccessibilityIdentifier("livePreview")
      if layoutKind != .panel { previewLabel.font = .systemFont(ofSize: 13, weight: .medium) }
      previewLabel.preferredMaxLayoutWidth = max(60, contentWidth - 18)
      equalizerCursor.translatesAutoresizingMaskIntoConstraints = false
      previewContainer.addSubview(previewLabel)
      previewContainer.addSubview(equalizerCursor)
      let previewHeight = previewContainer.heightAnchor.constraint(equalToConstant: 18)
      previewHeightConstraint = previewHeight
      NSLayoutConstraint.activate([
        previewLabel.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
        previewLabel.trailingAnchor.constraint(
          equalTo: equalizerCursor.leadingAnchor, constant: -4),
        previewLabel.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),
        equalizerCursor.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
        equalizerCursor.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -2),
        equalizerCursor.widthAnchor.constraint(equalToConstant: 14),
        equalizerCursor.heightAnchor.constraint(equalToConstant: 12),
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

      for label in [compactStatusLabel, timerLabel, modelLabel, badgeLabel, keycapLabel, cancelGuardLabel, silentMicLabel] {
        label.maximumNumberOfLines = 1
      }
      compactStatusLabel.lineBreakMode = .byTruncatingTail
      timerLabel.setContentHuggingPriority(.required, for: .horizontal)
      timerLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
      modelLabel.lineBreakMode = .byTruncatingMiddle
      badgeLabel.lineBreakMode = .byTruncatingTail

      keycapContainer.wantsLayer = true
      keycapContainer.layer?.cornerRadius = 6
      keycapContainer.layer?.borderWidth = 0.5
      keycapContainer.translatesAutoresizingMaskIntoConstraints = false
      keycapLabel.stringValue = MacAccess.activeKeycapLabel
      keycapContainer.addSubview(keycapLabel)
      NSLayoutConstraint.activate([
        keycapLabel.leadingAnchor.constraint(equalTo: keycapContainer.leadingAnchor, constant: 6),
        keycapLabel.trailingAnchor.constraint(equalTo: keycapContainer.trailingAnchor, constant: -6),
        keycapLabel.topAnchor.constraint(equalTo: keycapContainer.topAnchor, constant: 2),
        keycapLabel.bottomAnchor.constraint(equalTo: keycapContainer.bottomAnchor, constant: -2),
      ])
      keycapContainer.setContentHuggingPriority(.required, for: .horizontal)
      keycapContainer.setContentCompressionResistancePriority(.required, for: .horizontal)

      let finishSize: CGFloat
      let cancelSize: CGFloat
      switch layoutKind {
      case .panel: (finishSize, cancelSize) = (26, 26)
      case .capsule: (finishSize, cancelSize) = (26, 22)
      case .notch: (finishSize, cancelSize) = (24, 20)
      }
      let forced = usesHardwareNotch

      // Idle mini quick-record button
      let recBtn = MacClickButton(
        title: "Dictate",
        font: .systemFont(ofSize: 11.5, weight: .semibold),
        textColor: { dark, _ in MacTheme.hudPrimary(dark: dark || forced) },
        fill: { dark, active in MacTheme.hudControlFillCG(dark: dark || forced, active: active) },
        cornerRadius: 12,
        horizontalPadding: 9,
        verticalPadding: 0,
        useAutoLayout: true,
        onClick: { CapturePanel.onStartDictation?() })
      recBtn.toolTip = "Start dictation"
      recBtn.isHidden = !idleMini
      NSLayoutConstraint.activate([
        recBtn.widthAnchor.constraint(equalToConstant: ceil(recBtn.measuredSize().width)),
        recBtn.heightAnchor.constraint(equalToConstant: 24),
      ])
      self.recordMiniButton = recBtn

      // Send (Finish + Enter) button
      if layoutKind != .notch {
        let sBtn = MacClickButton(
          title: "↵",
          font: .systemFont(ofSize: 12, weight: .semibold),
          textColor: { dark, _ in MacTheme.hudPrimary(dark: dark || forced) },
          fill: { dark, active in MacTheme.hudControlFillCG(dark: dark || forced, active: active) },
          cornerRadius: finishSize / 2,
          horizontalPadding: 0,
          verticalPadding: 0,
          useAutoLayout: true,
          onClick: { [weak self] in self?.sendPressed() })
        sBtn.toolTip = "Finish and send (Enter)"
        sBtn.accessibilityText = "Finish and send"
        NSLayoutConstraint.activate([
          sBtn.widthAnchor.constraint(equalToConstant: finishSize),
          sBtn.heightAnchor.constraint(equalToConstant: finishSize),
        ])
        self.sendButton = sBtn
      }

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
      let stopLight = MacAssets.glyphStopSquareCG(
        size: stopSize, color: MacTheme.hudRecordingDotCG(dark: false))
      let stopDark = MacAssets.glyphStopSquareCG(
        size: stopSize, color: MacTheme.hudRecordingDotCG(dark: true))
      let labeled = layoutKind == .panel && contentWidth >= 350
      let finishButton = MacClickButton(
        title: labeled ? "Stop  " + MacAccess.activeKeycapLabel : "",
        font: .systemFont(ofSize: 12, weight: .medium),
        textColor: { dark, _ in MacTheme.hudPrimary(dark: dark) },
        fill: { dark, active in MacTheme.hudStopTintFillCG(dark: dark || forced, active: active) },
        cornerRadius: finishSize / 2,
        iconPointSize: stopSize,
        iconResolver: { dark in labeled ? nil : (dark || forced ? stopDark : stopLight) },
        useAutoLayout: true,
        onClick: { [weak self] in self?.finishPressed() })
      finishButton.toolTip = "Finish dictation"
      finishButton.accessibilityText = "Finish dictation"
      NSLayoutConstraint.activate([
        finishButton.widthAnchor.constraint(equalToConstant: labeled ? ceil(finishButton.measuredSize().width) + 16 : finishSize),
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
        title: labeled ? "Cancel  esc" : "",
        font: .systemFont(ofSize: 12, weight: .medium),
        textColor: { dark, _ in MacTheme.hudSecondary(dark: dark) },
        fill: { dark, active in
          active ? MacTheme.hudControlFillCG(dark: dark || forced, active: false) : MacTheme.clearCG
        },
        cornerRadius: cancelSize / 2,
        iconPointSize: cancelSize,
        iconResolver: { dark in labeled ? nil : (dark || forced ? xDark : xLight) },
        useAutoLayout: true,
        onClick: { [weak self] in self?.cancelPressed() })
      cancelButton.toolTip = "Cancel recording (Esc)"
      cancelButton.accessibilityText = "Cancel recording"
      NSLayoutConstraint.activate([
        cancelButton.widthAnchor.constraint(equalToConstant: labeled ? 78 : cancelSize),
        cancelButton.heightAnchor.constraint(equalToConstant: cancelSize),
      ])
      self.cancelButton = cancelButton

      // Cancel-guard confirmation row (>= 30 s takes)
      cancelGuardRow.orientation = .horizontal
      cancelGuardRow.alignment = .centerY
      cancelGuardRow.spacing = 6
      cancelGuardRow.translatesAutoresizingMaskIntoConstraints = false
      cancelGuardLabel.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
      cancelGuardLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      let discardBtn = MacClickButton(
        title: "Discard",
        font: .systemFont(ofSize: 11.5, weight: .semibold),
        textColor: { dark, _ in NSColor(cgColor: MacTheme.hudRecordingDotCG(dark: dark || forced)) ?? .systemRed },
        fill: { dark, active in MacTheme.hudStopTintFillCG(dark: dark || forced, active: active) },
        cornerRadius: 11,
        horizontalPadding: 9,
        verticalPadding: 0,
        useAutoLayout: true,
        onClick: { [weak self] in self?.confirmDiscardPressed() })
      NSLayoutConstraint.activate([
        discardBtn.widthAnchor.constraint(equalToConstant: ceil(discardBtn.measuredSize().width)),
        discardBtn.heightAnchor.constraint(equalToConstant: 22),
      ])
      let resumeBtn = MacClickButton(
        title: "Resume",
        font: .systemFont(ofSize: 11.5, weight: .semibold),
        textColor: { dark, _ in MacTheme.hudPrimary(dark: dark || forced) },
        fill: { dark, active in MacTheme.hudControlFillCG(dark: dark || forced, active: active) },
        cornerRadius: 11,
        horizontalPadding: 9,
        verticalPadding: 0,
        useAutoLayout: true,
        onClick: { [weak self] in self?.resumeRecordingPressed() })
      NSLayoutConstraint.activate([
        resumeBtn.widthAnchor.constraint(equalToConstant: ceil(resumeBtn.measuredSize().width)),
        resumeBtn.heightAnchor.constraint(equalToConstant: 22),
      ])
      self.discardConfirmButton = discardBtn
      self.resumeButton = resumeBtn
      cancelGuardRow.addArrangedSubview(cancelGuardLabel)
      cancelGuardRow.addArrangedSubview(resumeBtn)
      cancelGuardRow.addArrangedSubview(discardBtn)
      cancelGuardRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
      cancelGuardRow.isHidden = true

      // Silent-mic alert + inline mic picker row
      silentMicRow.orientation = .horizontal
      silentMicRow.alignment = .centerY
      silentMicRow.spacing = 6
      silentMicRow.translatesAutoresizingMaskIntoConstraints = false
      silentMicLabel.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
      let micBtn = MacClickButton(
        title: "Switch mic ▾",
        font: .systemFont(ofSize: 11, weight: .semibold),
        textColor: { dark, _ in MacTheme.hudPrimary(dark: dark || forced) },
        fill: { dark, active in MacTheme.hudControlFillCG(dark: dark || forced, active: active) },
        cornerRadius: 10,
        horizontalPadding: 8,
        verticalPadding: 0,
        useAutoLayout: true,
        onClick: { [weak self] in self?.showMicPickerMenu() })
      NSLayoutConstraint.activate([
        micBtn.widthAnchor.constraint(equalToConstant: ceil(micBtn.measuredSize().width)),
        micBtn.heightAnchor.constraint(equalToConstant: 20),
      ])
      self.micPickerButton = micBtn
      silentMicRow.addArrangedSubview(silentMicLabel)
      silentMicRow.addArrangedSubview(micBtn)
      silentMicRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
      silentMicRow.isHidden = true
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

    private var growsUpward: Bool {
      if let snapAnchor { return snapAnchor.expandsUpward }
      return !style.anchorsAtTop
    }

    func refreshIdleKeycap() {
      guard idleMini else { return }
      keycapLabel.stringValue = MacAccess.activeKeycapLabel
    }

    func updateSnapAnchor(_ anchor: MacSnapAnchor?) {
      guard !usesHardwareNotch else { return }
      let wasUpward = growsUpward
      snapAnchor = anchor
      guard growsUpward != wasUpward else { return }
      let sections: [NSView]
      switch layoutKind {
      case .panel:
        return
      case .capsule:
        guard let capsuleRow = capsuleControlRow else { return }
        sections =
          growsUpward
          ? [previewContainer, divider, silentMicRow, cancelGuardRow, capsuleRow]
          : [capsuleRow, cancelGuardRow, silentMicRow, divider, previewContainer]
      case .notch:
        return
      }
      for subview in stack.arrangedSubviews {
        stack.removeArrangedSubview(subview)
        subview.removeFromSuperview()
      }
      for section in sections { stack.addArrangedSubview(section) }
      layoutSubtreeIfNeeded()
    }

    // MARK: A. Panel

    private func setupPanelLayout() {
      stack.spacing = 8

      waveform.stationaryBarCount = 96
      classicStage.translatesAutoresizingMaskIntoConstraints = false
      for view in [waveform, previewContainer, silentMicRow, cancelGuardRow] {
        classicStage.addSubview(view)
        view.centerXAnchor.constraint(equalTo: classicStage.centerXAnchor).isActive = true
        if view === previewContainer {
          view.topAnchor.constraint(equalTo: classicStage.topAnchor, constant: 4).isActive = true
        } else {
          view.centerYAnchor.constraint(equalTo: classicStage.centerYAnchor).isActive = true
        }
      }
      NSLayoutConstraint.activate([
        classicStage.widthAnchor.constraint(equalToConstant: contentWidth),
        classicStage.heightAnchor.constraint(equalToConstant: 62),
        waveform.heightAnchor.constraint(equalToConstant: 36),
        waveform.widthAnchor.constraint(equalToConstant: contentWidth - 18),
      ])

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

      let controlRow = horizontalRow(spacing: 8)
      controlRow.addArrangedSubview(songbirdBadge)
      controlRow.addArrangedSubview(textStack)
      if let swapButton { controlRow.addArrangedSubview(swapButton) }
      if let sendButton { controlRow.addArrangedSubview(sendButton) }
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
      controlRow.heightAnchor.constraint(equalToConstant: 30).isActive = true
      stack.addArrangedSubview(classicStage)
      stack.addArrangedSubview(controlRow)
    }

    // MARK: B. Mini (bottom capsule)

    private func setupCapsuleLayout() {
      stack.spacing = 7

      waveform.stationaryBarCount = 28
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

      let capsuleRow = horizontalRow(spacing: 7)
      capsuleRow.addArrangedSubview(songbird)
      capsuleRow.addArrangedSubview(recordingDot)
      capsuleRow.addArrangedSubview(waveform)
      capsuleRow.addArrangedSubview(timerLabel)
      capsuleRow.addArrangedSubview(statusLabel)
      capsuleRow.addArrangedSubview(keycapContainer)
      if let recordMiniButton { capsuleRow.addArrangedSubview(recordMiniButton) }
      if let swapButton { capsuleRow.addArrangedSubview(swapButton) }
      if let sendButton { capsuleRow.addArrangedSubview(sendButton) }
      if let translateButton {
        capsuleRow.addArrangedSubview(translateButton)
        capsuleRow.setCustomSpacing(5, after: translateButton)
      }
      if let finishButton, let cancelButton {
        capsuleRow.addArrangedSubview(finishButton)
        capsuleRow.addArrangedSubview(cancelButton)
        capsuleRow.setCustomSpacing(5, after: finishButton)
      }
      capsuleRow.setCustomSpacing(5, after: songbird)
      capsuleRow.setCustomSpacing(8, after: recordingDot)
      NSLayoutConstraint.activate([
        capsuleRow.heightAnchor.constraint(equalToConstant: 30),
        capsuleRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
      ])
      capsuleRow.wantsLayer = true
      capsuleRow.layer?.masksToBounds = false
      capsuleControlRow = capsuleRow

      let sections: [NSView] =
        growsUpward
        ? [previewContainer, divider, silentMicRow, cancelGuardRow, capsuleRow]
        : [capsuleRow, cancelGuardRow, silentMicRow, divider, previewContainer]
      for section in sections { stack.addArrangedSubview(section) }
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
      if let translateButton { rightWing.addArrangedSubview(translateButton) }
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

      statusLabel.maximumNumberOfLines = 3
      statusLabel.lineBreakMode = .byWordWrapping
      statusLabel.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
      statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

      let notchResultRow = horizontalRow(spacing: 8)
      notchResultRow.addArrangedSubview(statusLabel)
      if let swapButton { notchResultRow.addArrangedSubview(swapButton) }
      notchResultRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

      stack.addArrangedSubview(wingRow)
      stack.addArrangedSubview(cancelGuardRow)
      stack.addArrangedSubview(silentMicRow)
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
      keycapLabel.textColor = MacTheme.hudSecondary(dark: dark)
      cancelGuardLabel.textColor = MacTheme.hudPrimary(dark: dark)
      silentMicLabel.textColor = NSColor.systemOrange
      badgeContainer.layer?.backgroundColor = MacTheme.hudControlFillCG(dark: dark, active: false)
      keycapContainer.layer?.backgroundColor = MacTheme.hudControlFillCG(dark: dark, active: false)
      keycapContainer.layer?.borderColor = MacTheme.separatorCG(dark: dark)
      songbirdBadge.layer?.backgroundColor = MacTheme.hudControlFillCG(dark: dark, active: false)
      divider.layer?.backgroundColor = MacTheme.separatorCG(dark: dark)
      recordingDot.layer?.backgroundColor = MacTheme.hudRecordingDotCG(dark: dark)
      waveform.barColor = MacTheme.hudWaveformCG(dark: dark)
      equalizerCursor.barColor = MacTheme.hudWaveformCG(dark: dark)
      songbird.forceDark = usesHardwareNotch
      songbird.needsDisplay = true
      effectView?.layer?.borderColor = MacTheme.windowBorderCG(dark: dark)
      if usesHardwareNotch {
        surfaceView.layer?.backgroundColor = MacTheme.notchFillCG
        surfaceView.layer?.borderColor = MacTheme.notchBorderCG
      }
      CATransaction.commit()
      recordMiniButton?.updateVisuals()
      sendButton?.updateVisuals()
      translateButton?.updateVisuals()
      swapButton?.updateVisuals()
      finishButton?.updateVisuals()
      cancelButton?.updateVisuals()
      discardConfirmButton?.updateVisuals()
      resumeButton?.updateVisuals()
      micPickerButton?.updateVisuals()
    }

    // MARK: State

    private var phase: Flow.Phase {
      guard let session else { return .idle }
      return recorder.flow.id == session ? recorder.flow.phase : .idle
    }

    var preferredHeight: CGFloat {
      layoutSubtreeIfNeeded()
      let fitted = ceil(stack.fittingSize.height + topPadding + bottomPadding)
      let minimum: CGFloat =
        switch layoutKind {
        case .panel: 122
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

    @discardableResult
    func handleCancelRequest() -> Bool {
      let currentPhase = phase
      guard currentPhase != .idle, recorder.flow.canCancel else { return false }
      if confirmingCancel {
        confirmingCancel = false
        recorder.cancel()
        return true
      }
      if CancelGuardPolicy.requiresConfirmation(elapsedSeconds: recorder.seconds, phase: currentPhase)
      {
        confirmingCancel = true
        refresh()
      } else {
        recorder.cancel()
      }
      return true
    }

    private func refresh(resizeWindow: Bool = true) {
      let currentPhase = phase
      let recording = currentPhase == .recording
      if !recording { confirmingCancel = false }
      let result = recorder.shortcutResult
      let livePreview = recorder.flow.livePreview(
        route: recorder.options.route, text: recorder.text, draft: recorder.draft)
      let preview =
        currentPhase == .translating && livePreview.isEmpty && !recorder.original.isEmpty
        ? String(recorder.original.suffix(256))
        : livePreview
      let showPreview = !idleMini && currentPhase != .idle && !preview.isEmpty
      previewContainer.isHidden = !showPreview
      previewLabel.alphaValue = currentPhase == .translating ? 0.5 : 1.0
      equalizerCursor.isHidden = !(showPreview && (recording || currentPhase == .finishing))
      equalizerCursor.isAnimating = !equalizerCursor.isHidden
      if showPreview {
        previewLabel.stringValue = preview
        let font = previewLabel.font ?? NSFont.systemFont(ofSize: 14, weight: .medium)
        let measured = (preview as NSString).boundingRect(
          with: NSSize(width: max(60, contentWidth - 18), height: 1000),
          options: [.usesLineFragmentOrigin, .usesFontLeading],
          attributes: [.font: font]
        ).height
        let line = ceil(font.ascender - font.descender + font.leading)
        let clampedHeight = min(line * 3 + 2, max(line, ceil(measured + 2)))
        previewHeightConstraint?.constant = clampedHeight
        if measured > line * 2.5 {
          previewFadeMask.frame = NSRect(x: 0, y: 0, width: contentWidth, height: clampedHeight)
          previewContainer.layer?.mask = previewFadeMask
        } else {
          previewContainer.layer?.mask = nil
        }
      } else {
        previewContainer.layer?.mask = nil
      }

      // Cancel guard & silent mic banners
      cancelGuardRow.isHidden = !confirmingCancel
      if confirmingCancel {
        cancelGuardLabel.stringValue = "Discard \(Self.clock(recorder.seconds)) recording?"
      }
      let showSilentMic =
        !idleMini && !confirmingCancel
        && SilentMicPolicy.shouldWarn(
          phase: currentPhase,
          elapsedSeconds: recorder.seconds,
          hadSignal: recorder.microphoneHistory.hasObservedSignal,
          hasPreview: !preview.isEmpty)
      silentMicRow.isHidden = !showSilentMic

      recordingDot.isHidden = !recording
      let capsuleHoverActive = layoutKind != .capsule || isHovered || confirmingCancel
      let showsFinish = recording && capsuleHoverActive
      let showsSend = recording && sendButton != nil && (layoutKind == .panel || isHovered)
      let showsTranslate = recording && translateButton != nil && capsuleHoverActive
      let showsCancel = !idleMini && currentPhase != .idle && recorder.flow.canCancel && capsuleHoverActive
      let swapTitle = !idleMini && currentPhase == .idle ? recorder.cursorSwapTitle : nil
      recordMiniButton?.isHidden = !(idleMini && isHovered)
      keycapContainer.isHidden = !(idleMini && !isHovered)
      keycapLabel.stringValue = MacAccess.activeKeycapLabel
      sendButton?.isHidden = !showsSend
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
        if idleMini {
          "Ready"
        } else {
          switch currentPhase {
          case .preparing: "Connecting…"
          case .recording: "Listening · " + Self.clock(recorder.seconds)
          case .finishing: "Finishing…"
          case .translating: translatingStatus
          case .delivering: "Inserting…"
          case .idle: result
          }
        }

      switch layoutKind {
      case .panel:
        previewContainer.isHidden = !showPreview || confirmingCancel || showSilentMic
        waveform.isHidden = !recording || showPreview || confirmingCancel || showSilentMic
        statusLabel.stringValue = recording ? recorder.options.route.dictationTitle : statusText
        statusLabel.maximumNumberOfLines = 1
        statusLabel.lineBreakMode = .byTruncatingTail
        badgeContainer.isHidden = true
        modelLabel.isHidden = true
        finishButton?.isHidden = !showsFinish || confirmingCancel
        cancelButton?.isHidden = !showsCancel || confirmingCancel
        statusLabel.preferredMaxLayoutWidth = max(60, contentWidth - 240)
      case .capsule:
        divider.isHidden = !showPreview
        waveform.isHidden = !recording
        timerLabel.isHidden = true
        recordingDot.isHidden = true
        songbird.isHidden = recording && !confirmingCancel
        keycapContainer.isHidden = !idleMini || !isHovered
        statusLabel.isHidden = recording || idleMini
        let wide = showPreview || confirmingCancel || showSilentMic || (!recording && !idleMini)
        let width = wide || isHovered ? stripWidth : (idleMini ? 44 : 112)
        if let miniWidth, miniWidth.constant != width {
          if window == nil || wide || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            miniWidth.constant = width
          } else {
            NSAnimationContext.runAnimationGroup { context in
              context.duration = isHovered ? Self.miniHoverRevealDuration : Self.miniHoverCollapseDuration
              context.timingFunction = CAMediaTimingFunction(name: .easeOut)
              miniWidth.animator().constant = width
            }
          }
        }
        timerLabel.stringValue = Self.clock(recorder.seconds)
        statusLabel.stringValue = recording ? "" : statusText
        setCornerRadius(showPreview || confirmingCancel || showSilentMic ? 18 : 22)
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

    @objc private func sendPressed() {
      recorder.stop(sendAfter: true)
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
      handleCancelRequest()
    }

    @objc private func confirmDiscardPressed() {
      confirmingCancel = false
      recorder.cancel()
    }

    @objc private func resumeRecordingPressed() {
      confirmingCancel = false
      refresh()
    }
  }
#endif
