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
