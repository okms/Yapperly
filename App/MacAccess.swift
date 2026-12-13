#if os(macOS)
  import AppKit
  import AudioToolbox
  import Carbon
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
    private static var handler: EventHandlerRef?
    private static var local: Any?
    private static var global: Any?
    private static var timer: Task<Void, Never>?
    private static var gesture = DictationGesture()
    private static var callback: ((DictationGesture.Action) -> Void)?
    private static var mode = DictationMode.both
    private static var selected: DictationKey?
    private static var generation: UInt32 = 0
    private static var soundIDs: [String: SystemSoundID] = [:]

    static var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }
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
      if selected == key {
        event(.interrupt)
        mode = newMode
        return true
      }
      var replacement: EventHotKeyRef?
      if let (code, flags) = key.chord {
        guard installHandler(),
          RegisterEventHotKey(
            UInt32(code), UInt32(flags),
            EventHotKeyID(signature: 0x5941_5050, id: generation &+ 1),
            GetApplicationEventTarget(), 0, &replacement) == noErr
        else { return false }
      }
      event(.interrupt)
      generation &+= 1
      if let hotKey { UnregisterEventHotKey(hotKey) }
      hotKey = replacement
      if let local { NSEvent.removeMonitor(local) }
      if let global { NSEvent.removeMonitor(global) }
      local = nil
      global = nil
      mode = newMode
      selected = key
      if key.modifier != nil {
        let mask: NSEvent.EventTypeMask = [
          .flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown,
        ]
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { input in
          MainActor.assumeIsolated { observe(input) }
          return input
        }
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { input in
          MainActor.assumeIsolated {
            // Without trust a partial event stream could mistake a chord for a tap.
            if AXIsProcessTrusted() { observe(input) }
          }
        }
      }
      return true
    }

    private static func observe(_ input: NSEvent) {
      guard let (code, flag) = selected?.modifier else { return }
      guard input.type == .flagsChanged, input.keyCode == UInt16(code) else {
        event(.interrupt)
        return
      }
      let flags = input.modifierFlags.intersection([.command, .option, .control, .shift, .function])
      if flags == flag {
        event(.down)
      } else if flags.isEmpty {
        event(.up)
      } else {
        event(.interrupt)
      }
    }

    private static func event(_ input: DictationGesture.Input) {
      if input == .up || input == .interrupt {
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
            if id == MacAccess.generation { MacAccess.event(pressed ? .down : .up) }
          }
          return noErr
        }, 2, &specs, nil, &handler) == noErr
    }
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
    let beforeCursor: String
    let afterCursor: String
    private let prefersPaste: Bool
    private let isPasteableRole: Bool
    private let pid: pid_t?
    private let field: AXUIElement?
    private let board: NSPasteboard
    private let before: CursorState?
    private var originalCount = 0
    private var writtenCount: Int?
    private var previous: [NSPasteboardItem]?
    private var insertionAttempted = false

    // A shortcut with no external target still needs a panel and clipboard delivery.
    init(board: NSPasteboard = .general, captureCursorText: Bool = false) {
      self.board = board
      let front = NSWorkspace.shared.frontmostApplication
      let app = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
      // Electron editors may acknowledge AXSelectedText without updating their document.
      if let bundleURL = app?.bundleURL {
        let path = bundleURL.path
        if let cached = Self.electronCache[path] {
          prefersPaste = cached
        } else {
          let isElectron = FileManager.default.fileExists(
            atPath: bundleURL.appendingPathComponent(
              "Contents/Frameworks/Electron Framework.framework"
            ).path)
          Self.electronCache[path] = isElectron
          prefersPaste = isElectron
        }
      } else {
        prefersPaste = false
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
          if captureCursorText {
            let surrounding = Self.readSurroundingText(of: focus, state: snapshot.state)
            beforeCursor = surrounding.before
            afterCursor = surrounding.after
          } else {
            beforeCursor = ""
            afterCursor = ""
          }
        } else {
          field = nil
          before = nil
          isPasteableRole = false
          beforeCursor = ""
          afterCursor = ""
        }
      } else {
        field = nil
        before = nil
        isPasteableRole = false
        beforeCursor = ""
        afterCursor = ""
      }
    }

    func capturedContext(options: Options, vocabulary: [String]) -> DictationContext {
      DictationContext(
        beforeCursor: options.includeCursorContext ? beforeCursor : "",
        afterCursor: options.includeCursorContext ? afterCursor : "",
        appName: options.includeAppContext ? (appName ?? "") : "",
        appBundleID: options.includeAppContext ? (bundleID ?? "") : "",
        vocabulary: options.includeVocabularyContext ? vocabulary : [],
        userPrompt: options.userPrompt
      )
    }

    /// Reads only bounded UTF-16 slices immediately before and after the caret via parameterized AX range queries.
    /// Never reads `kAXValueAttribute` or full documents, and never runs on secure fields.
    private static func readSurroundingText(
      of field: AXUIElement, state: CursorState
    ) -> (before: String, after: String) {
      let ranges = CursorContextWindow.ranges(selection: state.selection, totalCount: state.count)
      let beforeText = ranges.before.map { string(for: $0, of: field) } ?? ""
      let afterText = ranges.after.map { string(for: $0, of: field) } ?? ""
      return (beforeText, afterText)
    }

    private static func string(for range: NSRange, of field: AXUIElement) -> String {
      guard range.length > 0 else { return "" }
      var cfRange = CFRange(location: range.location, length: range.length)
      guard let axRange = AXValueCreate(.cfRange, &cfRange) else { return "" }
      var value: CFTypeRef?
      guard
        AXUIElementCopyParameterizedAttributeValue(
          field, kAXStringForRangeParameterizedAttribute as CFString, axRange, &value) == .success
      else { return "" }
      return value as? String ?? ""
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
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

    func deliver(_ text: String) async -> Delivery {
      originalCount = board.changeCount
      insertionAttempted = false
      let verdict = destination
      return await verdict.perform(
        text, to: self, allowPaste: MacAccess.pasteFallback,
        preferPaste: prefersPaste && isPasteableRole && verdict == .insert)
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
        // Ask only about the newly inserted range, never the document or surrounding text.
        guard let start = before.selection?.location else {
          return before.confirms(text, after: after, inserted: nil)
        }
        var range = CFRange(location: start, length: text.utf16.count)
        var inserted: CFTypeRef?
        if let value = AXValueCreate(.cfRange, &range) {
          AXUIElementCopyParameterizedAttributeValue(
            field, kAXStringForRangeParameterizedAttribute as CFString, value, &inserted)
        }
        if before.confirms(text, after: after, inserted: inserted as? String) { return true }
      }
      return false
    }

    func copy(_ text: String, forPaste: Bool) -> Bool {
      guard board.changeCount == originalCount else { return false }
      if forPaste && isPasteableRole { previous = snapshot() }
      guard board.changeCount == originalCount else { return false }
      let cleared = board.clearContents()
      guard board.changeCount == cleared, board.setString(text, forType: .string) else {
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
  }

  /// A nonactivating panel leaves the destination app and its insertion point alone.
  @MainActor
  enum CapturePanel {
    private static let panel: NSPanel = {
      let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
      panel.colorSpace = .sRGB
      panel.depthLimit = .twentyfourBitRGB
      panel.displaysWhenScreenProfileChanges = false
      panel.hidesOnDeactivate = false
      panel.becomesKeyOnlyIfNeeded = true
      panel.isOpaque = false
      panel.backgroundColor = MacTheme.clear
      panel.level = .floating
      panel.collectionBehavior = [
        .canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle,
      ]
      return panel
    }()
    private static var dismiss: Task<Void, Never>?

    static func show(_ recorder: Recorder, on target: NSScreen?) {
      dismiss?.cancel()
      let pointer = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
      guard let frame = (target ?? pointer ?? NSScreen.main)?.visibleFrame,
        let session = recorder.flow.id
      else { return }
      let width = min(416, frame.width - 32)
      panel.colorSpace = .sRGB
      let strip = CaptureStripView(recorder: recorder, session: session, width: width)
      panel.contentView = strip
      let initialHeight = strip.preferredHeight
      panel.setFrame(
        NSRect(x: frame.midX - width / 2, y: frame.minY + 26, width: width, height: initialHeight),
        display: true)
      panel.orderFrontRegardless()
    }

    static func resize(height: CGFloat) {
      let rounded = ceil(height)
      guard rounded > 0, panel.frame.height != rounded else { return }
      var frame = panel.frame
      frame.size.height = rounded
      panel.setFrame(frame, display: true)
    }

    static func finish() {
      dismiss?.cancel()
      dismiss = Task {
        do { try await Task.sleep(for: .seconds(4)) } catch { return }
        panel.orderOut(nil)
        (panel.contentView as? CaptureStripView)?.detach()
        panel.contentView = nil
        MacMemory.relievePressure()
      }
    }
  }

  /// Pure AppKit floating dictation strip (zero SwiftUI / AttributeGraph).
  @MainActor
  private final class CaptureStripView: NSView {
    private let recorder: Recorder
    private let session: UUID
    private let stripWidth: CGFloat
    private var stateToken: UUID?
    private var waveformToken: UUID?

    private let backgroundView = MacGradientView(
      cornerRadius: 21, colors: [MacTheme.song, MacTheme.songDeep])
    private let stack = NSStackView()
    private let previewContainer = NSView()
    private let previewLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 15, weight: .medium), color: MacTheme.white, wrapping: true)
    private let divider = NSView()
    private let waveform = MacWaveformView()
    private let controlRow = NSStackView()
    private let birdView = NSImageView()
    private let textStack = NSStackView()
    private let titleRow = NSStackView()
    private let statusLabel = makeMacLabel(
      "", font: .monospacedDigitSystemFont(ofSize: 14, weight: .semibold), color: MacTheme.white,
      wrapping: true)
    private let badgeContainer = NSView()
    private let badgeLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 11, weight: .semibold), color: MacTheme.white)
    private let modelLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 12), color: MacTheme.whiteAlpha(0.88))
    private var finishButton: MacClickButton!
    private var cancelButton: MacClickButton!
    private var previewHeightConstraint: NSLayoutConstraint?

    init(recorder: Recorder, session: UUID, width: CGFloat) {
      self.recorder = recorder
      self.session = session
      self.stripWidth = width
      super.init(frame: NSRect(x: 0, y: 0, width: width, height: 64))
      setupViews()
      stateToken = recorder.addStateObserver { [weak self] in self?.refresh() }
      waveformToken = recorder.addWaveformObserver { [weak self] in self?.refreshWaveform() }
      refresh()
      refreshWaveform()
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

    private func setupViews() {
      wantsLayer = true
      backgroundView.translatesAutoresizingMaskIntoConstraints = false
      addSubview(backgroundView)
      NSLayoutConstraint.activate([
        backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
        backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
        backgroundView.topAnchor.constraint(equalTo: topAnchor),
        backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])

      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 10
      stack.translatesAutoresizingMaskIntoConstraints = false
      backgroundView.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: backgroundView.leadingAnchor, constant: 16),
        stack.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor, constant: -16),
        stack.topAnchor.constraint(equalTo: backgroundView.topAnchor, constant: 13),
        stack.bottomAnchor.constraint(equalTo: backgroundView.bottomAnchor, constant: -13),
      ])

      // Live preview container clips to max 62 pt and anchors newest text at the bottom.
      previewContainer.translatesAutoresizingMaskIntoConstraints = false
      previewContainer.wantsLayer = true
      previewContainer.layer?.masksToBounds = true
      previewLabel.setAccessibilityIdentifier("livePreview")
      previewContainer.addSubview(previewLabel)
      let previewHeight = previewContainer.heightAnchor.constraint(equalToConstant: 20)
      previewHeightConstraint = previewHeight
      NSLayoutConstraint.activate([
        previewLabel.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
        previewLabel.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
        previewLabel.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),
        previewHeight,
        previewContainer.widthAnchor.constraint(equalToConstant: stripWidth - 32),
      ])

      divider.wantsLayer = true
      divider.layer?.backgroundColor = MacTheme.whiteAlphaCG(0.25)
      divider.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        divider.heightAnchor.constraint(equalToConstant: 1),
        divider.widthAnchor.constraint(equalToConstant: stripWidth - 32),
      ])

      waveform.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        waveform.heightAnchor.constraint(equalToConstant: 28),
        waveform.widthAnchor.constraint(equalToConstant: stripWidth - 32),
      ])

      // Bottom control row
      birdView.image = MacAssets.songbird(pointSize: 36)
      birdView.imageScaling = .scaleProportionallyUpOrDown
      birdView.wantsLayer = true
      birdView.layer?.cornerRadius = 18
      birdView.layer?.masksToBounds = true
      birdView.layer?.contentsFormat = .RGBA8Uint
      birdView.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        birdView.widthAnchor.constraint(equalToConstant: 36),
        birdView.heightAnchor.constraint(equalToConstant: 36),
      ])

      statusLabel.maximumNumberOfLines = 2
      statusLabel.lineBreakMode = .byWordWrapping

      badgeContainer.wantsLayer = true
      badgeContainer.layer?.backgroundColor = MacTheme.whiteAlphaCG(0.16)
      badgeContainer.layer?.cornerRadius = 9
      badgeContainer.translatesAutoresizingMaskIntoConstraints = false
      badgeLabel.lineBreakMode = .byTruncatingTail
      badgeContainer.addSubview(badgeLabel)
      NSLayoutConstraint.activate([
        badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 7),
        badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -7),
        badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 2),
        badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -2),
      ])
      badgeContainer.setContentHuggingPriority(.required, for: .horizontal)
      badgeContainer.setContentCompressionResistancePriority(.required, for: .horizontal)

      titleRow.orientation = .horizontal
      titleRow.alignment = .centerY
      titleRow.spacing = 8
      titleRow.translatesAutoresizingMaskIntoConstraints = false
      titleRow.addArrangedSubview(statusLabel)
      titleRow.addArrangedSubview(badgeContainer)

      modelLabel.lineBreakMode = .byTruncatingMiddle
      modelLabel.maximumNumberOfLines = 1

      textStack.orientation = .vertical
      textStack.alignment = .leading
      textStack.spacing = 3
      textStack.translatesAutoresizingMaskIntoConstraints = false
      textStack.addArrangedSubview(titleRow)
      textStack.addArrangedSubview(modelLabel)
      textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

      finishButton = MacClickButton(
        fill: { _, _ in MacTheme.orangeCG },
        cornerRadius: 16,
        cgIcon: MacAssets.glyphStopSquareCG(size: 12, color: MacTheme.whiteCG),
        iconPointSize: 12,
        useAutoLayout: true,
        onClick: { [weak self] in self?.finishPressed() })
      finishButton.toolTip = "Finish dictation"
      finishButton.accessibilityText = "Finish dictation"
      NSLayoutConstraint.activate([
        finishButton.widthAnchor.constraint(equalToConstant: 32),
        finishButton.heightAnchor.constraint(equalToConstant: 32),
      ])

      cancelButton = MacClickButton(
        fill: { _, _ in MacTheme.clearCG },
        cornerRadius: 12,
        image: MacAssets.glyphCircleX(size: 22, color: MacTheme.whiteCG),
        iconPointSize: 22,
        useAutoLayout: true,
        onClick: { [weak self] in self?.cancelPressed() })
      cancelButton.toolTip = "Cancel recording"
      cancelButton.accessibilityText = "Cancel recording"
      NSLayoutConstraint.activate([
        cancelButton.widthAnchor.constraint(equalToConstant: 24),
        cancelButton.heightAnchor.constraint(equalToConstant: 24),
      ])

      controlRow.orientation = .horizontal
      controlRow.alignment = .centerY
      controlRow.spacing = 12
      controlRow.translatesAutoresizingMaskIntoConstraints = false
      controlRow.addArrangedSubview(birdView)
      controlRow.addArrangedSubview(textStack)
      controlRow.addArrangedSubview(finishButton)
      controlRow.addArrangedSubview(cancelButton)
      controlRow.widthAnchor.constraint(equalToConstant: stripWidth - 32).isActive = true

      stack.addArrangedSubview(previewContainer)
      stack.addArrangedSubview(divider)
      stack.addArrangedSubview(waveform)
      stack.addArrangedSubview(controlRow)
    }

    private var phase: Flow.Phase {
      recorder.flow.id == session ? recorder.flow.phase : .idle
    }

    var preferredHeight: CGFloat {
      layoutSubtreeIfNeeded()
      return max(64, ceil(fittingSize.height))
    }

    private func refreshWaveform() {
      if phase == .recording {
        waveform.history = recorder.microphoneHistory
      }
    }

    private func refresh() {
      let currentPhase = phase
      let preview = recorder.flow.livePreview(
        route: recorder.options.route, text: recorder.text, draft: recorder.draft)
      let showPreview = currentPhase != .idle && !preview.isEmpty
      previewContainer.isHidden = !showPreview
      divider.isHidden = !showPreview
      if showPreview {
        previewLabel.stringValue = preview
        let measured = (preview as NSString).boundingRect(
          with: NSSize(width: stripWidth - 32, height: 1000),
          options: [.usesLineFragmentOrigin, .usesFontLeading],
          attributes: [.font: previewLabel.font ?? NSFont.systemFont(ofSize: 15, weight: .medium)]
        ).height
        previewHeightConstraint?.constant = min(62, max(20, ceil(measured + 2)))
      }

      waveform.isHidden = currentPhase != .recording

      let labelText: String =
        switch currentPhase {
        case .preparing: "Connecting…"
        case .recording: "Listening · \(recorder.seconds)s"
        case .finishing: "Finishing…"
        case .delivering: "Inserting…"
        case .idle: recorder.shortcutResult
        }
      statusLabel.stringValue = labelText
      badgeContainer.isHidden = currentPhase == .idle
      if currentPhase != .idle {
        badgeLabel.stringValue = recorder.options.route.dictationTitle
      }
      modelLabel.isHidden = currentPhase == .idle
      if currentPhase != .idle {
        modelLabel.stringValue = recorder.options.model
      }
      finishButton.isHidden = currentPhase != .recording
      cancelButton.isHidden = !(currentPhase != .idle && recorder.flow.canCancel)

      CapturePanel.resize(height: preferredHeight)
    }

    @objc private func finishPressed() {
      recorder.stop()
    }

    @objc private func cancelPressed() {
      recorder.cancel()
    }
  }
#endif
