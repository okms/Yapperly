import Foundation
import Testing
@testable import YapperCore

struct NearbyTests {
  @Test func writingSettingsAwaitingReviewCannotBeReplaced() throws {
    var first = StudioStyle()
    first.vocabulary = "first"
    var second = first
    second.vocabulary = "second"
    let encodedFirst = try NearbyTransfer.encodeStyle(first)
    let encodedSecond = try NearbyTransfer.encodeStyle(second)
    var receiver = NearbyTransfer.Receiver()
    try receiver.receive(encodedFirst)
    #expect(throws: Problem.self) { try receiver.receive(encodedSecond) }
    #expect(receiver.pendingStyle == first)
    receiver.discardStyle()
    try receiver.receive(encodedSecond)
    #expect(receiver.pendingStyle == second)
  }

  @Test func writingSettingsRequireASinglePacket() throws {
    let style = try JSONEncoder().encode(StudioStyle())
    let packet = NearbyTransfer.Packet(kind: .style, id: UUID(), index: 1, count: 2, data: style)
    let encoded = try JSONEncoder().encode(packet)
    var receiver = NearbyTransfer.Receiver()
    #expect(throws: Problem.self) { try receiver.receive(encoded) }
    #expect(receiver.pendingStyle == nil)
  }

  @Test(arguments: [Data(), Data([1]), Data([1, 2, 3])])
  func invalidPCMIsRejected(_ pcm: Data) throws {
    let packet = NearbyTransfer.Packet(kind: .pcm, id: UUID(), index: 0, count: 1, data: pcm)
    let encoded = try JSONEncoder().encode(packet)
    var receiver = NearbyTransfer.Receiver()
    #expect(throws: Problem.self) { try receiver.receive(encoded) }
    #expect(receiver.pendingRecording == nil)
    #expect(throws: Problem.self) { try NearbyTransfer.sendRecording(pcm) { _ in } }
  }

  @Test func outgoingWritingSettingsFitTheWireLimit() throws {
    var style = StudioStyle()
    style.presets = (0..<50).map { index in
      WritingPreset(name: "Preset \(index)", instruction: String(repeating: "a", count: 16_000))
    }
    #expect(throws: Problem.self) { try NearbyTransfer.encodeStyle(style) }
  }

  @Test func completePCMWaitsForReviewAndCannotBeReplaced() throws {
    let prefixedPCM = Data(repeating: 1, count: NearbyTransfer.chunkBytes + 4)
    let pcm = prefixedPCM.dropFirst(2)
    var packets = [Data]()
    try NearbyTransfer.sendRecording(pcm) { packets.append($0) }
    #expect(packets.count == 2)
    var receiver = NearbyTransfer.Receiver()
    try receiver.receive(packets[0])
    #expect(receiver.pendingRecording == nil)
    try receiver.receive(packets[1])
    #expect(receiver.pendingRecording == pcm)
    #expect(throws: Problem.self) { try receiver.receive(packets[0]) }
    #expect(receiver.pendingRecording == pcm)
    receiver.discardRecording()
    #expect(receiver.pendingRecording == nil)
  }

  @Test func recordingCannotExceedTheTotalLimitAcrossChunks() throws {
    let chunkCount = NearbyTransfer.maximumChunks
    let chunk = Data(repeating: 0, count: NearbyTransfer.chunkBytes)
    let id = UUID()
    var receiver = NearbyTransfer.Receiver()
    for index in 0..<chunkCount - 1 {
      let packet = NearbyTransfer.Packet(kind: .pcm, id: id, index: index, count: chunkCount, data: chunk)
      try receiver.receive(JSONEncoder().encode(packet))
      #expect(receiver.pendingRecording == nil)
    }
    let last = NearbyTransfer.Packet(kind: .pcm, id: id, index: chunkCount - 1, count: chunkCount, data: chunk)
    let lastMessage = try JSONEncoder().encode(last)
    #expect(throws: Problem.self) { try receiver.receive(lastMessage) }
    #expect(receiver.pendingRecording == nil)
  }
}
