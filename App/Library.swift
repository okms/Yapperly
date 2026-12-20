#if os(iOS)
  import AVFoundation
  import SwiftUI
  import UniformTypeIdentifiers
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
    var playingID: UUID?
    @ObservationIgnored private var playerDelegate: PlayerDelegate?
  #endif
  func archive(
    text: String, pcm: Data, durationSeconds: Int? = nil, routeName: String? = nil,
    modelName: String? = nil, presetName: String? = nil
  ) throws {
    guard mode != .off else { return }
    try store.save(
      text, audio: pcm, mode: mode, durationSeconds: durationSeconds,
      routeName: routeName, modelName: modelName, presetName: presetName)
  }
  func archiveInBackground(
    text: String, pcm: Data, durationSeconds: Int? = nil, routeName: String? = nil,
    modelName: String? = nil, presetName: String? = nil,
    onError: @escaping @MainActor () -> Void
  ) {
    let currentMode = mode
    guard currentMode != .off else { return }
    let targetStore = store
    Task.detached(priority: .utility) {
      do {
        try targetStore.save(
          text, audio: pcm, mode: currentMode, durationSeconds: durationSeconds,
          routeName: routeName, modelName: modelName, presetName: presetName)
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
      playingID = nil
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
  #if os(iOS)
    func seek(to fraction: Double) {
      guard let player, player.duration > 0 else { return }
      player.currentTime = max(0, min(1, fraction)) * player.duration
    }
  #endif
  func play(_ item: Take, pcm preloadedPCM: Data? = nil) throws {
    stop()
    #if os(iOS)
      try AVAudioSession.sharedInstance().setCategory(.playback)
      try AVAudioSession.sharedInstance().setActive(true)
      let pcm = try preloadedPCM ?? store.audio(item)
      let created = try AVAudioPlayer(data: Wire.wav(pcm))
      let delegate = PlayerDelegate { [weak self] in
        Task { @MainActor [weak self] in self?.stop() }
      }
      created.delegate = delegate
      playerDelegate = delegate
      player = created
      playingID = item.id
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
    @State private var reprocessingID: UUID?
    @State private var playbackPeaks: [Float] = []
    @State private var playbackFraction: Double = 0
    @State private var cachedMarkdown = ""
    @State private var cachedJSONL = ""
    private func refreshExports(for takes: [Take]) {
      cachedMarkdown = HistoryExport.markdown(takes)
      cachedJSONL = (try? HistoryExport.jsonl(takes)) ?? ""
    }
    private func update(_ operation: () throws -> Void = {}) {
      do {
        try operation()
        items = try recorder.library.store.entries()
        refreshExports(for: items)
        message = ""
      } catch { message = error.localizedDescription }
    }
    private func metadataLine(for item: Take) -> String {
      var parts = [item.date.formatted(), "\(item.wordCount) words"]
      if let secs = item.durationSeconds, secs > 0 { parts.append("\(secs)s") }
      if let route = item.routeName, !route.isEmpty { parts.append(route) }
      if let preset = item.presetName, !preset.isEmpty { parts.append(preset) }
      return parts.joined(separator: " · ")
    }
    private func runReprocess(_ item: Take, presetID: UUID?, localOnly: Bool) {
      guard reprocessingID == nil else { return }
      reprocessingID = item.id
      message = ""
      Task {
        defer { reprocessingID = nil }
        do {
          _ = try await recorder.reprocess(item, presetID: presetID, localOnly: localOnly)
          items = try recorder.library.store.entries()
          refreshExports(for: items)
        } catch {
          message = error.localizedDescription
        }
      }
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
              Text(DictationStats.compute(from: items).summaryLine)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
              HStack {
                Menu("Export") {
                  ShareLink(
                    "Export Markdown",
                    item: cachedMarkdown,
                    subject: Text("Yapperly History"))
                  if !cachedJSONL.isEmpty {
                    ShareLink(
                      "Export JSONL",
                      item: cachedJSONL,
                      subject: Text("Yapperly History (JSONL)"))
                  }
                }
                Spacer()
                Button("Delete all history", role: .destructive) { erase = true }
              }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.orange) }
          }
          ForEach(
            items.filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) }
          ) { item in
            VStack(alignment: .leading, spacing: 8) {
              Text(metadataLine(for: item)).font(.caption).foregroundStyle(.secondary)
              Text(item.text).lineLimit(4).textSelection(.enabled)
              HStack {
                Button("Open") {
                  recorder.text = item.text
                  recorder.original = item.text
                  dismiss()
                }
                if item.hasAudio {
                  Button("Play") {
                    update {
                      let pcm = try library.store.audio(item)
                      playbackPeaks = WaveformEnvelope.peaks(from: pcm, count: 32)
                      playbackFraction = 0
                      try library.play(item, pcm: pcm)
                    }
                  }
                  Button("Stop") {
                    library.stop()
                    playbackPeaks = []
                    playbackFraction = 0
                  }
                }
                Menu(reprocessingID == item.id ? "Working…" : "Reprocess") {
                  Button("Apply local formatting & rules") {
                    runReprocess(item, presetID: nil, localOnly: true)
                  }
                  if recorder.options.polish {
                    Divider()
                    ForEach(recorder.style.presets) { preset in
                      Button("Preset: \(preset.name)") {
                        runReprocess(item, presetID: preset.id, localOnly: false)
                      }
                    }
                  }
                  if item.hasAudio {
                    Divider()
                    Button("Re-transcribe audio") {
                      do {
                        let pcm = try library.store.audio(item)
                        dismiss()
                        recorder.importPCM(pcm)
                      } catch { message = error.localizedDescription }
                    }
                  }
                }
                .disabled(reprocessingID != nil || recorder.busy)
                ShareLink(item: item.text)
                Spacer()
                Button("Delete", systemImage: "trash", role: .destructive) {
                  update {
                    library.stop()
                    try library.store.remove(item)
                  }
                }.labelStyle(.iconOnly)
              }.buttonStyle(.borderless)
              if library.playingID == item.id, !playbackPeaks.isEmpty {
                VStack(spacing: 4) {
                  HStack(alignment: .center, spacing: 2) {
                    ForEach(Array(playbackPeaks.enumerated()), id: \.offset) { idx, peak in
                      let barFraction = Double(idx) / Double(max(1, playbackPeaks.count - 1))
                      Capsule()
                        .fill(barFraction <= playbackFraction ? Color.accentColor : Color.secondary.opacity(0.35))
                        .frame(maxWidth: .infinity, minHeight: 3, maxHeight: max(4, CGFloat(peak) * 22))
                    }
                  }
                  .frame(height: 22)
                  Slider(
                    value: Binding(
                      get: { playbackFraction },
                      set: { newVal in
                        playbackFraction = newVal
                        library.seek(to: newVal)
                      }),
                    in: 0...1)
                }
              }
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
        .task(id: library.playingID) {
          guard library.playingID != nil else {
            playbackPeaks = []
            playbackFraction = 0
            return
          }
          while !Task.isCancelled, library.playingID != nil {
            if let player = library.player, player.duration > 0 {
              playbackFraction = min(max(player.currentTime / player.duration, 0), 1)
            }
            try? await Task.sleep(for: .milliseconds(150))
          }
        }
      }
    }
  }

  private struct CSVTokenField: View {
    let title: String
    @Binding var values: [String]
    let limit: Int
    @State private var text = ""
    @State private var loaded = false

    var body: some View {
      TextField(title, text: $text)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .onAppear {
          guard !loaded else { return }
          loaded = true
          text = values.joined(separator: ", ")
        }
        .onChange(of: text) { _, newValue in
          values = Array(
            newValue.split(separator: ",")
              .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
              .filter { !$0.isEmpty }
              .prefix(limit))
        }
    }
  }

  struct StylesSheet: View {
    let recorder: Recorder
    @State var style: StudioStyle
    @State private var message = ""
    @State private var messageIsInfo = false
    @State private var importingCSV = false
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
              "Empty instructions skip cleanup. Other instructions use the text provider only when cleanup is enabled in Settings."
            )
            .font(.footnote).foregroundStyle(.secondary)
            ForEach($style.presets) { $preset in
              DisclosureGroup(preset.name.isEmpty ? "Unnamed" : preset.name) {
                TextField("Name", text: $preset.name).accessibilityIdentifier("presetName")
                TextField("Instructions", text: $preset.instruction, axis: .vertical).lineLimit(
                  2...6)
                CSVTokenField(
                  title: "Languages override (e.g. nb-NO, en-US)",
                  values: $preset.languagesOverride,
                  limit: 2)
                Picker(
                  "Cleanup",
                  selection: Binding(
                    get: {
                      switch preset.enableCleanupOverride {
                      case false: 1
                      case true: 2
                      default: 0
                      }
                    },
                    set: { choice in
                      switch choice {
                      case 1: preset.enableCleanupOverride = false
                      case 2: preset.enableCleanupOverride = true
                      default: preset.enableCleanupOverride = nil
                      }
                    })
                ) {
                  Text("Follow instructions").tag(0)
                  Text("Skip cleanup").tag(1)
                  Text("Use if enabled in Settings").tag(2)
                }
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
            Text(
              "One phrase = replacement per line. Applied on this device after cleanup, ignoring case."
                + (style.sharesVocabulary
                  ? " Short replacements are also sent as spelling hints, like the dictionary below."
                  : "")
            )
            .font(.footnote).foregroundStyle(.secondary)
            TextEditor(text: $style.rules).frame(minHeight: 80)
          }
          Section("Dictionary") {
            Text(
              style.sharesVocabulary
                ? "One name, product or term per line. Sent as spelling hints to your speech provider where it supports them, and to the text model when cleanup is on. Apple Speech uses the first 100 on this device."
                : "One name, product or term per line. Stays on this device, where Apple Speech uses the first 100 as hints."
            )
            .font(.footnote).foregroundStyle(.secondary)
            TextEditor(text: $style.vocabulary).frame(minHeight: 80)
            Toggle("Send to speech and text providers", isOn: $style.sharesVocabulary)
              .accessibilityIdentifier("sharesVocabulary")
            Button("Import CSV or TSV…", systemImage: "square.and.arrow.down") {
              importingCSV = true
            }
          }
          Section("Offline formatting") {
            Toggle("Spoken punctuation & formatting", isOn: $style.spokenFormatting)
            Toggle("Spoken self-corrections", isOn: $style.selfCorrections)
            Toggle("Fuzzy dictionary matching", isOn: $style.fuzzyVocabulary)
            Text(
              "Runs locally on this device without sending text to a cloud provider. Spoken formatting handles commands like “new line”, “period”, and “bullet point”; self-corrections handle “scratch that” and “no wait”; fuzzy matching corrects near-miss dictionary spellings."
            )
            .font(.footnote).foregroundStyle(.secondary)
          }
          Section("Model instructions") {
            Text(
              "Optional guidance for a specific speech model (OpenAI and compatible endpoints) or cleanup model (when cleanup is enabled in Settings). Never enables cleanup on its own."
            )
            .font(.footnote).foregroundStyle(.secondary)
            ForEach($style.modelInstructions) { $entry in
              DisclosureGroup(
                entry.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  ? "\(entry.role.label) model"
                  : "\(entry.role.label): \(entry.model)"
              ) {
                Picker("Role", selection: $entry.role) {
                  ForEach(ModelInstruction.Role.allCases, id: \.self) { role in
                    Text(role.label).tag(role)
                  }
                }
                TextField("Model ID", text: $entry.model)
                  .autocorrectionDisabled()
                  .textInputAutocapitalization(.never)
                TextField("Custom instructions", text: $entry.instruction, axis: .vertical)
                  .lineLimit(2...6)
                Button("Remove", role: .destructive) {
                  let id = entry.id
                  style.modelInstructions.removeAll { $0.id == id }
                }
              }
            }
            Button("Add model instruction") {
              let defaultRole: ModelInstruction.Role =
                recorder.options.route.acceptsSpeechPrompt ? .speech : .cleanup
              let defaultModel =
                defaultRole == .speech ? recorder.options.model : recorder.options.textModel
              style.modelInstructions.append(
                ModelInstruction(role: defaultRole, model: defaultModel, instruction: ""))
            }
          }
          if !message.isEmpty {
            Text(message).foregroundStyle(messageIsInfo ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
          }
        }
        .formStyle(.grouped).navigationTitle("Writing")
        .fileImporter(
          isPresented: $importingCSV,
          allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .plainText]
        ) { result in
          switch result {
          case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
              let values = try url.resourceValues(forKeys: [.fileSizeKey])
              if let size = values.fileSize, size > VocabCSV.maxBytes {
                throw Problem("Import file is too large (maximum 64 KB).")
              }
              let handle = try FileHandle(forReadingFrom: url)
              defer { try? handle.close() }
              let data = try handle.read(upToCount: VocabCSV.maxBytes + 1) ?? Data()
              guard data.count <= VocabCSV.maxBytes else {
                throw Problem("Import file is too large (maximum 64 KB).")
              }
              guard let text = String(data: data, encoding: .utf8) else {
                throw Problem("Choose a UTF-8 CSV or TSV file.")
              }
              let parsed = try VocabCSV.parse(text)
              let merged = try VocabCSV.merge(
                existingVocabulary: style.vocabulary, existingRules: style.rules, imported: parsed)
              style.vocabulary = merged.vocabulary
              style.rules = merged.rules
              messageIsInfo = true
              message =
                "Imported \(parsed.vocabulary.count) terms and \(parsed.rules.count) replacements."
            } catch {
              messageIsInfo = false
              message = error.localizedDescription
            }
          case .failure(let error):
            messageIsInfo = false
            message = error.localizedDescription
          }
        }
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              do {
                try recorder.saveStyle(style)
                dismiss()
              } catch {
                messageIsInfo = false
                message = error.localizedDescription
              }
            }
          }
        }
      }
    }
  }
#endif
