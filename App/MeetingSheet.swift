#if os(macOS)
import SwiftUI
import YapperCore

struct MeetingSheet: View {
  let recorder: Recorder
  @Environment(\.dismiss) var dismiss
  @StateObject private var capture = MeetingCapture()
  @State private var working = false
  @State private var error = ""
  @State private var start = Date()
  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      Label("Record a meeting", systemImage: "person.2.wave.2").font(.title2.bold())
      Text("Get everyone’s permission first. This records your microphone and other apps’ audio, including notifications. No screen video is saved.")
      Text("When you finish, the audio is transcribed with " + recorder.options.route.provider + ". " +
        (recorder.options.polish ? "Cleanup also sends text to your text provider." : ""))
      Text("The temporary file is removed after decoding. History follows your retention settings.")
        .foregroundStyle(.secondary)
      if let failure = capture.failure { Text(failure).foregroundStyle(.red) }
      if !error.isEmpty { Text(error).foregroundStyle(.red) }
      if capture.isRecording {
        HStack {
          Label("Recording", systemImage: "record.circle").foregroundStyle(.red)
          Text(start, style: .timer).monospacedDigit()
        }
      }
      HStack {
        Button(capture.isRecording ? "Discard" : "Cancel", role: .cancel) {
          working = true
          Task { await capture.cancel(); dismiss() }
        }
        Spacer()
        if working { ProgressView().controlSize(.small) }
        Button(capture.isRecording ? "Finish and transcribe" : "Start meeting capture") {
          working = true
          error = ""
          Task {
            defer { working = false }
            do {
              if capture.isRecording {
                let url = try await capture.stop()
                defer { try? FileManager.default.removeItem(at: url) }
                let pcm = try await LocalSpeech.decodeMedia(fileAt: url)
                recorder.importPCM(pcm)
                dismiss()
              } else {
                guard await AccessGuide.requestMicrophone() == .allowed else {
                  throw Problem("Allow microphone access in System Settings.")
                }
                try await capture.start()
                start = Date()
              }
            } catch { self.error = error.localizedDescription }
          }
        }.buttonStyle(.borderedProminent)
      }.disabled(working)
    }
    .padding(24)
    .interactiveDismissDisabled(capture.isRecording || working)
    .onDisappear { Task { await capture.cancel() } }
  }
}
#endif
