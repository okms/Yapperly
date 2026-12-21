#if os(iOS)
import AVFoundation
import UniformTypeIdentifiers
import SwiftUI
import YapperCore

/// Receives the system's events for model downloads that ran while the app was away.
final class PhoneDelegate: NSObject, UIApplicationDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    // Joins the download session early, so what finished while the app was away has arrived
    // before the first screen asks about it.
    OnDeviceSpeech.transfers.connect()
    Self.logLaunch("didFinishLaunching")
    return true
  }

  /// Logs process start to `stage` once per stage, in milliseconds only. iOS can start the
  /// process ahead of a tap ("prewarm"), which the line says, since that time is not the user's.
  @MainActor static func logLaunch(_ stage: String) {
    guard !loggedLaunchStages.contains(stage), let elapsed = ProcessLaunch.elapsed() else { return }
    loggedLaunchStages.insert(stage)
    let prewarmed = ProcessInfo.processInfo.environment["ActivePrewarm"] == "1"
    Recorder.timingLog.notice(
      "launch \(stage, privacy: .public)=\(DictationTimings.milliseconds(elapsed))ms prewarmed=\(prewarmed)")
  }

  @MainActor private static var loggedLaunchStages: Set<String> = []

  func application(
    _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    OnDeviceSpeech.finishBackgroundDownloads(completionHandler)
  }
}

@main
struct YapperlyApp: App {
  @UIApplicationDelegateAdaptor(PhoneDelegate.self) private var phoneDelegate
  @State private var recorder = Recorder.shared
  @State private var configure = false
  @Environment(\.openWindow) private var openWindow
  #if os(macOS)
    @AppStorage("dictationKey") private var key = DictationKey.command
    @AppStorage("dictationMode") private var mode = DictationMode.both
    @State private var heldSession: UUID?
  #endif
  var body: some Scene {
    #if os(macOS)
      Window("Yapperly", id: "studio") {
        Studio(recorder: recorder, configure: $configure)
          .frame(minWidth: 440, minHeight: 560)
          .onAppear {
            if UserDefaults.standard.object(forKey: "dictationKey") == nil && !AXIsProcessTrusted() {
              if MacAccess.register(.space, mode: mode, action: shortcut) {
                key = .space
              } else {
                recorder.notice = "Shortcut unavailable. Choose another in Settings."
              }
            } else if !MacAccess.register(key, mode: mode, action: shortcut) {
              recorder.notice = "Shortcut unavailable. Choose another in Settings."
            }
          }
      }
      .windowStyle(.hiddenTitleBar)
      .defaultSize(width: 510, height: 680)
      .commands {
        CommandGroup(replacing: .appSettings) {
          Button("Settings…") { configure = true }.keyboardShortcut(",", modifiers: .command)
            .disabled(recorder.busy || recorder.showingSetup || recorder.showingExtras)
        }
      }
      MenuBarExtra {
        MenuControls(recorder: recorder, configure: $configure, toggle: toggleFromShortcut)
      } label: {
        Image(systemName: recorder.busy ? "record.circle.fill" :
          (recorder.options.route.isLive ? "waveform" : "mic.fill"))
          .accessibilityLabel(recorder.busy ? "Yapperly active" : "Yapperly")
          .accessibilityValue(recorder.options.menuTitle)
          .help(recorder.options.menuTitle)
      }
    #else
      WindowGroup {
        Studio(recorder: recorder, configure: $configure)
          .onAppear {
            Recorder.bindListeningActivityActions()
            PhoneDelegate.logLaunch("firstAppear")
          }
      }
    #endif
  }

  #if os(macOS)
    private func shortcut(_ action: DictationGesture.Action) {
      if recorder.shortcutTesting {
        if action == .toggle || action == .begin { recorder.shortcutDetected = true }
        return
      }
      switch action {
      case .toggle:
        if recorder.flow.phase == .preparing { recorder.cancel() } else { toggleFromShortcut() }
      case .begin:
        guard !recorder.busy else { return }
        toggleFromShortcut()
        heldSession = recorder.flow.id
      case .end, .cancel:
        defer { heldSession = nil }
        guard let heldSession, heldSession == recorder.flow.id else { return }
        if action == .cancel || recorder.flow.phase == .preparing {
          recorder.cancel()
        } else {
          recorder.stop()
        }
      default: break
      }
    }

    private func toggleFromShortcut() {
      if recorder.flow.phase == .recording {
        recorder.stop()
        return
      }
      guard !recorder.busy && !recorder.modal && !configure else { return }
      recorder.refreshAccess()
      if recorder.showingSetup || recorder.showingExtras || recorder.consent.next != .record {
        if recorder.consent.next == .provider { recorder.showingSetup = true }
        openWindow(id: "studio")
        NSApp.activate(ignoringOtherApps: true)
        return
      }
      recorder.start(atCursor: true)
    }
  #endif
}

#if os(macOS)
  private extension Options {
    var menuTitle: String { route.dictationTitle + "  —  " + modelTitle }
  }

  struct MenuControls: View {
    var recorder: Recorder
    @Binding var configure: Bool
    var toggle: () -> Void
    @Environment(\.openWindow) var open

    private var canConfigure: Bool {
      !recorder.busy && !recorder.modal && !configure && !recorder.showingSetup
        && !recorder.showingExtras
    }

    private func select(_ choice: Options) {
      guard canConfigure, choice.route != recorder.options.route else { return }
      do {
        let selected = try recorder.options.selectingMacDictation(
          choice, phase: recorder.flow.phase, hasKey: Vault.contains)
        try recorder.save(selected)
        recorder.notice = ""
      } catch {
        recorder.notice = error.localizedDescription
        showStudio()
      }
    }

    private func showStudio() {
      open(id: "studio")
      NSApp.activate(ignoringOtherApps: true)
    }

    var body: some View {
      switch recorder.flow.phase {
      case .idle:
        Button("Dictate at cursor", systemImage: "mic.fill", action: toggle)
          .disabled(recorder.modal || configure)
      case .preparing: Label("Connecting…", systemImage: "waveform")
      case .recording: Button("Finish dictation", systemImage: "stop.fill", action: toggle)
      case .finishing: Label("Finishing…", systemImage: "waveform")
      case .translating: Label("Translating…", systemImage: "globe")
      case .delivering: Label("Inserting…", systemImage: "text.cursor")
      }
      if recorder.flow.canCancel {
        Button("Cancel recording", systemImage: "xmark.circle.fill") { recorder.cancel() }
      }
      if !recorder.notice.isEmpty { Text(recorder.notice) }
      Divider()
      Section("Speech model") {
        if canConfigure {
          let choices = recorder.options.macDictationChoices(hasKey: Vault.contains)
          if !choices.contains(where: { $0.route == recorder.options.route }) {
            Label(recorder.options.menuTitle + " · Setup needed", systemImage: "key.fill")
          }
          ForEach(choices, id: \.route) { choice in
            let selected = choice.route == recorder.options.route
            Button(choice.menuTitle, systemImage: selected ? "checkmark.circle.fill" : "circle") {
              select(choice)
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
          }
        } else {
          Label(recorder.options.menuTitle, systemImage: "checkmark.circle.fill")
        }
      }
      Divider()
      Button("Show Yapperly", systemImage: "macwindow", action: showStudio)
      Button("Settings…", systemImage: "slider.horizontal.3") {
        showStudio()
        configure = true
      }.disabled(!canConfigure)
      Divider()
      Button("Quit Yapperly") { NSApp.terminate(nil) }
    }
  }
#endif

extension Route {
  var label: String {
    switch self {
    case .apple: return "Apple on-device"
    case .live: return "Gemini Live"
    case .batch: return "Gemini batch"
    case .compatible: return "Custom · batch"
    case .openAILive, .openAIBatch, .xaiLive, .xaiBatch, .deepgramLive, .deepgramBatch:
      let name = provider == "xAI" ? "Grok" : provider
      return name + (isLive ? " Live" : " batch")
    }
  }
}
extension Color {
  static let song = Color(red: 0.08, green: 0.12, blue: 0.81)
}

struct Studio: View {
  @Bindable var recorder: Recorder
  @Binding var configure: Bool
  @Environment(\.colorScheme) var scheme
  @Environment(\.scenePhase) private var lifecycle
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  #if os(macOS)
    @AppStorage("dictationKey") private var shortcutKey = DictationKey.command
    @AppStorage("dictationMode") private var shortcutMode = DictationMode.both
  #endif
  enum Tool: String, Identifiable {
    case history, writing, nearby, inputs
    #if os(macOS)
      case meeting
    #endif
    var id: String { rawValue }
  }
  @State private var tool: Tool?
  @State private var importing = false
  @State private var selectedFile: URL?
  @State private var copied = false
  @State private var confirmClear = false
  #if os(iOS)
    @State private var editingTranscript = false
    @FocusState private var transcriptFocused: Bool
  #endif
  private var phase: Flow.Phase { recorder.flow.phase }
  private var status: String {
    switch phase {
    case .idle:
      switch recorder.consent.next {
      case .provider: "Setup needed"
      case .request: "First dictation"
      case .settings: "Microphone off"
      case .restricted: "Access restricted"
      case .record: "Ready"
      }
    case .preparing: "Connecting…"
    case .recording: "Listening"
    case .finishing: "Finishing…"
    case .translating: "Translating…"
    case .delivering: "Inserting…"
    }
  }
  private var actionTitle: String {
    if phase != .idle { return phase == .recording ? "Finish" : status }
    switch recorder.consent.next {
    case .provider: return "Set up dictation"
    case .settings: return "Open microphone settings"
    case .restricted: return "Microphone restricted"
    default: return "Start dictation"
    }
  }
  private var guidance: String {
    switch recorder.consent.next {
    case .provider: "Add a provider key to record. You can still type and copy text below."
    case .settings: "Allow microphone access in Settings, then return here to start."
    case .restricted: "Device restrictions prevent recording. You can still edit and copy text."
    case .request:
      "Allow microphone access to dictate. " + recorder.options.disclosure
    case .record: recorder.options.disclosure
    }
  }
  var body: some View {
    Group {
      if recorder.showingSetup {
        Welcome(recorder: recorder)
      } else {
        studio
      }
    }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: recorder.showingSetup)
    .onOpenURL { url in
      if url.scheme == "yapperly", url.host == "keyboard", !recorder.busy, !recorder.showingSetup {
        recorder.showingExtras = true
      }
    }
    .onChange(of: lifecycle) { _, state in
      if state == .active {
        recorder.refreshAccessIfNeeded()
        OnDeviceSpeech.adoptDownloads()
        if let take = recorder.failed, !take.permits(take.options) { recorder.failed = nil }
      }
    }
    .task {
      recorder.refreshAccessIfNeeded()
      OnDeviceSpeech.adoptDownloads()
    }
    .sheet(isPresented: $recorder.showingExtras, onDismiss: { recorder.refreshAccess() }) {
      NavigationStack {
        Form {
          ExtrasGuide(showSpeech: recorder.options.usesAppleSpeech)
          #if os(macOS)
            Section("Test shortcut") {
              Text("Press " + shortcutKey.rawValue + " to test without recording.")
              Text(recorder.shortcutDetected ? "Shortcut detected" : "Waiting for shortcut…")
                .foregroundStyle(recorder.shortcutDetected ? Color.green : Color.secondary)
            }
            .onAppear { recorder.shortcutDetected = false; recorder.shortcutTesting = true }
            .onDisappear { recorder.shortcutTesting = false }
          #endif
          #if os(iOS)
            Section {
              Text("In Shortcuts, add Toggle Yapperly Dictation. Run once to record, then again to copy. Enable Live Activities and first grant microphone access here.")
              if recorder.consent.next == .provider {
                Button("Set up dictation") {
                  recorder.showingExtras = false
                  recorder.showingSetup = true
                }
              } else {
                Button("Record from the app instead", systemImage: "mic.fill") {
                  recorder.showingExtras = false
                  recorder.start(keyboard: true)
                  if let id = recorder.flow.id, recorder.activity == nil {
                    Task { @MainActor in
                      guard recorder.flow.id == id,
                        recorder.flow.phase == .preparing || recorder.flow.phase == .recording
                      else { return }
                      guard let activity = try? await ListeningActivityController.start(sessionID: id)
                      else { return }
                      if recorder.flow.id == id
                        && (recorder.flow.phase == .preparing || recorder.flow.phase == .recording)
                      {
                        recorder.activity = activity
                      } else {
                        await ListeningActivityController.end(activity)
                      }
                    }
                  }
                }.disabled(recorder.consent.next != .record && recorder.consent.next != .request)
                Text(
                  "Recording continues when you switch apps, for up to 90 seconds. "
                    + recorder.options.disclosure
                )
                .font(.footnote).foregroundStyle(.secondary)
              }
            }
            if #available(iOS 26.0, *), recorder.options.route.isLocal {
              Section { KeyboardSetup(languages: recorder.options.languageChoices) }
            }
          #endif
        }.formStyle(.grouped).navigationTitle("Dictate in other apps")
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("Done") { recorder.showingExtras = false }
            }
          }
      }
      #if os(macOS)
        .frame(width: 450, height: 360)
      #endif
    }
  }
  @ViewBuilder private var studio: some View {
    #if os(iOS)
      GeometryReader { proxy in
        ScrollView {
          content.frame(minHeight: proxy.size.height, alignment: .top)
        }.scrollDismissesKeyboard(.interactively)
      }
      .background(
        scheme == .dark ? Color(white: 0.09) : Color(red: 0.967, green: 0.966, blue: 0.944)
      )
      .task {
        // Reap any expired App Group handoff off the first-frame render path.
        if Bridge.hasHandoffFile { _ = Bridge.read() }
      }
    #else
      content
    #endif
  }
  private var content: some View {
    VStack(spacing: 18) {
      HStack(spacing: 10) {
        Image("Songbird").resizable().frame(width: 38, height: 38).clipShape(
          RoundedRectangle(cornerRadius: 11))
        Text("Yapperly").font(.system(size: 24, weight: .bold, design: .rounded))
        Spacer()
        Menu {
          Button("Writing presets and dictionary", systemImage: "textformat") { tool = .writing }
          Button("Microphones", systemImage: "mic") { tool = .inputs }
          Button("Nearby devices", systemImage: "dot.radiowaves.left.and.right") { tool = .nearby }
          Button("History", systemImage: "clock") { tool = .history }
          #if os(macOS)
            Button("Record meeting", systemImage: "person.2") { tool = .meeting }
              .disabled(recorder.consent.next == .provider)
          #endif
          Button("Transcribe file", systemImage: "waveform") { importing = true }
        } label: {
          Image(systemName: "ellipsis.circle").font(.title2).frame(width: 36, height: 40)
        }.accessibilityLabel("Dictation tools").disabled(recorder.busy)
        Button {
          configure = true
        } label: {
          Image(systemName: "slider.horizontal.3").font(.title3).frame(width: 40, height: 40)
            .background(.quaternary, in: Circle())
        }
        .buttonStyle(.plain).accessibilityLabel("Settings").disabled(recorder.busy)
      }
      deck
      if let take = recorder.failed, !recorder.busy {
        VStack(alignment: .leading, spacing: 6) {
          Text("Failed audio stays in memory for five minutes. Retry uses the original settings and may incur charges.").font(.footnote)
          HStack {
            Button("Retry with " + take.options.route.provider) { recorder.retry() }
            Button("Discard", role: .destructive) { recorder.failed = nil }
          }.buttonStyle(.bordered)
        }
      }
      if !recorder.notice.isEmpty {
        HStack {
          Text(recorder.notice).font(.callout).fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button("Dismiss", systemImage: "xmark") { recorder.notice = "" }.labelStyle(.iconOnly)
            .buttonStyle(.plain)
        }.padding(12).background(.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
      }
      #if os(iOS)
        // The transcript takes the height the other rows leave, so the screen is filled.
        output.frame(maxHeight: .infinity)
      #else
        output
      #endif
      #if os(macOS)
        Button(
          "\(shortcutKey.rawValue)   ·   \(shortcutMode.rawValue)", systemImage: "cursorarrow.click"
        ) {
          recorder.showingExtras = true
        }.font(.callout).buttonStyle(.borderless).disabled(recorder.busy)
      #else
        if !recorder.busy {
          Button("Use the Yapperly keyboard", systemImage: "keyboard") {
            recorder.showingExtras = true
          }
          .font(.subheadline.weight(.medium))
          .keyboardShortcut("d", modifiers: [.command, .shift])
        } else if recorder.keyboard {
          Text("Switch to the Yapperly keyboard to finish. Limit 90 seconds.").font(.footnote)
        }
      #endif
      Text(BuildIdentity.label)
        .font(.caption2.monospaced())
        .foregroundStyle(.tertiary)
        .accessibilityLabel("Version \(BuildIdentity.label)")
    }
    .padding(20)
    .background(scheme == .dark ? Color(white: 0.09) : Color(red: 0.967, green: 0.966, blue: 0.944))
    .onChange(of: tool != nil || configure || importing || selectedFile != nil) { _, showing in
      recorder.modal = showing
    }
    .sheet(item: $tool) { selection in
      Group {
        switch selection {
        #if os(macOS)
        case .meeting: MeetingSheet(recorder: recorder)
        #endif
        case .inputs: InputsSheet()
        case .nearby:
          NavigationStack {
            ScrollView { NearbyView(recorder: recorder).padding() }
              .navigationTitle("Nearby devices")
              .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { tool = nil } } }
          }
        case .history: HistorySheet(recorder: recorder)
        case .writing: StylesSheet(recorder: recorder, style: recorder.style)
        }
      }
      #if os(macOS)
        .frame(minWidth: 510, minHeight: 540)
      #endif
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .movie]) { result in
      do { selectedFile = try result.get() } catch { recorder.notice = error.localizedDescription }
    }
    .confirmationDialog("Transcribe this file?", isPresented: Binding(
      get: { selectedFile != nil }, set: { if !$0 { selectedFile = nil } }
    ), presenting: selectedFile) { file in
      Button("Transcribe with " + recorder.options.route.provider) { recorder.importFile(file) }
      Button("Cancel", role: .cancel) {}
    } message: { file in
      Text(file.lastPathComponent + " · " + (recorder.options.route.isLocal ? "On-device transcription." : "The selected provider will receive the audio.") + (recorder.options.polish ? " Cleanup sends text to your text provider." : ""))
    }
    .sheet(isPresented: $configure, onDismiss: { recorder.refreshAccess() }) {
      Preferences(recorder: recorder, options: recorder.options)
    }
    .confirmationDialog("Clear this transcript?", isPresented: $confirmClear) {
      Button("Clear", role: .destructive) {
        recorder.text = ""
        recorder.original = ""
        #if os(iOS)
          editingTranscript = false
          transcriptFocused = false
          Bridge.clear()
        #endif
      }
    }
    #if os(iOS)
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification))
      { _ in
        if phase == .recording { recorder.stop() }
      }
    #endif
  }
  private var deck: some View {
    VStack(spacing: 18) {
      HStack {
        Circle().fill(phase == .recording ? .orange : .white.opacity(0.72)).frame(
          width: 8, height: 8)
        Text(status).font(.headline)
        Spacer()
        Text(String(format: "%02d:%02d", recorder.seconds / 60, recorder.seconds % 60))
          .monospacedDigit()
      }
      if phase == .idle {
        Text(guidance).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
          .fixedSize(horizontal: false, vertical: true)
      } else if phase == .recording {
        LiveWaveform(meter: recorder.meter).frame(height: 50)
      } else {
        MicrophoneWaveform(history: MicrophoneWaveform.empty).frame(height: 50)
      }
      HStack(spacing: 12) {
        if recorder.flow.canCancel {
          Button {
            recorder.cancel()
          } label: {
            Image(systemName: "xmark").frame(width: 39, height: 39).background(
              .white.opacity(0.18), in: Circle())
          }
          .accessibilityLabel("Cancel")
        }
        Button {
          if phase == .idle { recorder.start() } else { recorder.stop() }
        } label: {
          HStack {
            if phase == .finishing || phase == .translating || phase == .preparing
              || phase == .delivering
            {
              ProgressView().controlSize(.small)
            } else {
              Image(
                systemName: phase == .recording
                  ? "stop.fill"
                  : recorder.consent.next == .provider
                    ? "key.fill" : recorder.consent.next == .settings ? "gearshape" : "mic.fill")
            }
            Text(actionTitle)
              .fontWeight(.semibold)
          }.frame(maxWidth: .infinity, minHeight: 46).foregroundStyle(Color.song).background(
            .white, in: Capsule())
        }.disabled(
          phase == .preparing || phase == .finishing || phase == .translating || phase == .delivering
            || (phase == .idle && recorder.consent.next == .restricted))
        #if os(iOS)
        .keyboardShortcut(.return, modifiers: [.command])
        #endif
      }.buttonStyle(.plain)
      #if os(iOS)
        if phase == .idle && recorder.consent.next == .request {
          Button("Allow microphone for the keyboard", systemImage: "keyboard") {
            Task {
              _ = await AccessGuide.requestMicrophone()
              recorder.refreshAccess()
            }
          }
          .buttonStyle(.borderless).foregroundStyle(.white).font(.subheadline.weight(.medium))
          .accessibilityHint("Requests access without starting a recording")
        }
      #endif
    }.padding(20).foregroundStyle(.white)
      .background(
        LinearGradient(
          colors: [Color.song, Color(red: 0.12, green: 0.15, blue: 0.63)], startPoint: .topLeading,
          endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 25))
  }
  private var output: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Transcript").font(.headline)
        Spacer()
        if !recorder.original.isEmpty && recorder.original != recorder.text {
          Button("Restore original", systemImage: "arrow.uturn.backward") {
            recorder.text = recorder.original
          }.labelStyle(.iconOnly).disabled(
            recorder.busy || recorder.showingSetup || recorder.showingExtras)
        }
        Button("Clear", systemImage: "trash") { confirmClear = true }.labelStyle(.iconOnly)
          .disabled(recorder.busy || recorder.text.isEmpty)
        Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
          copied = copyText(recorder.text)
          guard copied else {
            recorder.notice = "Couldn’t copy to the clipboard. Select the text and try again."
            return
          }
          Task {
            try? await Task.sleep(for: .seconds(1.3))
            copied = false
          }
        }.disabled(recorder.busy || recorder.text.isEmpty)
      }.buttonStyle(.borderless)
      #if os(iOS)
        Group {
          if !recorder.text.isEmpty || editingTranscript {
            ZStack(alignment: .topLeading) {
              TextEditor(text: $recorder.text)
                .scrollContentBackground(.hidden)
                .font(.body)
                .disabled(recorder.busy)
                .focused($transcriptFocused)
              if recorder.text.isEmpty {
                Text("Your words will appear here.").foregroundStyle(.secondary)
                  .padding(.horizontal, 5).padding(.vertical, 8).allowsHitTesting(false)
              }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          } else {
            // Defer UITextView / TextKit 2 initialization on cold launch until tapped or populated.
            Text("Your words will appear here.")
              .foregroundStyle(.secondary)
              .padding(.horizontal, 5)
              .padding(.vertical, 8)
              .frame(maxWidth: .infinity, minHeight: 110, maxHeight: .infinity, alignment: .topLeading)
              .contentShape(Rectangle())
              .onTapGesture {
                guard !recorder.busy else { return }
                editingTranscript = true
                transcriptFocused = true
              }
          }
        }.frame(minHeight: 110, maxHeight: .infinity, alignment: .topLeading)
      #else
        ZStack(alignment: .topLeading) {
          TextEditor(text: $recorder.text).scrollContentBackground(.hidden).font(.body).disabled(
            recorder.busy)
          if recorder.text.isEmpty {
            Text("Your words will appear here.").foregroundStyle(.secondary).padding(.horizontal, 5)
              .padding(.vertical, 8).allowsHitTesting(false)
          }
        }.frame(minHeight: 110)
      #endif
      if !recorder.draft.isEmpty {
        Text(recorder.draft).italic().foregroundStyle(.secondary).lineLimit(3)
      }
      Divider()
      HStack {
        Text(recorder.options.route.label)
        if recorder.options.polish {
          Image(systemName: "wand.and.stars").accessibilityLabel("Cleanup enabled")
        }
        Spacer()
        Text("\(recorder.wordCount) words")
      }.font(.caption).foregroundStyle(.secondary)
    }
    #if os(iOS)
      .frame(maxHeight: .infinity, alignment: .top)
    #endif
    .padding(16).background(
      scheme == .dark ? Color(white: 0.14) : Color.white, in: RoundedRectangle(cornerRadius: 20))
  }
}
private struct LiveWaveform: View {
  let meter: MeterState
  var body: some View {
    MicrophoneWaveform(history: meter.history)
  }
}
#endif
