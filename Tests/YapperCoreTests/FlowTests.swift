import Foundation
import Testing
import YapperCore

@Test func deliveryOnlyAfterStop() throws {
  var flow = Flow()
  #expect(!flow.stop() == true)
  let token = try flow.begin()
  #expect(throws: Problem.self) { try flow.begin() }
  #expect(flow.started(token) == true)
  #expect(flow.stop() == true)
  #expect(!flow.stop() == true)
  #expect(flow.complete(token) == true)
  #expect(!flow.complete(token) == true)
}

@Test func cancellationInvalidatesWork() throws {
  var flow = Flow()
  let old = try flow.begin()
  flow.cancel()
  let current = try flow.begin()
  #expect(!flow.started(old) == true)
  #expect(flow.started(current) == true)
  #expect(!flow.complete(old) == true)
  #expect(flow.phase == .recording)
}

@Test func keyboardHandoffExpires() {
  let now = Date()
  let job = Handoff(id: UUID(), stamp: now, action: .deliver, text: "Hello.")
  #expect(job.valid(at: now))
  #expect(!Handoff(id: UUID(), stamp: now, action: .deliver).valid(at: now))
  #expect(
    !Handoff(id: UUID(), stamp: now, action: .recording, text: "stale transcript").valid(at: now))
  #expect(
    !Handoff(id: UUID(), stamp: now, action: .deliver, text: String(repeating: "a", count: 65_537))
      .valid(at: now))
  #expect(!job.valid(at: now.addingTimeInterval(121)))
  #expect(!job.valid(at: now.addingTimeInterval(-60)))
}

@Test func keyboardHandoffFailureIsShortAndUserFacing() {
  let now = Date()
  #expect(
    Handoff(id: UUID(), stamp: now, action: .failed, text: "The provider timed out.").valid(at: now)
  )
  #expect(!Handoff(id: UUID(), stamp: now, action: .failed, text: " ").valid(at: now))
  #expect(
    !Handoff(id: UUID(), stamp: now, action: .failed, text: String(repeating: "x", count: 513))
      .valid(at: now))
}

@Test func expirationOnlyInterruptsItsOwnFinishingSession() throws {
  var flow = Flow()
  let old = try flow.begin()
  #expect(flow.started(old) == true)
  #expect(flow.stop() == true)
  #expect(flow.canExpire(old))
  flow.cancel()
  let next = try flow.begin()
  #expect(!flow.canExpire(old))
  #expect(!flow.canExpire(next))
  #expect(flow.started(next) == true)
  #expect(!flow.canExpire(next))
  #expect(flow.stop() == true)
  #expect(!flow.canExpire(old))
  #expect(flow.canExpire(next))
}

@Test func livePanelShowsCommittedAndRevisableWordsThroughFinishing() throws {
  var flow = Flow()
  let id = try flow.begin()
  func preview(_ text: String, _ draft: String, route: Route = .live) -> String {
    flow.livePreview(route: route, text: text, draft: draft)
  }
  #expect(preview("old", "take").isEmpty)
  #expect(flow.started(id) == true)
  #expect(preview("Hei", "") == "Hei")
  #expect(preview("Hei", "the") == "Hei the")
  #expect(preview("Hei", "there") == "Hei there")
  #expect(preview("Hei", ", now") == "Hei, now")
  #expect(preview("Hei ", "there") == "Hei there")
  #expect(preview("First line\nSecond line", "third") == "First line\nSecond line third")
  #expect(flow.stop() == true)
  #expect(preview("Hei", "there") == "Hei there")
  #expect(preview("Hei there!", "") == "Hei there!")
  #expect(flow.complete(id) == true)
  #expect(preview("Hei there!", "").isEmpty)
}

@Test func previewFollowsTheEndOfLongLiveTakesAndNeverAppearsForBatch() throws {
  var flow = Flow()
  let id = try flow.begin()
  #expect(flow.started(id) == true)
  let words = String(repeating: "📢", count: 400) + " siste"
  for route in Route.allCases {
    let preview = flow.livePreview(route: route, text: words, draft: "ord")
    if route.isLive {
      #expect(preview.count == 256)
      #expect(preview.hasSuffix("siste ord"))
    } else {
      #expect(preview.isEmpty)
    }
  }
  flow.cancel()
  #expect(flow.livePreview(route: .live, text: words, draft: "ord").isEmpty)
}

@Test func aDispatchedCursorEditRemainsOwnedUntilItsOutcomeIsKnown() throws {
  var flow = Flow()
  let id = try flow.begin()
  #expect(flow.beginDelivery(id) == false)
  #expect(flow.started(id) == true)
  #expect(flow.beginDelivery(id) == false)
  #expect(flow.stop() == true)
  #expect(flow.canCancel)
  #expect(flow.beginDelivery(UUID()) == false)
  #expect(flow.beginDelivery(id) == true)
  #expect(flow.beginDelivery(id) == false)
  #expect(!flow.canCancel)
  #expect(flow.livePreview(route: .live, text: "final", draft: "") == "final")
  // Once delivery has started a cancellation cannot undo the external edit.
  flow.cancel()
  #expect(flow.id == id)
  #expect(throws: Problem.self) { try flow.begin() }
  #expect(flow.complete(id) == true)
  #expect(flow.complete(id) == false)
}

@Test func silentShortcut() {
  var meter = MicrophoneHistory()
  #expect(meter.shouldDiscardShortcut(elapsed: .milliseconds(80), hasPreview: false))
  meter.append(rms: 0.001)
  #expect(meter.shouldDiscardShortcut(elapsed: .seconds(2), hasPreview: false))
  #expect(!meter.shouldDiscardShortcut(elapsed: .seconds(2), hasPreview: true))
  meter.append(rms: 0.02)
  #expect(meter.shouldDiscardShortcut(elapsed: .milliseconds(100), hasPreview: false))
  for _ in 0..<100 { meter.append(rms: 0) }
  #expect(!meter.shouldDiscardShortcut(elapsed: .seconds(10), hasPreview: false))
  meter.reset()
  #expect(meter.shouldDiscardShortcut(elapsed: .seconds(1), hasPreview: false))
}

@Test func repeatedEmptyTakesReleaseTheShortcutForSpeech() throws {
  var flow = Flow()
  for _ in 0..<20 {
    let id = try flow.begin()
    #expect(flow.started(id) == true)
    #expect(flow.stop() == true)
    flow.cancel()
    #expect(flow.phase == .idle)
    #expect(flow.complete(id) == false)
  }
  let id = try flow.begin()
  #expect(flow.started(id) == true)
  #expect(flow.stop() == true)
  #expect(flow.beginDelivery(id) == true)
  #expect(flow.complete(id) == true)
}

@Test func silentUpload() {
  var gate = PauseFilter()
  for _ in 0..<400 {
    #expect(gate.consume(Data(repeating: 0, count: 3200)).isEmpty)
  }
}

@Test func preserveBriefPausesAndBoundLongGaps() {
  let quiet = Data(repeating: 0, count: 3200)
  let signal = Data(repeating: 10, count: 3200)
  var gate = PauseFilter()
  for _ in 0..<10 { #expect(gate.consume(quiet).isEmpty) }
  #expect(gate.consume(signal) == quiet + quiet + signal)
  for _ in 0..<3 { #expect(gate.consume(quiet) == quiet) }
  #expect(gate.consume(signal) == signal)
  var gap = Data()
  for _ in 0..<50 { gap.append(gate.consume(quiet)) }
  gap.append(gate.consume(signal))
  #expect(gap == Data(repeating: 0, count: 19200) + signal)
}
