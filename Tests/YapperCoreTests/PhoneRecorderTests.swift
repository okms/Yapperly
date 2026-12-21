import Testing
import YapperCore

@Suite struct PhoneRecorderTests {
  @Test func idleControlsFollowMicrophoneConsent() {
    let ready = PhoneRecorderControls(phase: .idle, next: .record, canCancel: false, translation: nil)
    #expect(ready.primary == .record)
    #expect(ready.title == "Start dictation")
    #expect(ready.status == "Ready")
    #expect(ready.primaryEnabled)
    #expect(!ready.showsCancel)
    #expect(!ready.isActive)

    let first = PhoneRecorderControls(phase: .idle, next: .request, canCancel: false, translation: nil)
    #expect(first.primary == .record)
    #expect(first.status == "First dictation")

    let setup = PhoneRecorderControls(phase: .idle, next: .provider, canCancel: false, translation: nil)
    #expect(setup.primary == .setup)
    #expect(setup.title == "Set up dictation")
    #expect(setup.status == "Setup needed")

    let denied = PhoneRecorderControls(phase: .idle, next: .settings, canCancel: false, translation: nil)
    #expect(denied.primary == .settings)
    #expect(denied.title == "Open microphone settings")
    #expect(denied.status == "Microphone off")

    let restricted = PhoneRecorderControls(
      phase: .idle, next: .restricted, canCancel: false, translation: nil)
    #expect(restricted.primary == .restricted)
    #expect(!restricted.primaryEnabled)
    #expect(restricted.status == "Access restricted")
  }

  @Test func recordingOffersStopCancelAndTranslatedFinish() {
    let recording = PhoneRecorderControls(
      phase: .recording, next: .record, canCancel: true, translation: .norwegian)
    #expect(recording.primary == .stop)
    #expect(recording.title == "Finish")
    #expect(recording.status == "Listening")
    #expect(recording.primaryEnabled)
    #expect(recording.showsCancel)
    #expect(recording.isActive)
    #expect(recording.translateTitle == "Finish in Norwegian")

    let untranslated = PhoneRecorderControls(
      phase: .recording, next: .record, canCancel: true, translation: nil)
    #expect(untranslated.translateTitle == nil)
  }

  @Test func workingPhasesDisableThePrimaryControl() {
    let cases: [(Flow.Phase, String)] = [
      (.preparing, "Connecting…"), (.finishing, "Finishing…"), (.translating, "Translating…"),
      (.delivering, "Inserting…"),
    ]
    for (phase, label) in cases {
      let controls = PhoneRecorderControls(
        phase: phase, next: .record, canCancel: phase != .delivering, translation: .english)
      #expect(controls.primary == .working)
      #expect(controls.title == label)
      #expect(controls.status == label)
      #expect(!controls.primaryEnabled)
      #expect(controls.showsCancel == (phase != .delivering))
      // Translation is chosen when the take finishes, so it is offered only while recording.
      #expect(controls.translateTitle == nil)
    }
  }

  @Test func elapsedClockUsesMinutesAndSeconds() {
    #expect(PhoneRecorderControls.clock(0) == "0:00")
    #expect(PhoneRecorderControls.clock(7) == "0:07")
    #expect(PhoneRecorderControls.clock(83) == "1:23")
    #expect(PhoneRecorderControls.clock(-4) == "0:00")
  }

  @Test func speechBarDensityFollowsWidth() {
    #expect(SpeechBarDensity.count(width: 0) == SpeechBarDensity.minimum)
    #expect(SpeechBarDensity.count(width: .nan) == SpeechBarDensity.minimum)
    #expect(SpeechBarDensity.count(width: 200) == 50)
    #expect(SpeechBarDensity.count(width: 2000) == SpeechBarDensity.maximum)
    #expect(SpeechBarDensity.count(width: 200, pitch: 5) == 40)
    #expect(SpeechBarDensity.count(width: -10) == SpeechBarDensity.minimum)
    #expect(SpeechBarDensity.count(width: .infinity) == SpeechBarDensity.minimum)
    #expect(SpeechBarDensity.count(width: 200, pitch: .infinity) == SpeechBarDensity.minimum)
    #expect(SpeechBarDensity.count(width: 200, pitch: 0) == SpeechBarDensity.minimum)
    #expect(SpeechBarDensity.count(width: 1e300, pitch: 1e-300) == SpeechBarDensity.maximum)
  }
}
