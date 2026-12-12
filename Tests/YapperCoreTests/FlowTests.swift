import Foundation
import Testing
import YapperCore

@Test func deliveryOnlyAfterStop() throws {
  var flow = Flow()
  #expect(!flow.stop())
  let token = try flow.begin()
  #expect(throws: Problem.self) { try flow.begin() }
  #expect(flow.started(token))
  #expect(flow.stop())
  #expect(!flow.stop())
  #expect(flow.complete(token))
  #expect(!flow.complete(token))
}

@Test func cancellationInvalidatesWork() throws {
  var flow = Flow()
  let old = try flow.begin()
  flow.cancel()
  let current = try flow.begin()
  #expect(!flow.started(old))
  #expect(flow.started(current))
  #expect(!flow.complete(old))
  #expect(flow.phase == .recording)
}

@Test func keyboardHandoffExpires() {
  let now = Date()
  let job = Handoff(id: UUID(), stamp: now, action: .deliver, text: "Hello.")
  #expect(job.valid(at: now))
  #expect(!job.valid(at: now.addingTimeInterval(121)))
  #expect(!job.valid(at: now.addingTimeInterval(-60)))
}
