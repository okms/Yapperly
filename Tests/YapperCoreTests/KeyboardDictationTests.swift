import Foundation
import Testing
import YapperCore

@Test func keyboardTapStartsWithoutHostAndFinishesOnlyInOriginalDocument() throws {
  let document = UUID()
  var take = KeyboardTake()
  let id = try take.start(document: document, fullAccess: true, hostBusy: false)
  #expect(take.phase == .starting)
  #expect(throws: Problem.self) { try take.start(document: document, fullAccess: true, hostBusy: false) }
  try take.append(Data([1, 2]), id: id)
  #expect(take.phase == .listening)
  let pcm = try take.finish(id: id)
  #expect(pcm == Data([1, 2]))
  #expect(take.phase == .transcribing)
  let result = take.complete("Hello", id: id, document: document)
  #expect(result == "Hello")
  let duplicate = take.complete("Hello", id: id, document: document)
  #expect(duplicate == nil)
  #expect(take.phase == .idle)
}

@Test func keyboardRejectsConflictsMissingAccessAndStaleResults() throws {
  var take = KeyboardTake()
  let doc = UUID()
  #expect(throws: Problem.self) { try take.start(document: doc, fullAccess: false, hostBusy: false) }
  #expect(throws: Problem.self) { try take.start(document: doc, fullAccess: true, hostBusy: true) }
  let old = try take.start(document: doc, fullAccess: true, hostBusy: false)
  take.cancel()
  let id = try take.start(document: doc, fullAccess: true, hostBusy: false)
  try take.append(Data([9, 9]), id: old)
  #expect(take.phase == .starting)
  try take.append(Data([1, 2]), id: id)
  _ = try take.finish(id: id)
  let stale = take.complete("wrong", id: old, document: doc)
  #expect(stale == nil)
  let moved = take.complete("wrong", id: id, document: UUID())
  #expect(moved == nil)
  #expect(take.phase == .idle)
}

@Test func keyboardAudioIsBoundedAndAllowsMoreThanNinetySeconds() throws {
  var take = KeyboardTake()
  let id = try take.start(document: UUID(), fullAccess: true, hostBusy: false)
  #expect(throws: Problem.self) { try take.finish(id: id) }
  #expect(throws: Problem.self) { try take.append(Data([1]), id: id) }
  try take.append(Data(repeating: 0, count: 91 * 32000), id: id)
  #expect(throws: Problem.self) { try take.append(Data(repeating: 0, count: 600 * 32000), id: id) }
  take.cancel()
  #expect(take.phase == .idle)
}

@Test func keyboardRecoversFromStaleExtensionPermissionAfterAppSetup() {
  #expect(KeyboardMicrophone.canRequest(extensionGranted: false, appGranted: true))
  #expect(KeyboardMicrophone.canRequest(extensionGranted: true, appGranted: nil))
  #expect(!KeyboardMicrophone.canRequest(extensionGranted: true, appGranted: false))
  #expect(!KeyboardMicrophone.canRequest(extensionGranted: false, appGranted: false))
}
