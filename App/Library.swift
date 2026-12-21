#if os(iOS)
  import AVFoundation
  import Charts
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
  /// Stats for this device, computed from local History only.
  struct StatsSheet: View {
    let recorder: Recorder
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var takes: [Take]?
    @State private var problem = ""
    @State private var period: StatsPeriod = .week
    @State private var now = Date()
    /// The hero number grows with Dynamic Type from 64 points at the default size.
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize = 64.0

    private var calendar: Calendar { .current }
    /// Song blue is too dark on a dark surface, so bars use a lighter blue there.
    private var barColor: Color {
      scheme == .dark ? Color(red: 0.45, green: 0.55, blue: 1.0) : .song
    }

    private var axisFormat: Date.FormatStyle {
      period == .week ? .dateTime.weekday(.narrow) : .dateTime.day().month(.abbreviated)
    }

    /// Label every day in a week, otherwise about five evenly spaced days.
    private func labelStep(_ days: [DailyWords]) -> Int {
      period == .week ? 1 : max(1, (days.count + 4) / 5)
    }

    private static func count(_ value: Int, _ noun: String) -> String {
      "\(value) \(noun)\(value == 1 ? "" : "s")"
    }

    var body: some View {
      NavigationStack {
        ScrollView {
          VStack(spacing: 20) {
            Picker("Period", selection: $period) {
              ForEach(StatsPeriod.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if !problem.isEmpty {
              Text(problem).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let takes {
              content(for: takes)
            } else if problem.isEmpty {
              ProgressView().padding(.top, 48)
            }
          }
          .padding(20)
        }
        .navigationTitle("Stats")
        .toolbar {
          ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .task {
          do {
            takes = try recorder.library.store.entries()
          } catch {
            problem = error.localizedDescription
          }
        }
      }
    }

    @ViewBuilder private func content(for takes: [Take]) -> some View {
      let filtered = takes.filter { period.includes($0.date, now: now, calendar: calendar) }
      if filtered.isEmpty {
        ContentUnavailableView(
          takes.isEmpty || period == .allTime
            ? "No dictations yet" : "No dictations " + period.title.lowercased(),
          systemImage: "chart.bar",
          description: Text("Stats come from History on this device.")
        )
        .padding(.top, 48)
      } else {
        let stats = DictationStats.compute(from: filtered, now: now, calendar: calendar)
        // The streak runs through today whatever the period, as in History.
        let streak = DictationStats.compute(from: takes, now: now, calendar: calendar)
          .currentStreakDays
        let preset = DictationStats.mostUsedPreset(from: filtered)
        let days = DictationStats.dailyWords(
          from: takes, period: period, now: now, calendar: calendar)
        let average = DictationStats.averageDailyWords(days, now: now, calendar: calendar)
        let saved = Int(stats.estimatedMinutesSaved.rounded())
        hero(stats: stats, saved: saved, preset: preset)
        totals(stats: stats, streak: streak, days: days, average: average)
        ShareLink(item: summary(stats: stats, saved: saved, streak: streak, preset: preset)) {
          Label("Share", systemImage: "square.and.arrow.up")
            .fontWeight(.semibold)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(Color.song)
      }
    }

    private func hero(stats: DictationStats, saved: Int, preset: String?) -> some View {
      VStack(alignment: .leading, spacing: 18) {
        VStack(alignment: .leading, spacing: 2) {
          Text(stats.averageWPM.map(String.init) ?? "—")
            .font(.system(size: heroSize, weight: .bold, design: .rounded))
            .minimumScaleFactor(0.5).lineLimit(1)
          Text("Words per minute").font(.subheadline.weight(.medium)).opacity(0.85)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
          "Words per minute: " + (stats.averageWPM.map(String.init) ?? "unavailable"))
        let layout = typeSize.isAccessibilitySize
          ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
          : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 28))
        layout {
          VStack(alignment: .leading, spacing: 2) {
            Text("\(saved)").font(.system(.title, design: .rounded).weight(.semibold))
              .lineLimit(1).minimumScaleFactor(0.7)
            Text("Minutes saved").font(.caption).opacity(0.85)
          }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(Self.count(saved, "minute") + " saved")
          if let preset {
            VStack(alignment: .leading, spacing: 2) {
              Text(preset).font(.system(.title3, design: .rounded).weight(.semibold))
                .lineLimit(2)
              Text("Most used preset").font(.caption).opacity(0.85)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Most used preset: \(preset)")
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(22)
      .foregroundStyle(.white)
      .background(
        LinearGradient(
          colors: [Color.song, Color(red: 0.12, green: 0.15, blue: 0.63)],
          startPoint: .topLeading, endPoint: .bottomTrailing),
        in: RoundedRectangle(cornerRadius: 25))
    }

    private func metric(_ value: Int, _ title: String, spoken: String) -> some View {
      VStack(alignment: .leading, spacing: 4) {
        Text("\(value)").font(.system(.title2, design: .rounded).weight(.semibold))
          .lineLimit(1).minimumScaleFactor(0.7)
        Text(title).font(.caption).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(spoken)
    }

    private func totals(stats: DictationStats, streak: Int, days: [DailyWords], average: Double)
      -> some View
    {
      VStack(alignment: .leading, spacing: 16) {
        let layout = typeSize.isAccessibilitySize
          ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
          : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        layout {
          metric(stats.totalWords, "Words", spoken: Self.count(stats.totalWords, "word"))
          metric(stats.totalTakes, "Takes", spoken: Self.count(stats.totalTakes, "take"))
          metric(streak, "Day streak", spoken: Self.count(streak, "day") + " in a row")
        }
        Divider()
        Text(period == .allTime ? "Words per day, last 30 days" : "Words per day")
          .font(.subheadline.weight(.medium))
        Chart {
          ForEach(days, id: \.day) { entry in
            BarMark(x: .value("Day", entry.day, unit: .day), y: .value("Words", entry.words))
              .foregroundStyle(barColor)
              .cornerRadius(3)
          }
          if average > 0 {
            RuleMark(y: .value("Average", average))
              .foregroundStyle(.secondary)
              .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
              .annotation(position: .top, alignment: .trailing) {
                Text("Average").font(.caption2).foregroundStyle(.secondary)
              }
          }
        }
        .frame(height: 160)
        .chartXAxis {
          // A mark on every bar keeps adjacent marks one day apart, so a centered label sits
          // under its own bar. Only every step-th day shows its label, and short spans never
          // repeat a date or show tomorrow.
          let step = labelStep(days)
          AxisMarks(values: days.map(\.day)) { value in
            if value.index % step == 0 {
              AxisValueLabel(format: axisFormat, centered: true)
            }
          }
        }
        .accessibilityLabel("Words per day")
        .accessibilityValue("Average " + Self.count(Int(average.rounded()), "word") + " a day")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(20)
      .background(.background.secondary, in: RoundedRectangle(cornerRadius: 25))
    }

    private func summary(stats: DictationStats, saved: Int, streak: Int, preset: String?)
      -> String
    {
      var lines = ["Yapperly stats, \(period.title.lowercased())"]
      if let wpm = stats.averageWPM { lines.append(Self.count(wpm, "word") + " per minute") }
      lines.append(Self.count(saved, "minute") + " saved")
      lines.append(Self.count(stats.totalWords, "word") + " in " + Self.count(stats.totalTakes, "take"))
      lines.append(Self.count(streak, "day") + " in a row")
      if let preset { lines.append("Most used preset: \(preset)") }
      return lines.joined(separator: "\n")
    }
  }

  struct HistorySheet: View {
    let recorder: Recorder
    @Environment(\.dismiss) private var dismiss
    @State private var items = [Take]()
    @State private var showingStats = false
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
        .toolbar {
          ToolbarItem(placement: .primaryAction) {
            Button("Stats", systemImage: "chart.bar") { showingStats = true }
          }
          ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .sheet(isPresented: $showingStats) { StatsSheet(recorder: recorder) }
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
