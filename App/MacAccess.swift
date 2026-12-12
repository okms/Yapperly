#if os(macOS)
  import Carbon
  import AppKit
  import ServiceManagement
  import SwiftUI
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

    static var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }
    static var pasteFallback: Bool {
      UserDefaults.standard.object(forKey: "pasteFallback") as? Bool ?? Delivery.defaultPasteFallback
    }

    static func setLaunchAtLogin(_ enabled: Bool) throws {
      if enabled {
        guard SMAppService.mainApp.status != .enabled else { return }
        try SMAppService.mainApp.register()
      } else if SMAppService.mainApp.status == .enabled {
        try SMAppService.mainApp.unregister()
      }
    }

    static func requestAccessibility() {
      _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static func play(_ resource: String) {
      guard UserDefaults.standard.object(forKey: "playSoundEffects") as? Bool ?? true,
        let sound = NSSound(named: NSSound.Name(resource))
      else { return }
      sound.play()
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
            UInt32(code), UInt32(flags), EventHotKeyID(signature: 0x5941_5050, id: generation &+ 1),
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
    let bundleID: String?
    private let prefersPaste: Bool
    private let pid: pid_t?
    private let field: AXUIElement?
    private let board: NSPasteboard
    private let before: CursorState?
    private var originalCount = 0
    private var writtenCount: Int?
    private var previous: [NSPasteboardItem]?

    // A shortcut with no external target still needs a panel and clipboard delivery.
    init(board: NSPasteboard = .general) {
      self.board = board
      let front = NSWorkspace.shared.frontmostApplication
      let app = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
      // Electron editors may acknowledge AXSelectedText without updating their document.
      prefersPaste = app?.bundleURL.map {
        FileManager.default.fileExists(
          atPath: $0.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
      } ?? false
      bundleID = app?.bundleIdentifier
      pid = app?.processIdentifier
      if let pid, let focus = Self.focused(pid), !Self.isSecure(focus) {
        field = focus
        before = Self.state(of: focus)
      } else {
        field = nil
        before = nil
      }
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
      let item = attribute(kAXFocusedUIElementAttribute, of: app)
        ?? attribute(kAXFocusedUIElementAttribute, of: AXUIElementCreateSystemWide())
      guard let item, CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
      let focus = item as! AXUIElement
      var owner: pid_t = 0
      guard AXUIElementGetPid(focus, &owner) == .success, owner == pid else { return nil }
      AXUIElementSetMessagingTimeout(focus, 0.25)
      return focus
    }

    private static func isSecure(_ field: AXUIElement) -> Bool {
      (attribute(kAXSubroleAttribute, of: field) as? String) == kAXSecureTextFieldSubrole
    }

    private static func state(of field: AXUIElement) -> CursorState {
      var selection: NSRange?
      if let raw = attribute(kAXSelectedTextRangeAttribute, of: field),
        CFGetTypeID(raw) == AXValueGetTypeID()
      {
        var range = CFRange()
        if AXValueGetValue(raw as! AXValue, .cfRange, &range),
          range.location >= 0, range.location != NSNotFound, range.length >= 0
        {
          selection = NSRange(location: range.location, length: range.length)
        }
      }
      let count = (attribute(kAXNumberOfCharactersAttribute, of: field) as? Int)
        .flatMap { $0 >= 0 ? $0 : nil }
      return CursorState(selection: selection, count: count)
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

    private var matchingField: AXUIElement? {
      guard let pid, let field, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
        let current = Self.focused(pid), CFEqual(current, field), !Self.isSecure(current)
      else { return nil }
      return current
    }

    private var destination: Delivery {
      let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
      let sameApp = pid != nil && front == pid
      guard sameApp, let pid, let field, let current = Self.focused(pid) else { return .clipboard }
      let sameField = CFEqual(field, current)
      let secure = Self.isSecure(current)
      return Delivery.choose(
        sameApp: sameApp, sameField: sameField, secure: secure, original: before,
        current: sameField && !secure ? Self.state(of: current) : nil)
    }

    func deliver(_ text: String) async -> Delivery {
      originalCount = board.changeCount
      return await destination.perform(
        text, to: self, allowPaste: MacAccess.pasteFallback, preferPaste: prefersPaste && canPaste)
    }

    func requestInsertion(_ text: String) -> Bool {
      guard let field else { return false }
      var writable: DarwinBoolean = false
      let selected = kAXSelectedTextAttribute as CFString
      let check = AXUIElementIsAttributeSettable(field, selected, &writable)
      if check == .success && !writable.boolValue { return false }
      guard destination == .insert else { return false }
      let result = AXUIElementSetAttributeValue(field, selected, text as CFString)
      // A timed-out editor may still complete the write. Do not send a second edit.
      return result == .success || result == .cannotComplete
    }

    func confirmInsertion(_ text: String) async -> Bool {
      guard let before, before.selection != nil || before.count != nil else { return false }
      // Give event-driven editors time to apply a posted paste without blocking the main thread.
      for delay in [0, 30, 70, 140, 260] {
        if delay > 0 {
          do { try await Task.sleep(for: .milliseconds(delay)) } catch { return false }
        }
        guard let field = matchingField else { return false }
        let after = Self.state(of: field)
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
      if forPaste && canPaste { previous = snapshot() }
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

    private var canPaste: Bool {
      guard let field, let role = Self.attribute(kAXRoleAttribute, of: field) as? String,
        [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role)
      else { return false }
      return destination == .insert
    }

    func requestPaste(_ text: String) -> Bool {
      guard let pid,
        let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
        let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
      else { return false }
      down.flags = .maskCommand
      up.flags = .maskCommand
      guard canPaste, ownsCopy(text) else { return false }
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
      panel.hidesOnDeactivate = false
      panel.becomesKeyOnlyIfNeeded = true
      panel.isOpaque = false
      panel.backgroundColor = .clear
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
      let strip = CaptureStrip(recorder: recorder, session: session, width: width)
      let view = NSHostingView(rootView: strip)
      view.sizingOptions = []
      panel.contentView = view
      panel.setFrame(
        NSRect(x: frame.midX - width / 2, y: frame.minY + 26, width: width, height: 64),
        display: true)
      panel.orderFrontRegardless()
    }

    static func resize(height: CGFloat) {
      guard height > 0, panel.frame.height != height else { return }
      var frame = panel.frame
      frame.size.height = height
      panel.setFrame(frame, display: true)
    }

    static func finish() {
      dismiss?.cancel()
      dismiss = Task {
        do { try await Task.sleep(for: .seconds(4)) } catch { return }
        panel.orderOut(nil)
        panel.contentView = nil
      }
    }
  }

  private struct CaptureStrip: View {
    let recorder: Recorder
    let session: UUID
    let width: CGFloat
    private var phase: Flow.Phase {
      recorder.flow.id == session ? recorder.flow.phase : .idle
    }
    private var label: String {
      switch phase {
      case .preparing: "Connecting…"
      case .recording: "Listening · \(recorder.seconds)s"
      case .finishing: "Finishing…"
      case .delivering: "Inserting…"
      case .idle: recorder.shortcutResult
      }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        // The panel grows upward, so keep the controls anchored to its bottom edge.
        let preview = recorder.flow.livePreview(
          route: recorder.options.route, text: recorder.text, draft: recorder.draft)
        if phase != .idle, !preview.isEmpty {
          Text(verbatim: preview)
            .font(.system(size: 15, weight: .medium)).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, maxHeight: 62, alignment: .bottomLeading)
            .clipped()
            .accessibilityIdentifier("livePreview")
          Divider().overlay(.white.opacity(0.25))
        }
        if phase == .recording {
          MicrophoneWaveform(history: recorder.microphoneHistory).frame(height: 28)
        }
        HStack(spacing: 12) {
          Image("Songbird").resizable().frame(width: 36, height: 36).clipShape(Circle())
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
              Text(label).font(.headline).monospacedDigit().lineLimit(2)
              if phase != .idle {
                Text(recorder.options.route.dictationTitle)
                  .font(.caption.weight(.semibold)).lineLimit(1)
                  .padding(.horizontal, 7).padding(.vertical, 2)
                  .background(.white.opacity(0.16), in: Capsule())
              }
            }
            if phase != .idle {
              Text(verbatim: recorder.options.model)
                .font(.callout).foregroundStyle(.white.opacity(0.88))
                .lineLimit(1).truncationMode(.middle)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
          if phase == .recording {
            Button { recorder.stop() } label: {
              Image(systemName: "stop.fill")
                .font(.system(size: 13, weight: .bold))
                .frame(width: 32, height: 32).background(.orange, in: Circle())
            }.accessibilityLabel("Finish dictation").help("Finish dictation")
          }
          if phase != .idle && recorder.flow.canCancel {
            Button("Cancel recording", systemImage: "xmark.circle.fill") { recorder.cancel() }
              .labelStyle(.iconOnly).font(.title2).help("Cancel recording")
          }
        }
      }
      .padding(.horizontal, 16).padding(.vertical, 13)
      .frame(width: width).fixedSize(horizontal: false, vertical: true)
      .foregroundStyle(.white).buttonStyle(.plain)
      .background(Color.song.gradient, in: RoundedRectangle(cornerRadius: 21))
      .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
        CapturePanel.resize(height: height)
      }
    }
  }
#endif
