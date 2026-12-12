#if os(macOS)
  import Carbon
  import AppKit
  import SwiftUI
  import YapperCore

  @MainActor
  enum MacAccess {
    private static var hotKey: EventHotKeyRef?
    private static var handler: EventHandlerRef?
    private static var callback: (() -> Void)?
    static func register(_ action: @escaping () -> Void) -> Bool {
      callback = action
      if hotKey != nil { return true }
      var spec = EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      let result = InstallEventHandler(
        GetApplicationEventTarget(),
        { _, event, _ in
          var key = EventHotKeyID()
          guard
            GetEventParameter(
              event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
              nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
            key.signature == 0x5941_5050
          else { return OSStatus(eventNotHandledErr) }
          Task { @MainActor in MacAccess.callback?() }
          return noErr
        }, 1, &spec, nil, &handler)
      guard result == noErr else { return false }
      return RegisterEventHotKey(
        UInt32(kVK_Space), UInt32(controlKey | optionKey),
        EventHotKeyID(signature: 0x5941_5050, id: 1), GetApplicationEventTarget(), 0, &hotKey)
        == noErr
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
