#if os(macOS)
  import Carbon
  import AppKit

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
    static func insert(_ text: String, into pid: pid_t) -> Bool {
      guard AXIsProcessTrusted(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
      else { return false }
      let app = AXUIElementCreateApplication(pid)
      var item: CFTypeRef?
      guard
        AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &item)
          == .success, let item, CFGetTypeID(item) == AXUIElementGetTypeID()
      else { return false }
      return AXUIElementSetAttributeValue(
        item as! AXUIElement, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }
  }
#endif
