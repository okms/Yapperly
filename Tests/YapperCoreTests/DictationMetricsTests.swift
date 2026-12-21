import Foundation
import Testing
import YapperCore

@Test func liveTakeWithPostProcessAndDelivery() {
  let t0 = ContinuousClock.now
  func at(_ ms: Int) -> ContinuousClock.Instant {
    t0.advanced(by: .milliseconds(ms))
  }

  var waterfall = DictationWaterfall(route: .live, start: t0)
  #expect(waterfall.instant(for: .trigger) == t0)
  waterfall.mark(.accessChecked, at: at(10))
  waterfall.mark(.micStarted, at: at(24))
  waterfall.mark(.firstFrame, at: at(69))
  waterfall.mark(.liveConnecting, at: at(80))
  waterfall.mark(.liveReady, at: at(190))
  waterfall.mark(.stopped, at: at(2000))
  waterfall.mark(.encoded, at: at(2010))
  waterfall.mark(.transcriptionDone, at: at(2180))
  waterfall.mark(.postProcessDone, at: at(2210))
  waterfall.mark(.delivered, at: at(2242))

  let timings = waterfall.timings()
  #expect(timings.route == .live)
  #expect(timings.startToMic == .milliseconds(24))
  #expect(timings.micToFirstFrame == .milliseconds(45))
  #expect(timings.liveHandshake == .milliseconds(110))
  #expect(timings.stopToEncode == .milliseconds(10))
  #expect(timings.stopToTranscript == .milliseconds(180))
  #expect(timings.postProcess == .milliseconds(30))
  #expect(timings.delivery == .milliseconds(32))
  #expect(timings.stopToDelivered == .milliseconds(242))
  #expect(timings.total == .milliseconds(2242))
  #expect(timings.summary ==
    "route=live start=24ms first=45ms frame=69ms ws=110ms encode=10ms stop2tx=180ms post=30ms deliver=32ms stop2deliver=242ms total=2242ms")
}

@Test func batchTakeWithEncodingAndNoLiveOrPostProcess() {
  let t0 = ContinuousClock.now
  func at(_ ms: Int) -> ContinuousClock.Instant {
    t0.advanced(by: .milliseconds(ms))
  }

  var waterfall = DictationWaterfall(route: .batch, start: t0)
  waterfall.mark(.accessChecked, at: at(5))
  waterfall.mark(.micStarted, at: at(20))
  waterfall.mark(.firstFrame, at: at(40))
  waterfall.mark(.stopped, at: at(1000))
  waterfall.mark(.encoded, at: at(1020))
  waterfall.mark(.transcriptionDone, at: at(1300))
  waterfall.mark(.delivered, at: at(1330))

  let timings = waterfall.timings()
  #expect(timings.route == .batch)
  #expect(timings.startToMic == .milliseconds(20))
  #expect(timings.micToFirstFrame == .milliseconds(20))
  #expect(timings.liveHandshake == nil)
  #expect(timings.stopToEncode == .milliseconds(20))
  #expect(timings.stopToTranscript == .milliseconds(300))
  #expect(timings.postProcess == nil)
  // Delivery falls back to transcriptionDone -> delivered.
  #expect(timings.delivery == .milliseconds(30))
  #expect(timings.stopToDelivered == .milliseconds(330))
  #expect(timings.total == .milliseconds(1330))
  #expect(timings.summary ==
    "route=batch start=20ms first=20ms frame=40ms encode=20ms stop2tx=300ms deliver=30ms stop2deliver=330ms total=1330ms")
}

@Test func markOncePreservesFirstFrame() {
  let t0 = ContinuousClock.now
  func at(_ ms: Int) -> ContinuousClock.Instant {
    t0.advanced(by: .milliseconds(ms))
  }

  var waterfall = DictationWaterfall(route: .live, start: t0)
  waterfall.mark(.micStarted, at: at(10))
  waterfall.markOnce(.firstFrame, at: at(100))
  waterfall.markOnce(.firstFrame, at: at(200))
  waterfall.markOnce(.firstFrame, at: at(300))

  #expect(waterfall.instant(for: .firstFrame) == at(100))
  #expect(waterfall.timings().micToFirstFrame == .milliseconds(90))
}

@Test func outOfOrderAndMissingStagesAreNilSafely() {
  let t0 = ContinuousClock.now
  func at(_ ms: Int) -> ContinuousClock.Instant {
    t0.advanced(by: .milliseconds(ms))
  }

  // Delivered before stopped: intervals that would be negative become nil.
  var waterfall = DictationWaterfall(route: .batch, start: t0)
  waterfall.mark(.delivered, at: at(0))
  waterfall.mark(.stopped, at: at(100))

  let timings = waterfall.timings()
  #expect(timings.stopToDelivered == nil)
  #expect(timings.delivery == nil)
  #expect(timings.stopToTranscript == nil)
  #expect(timings.startToMic == nil)
  #expect(timings.liveHandshake == nil)
  // trigger -> delivered is 0 ms, not negative.
  #expect(timings.total == .zero)

  // Only the trigger mark: every derived timing is nil.
  let empty = DictationWaterfall(route: .apple, start: t0)
  let emptyTimings = empty.timings()
  #expect(emptyTimings.startToMic == nil)
  #expect(emptyTimings.micToFirstFrame == nil)
  #expect(emptyTimings.liveHandshake == nil)
  #expect(emptyTimings.stopToEncode == nil)
  #expect(emptyTimings.stopToTranscript == nil)
  #expect(emptyTimings.postProcess == nil)
  #expect(emptyTimings.delivery == nil)
  #expect(emptyTimings.stopToDelivered == nil)
  #expect(emptyTimings.total == nil)
  #expect(emptyTimings.summary == "route=apple")
  #expect(empty.instant(for: .delivered) == nil)
}

@Test func millisecondsHelperRoundsAndClamps() {
  #expect(DictationTimings.milliseconds(.milliseconds(24)) == 24)
  #expect(DictationTimings.milliseconds(.zero) == 0)
  #expect(DictationTimings.milliseconds(.milliseconds(-5)) == 0)
  #expect(DictationTimings.milliseconds(.nanoseconds(1_400_000)) == 1)
  #expect(DictationTimings.milliseconds(.nanoseconds(1_600_000)) == 2)
  #expect(DictationTimings.milliseconds(.nanoseconds(1_500_000)) == 2)
  #expect(DictationTimings.milliseconds(.seconds(2)) == 2000)
}

@Test func summaryContainsOnlyRouteAndMillisecondTimings() {
  let timings = DictationTimings(route: .openAILive, total: .milliseconds(1200))
  #expect(timings.summary == "route=openAILive total=1200ms")
  // Single-line: no newlines.
  #expect(!timings.summary.contains("\n"))
  let allNil = DictationTimings(route: .compatible)
  #expect(allNil.summary == "route=compatible")
}

@Test func firstTextMeasuresTapToFirstProviderWords() {
  let t0 = ContinuousClock.now
  func at(_ ms: Int) -> ContinuousClock.Instant {
    t0.advanced(by: .milliseconds(ms))
  }

  var waterfall = DictationWaterfall(route: .live, start: t0)
  waterfall.mark(.micStarted, at: at(30))
  waterfall.mark(.firstFrame, at: at(70))
  waterfall.mark(.liveConnecting, at: at(35))
  waterfall.mark(.liveReady, at: at(160))
  // The first words arrive while recording; later updates must not move the mark.
  waterfall.markOnce(.firstText, at: at(900))
  waterfall.markOnce(.firstText, at: at(1500))
  waterfall.mark(.stopped, at: at(2000))
  waterfall.mark(.transcriptionDone, at: at(2150))

  let timings = waterfall.timings()
  #expect(timings.startToFirstFrame == .milliseconds(70))
  #expect(timings.startToFirstText == .milliseconds(900))
  #expect(timings.summary ==
    "route=live start=30ms first=40ms frame=70ms ws=125ms text=900ms stop2tx=150ms total=2150ms")
}

@Test func firstFrameWithoutMicStartStillMeasuresFromTap() {
  let t0 = ContinuousClock.now
  var waterfall = DictationWaterfall(route: .batch, start: t0)
  waterfall.markOnce(.firstFrame, at: t0.advanced(by: .milliseconds(410)))
  let timings = waterfall.timings()
  #expect(timings.micToFirstFrame == nil)
  #expect(timings.startToFirstFrame == .milliseconds(410))
  #expect(timings.startToFirstText == nil)
  #expect(timings.summary == "route=batch frame=410ms")
}

@Test func processLaunchReportsTimeSinceTheProcessStarted() {
  #if canImport(Darwin)
    let elapsed = ProcessLaunch.elapsed()
    #expect(elapsed != nil)
    if let elapsed {
      #expect(elapsed > .zero)
      #expect(elapsed < .seconds(86_400))
    }
    // A clock reading from before the process started yields nothing rather than a negative time.
    #expect(ProcessLaunch.elapsed(now: Date(timeIntervalSince1970: 0)) == nil)
  #endif
}
