#if os(iOS)
import AVFoundation
import Combine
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
    case .apple: return provider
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

/// The main screen. A dictation surface in the spirit of a voice recorder: microphone and
/// writing preset at the top, a large stage for speech and the transcript, and one large
/// control at the bottom. iPhone shows the stage or the transcript; iPad shows both side by side.
struct Studio: View {
  @Bindable var recorder: Recorder
  @Binding var configure: Bool
  @Environment(\.colorScheme) var scheme
  @Environment(\.scenePhase) private var lifecycle
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.horizontalSizeClass) private var widthClass
  @Environment(\.dynamicTypeSize) private var typeSize
  enum Tool: String, Identifiable {
    case history, writing, nearby, inputs
    var id: String { rawValue }
  }
  @State private var tool: Tool?
  @State private var importing = false
  @State private var selectedFile: URL?
  @State private var copied = false
  @State private var confirmClear = false
  @State private var confirmCancel = false
  @State private var editingTranscript = false
  @FocusState private var transcriptFocused: Bool
  /// Read once per take, so the Keychain is never queried while drawing.
  @State private var translationTarget: TranslationTarget?
  @State private var microphoneName = "Microphone"
  private var phase: Flow.Phase { recorder.flow.phase }
  private var controls: PhoneRecorderControls {
    PhoneRecorderControls(
      phase: phase, next: recorder.consent.next, canCancel: recorder.flow.canCancel,
      translation: translationTarget)
  }
  private var regular: Bool { widthClass == .regular }
  private var canvas: Color {
    scheme == .dark ? Color(white: 0.09) : Color(red: 0.967, green: 0.966, blue: 0.944)
  }
  private var card: Color { scheme == .dark ? Color(white: 0.14) : Color.white }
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
  private var activePreset: WritingPreset? {
    recorder.style.active.flatMap { id in recorder.style.presets.first { $0.id == id } }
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
        if !configure { recorder.prepareKeyboardSpeech() }
        OnDeviceSpeech.adoptDownloads()
        if let take = recorder.failed, !take.permits(take.options) { recorder.failed = nil }
      }
    }
    .task {
      recorder.refreshAccessIfNeeded()
      if !configure { recorder.prepareKeyboardSpeech() }
      OnDeviceSpeech.adoptDownloads()
    }
    .sheet(isPresented: $recorder.showingExtras, onDismiss: { recorder.refreshAccess() }) {
      extras
    }
  }

  private var extras: some View {
    NavigationStack {
      Form {
        ExtrasGuide(showSpeech: recorder.options.usesAppleSpeech)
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
      }.formStyle(.grouped).navigationTitle("Dictate in other apps")
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { recorder.showingExtras = false }
          }
        }
    }
  }

  // MARK: Layout

  @ViewBuilder private var studio: some View {
    presentations(
      // Fills a portrait screen without scrolling, and scrolls when landscape, the software
      // keyboard, notices or large text need more height than the screen has.
      GeometryReader { proxy in
        ScrollView {
          Group {
            if regular { padLayout } else { phoneLayout }
          }
          .padding(regular ? 24 : 16)
          .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .top)
        }
      }
      .background(canvas)
    )
    .task {
      // Reap any expired App Group handoff off the first-frame render path.
      if Bridge.hasHandoffFile { _ = Bridge.read() }
      refreshMicrophoneName()
    }
    .onChange(of: phase, initial: true) { _, new in
      if new != .recording { confirmCancel = false }
      if new == .idle {
        translationTarget = nil
      } else if translationTarget == nil {
        // Also covers a take that started before this screen appeared, such as from Shortcuts.
        translationTarget = recorder.options.macTranslationTarget(
          hasKey: { account in Vault.cachedContains(account) ?? Vault.contains(account) })
      }
    }
    .onChange(of: lifecycle) { _, state in
      if state == .active { refreshMicrophoneName() }
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
      .receive(on: RunLoop.main))
    { _ in refreshMicrophoneName() }
  }

  /// iPhone: the stage takes the screen while a take runs, the transcript otherwise.
  private var phoneLayout: some View {
    VStack(spacing: 14) {
      topBar
      Group {
        if controls.isActive {
          stage.transition(.opacity)
        } else {
          output.transition(.opacity)
        }
      }
      .frame(maxHeight: .infinity)
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: controls.isActive)
      notices
      controlBar
      footer
    }
  }

  /// iPad: the recorder column on the leading side, the transcript beside it.
  private var padLayout: some View {
    VStack(spacing: 18) {
      topBar
      HStack(alignment: .top, spacing: 20) {
        VStack(spacing: 16) {
          stage.frame(maxHeight: .infinity)
          notices
          controlBar
          footer
        }
        .frame(maxWidth: 440)
        output.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(maxWidth: 1100)
  }

  // MARK: Top bar

  private var topBar: some View {
    HStack(spacing: 8) {
      Button {
        tool = .inputs
      } label: {
        // iPhone shows the icon only, so the preset name keeps the room.
        Group {
          if regular && !typeSize.isAccessibilitySize {
            Label(microphoneName, systemImage: "mic").lineLimit(1)
              .padding(.horizontal, 14)
          } else {
            Image(systemName: "mic").frame(minWidth: 44)
          }
        }
        .font(.subheadline.weight(.medium))
        .frame(minHeight: 44)
        .background(.quaternary, in: Capsule())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Microphones")
      .accessibilityValue(microphoneName)
      .frame(maxWidth: regular ? 260 : nil, alignment: .leading)
      presetMenu.frame(maxWidth: .infinity)
      Button {
        tool = .history
      } label: {
        Image(systemName: "clock.arrow.circlepath").font(.title3).frame(width: 44, height: 44)
          .background(.quaternary, in: Circle())
      }
      .buttonStyle(.plain).accessibilityLabel("Open history")
      Button {
        configure = true
      } label: {
        Image(systemName: "slider.horizontal.3").font(.title3).frame(width: 44, height: 44)
          .background(.quaternary, in: Circle())
      }
      .buttonStyle(.plain).accessibilityLabel("Settings")
    }
    .disabled(recorder.busy)
  }

  /// The writing preset is Yapperly's mode: it decides what cleanup does with a take.
  private var presetMenu: some View {
    Menu {
      Picker("Writing preset", selection: Binding(
        get: { recorder.style.active },
        set: { choice in
          var style = recorder.style
          style.active = choice
          do { try recorder.saveStyle(style) } catch {
            recorder.notice = error.localizedDescription
          }
        }
      )) {
        Text("Provider settings").tag(UUID?.none)
        ForEach(recorder.style.presets) { preset in
          Text(preset.name.isEmpty ? "Unnamed" : preset.name).tag(Optional(preset.id))
        }
      }
      Divider()
      Button("Edit presets and dictionary", systemImage: "pencil") { tool = .writing }
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "wand.and.stars").imageScale(.small)
        Text(activePreset.map { $0.name.isEmpty ? "Unnamed" : $0.name } ?? "Default")
          .lineLimit(1)
        Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(.secondary)
      }
      .font(.subheadline.weight(.semibold))
      .padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 44)
      .background(.quaternary, in: Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Writing preset")
    .accessibilityValue(
      activePreset.map { $0.name.isEmpty ? "Unnamed" : $0.name } ?? "Provider settings")
  }

  // MARK: Stage

  /// The take as it happens: elapsed time, speech bars that keep their places, and the words
  /// so far when the speech model is Live.
  private var stage: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 8) {
        Circle().fill(phase == .recording ? Color.red : .white.opacity(0.72))
          .frame(width: 8, height: 8)
        Text(controls.status).font(.headline)
        Spacer()
        if controls.isActive {
          Text(PhoneRecorderControls.clock(recorder.seconds)).monospacedDigit()
            .font(.headline)
            .accessibilityLabel("Elapsed \(recorder.seconds) seconds")
        }
      }
      ZStack {
        if phase == .recording {
          SpeechBars(recorder: recorder)
        } else {
          MicrophoneWaveform(history: MicrophoneWaveform.empty).opacity(0.5)
        }
      }
      .frame(height: regular ? 110 : 88)
      .accessibilityHidden(true)
      if phase == .recording {
        SilentMicrophoneWarning(recorder: recorder, meter: recorder.meter)
      }
      livePreview
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      if recorder.keyboard && recorder.busy {
        Text("Switch to the Yapperly keyboard to finish. Limit 90 seconds.").font(.footnote)
          .foregroundStyle(.white.opacity(0.8))
      }
    }
    .padding(20).foregroundStyle(.white)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(
      LinearGradient(
        colors: [Color.song, Color(red: 0.12, green: 0.15, blue: 0.63)], startPoint: .topLeading,
        endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 28))
  }

  @ViewBuilder private var livePreview: some View {
    let preview = recorder.flow.livePreview(
      route: recorder.options.route, text: recorder.text, draft: recorder.draft)
    if !preview.isEmpty {
      ScrollViewReader { reader in
        ScrollView {
          Text(preview)
            .font(.system(regular ? .title2 : .title3, design: .rounded).weight(.medium))
            .opacity(phase == .translating ? 0.55 : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Live transcript")
            .accessibilityValue(preview)
            .id("end")
        }
        .scrollIndicators(.hidden)
        .onChange(of: preview, initial: true) { reader.scrollTo("end", anchor: .bottom) }
      }
      // Inside the screen's scroll view the height is open, so bound the ideal height. Otherwise
      // long Live text would grow the stage past the screen and push the controls away.
      .frame(minHeight: 72, idealHeight: 140, maxHeight: .infinity)
    } else if phase == .recording {
      Text(
        recorder.options.route.isLive
          ? "Speak naturally. Your words appear here." : "Speak naturally. Tap Finish when you’re done."
      )
      .font(.callout).foregroundStyle(.white.opacity(0.75))
    } else if !controls.isActive {
      Text(guidance).font(.callout).foregroundStyle(.white.opacity(0.85))
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  // MARK: Controls

  /// Cancel, one large record or finish control, and the translated finish when available.
  private var controlBar: some View {
    HStack(alignment: .center) {
      // ZStacks, not Groups: an empty Group has no frame, which would pull the primary control
      // off center whenever a side has nothing to show.
      ZStack(alignment: .leading) {
        Color.clear.frame(width: 0, height: 0)
        if controls.showsCancel {
          Button {
            requestCancel()
          } label: {
            Text("Cancel").font(.body.weight(.medium)).foregroundStyle(.secondary)
              .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
          }
        } else if !recorder.busy {
          Button {
            recorder.showingExtras = true
          } label: {
            Image(systemName: "keyboard").font(.title3).frame(width: 44, height: 44)
          }
          .accessibilityLabel("Use the Yapperly keyboard")
          .keyboardShortcut("d", modifiers: [.command, .shift])
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      primaryButton
      ZStack(alignment: .trailing) {
        Color.clear.frame(width: 0, height: 0)
        if let title = controls.translateTitle, let target = translationTarget {
          Button {
            recorder.stop(translate: true, target: target)
          } label: {
            Label(target.shortCode, systemImage: "globe")
              .font(.subheadline.weight(.semibold))
              .padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 44)
              .background(.quaternary, in: Capsule())
          }
          .accessibilityLabel(title)
        } else if !recorder.busy {
          toolsMenu
        }
      }
      .frame(maxWidth: .infinity, alignment: .trailing)
    }
    .buttonStyle(.plain)
    .confirmationDialog(
      "Discard \(PhoneRecorderControls.clock(recorder.seconds)) recording?",
      isPresented: $confirmCancel, titleVisibility: .visible
    ) {
      Button("Discard", role: .destructive) { recorder.cancel() }
      Button("Keep recording", role: .cancel) {}
    }
  }

  private var primaryButton: some View {
    Button {
      if phase == .idle { recorder.start() } else { recorder.stop() }
    } label: {
      ZStack {
        Circle()
          .fill(primaryFill)
          .frame(width: 76, height: 76)
        Circle()
          .strokeBorder(primaryRing, lineWidth: 3)
          .frame(width: 88, height: 88)
        switch controls.primary {
        case .stop:
          RoundedRectangle(cornerRadius: 7).fill(.white).frame(width: 26, height: 26)
        case .working:
          ProgressView().tint(.white)
        default:
          Image(systemName: primarySymbol).font(.system(size: 28, weight: .semibold))
            .foregroundStyle(.white)
        }
      }
      .frame(width: 92, height: 92)
      .contentShape(Circle())
    }
    .disabled(!controls.primaryEnabled)
    .accessibilityLabel(controls.title)
    .keyboardShortcut(.return, modifiers: [.command])
    .sensoryFeedback(.impact(weight: .medium), trigger: phase == .recording)
  }

  private var primaryFill: Color {
    switch controls.primary {
    case .stop: Color(red: 0.86, green: 0.17, blue: 0.16)
    case .working, .restricted: Color.gray.opacity(0.55)
    default: Color.song
    }
  }
  private var primaryRing: Color {
    switch controls.primary {
    case .stop: Color(red: 0.86, green: 0.17, blue: 0.16).opacity(0.45)
    case .working, .restricted: Color.gray.opacity(0.25)
    default: Color.song.opacity(0.3)
    }
  }
  private var primarySymbol: String {
    switch controls.primary {
    case .setup: "key.fill"
    case .settings: "gearshape.fill"
    case .restricted: "mic.slash.fill"
    default: "mic.fill"
    }
  }

  private var toolsMenu: some View {
    Menu {
      Button("Writing presets and dictionary", systemImage: "textformat") { tool = .writing }
      Button("Microphones", systemImage: "mic") { tool = .inputs }
      Button("Nearby devices", systemImage: "dot.radiowaves.left.and.right") { tool = .nearby }
      Button("History", systemImage: "clock") { tool = .history }
      Button("Transcribe file", systemImage: "waveform") { importing = true }
    } label: {
      Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44)
    }
    .accessibilityLabel("Dictation tools")
  }

  private func requestCancel() {
    if CancelGuardPolicy.requiresConfirmation(elapsedSeconds: recorder.seconds, phase: phase) {
      confirmCancel = true
    } else {
      recorder.cancel()
    }
  }

  @ViewBuilder private var footer: some View {
    VStack(spacing: 6) {
      if phase == .idle && !regular {
        // iPad shows the same guidance inside its stage.
        Text(controls.status).font(.subheadline.weight(.semibold))
        Text(guidance).font(.caption).foregroundStyle(.secondary)
          .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      }
      if phase == .idle && recorder.consent.next == .request {
        Button("Allow microphone for the keyboard", systemImage: "keyboard") {
          Task {
            _ = await AccessGuide.requestMicrophone()
            recorder.refreshAccess()
          }
        }
        .buttonStyle(.borderless).font(.subheadline.weight(.medium))
        .accessibilityHint("Requests access without starting a recording")
      }
      Text(BuildIdentity.label)
        .font(.caption2.monospaced())
        .foregroundStyle(.tertiary)
        .accessibilityLabel("Version \(BuildIdentity.label)")
    }
  }

  @ViewBuilder private var notices: some View {
    if let take = recorder.failed, !recorder.busy {
      VStack(alignment: .leading, spacing: 6) {
        Text("Failed audio stays in memory for five minutes. Retry uses the original settings and may incur charges.").font(.footnote)
        HStack {
          Button("Retry with " + take.options.route.provider) { recorder.retry() }
          Button("Discard", role: .destructive) { recorder.failed = nil }
        }.buttonStyle(.bordered)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    if !recorder.notice.isEmpty {
      HStack {
        Text(recorder.notice).font(.callout).fixedSize(horizontal: false, vertical: true)
        Spacer()
        Button("Dismiss", systemImage: "xmark") { recorder.notice = "" }.labelStyle(.iconOnly)
          .buttonStyle(.plain)
      }.padding(12).background(.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
    }
  }

  // MARK: Transcript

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
        ShareLink(item: recorder.text) {
          Image(systemName: "square.and.arrow.up")
        }
        .accessibilityLabel("Share")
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
      Group {
        if !recorder.text.isEmpty || editingTranscript {
          ZStack(alignment: .topLeading) {
            TextEditor(text: $recorder.text)
              .scrollContentBackground(.hidden)
              .font(regular ? .title3 : .body)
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
      if !recorder.draft.isEmpty && !controls.isActive {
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
    .frame(maxHeight: .infinity, alignment: .top)
    .padding(16).background(card, in: RoundedRectangle(cornerRadius: 22))
  }

  // MARK: Sheets and dialogs

  private func presentations<Content: View>(_ content: Content) -> some View {
    content
      .scrollDismissesKeyboard(.interactively)
      .onChange(of: tool != nil || configure || importing || selectedFile != nil) { _, showing in
        recorder.modal = showing
      }
      .sheet(item: $tool, onDismiss: { refreshMicrophoneName() }) { selection in
        switch selection {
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
          editingTranscript = false
          transcriptFocused = false
          Bridge.clear()
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification))
      { _ in
        if phase == .recording { recorder.stop() }
      }
  }

  /// The first preferred microphone that is connected, else the system input.
  private func refreshMicrophoneName() {
    let devices = AudioInput.list()
    if let uid = InputPriority.first(AudioInput.order, available: Set(devices.map(\.id))),
      let match = devices.first(where: { $0.id == uid })
    {
      microphoneName = match.name
    } else {
      microphoneName = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName
        ?? "Microphone"
    }
  }
}

/// Speech bars fed straight from captured frames. Frames bypass SwiftUI observation, so only
/// this view redraws while speaking.
private struct SpeechBars: UIViewRepresentable {
  let recorder: Recorder

  @MainActor final class Coordinator {
    var token: UUID?
    weak var recorder: Recorder?
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> SpeechBarsView {
    let view = SpeechBarsView()
    view.barColor = .white
    context.coordinator.recorder = recorder
    context.coordinator.token = recorder.addSpeechObserver { [weak view] frame in
      view?.push(pcm: frame.pcm, level: frame.level)
    }
    return view
  }

  func updateUIView(_ view: SpeechBarsView, context: Context) {}

  static func dismantleUIView(_ view: SpeechBarsView, coordinator: Coordinator) {
    if let token = coordinator.token { coordinator.recorder?.removeSpeechObserver(token) }
  }
}

/// Warns when the microphone has stayed silent. Reads the level meter in its own view, so
/// level changes never re-render the rest of the screen.
private struct SilentMicrophoneWarning: View {
  let recorder: Recorder
  let meter: MeterState
  var body: some View {
    let hasPreview = !recorder.text.isEmpty || !recorder.draft.isEmpty
    if SilentMicPolicy.shouldWarn(
      phase: recorder.flow.phase, elapsedSeconds: recorder.seconds,
      hadSignal: meter.history.hasObservedSignal, hasPreview: hasPreview)
    {
      Label("No sound from the microphone", systemImage: "mic.slash")
        .font(.callout.weight(.semibold))
        .foregroundStyle(.orange)
    }
  }
}
#endif
