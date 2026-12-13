import Foundation

public enum NearbyTransfer {
  public static let maximumRecordingBytes = 19_200_000
  static let maximumMessageBytes = 1_000_000
  static let chunkBytes = 256 * 1024
  static let maximumChunks = (maximumRecordingBytes + chunkBytes - 1) / chunkBytes

  struct Packet: Codable {
    enum Kind: String, Codable { case style, pcm }
    let kind: Kind
    let id: UUID
    let index: Int
    let count: Int
    let data: Data
  }

  public enum Update {
    case style, receivingRecording, recording
  }

  public static func encodeStyle(_ style: StudioStyle) throws -> Data {
    let data = try JSONEncoder().encode(style.validated())
    let message = try JSONEncoder().encode(Packet(kind: .style, id: UUID(), index: 0, count: 1, data: data))
    guard message.count <= maximumMessageBytes else {
      throw Problem("The writing settings are too large to send to a nearby device.")
    }
    return message
  }

  public static func sendRecording(_ pcm: Data, send: (Data) throws -> Void) throws {
    guard pcm.count <= maximumRecordingBytes else {
      throw Problem("Remote recordings are limited to ten minutes.")
    }
    guard !pcm.isEmpty, pcm.count.isMultiple(of: 2) else {
      throw Problem("The nearby recording must contain complete PCM samples.")
    }
    let count = (pcm.count + chunkBytes - 1) / chunkBytes
    let id = UUID()
    for index in 0..<count {
      let lower = pcm.startIndex + index * chunkBytes
      let upper = min(lower + chunkBytes, pcm.endIndex)
      let chunk = Packet(kind: .pcm, id: id, index: index, count: count, data: pcm[lower..<upper])
      try send(JSONEncoder().encode(chunk))
    }
  }

  public struct Receiver {
    public private(set) var pendingStyle: StudioStyle?
    public private(set) var pendingRecording: Data?
    private var incomingID: UUID?
    private var incomingCount = 0
    private var incomingNext = 0
    private var incomingPCM = Data()

    public init() {}

    public mutating func discardStyle() { pendingStyle = nil }
    public mutating func discardRecording() { pendingRecording = nil }

    @discardableResult
    public mutating func receive(_ data: Data) throws -> Update? {
      guard data.count <= maximumMessageBytes else {
        resetIncoming()
        throw Problem("Nearby message exceeded the size limit.")
      }
      guard let packet = try? JSONDecoder().decode(Packet.self, from: data) else {
        throw Problem("Received an invalid nearby message.")
      }
      switch packet.kind {
      case .style:
        guard pendingStyle == nil else {
          throw Problem("Review or discard the received writing settings before receiving more.")
        }
        guard packet.index == 0, packet.count == 1,
          let style = try? JSONDecoder().decode(StudioStyle.self, from: packet.data),
          let safe = try? style.validated() else {
          throw Problem("The nearby device sent invalid writing settings.")
        }
        pendingStyle = safe
        return .style
      case .pcm:
        guard pendingRecording == nil else {
          throw Problem("Review or discard the received recording before receiving another.")
        }
        guard packet.count > 0, packet.count <= maximumChunks, packet.index >= 0,
          packet.index < packet.count, !packet.data.isEmpty,
          packet.data.count.isMultiple(of: 2), packet.data.count <= chunkBytes else {
          resetIncoming()
          throw Problem("The nearby recording was invalid.")
        }
        if incomingID != packet.id {
          guard packet.index == 0 else { return nil }
          resetIncoming()
          incomingID = packet.id
          incomingCount = packet.count
          incomingPCM.reserveCapacity(
            min(NearbyTransfer.maximumRecordingBytes, packet.count * NearbyTransfer.chunkBytes))
        }
        guard incomingCount == packet.count, packet.index == incomingNext,
          incomingPCM.count <= maximumRecordingBytes - packet.data.count else {
          resetIncoming()
          throw Problem("The nearby recording arrived out of order.")
        }
        incomingPCM.append(packet.data)
        incomingNext += 1
        if incomingNext == incomingCount {
          pendingRecording = incomingPCM
          resetIncoming()
          return .recording
        }
        return .receivingRecording
      }
    }

    private mutating func resetIncoming() {
      incomingID = nil
      incomingCount = 0
      incomingNext = 0
      incomingPCM.removeAll(keepingCapacity: false)
    }
  }
}
