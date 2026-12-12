import AVFoundation
import SwiftUI
import Speech
import YapperCore

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

/// Requests microphone consent only after someone chooses to set it up.
@MainActor
enum AccessGuide {
  static var microphone: MicAccess {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .notDetermined: .unknown
    case .authorized: .allowed
    case .denied: .denied
    case .restricted: .restricted
    @unknown default: .restricted
    }
  }

  static func requestMicrophone() async -> MicAccess {
    guard microphone == .unknown else { return microphone }
    _ = await AVCaptureDevice.requestAccess(for: .audio)
    let result = microphone
    #if os(iOS)
      Bridge.microphoneAllowed = result == .allowed
    #endif
    return result
  }

  static var speechAuthorized: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

  static func requestSpeech() async {
    await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
    }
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

/// Small, optional setup guidance shown near the main dictation control.
/// The keyboard is optional. On iOS its enabled state cannot be read by the host app.
struct ExtrasGuide: View {
  var showSpeech = false
  @Environment(\.scenePhase) private var scenePhase
  @State private var microphone = AccessGuide.microphone
  @State private var speech = AccessGuide.speechAuthorized
  #if os(macOS)
    @State private var trusted = AXIsProcessTrusted()
  #endif

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("Dictation access", systemImage: "waveform")
        .font(.subheadline.weight(.semibold))

      microphoneRow

      if showSpeech { speechRow }

      #if os(iOS)
        keyboardRow
      #else
        accessibilityRow
      #endif
    }
    .buttonStyle(.borderless)
    .task { refreshAccess() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { refreshAccess() }
    }
  }

  private var speechRow: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: speech ? "checkmark.circle.fill" : "waveform")
        .foregroundStyle(speech ? .green : .secondary)
      VStack(alignment: .leading, spacing: 3) {
        Text("Speech Recognition").font(.subheadline.weight(.medium))
        Text(speech ? "Access allowed. Audio recognition is configured for on-device use." : "Allow speech recognition to use Apple On-device Speech.")
          .font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength: 4)
      if !speech {
        Button("Allow") { Task { await AccessGuide.requestSpeech(); speech = AccessGuide.speechAuthorized } }
          .buttonStyle(.bordered).controlSize(.small)
      }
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
      if microphone == .denied {
        Button("Settings") { AccessGuide.openMicrophoneSettings() }
          .buttonStyle(.bordered)
          .controlSize(.small)
      }
    }
  }

  #if os(iOS)
    private var keyboardRow: some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .firstTextBaseline) {
          Label("Keyboard", systemImage: "keyboard")
            .font(.subheadline.weight(.medium))
          Spacer()
          Text("Optional")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Text("In Settings, tap Keyboards. Turn on Yapperly, then Allow Full Access.")
          .font(.subheadline)
        Text(
          "Full Access permits network access and lets the keyboard share transcripts with Yapperly. Only the main app uses your API key. On iOS 26 or later, Dictate records in the keyboard and transcribes on this device."
        )
        .font(.footnote).foregroundStyle(.secondary)
        Button {
          AccessGuide.openAppSettings()
        } label: {
          Label("Open Yapperly Settings", systemImage: "gearshape")
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("keyboardSettings")
        Text(
          "If Settings opens at the top, tap Apps → Yapperly. Missing Keyboards? Go to General → Keyboard → Keyboards → Add New Keyboard → Yapperly."
        )
        .font(.caption).foregroundStyle(.secondary)
        Text(
          "Hold the globe key in a text field and choose Yapperly. Tap Dictate, speak, then tap Finish and insert. For your configured provider or earlier iOS versions, start in Yapperly or use Toggle Yapperly Dictation in Shortcuts."
        )
        .font(.subheadline).padding(.top, 6)
      }.fixedSize(horizontal: false, vertical: true)
    }
  #else
    private var accessibilityRow: some View {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: trusted ? "checkmark.circle.fill" : "cursorarrow.click")
          .foregroundStyle(trusted ? .green : .secondary)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text("Insert at the cursor")
            .font(.subheadline.weight(.medium))
          Text(
            trusted
              ? "Accessibility is allowed."
              : "Allow Accessibility for single modifier shortcuts and cursor insertion in other apps. For clipboard delivery without access, choose ⌃⌥Space in Settings."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 4)
        if !trusted {
          VStack(alignment: .trailing, spacing: 6) {
            Button("Request access") { MacAccess.requestAccessibility() }
              .buttonStyle(.borderedProminent)
              .controlSize(.small)
            Button("Settings") {
              NSWorkspace.shared.open(
                URL(
                  string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                )!)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }
        }
      }
    }
  #endif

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
    speech = AccessGuide.speechAuthorized
    #if os(macOS)
      trusted = AXIsProcessTrusted()
    #endif
  }
}

#if os(iOS)
@available(iOS 26.0, *)
struct KeyboardSetup: View {
  @Environment(\.scenePhase) private var phase
  @State private var notice: KeyboardNotice?
  @State private var language = Bridge.keyboardLocale.identifier
  @State private var preparing = false
  @State private var message = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("On-device keyboard language").font(.subheadline.bold())
      if let notice {
        Text("Last keyboard status").font(.caption.bold())
        Text(notice.localizedDescription).font(.footnote).textSelection(.enabled)
      }
      TextField("Language code, e.g. nb-NO", text: $language)
        .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
        .disabled(preparing).onChange(of: language) { message = "" }
      Text("Prepare downloads Apple speech support if needed and requests microphone access. Keyboard dictation skips cloud cleanup and history.")
        .font(.footnote).foregroundStyle(.secondary)
      Button(preparing ? "Preparing…" : "Prepare keyboard dictation") {
        let locale = Locale(identifier: language.trimmingCharacters(in: .whitespacesAndNewlines))
        preparing = true
        message = ""
        Task {
          defer { preparing = false }
          do {
            guard await AccessGuide.requestMicrophone() == .allowed else {
              throw Problem("Allow microphone access for Yapperly in Settings.")
            }
            try await KeyboardSpeech.prepare(locale: locale)
            Bridge.keyboardLocale = locale
            message = "Ready for on-device dictation."
          } catch { message = error.localizedDescription }
        }
      }.disabled(preparing || language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      if !message.isEmpty { Text(message).font(.footnote) }
    }
    .onAppear { notice = Bridge.keyboardNotice }
    .onChange(of: phase) { _, value in
      if value == .active { notice = Bridge.keyboardNotice }
    }
  }
}
#endif
