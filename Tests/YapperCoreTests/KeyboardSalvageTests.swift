import Foundation
import Testing
import YapperCore

@Test func takeDetachesOnlyOnceARequestIsRunning() throws {
  let document = UUID()
  var take = KeyboardTake()
  var id = try take.start(document: document, fullAccess: true, hostBusy: false)
  #expect(take.detach(id: id) == nil)
  #expect(take.phase == .starting)
  try take.append(Data([1, 2]), id: id)
  #expect(take.detach(id: id) == nil)
  #expect(take.phase == .listening)
  _ = try take.finish(id: id)
  #expect(take.detach(id: UUID()) == nil)
  #expect(take.phase == .transcribing)
  #expect(take.detach(id: id) == KeyboardTake.Detached(document: document, translate: false))
  #expect(take.phase == .idle)
  #expect(take.complete("Late", id: id, document: document) == nil)

  // The choice made at Finish travels with a take that is still being transcribed.
  id = try take.start(document: document, fullAccess: true, hostBusy: false)
  try take.append(Data([1, 2]), id: id)
  _ = try take.finish(id: id, translate: true)
  #expect(take.detach(id: id) == KeyboardTake.Detached(document: document, translate: true))

  // Once translation runs, nothing is left to start.
  id = try take.start(document: document, fullAccess: true, hostBusy: false)
  try take.append(Data([1, 2]), id: id)
  _ = try take.finish(id: id, translate: true)
  #expect(take.beginTranslation("Hei der", id: id) == "Hei der")
  #expect(take.detach(id: id) == KeyboardTake.Detached(document: document, translate: false))
  #expect(take.phase == .idle)
  #expect(take.previewText.isEmpty)
}

@Test func interruptedTakeIsOfferedInsteadOfDiscarded() {
  let document = UUID()
  let start = Date(timeIntervalSince1970: 1_000)
  var salvage = KeyboardSalvage(document: document, now: start)
  #expect(salvage.offer(in: document, now: start) == .working)
  #expect(salvage.offer(in: UUID(), now: start) == .working)
  #expect(salvage.retry() == false)

  salvage.resolve("Hei der")
  #expect(salvage.offer(in: document, now: start) == .insert("Hei der"))
  // Another field never receives the text. It can only be copied from there.
  #expect(salvage.offer(in: UUID(), now: start) == .copy("Hei der"))
  #expect(salvage.retry() == false)

  let late = start.addingTimeInterval(KeyboardSalvage.lifetime)
  #expect(salvage.offer(in: document, now: late.addingTimeInterval(-1)) == .insert("Hei der"))
  #expect(salvage.offer(in: document, now: late) == nil)
}

@Test func interruptedTakeFallsBackThenAsksForRetry() {
  let document = UUID()
  let start = Date(timeIntervalSince1970: 1_000)
  var salvage = KeyboardSalvage(document: document, now: start)
  salvage.resolve(nil, fallback: "Det som kom frem")
  #expect(salvage.offer(in: document, now: start) == .insert("Det som kom frem"))

  salvage = KeyboardSalvage(document: document, now: start)
  salvage.resolve(" \n", fallback: "")
  #expect(salvage.offer(in: document, now: start) == .retry)
  #expect(salvage.offer(in: UUID(), now: start) == .retry)
  #expect(salvage.retry() == true)
  #expect(salvage.offer(in: document, now: start) == .working)
  salvage.resolve("Andre forsøk")
  #expect(salvage.offer(in: document, now: start) == .insert("Andre forsøk"))
}
