import AVFoundation
import SwiftUI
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
    return microphone
  }

  static func openMicrophoneSettings() {
    #if os(iOS)
      guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
      UIApplication.shared.open(url)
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
  @Environment(\.scenePhase) private var scenePhase
  @State private var microphone = AccessGuide.microphone
  @State private var requestingMicrophone = false
  @State private var showingKeyboardSteps = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("One quick setup", systemImage: "sparkles")
        .font(.subheadline.weight(.semibold))

      microphoneRow

      #if os(iOS)
        keyboardRow
      #else
        accessibilityRow
      #endif
    }
    .padding(14)
    .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 18))
    .task { refreshMicrophone() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { refreshMicrophone() }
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
        Button {
          Task { await askForMicrophone() }
        } label: {
          if requestingMicrophone { ProgressView().controlSize(.small) } else { Text("Set up") }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(requestingMicrophone)
        .accessibilityHint("Shows Apple's microphone permission prompt")
      } else if microphone == .denied {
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
        Text("Dictation works here without a keyboard. Add Yapperly to use it in other apps.")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        DisclosureGroup("Show keyboard setup", isExpanded: $showingKeyboardSteps) {
          VStack(alignment: .leading, spacing: 5) {
            setupStep(
              "Open Settings → General → Keyboard → Keyboards → Add New Keyboard → Yapperly.")
            setupStep(
              "Choose Yapperly's keyboard with the globe key. Use Full Access to share a transcript for insertion."
            )
            Text(
              "Microphone recording and provider keys stay in the Yapperly app. The keyboard receives the finished transcript only. You can also copy it from the app."
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
          }
          .padding(.top, 6)
        }
        .font(.caption.weight(.medium))
      }
    }

    private func setupStep(_ text: String) -> some View {
      Label(text, systemImage: "circle.fill")
        .font(.caption)
        .foregroundStyle(.secondary)
        .labelStyle(SetupStepStyle())
        .fixedSize(horizontal: false, vertical: true)
    }
  #else
    private var accessibilityRow: some View {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: AXIsProcessTrusted() ? "checkmark.circle.fill" : "cursorarrow.click")
          .foregroundStyle(AXIsProcessTrusted() ? .green : .secondary)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text("Insert at the cursor")
            .font(.subheadline.weight(.medium))
          Text(
            AXIsProcessTrusted()
              ? "Accessibility is allowed."
              : "Allow Accessibility for cursor insertion. Clipboard copy is available as a fallback."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 4)
        if !AXIsProcessTrusted() {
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
  #endif

  private var microphoneDescription: String {
    switch microphone {
    case .unknown: "Needed when you start your first recording."
    case .allowed: "Ready when you are."
    case .denied: "Allow access in system settings to record."
    case .restricted: "Microphone access is restricted on this device."
    }
  }

  private func refreshMicrophone() {
    microphone = AccessGuide.microphone
  }

  private func askForMicrophone() async {
    requestingMicrophone = true
    defer { requestingMicrophone = false }
    microphone = await AccessGuide.requestMicrophone()
  }
}

#if os(iOS)
  private struct SetupStepStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
      HStack(alignment: .firstTextBaseline, spacing: 7) {
        configuration.icon
          .font(.system(size: 4))
        configuration.title
      }
    }
  }
#endif
