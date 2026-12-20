#if os(iOS)
  import AVFoundation
  import SwiftUI
#else
  import AudioToolbox
  import CoreAudio
  import Foundation
#endif
import YapperCore

struct AudioInput: Identifiable, Sendable {
  let id: String
  let name: String
  #if os(macOS)
    let device: AudioDeviceID

    private static func property(
      _ selector: AudioObjectPropertySelector, input: Bool = false
    ) -> AudioObjectPropertyAddress {
      AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: input ? kAudioDevicePropertyScopeInput : kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    }
    private static func string(
      _ selector: AudioObjectPropertySelector, on device: AudioDeviceID
    ) -> String? {
      var address = property(selector)
      var label: Unmanaged<CFString>?
      var count = UInt32(MemoryLayout.size(ofValue: label))
      guard AudioObjectGetPropertyData(device, &address, 0, nil, &count, &label) == noErr,
        let label
      else { return nil }
      return label.takeRetainedValue() as String
    }
    static func list() -> [Self] {
      var address = property(kAudioHardwarePropertyDevices)
      let system = AudioObjectID(kAudioObjectSystemObject)
      var size: UInt32 = 0
      guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0
      else { return [] }
      var ids = Array(
        repeating: AudioDeviceID(0), count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
      guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else {
        return []
      }
      return ids.compactMap { device in
        var streams = property(kAudioDevicePropertyStreams, input: true)
        var length: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &length) == noErr,
          length > 0,
          let id = string(kAudioDevicePropertyDeviceUID, on: device),
          let name = string(kAudioObjectPropertyName, on: device)
        else { return nil }
        return Self(id: id, name: name, device: device)
      }
    }

    static func preferredUID() -> String? {
      let saved = order
      guard !saved.isEmpty else { return nil }
      return InputPriority.first(saved, available: Set(list().map(\.id)))
    }

    static func activeInputIsBuiltIn() -> Bool {
      let device: AudioDeviceID
      if let uid = preferredUID(), let match = list().first(where: { $0.id == uid }) {
        device = match.device
      } else {
        var address = property(kAudioHardwarePropertyDefaultInputDevice)
        var defaultDevice = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
          AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &defaultDevice
        ) == noErr, defaultDevice != kAudioObjectUnknown else {
          return false
        }
        device = defaultDevice
      }
      var transportAddress = property(kAudioDevicePropertyTransportType)
      var transport: UInt32 = 0
      var size = UInt32(MemoryLayout<UInt32>.size)
      guard AudioObjectGetPropertyData(device, &transportAddress, 0, nil, &size, &transport) == noErr
      else { return false }
      return transport == kAudioDeviceTransportTypeBuiltIn
    }
  #else
    static func list() -> [Self] {
      (AVAudioSession.sharedInstance().availableInputs ?? []).map {
        Self(id: $0.uid, name: $0.portName)
      }
    }
  #endif
  static var order: [String] { UserDefaults.standard.stringArray(forKey: "microphoneOrder") ?? [] }

  #if os(iOS)
    @MainActor static func configure(_ input: AVAudioInputNode) throws {
      guard !order.isEmpty else { return }
      let devices = list()
      guard let uid = InputPriority.first(order, available: Set(devices.map(\.id))) else { return }
      let session = AVAudioSession.sharedInstance()
      try session.setPreferredInput(session.availableInputs?.first(where: { $0.uid == uid }))
    }
  #endif
}

#if os(iOS)
  /// The voice isolation switch for Settings. Rows only, so Settings chooses the section, and
  /// the switch writes nothing but its binding.
  struct VoiceIsolationRows: View {
    /// Read with the switch off as well, so it is worded as what turning it on does. The
    /// keyboard records from iOS 26 only.
    static var note: String {
      var uses = "The app uses Apple’s sound isolation"
      if #available(iOS 26.0, *) { uses += " and the Yapperly keyboard uses Apple’s voice processing" }
      return
        "When this is on, Yapperly keeps your voice and reduces background sound on this device before the audio is transcribed. "
        + uses
        + ". It does not change where audio goes and is separate from Mic Mode in Control Center."
    }

    @Binding var isOn: Bool
    var showsNote = true

    var body: some View {
      Toggle("Voice isolation", isOn: $isOn)
      if showsNote { Text(Self.note).font(.footnote).foregroundStyle(.secondary) }
    }
  }

  struct InputsSheet: View {
    @State private var devices = AudioInput.list()
    @State private var order = AudioInput.order
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    var body: some View {
      NavigationStack {
        Form {
          Section("Preferred microphones") {
            Text(
              "The first connected microphone wins. If none are available, Yapperly follows the system input."
            )
            .font(.callout)
            ForEach(order, id: \.self) { id in
              HStack {
                Text(devices.first { $0.id == id }?.name ?? "Disconnected input")
                Spacer()
                Button("First") {
                  order.removeAll { $0 == id }
                  order.insert(id, at: 0)
                }
                Button("Remove") { order.removeAll { $0 == id } }
              }.buttonStyle(.borderless)
            }
            Button("Use system default") { order = [] }.disabled(order.isEmpty)
          }
          Section("Available inputs") {
            ForEach(devices.filter { !order.contains($0.id) }) { item in
              Button(item.name, systemImage: "plus.circle") { order.append(item.id) }
            }
            Button("Refresh microphones") {
              Task {
                do {
                  let refreshed = try await Task.detached(priority: .userInitiated) {
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
                    try session.setActive(true)
                    let found = AudioInput.list()
                    try session.setActive(false, options: .notifyOthersOnDeactivation)
                    return found
                  }.value
                  devices = refreshed
                  message = ""
                } catch { message = error.localizedDescription }
              }
            }
            if !message.isEmpty { Text(message) }
          }
        }.formStyle(.grouped)
          .navigationTitle("Microphones")
          .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
              Button("Save") {
                UserDefaults.standard.set(order, forKey: "microphoneOrder")
                dismiss()
              }
            }
          }
      }
    }
  }
#endif
