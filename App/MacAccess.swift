#if os(macOS)
  import Carbon
  import AppKit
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
  struct MacTarget {
    let pid: pid_t
    private let field: AXUIElement?

    init(_ pid: pid_t) {
      self.pid = pid
      field = Self.focused(pid)
    }

    private static func focused(_ pid: pid_t) -> AXUIElement? {
      guard AXIsProcessTrusted() else { return nil }
      let app = AXUIElementCreateApplication(pid)
      var item: CFTypeRef?
      guard
        AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &item)
          == .success,
        let item, CFGetTypeID(item) == AXUIElementGetTypeID()
      else { return nil }
      return (item as! AXUIElement)
    }

    func deliver(_ text: String) -> Delivery {
      let sameApp = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
      let now = sameApp ? Self.focused(pid) : nil
      var role: CFTypeRef?
      if let now { AXUIElementCopyAttributeValue(now, kAXSubroleAttribute as CFString, &role) }
      let sameField = field.map { original in now.map { CFEqual(original, $0) } ?? false } ?? false
      let choice = Delivery.choose(
        sameApp: sameApp, sameField: sameField,
        secure: (role as? String) == kAXSecureTextFieldSubrole, canInsert: field != nil)
      if choice == .insert, let field {
        let status = AXUIElementSetAttributeValue(
          field, kAXSelectedTextAttribute as CFString, text as CFString)
        return status == .success ? .insert : .clipboard
      }
      return choice
    }
  }

  /// A nonactivating panel leaves the destination app and its insertion point alone.
  @MainActor
  enum CapturePanel {
    private static let panel: NSPanel = {
      let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 288, height: 60),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      panel.hidesOnDeactivate = false
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.level = .floating
      panel.collectionBehavior = [
        .canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle,
      ]
      return panel
    }()
    private static var dismiss: Task<Void, Never>?

    static func show(_ recorder: Recorder) {
      dismiss?.cancel()
      guard let frame = NSScreen.main?.visibleFrame else { return }
      panel.contentView = NSHostingView(rootView: CaptureStrip(recorder: recorder))
      panel.setFrame(
        NSRect(x: frame.midX - 144, y: frame.minY + 26, width: 288, height: 60), display: true)
      panel.orderFrontRegardless()
    }

    static func finish() {
      dismiss?.cancel()
      dismiss = Task {
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        panel.orderOut(nil)
        panel.contentView = nil
      }
    }
  }

  private struct CaptureStrip: View {
    var recorder: Recorder
    private var label: String {
      switch recorder.flow.phase {
      case .preparing: "Connecting…"
      case .recording: "Listening · \(recorder.seconds)s"
      case .finishing: "Finishing…"
      case .idle: recorder.shortcutResult
      }
    }
    var body: some View {
      HStack(spacing: 10) {
        Image("Songbird").resizable().frame(width: 32, height: 32).clipShape(Circle())
        Text(label).font(.headline).lineLimit(2)
        Spacer()
        if recorder.flow.phase == .recording {
          Button("Finish", systemImage: "stop.circle.fill") { recorder.stop() }
            .labelStyle(.iconOnly).font(.title2).foregroundStyle(.orange)
        }
        if recorder.busy {
          Button("Cancel", systemImage: "xmark") { recorder.cancel() }.labelStyle(.iconOnly)
        }
      }.padding(.horizontal, 18).frame(width: 288, height: 56)
        .foregroundStyle(.white).buttonStyle(.plain).background(Color.song, in: Capsule())
    }
  }
#endif
