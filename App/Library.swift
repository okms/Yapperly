#if os(iOS)
  import AVFoundation
  import SwiftUI
#else
  import Foundation
  import Observation
#endif
import YapperCore

@MainActor @Observable final class TakeLibrary {
  @ObservationIgnored private var cachedStore: TakeStore?
  var store: TakeStore {
    if let cachedStore { return cachedStore }
    let created = TakeStore(
      folder: URL.applicationSupportDirectory
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Yapperly")
        .appendingPathComponent("Recordings"))
    cachedStore = created
    return created
  }
  var mode = Retention(rawValue: UserDefaults.standard.string(forKey: "retention") ?? "") ?? .off {
    didSet { UserDefaults.standard.set(mode.rawValue, forKey: "retention") }
  }
  #if os(iOS)
    var player: AVAudioPlayer?
    @ObservationIgnored private var playerDelegate: PlayerDelegate?
  #endif
  func archive(text: String, pcm: Data) throws {
    guard mode != .off else { return }
    try store.save(text, audio: pcm, mode: mode)
  }
  func archiveInBackground(text: String, pcm: Data, onError: @escaping @MainActor () -> Void) {
    let currentMode = mode
    guard currentMode != .off else { return }
    let targetStore = store
    Task.detached(priority: .utility) {
      do {
        try targetStore.save(text, audio: pcm, mode: currentMode)
      } catch {
        await onError()
      }
    }
  }
  func stop() {
    #if os(iOS)
      let hadPlayer = player != nil
      player?.delegate = nil
      player?.stop()
      player = nil
      playerDelegate = nil
      if hadPlayer {
        DispatchQueue.global(qos: .utility).async {
          try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
      }
    #else
      MacExtrasLoader.ifLoaded?.stopAudio()
    #endif
  }
  func play(_ item: Take) throws {
    stop()
    #if os(iOS)
      try AVAudioSession.sharedInstance().setCategory(.playback)
      try AVAudioSession.sharedInstance().setActive(true)
      let created = try AVAudioPlayer(data: Wire.wav(store.audio(item)))
      let delegate = PlayerDelegate { [weak self] in
        Task { @MainActor [weak self] in self?.stop() }
      }
      created.delegate = delegate
      playerDelegate = delegate
      player = created
      guard created.play() else {
        stop()
        throw Problem("Audio playback unavailable.")
      }
    #else
      let wav = try Wire.wav(store.audio(item))
      try MacExtrasLoader.load().playAudio(wavData: wav)
    #endif
  }
}

#if os(iOS)
  private final class PlayerDelegate: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    private let onFinish: @Sendable () -> Void
    init(onFinish: @escaping @Sendable () -> Void) { self.onFinish = onFinish }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
      onFinish()
    }
  }
#endif

#if os(iOS)
  struct HistorySheet: View {
    let recorder: Recorder
    @Environment(\.dismiss) private var dismiss
    @State private var items = [Take]()
    @State private var message = ""
    @State private var erase = false
    @State private var search = ""
    private func update(_ operation: () throws -> Void = {}) {
      do {
        try operation()
        items = try recorder.library.store.entries()
        message = ""
      } catch { message = error.localizedDescription }
    }
    var body: some View {
      @Bindable var library = recorder.library
      NavigationStack {
        List {
          Section {
            Picker("Keep on this device", selection: $library.mode) {
              ForEach(Retention.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Text(
              "Keep the last 30 results. Turning this off stops future saves. Delete existing entries below."
            )
            .font(.footnote).foregroundStyle(.secondary)
            if !items.isEmpty {
              Button("Delete all history", role: .destructive) { erase = true }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.orange) }
          }
          ForEach(
            items.filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) }
          ) { item in
            VStack(alignment: .leading, spacing: 8) {
              Text(item.date.formatted()).font(.caption).foregroundStyle(.secondary)
              Text(item.text).lineLimit(4).textSelection(.enabled)
              HStack {
                Button("Open") {
                  recorder.text = item.text
                  recorder.original = item.text
                  dismiss()
                }
                if item.hasAudio {
                  Button("Play") { update { try library.play(item) } }
                  Button("Stop") { library.stop() }
                }
                ShareLink(item: item.text)
                Spacer()
                Button("Delete", systemImage: "trash", role: .destructive) {
                  update {
                    library.stop()
                    try library.store.remove(item)
                  }
                }.labelStyle(.iconOnly)
              }.buttonStyle(.borderless)
            }
          }
        }
        .searchable(text: $search)
        .navigationTitle("History")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .confirmationDialog("Delete saved text and recordings?", isPresented: $erase) {
          Button("Delete all", role: .destructive) {
            update {
              library.stop()
              try library.store.erase()
            }
          }
        }
        .onAppear { update() }
        .onDisappear { library.stop() }
      }
    }
  }

  struct StylesSheet: View {
    let recorder: Recorder
    @State var style: StudioStyle
    @State private var message = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
      NavigationStack {
        Form {
          Section("Writing preset") {
            Picker("Use", selection: $style.active) {
              Text("Provider settings").tag(UUID?.none)
              ForEach(style.presets) { Text($0.name).tag(Optional($0.id)) }
            }
            Text(
              "Empty instructions skip cleanup. Other instructions use the text provider only when cleanup is enabled in Settings, and support tokens like {{context_before}}, {{context_after}}, {{app_name}}, {{vocabulary}}, and {{user_prompt}}."
            )
            .font(.footnote).foregroundStyle(.secondary)
            ForEach($style.presets) { $preset in
              DisclosureGroup(preset.name.isEmpty ? "Unnamed" : preset.name) {
                TextField("Name", text: $preset.name).accessibilityIdentifier("presetName")
                TextField("Instructions", text: $preset.instruction, axis: .vertical).lineLimit(
                  2...6)
                Button("Remove", role: .destructive) {
                  let id = preset.id
                  if style.active == id { style.active = nil }
                  style.presets.removeAll { $0.id == id }
                }
              }
            }
            Button("Add preset") {
              style.presets.append(WritingPreset(name: "New preset", instruction: ""))
            }
          }
          Section("Word replacements") {
            Text("One phrase = replacement per line. Applied locally after cleanup, ignoring case.")
              .font(.footnote).foregroundStyle(.secondary)
            TextEditor(text: $style.rules).frame(minHeight: 80)
          }
          Section("On-device dictionary") {
            Text("One name or term per line. Apple Speech uses the first 100 as hints.").font(
              .footnote)
            TextEditor(text: $style.vocabulary).frame(minHeight: 80)
          }
          if !message.isEmpty { Text(message).foregroundStyle(.orange) }
        }
        .formStyle(.grouped).navigationTitle("Writing")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              do {
                try recorder.saveStyle(style)
                dismiss()
              } catch { message = error.localizedDescription }
            }
          }
        }
      }
    }
  }
#endif
