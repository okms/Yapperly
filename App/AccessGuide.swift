import YapperCore

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import AVFoundation
  import Speech
  import SwiftUI
  import UIKit
#endif

/// Requests microphone consent only after someone chooses to set it up.
@MainActor
enum AccessGuide {
  #if os(macOS)
    private static let micHintKey = "knownMicrophoneAllowed"
    private static var cachedMicrophoneAllowed = false

    /// Non-secret launch hint so launch avoids calling AVCaptureDevice.authorizationStatus.
    static var cachedLaunchMicrophone: MicAccess {
      UserDefaults.standard.bool(forKey: micHintKey) ? .allowed : .unknown
    }

    static func resetMicrophoneCache() {
      cachedMicrophoneAllowed = false
    }
  #endif

  static var microphone: MicAccess {
    #if os(macOS)
      if cachedMicrophoneAllowed { return .allowed }
      let result = MacExtrasLoader.microphoneAuthorizationStatus()
      if result == .allowed {
        cachedMicrophoneAllowed = true
        if !UserDefaults.standard.bool(forKey: micHintKey) {
          UserDefaults.standard.set(true, forKey: micHintKey)
        }
      } else if UserDefaults.standard.bool(forKey: micHintKey) {
        UserDefaults.standard.set(false, forKey: micHintKey)
      }
      return result
    #else
      switch AVCaptureDevice.authorizationStatus(for: .audio) {
      case .notDetermined: .unknown
      case .authorized: .allowed
      case .denied: .denied
      case .restricted: .restricted
      @unknown default: .restricted
      }
    #endif
  }

  static func requestMicrophone() async -> MicAccess {
    let current = microphone
    guard current == .unknown else { return current }
    #if os(macOS)
      await MacExtrasLoader.requestMicrophoneAccess()
      cachedMicrophoneAllowed = false
    #else
      _ = await AVCaptureDevice.requestAccess(for: .audio)
    #endif
    let result = microphone
    #if os(iOS)
      Bridge.microphoneAllowed = result == .allowed
    #endif
    return result
  }

  static var speechAuthorized: Bool {
    #if os(iOS)
      SFSpeechRecognizer.authorizationStatus() == .authorized
    #else
      MacExtrasLoader.speechAuthorized()
    #endif
  }

  static func requestSpeech() async {
    #if os(iOS)
      await withCheckedContinuation { continuation in
        // The system answers on a background queue. Without @Sendable the closure inherits
        // the main actor from this type and the runtime check ends the app there.
        SFSpeechRecognizer.requestAuthorization { @Sendable _ in continuation.resume() }
      }
    #else
      await MacExtrasLoader.requestSpeechAuthorization()
    #endif
  }

  #if os(iOS)
    static func openAppSettings() {
      guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
      UIApplication.shared.open(url)
    }
  #endif

  static func openMicrophoneSettings() {
    #if os(iOS)
      openAppSettings()
    #elseif os(macOS)
      guard
        let url = URL(
          string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        )
      else { return }
      NSWorkspace.shared.open(url)
    #endif
  }
}

#if os(iOS)
  /// Small, optional setup guidance shown near the main dictation control.
  /// The keyboard is optional. On iOS its enabled state cannot be read by the host app.
  struct ExtrasGuide: View {
    /// Settings shows permissions and the keyboard guide in separate places.
    enum Part { case all, permissions, keyboard }
    var showSpeech = false
    var part = Part.all
    @Environment(\.scenePhase) private var scenePhase
    @State private var microphone = AccessGuide.microphone
    @State private var speech = false
    /// Once refused, the system does not ask again, so Allow would do nothing.
    @State private var speechStatus = SFSpeechRecognizer.authorizationStatus()
    @State private var notice: KeyboardNotice?
    /// Whether the keyboard has been given a translation setup. The guide describes the
    /// keyboard as it is, and stays short while it has none.
    @State private var translates = false
    @State private var cleans = false

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        if part == .all {
          Label("Dictation access", systemImage: "waveform")
            .font(.subheadline.weight(.semibold))
        }

        if part != .keyboard {
          microphoneRow

          if showSpeech { speechRow }
        }

        if part != .permissions { keyboardRow }
      }
      .buttonStyle(.borderless)
      .task { refreshAccess() }
      .onChange(of: scenePhase) { _, phase in
        if phase == .active { refreshAccess() }
      }
      // The speech row appears when on-device speech is chosen while this view is showing.
      .onChange(of: showSpeech) { refreshAccess() }
    }

    private var speechRow: some View {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: speech ? "checkmark.circle.fill" : "waveform")
          .foregroundStyle(speech ? .green : .secondary)
        VStack(alignment: .leading, spacing: 3) {
          Text("Speech Recognition").font(.subheadline.weight(.medium))
          Text(speechDescription)
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 4)
        if !speech {
          switch speechStatus {
          case .denied:
            Button("Settings") { AccessGuide.openAppSettings() }
              .buttonStyle(.bordered).controlSize(.small).fixedSize()
              .accessibilityLabel("Open the Settings app for Speech Recognition")
          case .restricted:
            EmptyView()
          default:
            Button("Allow") {
              Task {
                await AccessGuide.requestSpeech()
                speech = AccessGuide.speechAuthorized
                speechStatus = SFSpeechRecognizer.authorizationStatus()
              }
            }
            .buttonStyle(.bordered).controlSize(.small)
            .accessibilityLabel("Allow speech recognition")
          }
        }
      }
    }

    private var speechDescription: String {
      if speech { return "Access allowed. Audio recognition is configured for on-device use." }
      switch speechStatus {
      case .denied:
        return
          "Speech Recognition is off. Turn it on in the Settings app under Privacy & Security → Speech Recognition → Yapperly."
      case .restricted:
        return "Speech Recognition is restricted on this device, for example by Screen Time."
      default:
        return "Allow speech recognition to use Apple On-device Speech."
      }
    }

    @ViewBuilder
    private var microphoneRow: some View {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: microphone == .allowed ? "checkmark.circle.fill" : "mic.circle")
          .foregroundStyle(microphone == .allowed ? .green : .secondary)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text("Microphone")
            .font(.subheadline.weight(.medium))
          Text(microphoneDescription)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 4)
        if microphone == .unknown {
          Button("Allow") {
            Task { microphone = await AccessGuide.requestMicrophone() }
          }
          .buttonStyle(.bordered).controlSize(.small)
          .accessibilityLabel("Allow microphone")
        }
        if microphone == .denied {
          Button("Settings") { AccessGuide.openMicrophoneSettings() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            // A narrow column would break the word in two at the largest text sizes.
            .fixedSize()
        }
      }
    }

    /// The keyboard records and holds keys from iOS 26 only. Before that it hands dictation
    /// to the app, so nothing here may say it sends audio.
    private var fullAccessNote: String {
      if #available(iOS 26.0, *) {
        let textShare: String
        switch (translates, cleans) {
        case (true, true):
          textShare =
            " Keyboard translation and cleanup are on, so choosing a translation or finishing with cleanup also sends your transcript and any writing rules to your text provider using its saved Keychain key."
        case (true, false):
          textShare =
            " Keyboard translation is on, so choosing a translation also sends your transcript and any writing rules to your text provider."
        case (false, true):
          textShare =
            " Keyboard cleanup is on, so finishing dictation with a cleanup preset also sends your transcript and any writing rules to your text provider using its saved Keychain key."
        case (false, false):
          textShare = ""
        }
        return
          "Full Access lets the keyboard use the network and share results with Yapperly. With a cloud provider, the keyboard uses the saved Keychain key to send your audio to that provider."
          + textShare
          + " Usage may cost money."
      }
      return
        "Full Access lets the keyboard share results with Yapperly. On this iOS version the keyboard doesn’t record or hold your key. Dictation starts in Yapperly or Shortcuts, and with a cloud provider the app sends your audio. Usage may cost money."
    }

    private var keyboardRow: some View {
      VStack(alignment: .leading, spacing: 6) {
        if part != .keyboard {
          // On its own page the title and the row that leads here already say this.
          HStack(alignment: .firstTextBaseline) {
            Label("Keyboard", systemImage: "keyboard")
              .font(.subheadline.weight(.medium))
            Spacer()
            Text("Optional")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        // On its own page the microphone row is elsewhere, and the keyboard records only
        // once the app has been allowed to.
        if part == .keyboard, let microphoneNeed {
          Label(microphoneNeed, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
        }
        Text("In the Settings app, tap Keyboards. Turn on Yapperly, then Allow Full Access.")
          .font(.subheadline)
        Text(fullAccessNote)
          .font(.footnote).foregroundStyle(.secondary)
        Button {
          AccessGuide.openAppSettings()
        } label: {
          Label("Open the Settings app", systemImage: "gearshape")
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("keyboardSettings")
        Text(
          "If it opens at the top level, tap Apps → Yapperly. Missing Keyboards? Go to General → Keyboard → Keyboards → Add New Keyboard → Yapperly."
        )
        .font(.caption).foregroundStyle(.secondary)
        Text(
          "On iOS 26 or later, hold the globe key and choose Yapperly. Tap Dictate and speak, then tap Finish and insert. With keyboard translation on, tap Finish for your own wording or the language button for a translation. On earlier versions, start in Yapperly or use Shortcuts."
        )
        .font(.subheadline).padding(.top, 6)
        if let notice {
          Text("Last keyboard status").font(.caption.bold())
          Text(notice.localizedDescription).font(.footnote).textSelection(.enabled)
        }
      }.fixedSize(horizontal: false, vertical: true)
    }

    private var microphoneNeed: String? {
      guard #available(iOS 26.0, *) else { return nil }
      return switch microphone {
      case .allowed: nil
      case .unknown:
        "The keyboard records only after Yapperly has microphone access. Allow Microphone under Access on the first Settings page."
      case .denied:
        "Microphone access is off, so the keyboard can’t record. Turn it on under Access on the first Settings page."
      case .restricted:
        "Microphone access is restricted on this device, so the keyboard can’t record."
      }
    }

    private var microphoneDescription: String {
      switch microphone {
      case .unknown: "You’ll be asked when you start recording."
      case .allowed: "Access allowed."
      case .denied: "Allow access in system settings to record."
      case .restricted: "Microphone access is restricted on this device."
      }
    }

    private func refreshAccess() {
      microphone = AccessGuide.microphone
      if showSpeech {
        speech = AccessGuide.speechAuthorized
        speechStatus = SFSpeechRecognizer.authorizationStatus()
      }
      notice = Bridge.keyboardNotice
      translates = Bridge.keyboardMenu?.translation != nil
      cleans = Bridge.keyboardMenu?.cleans == true
    }
  }

  @available(iOS 26.0, *)
  struct KeyboardSetup: View {
    let languages: [String]
    /// In the settings sheet the language row is a few rows up, in the same list.
    var inSettings = false
    @State private var preparing = false
    @State private var message = ""
    private var locale: Locale {
      languages.first.map { Locale(identifier: $0) } ?? .current
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        if inSettings {
          Text("On-device keyboard")
        } else {
          Text("On-device keyboard").font(.subheadline.bold())
        }
        let name =
          Locale.current.localizedString(forIdentifier: locale.identifier) ?? "your device language"
        Text(
          "Prepare Apple speech for \(name). This may download a speech model. "
            + (inSettings
              ? "Uses the language chosen under Dictation."
              : "Change the language under Dictation in Yapperly Settings.")
        )
        .font(.footnote).foregroundStyle(.secondary)
        Button(preparing ? "Preparing…" : "Prepare keyboard dictation") {
          let chosen = locale
          preparing = true
          message = ""
          Task {
            defer { preparing = false }
            do {
              let microphone = await AccessGuide.requestMicrophone()
              guard microphone == .allowed else {
                throw Problem(
                  microphone == .restricted
                    ? "Microphone access is restricted on this device."
                    : "Allow microphone access for Yapperly in Settings.")
              }
              try await KeyboardSpeech.prepare(locale: chosen)
              message = "Ready for on-device dictation."
            } catch { message = error.localizedDescription }
          }
        }.disabled(preparing)
        if !message.isEmpty { Text(message).font(.footnote) }
      }
    }
  }
#endif
