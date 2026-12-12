import AVFoundation
import SwiftUI
import YapperCore

@main
struct YapperlyApp: App {
  @State private var recorder = Recorder()
  @State private var configure = false
  var body: some Scene {
    #if os(macOS)
      Window("Yapperly", id: "studio") {
        Studio(recorder: recorder, configure: $configure)
          .frame(minWidth: 430, minHeight: 540)
          .onAppear {
            if !MacAccess.register({ toggleFromShortcut() }) {
              recorder.notice = "Control–Option–Space is in use by another app."
            }
          }
      }
      .windowStyle(.hiddenTitleBar)
      .defaultSize(width: 510, height: 610)
      .commands {
        CommandGroup(replacing: .appSettings) {
          Button("Settings…") { configure = true }.keyboardShortcut(",", modifiers: .command)
            .disabled(recorder.busy)
        }
      }
      MenuBarExtra {
        MenuControls(recorder: recorder, toggle: toggleFromShortcut)
      } label: {
        Image(systemName: recorder.busy ? "record.circle.fill" : "waveform")
          .accessibilityLabel(recorder.busy ? "Yapperly active" : "Yapperly")
      }
    #else
      WindowGroup { Studio(recorder: recorder, configure: $configure) }
    #endif
  }

  #if os(macOS)
    private func toggleFromShortcut() {
      if recorder.flow.phase == .recording {
        recorder.stop()
        return
      }
      guard !recorder.busy && !configure else { return }
      if let app = NSWorkspace.shared.frontmostApplication,
        app.processIdentifier != ProcessInfo.processInfo.processIdentifier
      {
        recorder.destination = MacTarget(app.processIdentifier)
      }
      recorder.start()
    }
  #endif
}

#if os(macOS)
  struct MenuControls: View {
    var recorder: Recorder
    var toggle: () -> Void
    @Environment(\.openWindow) var open
    var body: some View {
      Button(recorder.busy ? "Finish dictation" : "Dictate at cursor") { toggle() }
      if recorder.busy { Button("Cancel recording") { recorder.cancel() } }
      if !recorder.notice.isEmpty { Text(recorder.notice) }
      Button("Show Yapperly") {
        open(id: "studio")
        NSApp.activate(ignoringOtherApps: true)
      }
      Divider()
      Button("Quit Yapperly") { NSApp.terminate(nil) }
    }
  }
#endif

extension Route {
  var label: String {
    switch self {
    case .live: "Gemini Live"
    case .batch: "Gemini batch"
    case .compatible: "OpenAI compatible"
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
  @State private var copied = false
  @State private var confirmClear = false
  private var phase: Flow.Phase { recorder.flow.phase }
  private var status: String {
    switch phase {
    case .idle: "Ready"
    case .preparing: "Connecting…"
    case .recording: "Listening"
    case .finishing: "Finishing…"
    }
  }
  var body: some View {
    #if os(iOS)
      GeometryReader { proxy in
        ScrollView {
          content.frame(minHeight: proxy.size.height)
        }.scrollDismissesKeyboard(.interactively)
      }
      .background(
        scheme == .dark ? Color(white: 0.09) : Color(red: 0.967, green: 0.966, blue: 0.944)
      )
      .onAppear { _ = Bridge.read() }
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
        Button {
          configure = true
        } label: {
          Image(systemName: "slider.horizontal.3").font(.title3).frame(width: 40, height: 40)
            .background(.quaternary, in: Circle())
        }
        .buttonStyle(.plain).accessibilityLabel("Settings").disabled(recorder.busy)
      }
      deck
      if !recorder.notice.isEmpty {
        HStack {
          Text(recorder.notice).font(.callout).fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button("Dismiss", systemImage: "xmark") { recorder.notice = "" }.labelStyle(.iconOnly)
            .buttonStyle(.plain)
        }.padding(12).background(.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
      }
      output
      #if os(macOS)
        Text("⌃ ⌥ Space    ·    Dictate at the cursor").font(.callout).foregroundStyle(.secondary)
      #else
        if !recorder.busy {
          Button("Start keyboard recording", systemImage: "keyboard") {
            recorder.start(keyboard: true)
          }
          .font(.subheadline.weight(.medium))
        } else if recorder.keyboard {
          Text("Switch to the Yapperly keyboard to finish. Limit 90 seconds.").font(.footnote)
        }
      #endif
    }
    .padding(20)
    .background(scheme == .dark ? Color(white: 0.09) : Color(red: 0.967, green: 0.966, blue: 0.944))
    .sheet(isPresented: $configure) { Preferences(recorder: recorder, options: recorder.options) }
    .confirmationDialog("Clear this transcript?", isPresented: $confirmClear) {
      Button("Clear", role: .destructive) {
        recorder.text = ""
        recorder.original = ""
        #if os(iOS)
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
      GeometryReader { proxy in
        let step = proxy.size.width / CGFloat(recorder.levels.count)
        HStack(spacing: 0) {
          ForEach(recorder.levels.indices, id: \.self) { i in
            let idle = 0.15 + abs(sin(Double(i) * 0.59) * cos(Double(i) * 0.12)) * 0.64
            let amount = phase == .recording ? Double(recorder.levels[i]) : idle
            Capsule().fill(.white.opacity(phase == .recording ? 1 : 0.65))
              .frame(width: max(2, step * 0.47), height: max(4, proxy.size.height * amount))
              .frame(width: step, height: proxy.size.height)
          }
        }
      }.frame(height: 50).accessibilityHidden(true)
      HStack(spacing: 12) {
        if recorder.busy {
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
            if phase == .finishing || phase == .preparing {
              ProgressView().controlSize(.small)
            } else {
              Image(systemName: phase == .recording ? "stop.fill" : "mic.fill")
            }
            Text(phase == .idle ? "Start dictation" : phase == .recording ? "Finish" : status)
              .fontWeight(.semibold)
          }.frame(maxWidth: .infinity, minHeight: 46).foregroundStyle(Color.song).background(
            .white, in: Capsule())
        }.disabled(phase == .preparing || phase == .finishing)
      }.buttonStyle(.plain)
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
          }.labelStyle(.iconOnly).disabled(recorder.busy)
        }
        Button("Clear", systemImage: "trash") { confirmClear = true }.labelStyle(.iconOnly)
          .disabled(recorder.busy || recorder.text.isEmpty)
        Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
          copyText(recorder.text)
          copied = true
          Task {
            try? await Task.sleep(for: .seconds(1.3))
            copied = false
          }
        }.disabled(recorder.busy || recorder.text.isEmpty)
      }.buttonStyle(.borderless)
      ZStack(alignment: .topLeading) {
        TextEditor(text: $recorder.text).scrollContentBackground(.hidden).font(.body).disabled(
          recorder.busy)
        if recorder.text.isEmpty {
          Text("Your words will appear here.").foregroundStyle(.secondary).padding(.horizontal, 5)
            .padding(.vertical, 8).allowsHitTesting(false)
        }
      }.frame(minHeight: 110)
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
        Text("\(recorder.text.split(whereSeparator: \.isWhitespace).count) words")
      }.font(.caption).foregroundStyle(.secondary)
    }.padding(16).background(
      scheme == .dark ? Color(white: 0.14) : Color.white, in: RoundedRectangle(cornerRadius: 20))
  }
}
