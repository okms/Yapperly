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

    static var stereoMinutes: Int {
      let saved = UserDefaults.standard.integer(forKey: "stereoHFPMinutes")
      return (1...60).contains(saved) ? saved : 5
    }

    @MainActor static func prepareStereo(_ capture: BtfoClient.Capture, uid: String? = nil) async {
      guard UserDefaults.standard.bool(forKey: "stereoHFP") else { return }
      let input: Self?
      if let uid {
        input = list().first { $0.id == uid }
      } else {
        var address = property(kAudioHardwarePropertyDefaultInputDevice)
        var device: AudioDeviceID = 0
        var size = UInt32(MemoryLayout.size(ofValue: device))
        guard AudioObjectGetPropertyData(
          AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        ) == noErr else { return }
        input = list().first { $0.device == device }
      }
      guard let input, input.isAirPods else { return }
      await BtfoClient.shared.begin(capture, input: input.device, minutes: stereoMinutes)
    }

    private var isAirPods: Bool {
      var address = Self.property(kAudioDevicePropertyTransportType)
      var transport: UInt32 = 0
      var size = UInt32(MemoryLayout.size(ofValue: transport))
      guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr,
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
      else { return false }
      let model = [kAudioObjectPropertyModelName, kAudioDevicePropertyModelUID]
        .compactMap { Self.string($0, on: device) }.joined(separator: " ")
      let maker = Self.string(kAudioObjectPropertyManufacturer, on: device) ?? ""
      return BtfoClient.isAirPods(model: model, manufacturer: maker, name: name)
    }

    static func preferredUID() -> String? {
      let saved = order
      guard !saved.isEmpty else { return nil }
      return InputPriority.first(saved, available: Set(list().map(\.id)))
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
