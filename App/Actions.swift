import AppIntents
import Foundation
import YapperCore
#if os(iOS)
  import ActivityKit
#endif

struct DictateIntent: AudioRecordingIntent {
  static let title: LocalizedStringResource = "Toggle Yapperly Dictation"
  static let description = IntentDescription("Run to start recording. Run again to finish and copy the result.")
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
  @Parameter(title: "Preset name") var presetName: String?

  @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
    let recorder = Recorder.shared
    if recorder.flow.phase == .recording {
      recorder.stop()
      return .result(dialog: "Finishing dictation.")
    }
    recorder.refreshAccess()
    guard !recorder.busy, !recorder.showingSetup, !recorder.showingExtras, !recorder.modal,
      recorder.consent.next == .record else {
      throw Problem("Open Yapperly and complete setup or finish the current session first.")
    }
    let presetOverride: UUID?
    if let presetName, !presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let trimmed = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let match = recorder.style.presets.first(where: {
        $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
      }) else {
        throw Problem("Choose a preset saved in Yapperly.")
      }
      presetOverride = match.id
    } else {
      presetOverride = nil
    }
    #if os(iOS)
      guard recorder.activity == nil else { throw Problem("A recording is already starting.") }
      Recorder.bindListeningActivityActions()
      recorder.start(keyboard: true, copy: true, presetOverride: presetOverride)
      guard let id = recorder.flow.id else {
        throw Problem("Open Yapperly to finish setup.")
      }
      async let startedActivity = ListeningActivityController.start(sessionID: id)
      await recorder.waitUntilStarted(id)
      let activity: String
      do {
        activity = try await startedActivity
      } catch {
        recorder.cancel()
        throw error
      }
      if recorder.flow.id == id && recorder.flow.phase == .recording {
        recorder.activity = activity
      } else {
        await ListeningActivityController.end(activity)
        throw Problem("Recording could not start. Check Yapperly for details.")
      }
      return .result(dialog: "Listening.")
    #else
      recorder.start(copy: true, presetOverride: presetOverride)
      guard let id = recorder.flow.id else {
        throw Problem("Open Yapperly to finish setup.")
      }
      await recorder.waitUntilStarted(id)
      guard recorder.flow.id == id, recorder.flow.phase == .recording else {
        throw Problem("Recording could not start. Check Yapperly for details.")
      }
      return .result(dialog: "Listening.")
    #endif
  }
}

/// Explicit input only. No ambient clipboard or browser access.
struct ApplyWritingIntent: AppIntent {
  static let title: LocalizedStringResource = "Apply Yapperly Writing Preset"
  static let description = IntentDescription("Apply local replacements to supplied text. When enabled, cleanup sends this text to your configured text provider.")
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
  @Parameter(title: "Text") var input: String
  @Parameter(title: "Preset name") var presetName: String?
  @Parameter(title: "Allow configured online cleanup", default: false) var online: Bool

  @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
    let recorder = Recorder.shared
    var style = recorder.style
    if let presetName, !presetName.isEmpty {
      guard let match = style.presets.first(where: { $0.name.localizedCaseInsensitiveCompare(presetName) == .orderedSame })
      else { throw Problem("Choose a preset saved in Yapperly.") }
      style.active = match.id
    }
    let options = style.configured(recorder.options)
    var output = input
    if online && options.polish {
      output = try await Client.polish(input, options: options, key: Vault.read(options.editorAccount))
    }
    return .result(value: try WritingRules(style.rules).apply(output))
  }
}

struct YapperlyActions: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(intent: DictateIntent(), phrases: ["Dictate with \(.applicationName)"],
      shortTitle: "Toggle dictation", systemImageName: "mic.fill")
  }
}
