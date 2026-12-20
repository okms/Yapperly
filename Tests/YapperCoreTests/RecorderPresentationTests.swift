import Foundation
import Testing
import YapperCore

@Suite struct RecorderPresentationTests {
  static let metrics = MacScreenMetrics(
    screenFrame: MacRect(x: 0, y: 0, width: 1000, height: 800),
    visibleFrame: MacRect(x: 0, y: 0, width: 1000, height: 775))

  // MARK: Snap anchors

  @Test func snapAnchorLabelsAndDirection() {
    #expect(MacSnapAnchor.allCases.count == 6)
    #expect(MacSnapAnchor.bottomCenter.expandsUpward)
    #expect(MacSnapAnchor.bottomLeft.expandsUpward)
    #expect(MacSnapAnchor.bottomRight.expandsUpward)
    #expect(!MacSnapAnchor.topCenter.expandsUpward)
    #expect(!MacSnapAnchor.topLeft.expandsUpward)
    #expect(!MacSnapAnchor.topRight.expandsUpward)
    #expect(MacSnapAnchor.bottomCenter.label == "Bottom Center")
    #expect(MacSnapAnchor.bottomLeft.label == "Bottom Left")
    #expect(MacSnapAnchor.bottomRight.label == "Bottom Right")
    #expect(MacSnapAnchor.topCenter.label == "Top Center")
    #expect(MacSnapAnchor.topLeft.label == "Top Left")
    #expect(MacSnapAnchor.topRight.label == "Top Right")
    #expect(MacPanelSnap.storageKeyPrefix == "macPanelSnapAnchor.")
    #expect(MacPanelSnap.magnetBreakDistance == 28)
  }

  @Test func snapTargets() {
    let targets = MacPanelSnap.targets(width: 324, height: 56, metrics: Self.metrics, margin: 18)
    #expect(targets.count == 6)
    #expect(targets.map(\.anchor) == MacSnapAnchor.allCases)
    func frame(_ a: MacSnapAnchor) -> MacRect { targets.first(where: { $0.anchor == a })!.frame }
    #expect(frame(.bottomCenter) == MacRect(x: 338, y: 18, width: 324, height: 56))
    #expect(frame(.bottomLeft) == MacRect(x: 18, y: 18, width: 324, height: 56))
    #expect(frame(.bottomRight) == MacRect(x: 658, y: 18, width: 324, height: 56))
    #expect(frame(.topCenter) == MacRect(x: 338, y: 701, width: 324, height: 56))
    #expect(frame(.topLeft) == MacRect(x: 18, y: 701, width: 324, height: 56))
    #expect(frame(.topRight) == MacRect(x: 658, y: 701, width: 324, height: 56))
    #expect(targets.first!.expandsUpward == MacSnapAnchor.bottomCenter.expandsUpward)
    // anchoredFrame matches targets
    #expect(MacPanelSnap.anchoredFrame(for: .topLeft, width: 324, height: 56, metrics: Self.metrics) == frame(.topLeft))
    // default margin 18
    #expect(MacPanelSnap.anchoredFrame(for: .bottomLeft, width: 100, height: 50, metrics: Self.metrics) == MacRect(x: 18, y: 18, width: 100, height: 50))
  }

  @Test func snapTargetsClampOversized() {
    let small = MacScreenMetrics(
      screenFrame: MacRect(x: 0, y: 0, width: 200, height: 100),
      visibleFrame: MacRect(x: 0, y: 0, width: 200, height: 100))
    let f = MacPanelSnap.anchoredFrame(for: .bottomCenter, width: 500, height: 200, metrics: small, margin: 18)
    #expect(f.width == 164) // 200 - 36
    #expect(f.height == 64)
    #expect(f.minX >= 0 && f.maxX <= 200 && f.minY >= 0 && f.maxY <= 100)
    let targets = MacPanelSnap.targets(width: 500, height: 200, metrics: small)
    #expect(targets.allSatisfy { $0.frame.width == 164 && $0.frame.height == 64 })
  }

  @Test func nearestTargetAndBreakFree() {
    let targets = MacPanelSnap.targets(width: 324, height: 56, metrics: Self.metrics)
    let nearBottomLeft = MacRect(x: 20, y: 20, width: 324, height: 56)
    #expect(MacPanelSnap.nearestTarget(for: nearBottomLeft, in: targets)?.anchor == .bottomLeft)
    #expect(MacPanelSnap.nearestTarget(for: MacRect(x: 338, y: 701, width: 324, height: 56), in: targets)?.anchor == .topCenter)
    #expect(MacPanelSnap.nearestTarget(for: nearBottomLeft, in: []) == nil)
    #expect(MacPanelSnap.shouldBreakFree(dx: 28, dy: 0))
    #expect(MacPanelSnap.shouldBreakFree(dx: 20, dy: 20)) // hypot ~28.28
    #expect(!MacPanelSnap.shouldBreakFree(dx: 27, dy: 0))
    #expect(!MacPanelSnap.shouldBreakFree(dx: 0, dy: 0))
    #expect(!MacPanelSnap.shouldBreakFree(dx: .nan, dy: 0))
    #expect(!MacPanelSnap.shouldBreakFree(dx: 0, dy: .infinity))
  }

  @Test func resizedSnappedFrame() {
    let current = MacRect(x: 100, y: 18, width: 324, height: 56)
    // bottom: keep minY
    let grown = MacPanelSnap.resizedSnappedFrame(current: current, newHeight: 200, anchor: .bottomCenter, metrics: Self.metrics)
    #expect(grown.minY == 18 && grown.height == 200)
    // bottom overflow: shift down
    let huge = MacPanelSnap.resizedSnappedFrame(current: current, newHeight: 900, anchor: .bottomLeft, metrics: Self.metrics)
    #expect(huge.y == Self.metrics.visibleFrame.minY) // clamped
    #expect(huge.height == 900)
    // top: keep maxY
    let topStart = MacRect(x: 100, y: 701, width: 324, height: 56)
    let topGrown = MacPanelSnap.resizedSnappedFrame(current: topStart, newHeight: 200, anchor: .topCenter, metrics: Self.metrics)
    #expect(topGrown.maxY == topStart.maxY && topGrown.y == topStart.maxY - 200)
    // top huge clamps to minY+margin (12)
    let topHuge = MacPanelSnap.resizedSnappedFrame(current: topStart, newHeight: 900, anchor: .topRight, metrics: Self.metrics)
    #expect(topHuge.y == 12)
    // invalid heights return current
    for h in [0.0, -1, .nan, .infinity] {
      #expect(MacPanelSnap.resizedSnappedFrame(current: current, newHeight: h, anchor: .bottomCenter, metrics: Self.metrics) == current)
      #expect(MacPanelSnap.resizedSnappedFrame(current: topStart, newHeight: h, anchor: .topCenter, metrics: Self.metrics) == topStart)
    }
  }

  // MARK: Spring

  @Test func springSettles() {
    var spring = MacSpring2D(x: 0, y: 0)
    #expect(!spring.isSettled(targetX: 100, targetY: 50))
    var steps = 0
    while !spring.isSettled(targetX: 100, targetY: 50) && steps < 1000 {
      spring.step(toward: 100, targetY: 50, dt: 1.0 / 60.0)
      steps += 1
    }
    #expect(spring.isSettled(targetX: 100, targetY: 50))
    #expect(abs(spring.x - 100) < 0.35)
    #expect(abs(spring.y - 50) < 0.35)
    // dt clamp: huge dt should not explode
    var s2 = MacSpring2D(x: 0, y: 0)
    s2.step(toward: 100, targetY: 0, dt: 10)
    #expect(s2.x.isFinite && s2.x < 100)
    // zero/negative dt no-op
    var s3 = MacSpring2D(x: 10, y: 10)
    s3.step(toward: 100, targetY: 100, dt: 0)
    #expect(s3.x == 10 && s3.y == 10)
    s3.step(toward: 100, targetY: 100, dt: -1)
    #expect(s3.x == 10)
    // settled at target with no velocity
    #expect(MacSpring2D(x: 5, y: 5).isSettled(targetX: 5, targetY: 5))
  }

  // MARK: Menu bar dot

  @Test func menuBarDotStates() {
    #expect(MacMenuBarDotState.from(phase: .preparing, meetingRecording: false, recentlyCompleted: false) == .starting)
    #expect(MacMenuBarDotState.from(phase: .recording, meetingRecording: false, recentlyCompleted: false) == .recording)
    for p in [Flow.Phase.finishing, .translating, .delivering] {
      #expect(MacMenuBarDotState.from(phase: p, meetingRecording: false, recentlyCompleted: false) == .processing)
    }
    #expect(MacMenuBarDotState.from(phase: .idle, meetingRecording: true, recentlyCompleted: true) == .recording)
    #expect(MacMenuBarDotState.from(phase: .idle, meetingRecording: false, recentlyCompleted: true) == .complete)
    #expect(MacMenuBarDotState.from(phase: .idle, meetingRecording: false, recentlyCompleted: false) == .none)
  }

  @Test func presentationStateEquatable() {
    #expect(RecorderPresentationState.cancelGuard(seconds: 45) == .cancelGuard(seconds: 45))
    #expect(RecorderPresentationState.result(text: "hi", swapTitle: nil) != .result(text: "hi", swapTitle: "EN"))
  }

  @Test func cancelGuardAndSilentMic() {
    #expect(CancelGuardPolicy.confirmationThresholdSeconds == 30)
    #expect(CancelGuardPolicy.requiresConfirmation(elapsedSeconds: 30, phase: .recording))
    #expect(CancelGuardPolicy.requiresConfirmation(elapsedSeconds: 31, phase: .recording))
    #expect(!CancelGuardPolicy.requiresConfirmation(elapsedSeconds: 29, phase: .recording))
    #expect(!CancelGuardPolicy.requiresConfirmation(elapsedSeconds: 100, phase: .preparing))
    #expect(!CancelGuardPolicy.requiresConfirmation(elapsedSeconds: 100, phase: .idle))
    #expect(SilentMicPolicy.detectionDelaySeconds == 2)
    #expect(SilentMicPolicy.shouldWarn(phase: .recording, elapsedSeconds: 2, hadSignal: false, hasPreview: false))
    #expect(!SilentMicPolicy.shouldWarn(phase: .recording, elapsedSeconds: 1, hadSignal: false, hasPreview: false))
    #expect(!SilentMicPolicy.shouldWarn(phase: .recording, elapsedSeconds: 5, hadSignal: true, hasPreview: false))
    #expect(!SilentMicPolicy.shouldWarn(phase: .recording, elapsedSeconds: 5, hadSignal: false, hasPreview: true))
    #expect(!SilentMicPolicy.shouldWarn(phase: .idle, elapsedSeconds: 5, hadSignal: false, hasPreview: false))
  }

  // MARK: WaveformSmoother

  @Test func waveformSmoother() {
    var s = WaveformSmoother(count: 3)
    #expect(s.displayed == [0, 0, 0])
    let out = s.step(toward: [1, 0.5, 0])
    #expect(abs(out[0] - 0.52) < 0.001)
    #expect(abs(out[1] - 0.26) < 0.001)
    #expect(out[2] == 0)
    // falling uses release
    let down = s.step(toward: [0, 0, 0])
    #expect(abs(down[0] - (0.52 * (1 - 0.20))) < 0.001)
    // clamps and non-finite
    var s2 = WaveformSmoother(count: 2)
    let clamped = s2.step(toward: [2, .nan])
    #expect(clamped[0] <= 1 && clamped[0] > 0)
    #expect(clamped[1] == 0) // non-finite ignored -> stays 0 (target replaced by current)
    // resize
    var s3 = WaveformSmoother(count: 2)
    _ = s3.step(toward: [0.5, 0.5, 0.5, 0.5])
    #expect(s3.displayed.count == 4)
    // reset
    s3.reset()
    #expect(s3.displayed == [0, 0, 0, 0])
    // default count 72
    #expect(WaveformSmoother().displayed.count == 72)
    // isSettled
    var s4 = WaveformSmoother(count: 2)
    _ = s4.step(toward: [1, 1])
    #expect(!s4.isSettled(against: [1, 1]))
    #expect(s4.isSettled(against: [0.52, 0.52]))
    #expect(!s4.isSettled(against: [1])) // count mismatch
  }
}

@Test func miniUsesQuietResultsAndShortActions() {
  #expect(MiniStatus.result("No speech detected") == "")
  #expect(MiniStatus.result("Cancelled") == "")
  #expect(MiniStatus.result("Copied to clipboard · ⌘V to paste") == "⌘V")
  #expect(MiniStatus.result("Copied to clipboard · Check before pasting") == "Check")
  #expect(MiniStatus.result("No transcript received · Retry in Yapperly") == "Retry")
  #expect(MiniStatus.result("Couldn’t finish. Open Yapperly.") == "!")
}
