import Foundation

#if canImport(AudioToolbox)
  import AudioToolbox
#endif

/// Encoded audio ready for multipart upload.
public struct EncodedAudio: Sendable, Equatable {
  public let data: Data
  public let filename: String
  public let mimeType: String

  public init(data: Data, filename: String, mimeType: String) {
    self.data = data
    self.filename = filename
    self.mimeType = mimeType
  }
}

#if canImport(AudioToolbox)
  fileprivate final class MemorySink {
    var data: Data
    init(capacity: Int) {
      data = Data()
      data.reserveCapacity(capacity)
    }
  }
#endif

/// Hardware-backed in-memory AAC/M4A encoding for batch uploads (16 kHz mono PCM16 input).
/// Cuts transmitted bytes by ~88–90% compared to raw WAV with zero temporary disk I/O.
public enum AudioEncoder {
  /// Returns M4A/AAC audio only when strictly smaller than an equivalent WAV payload.
  public static func compressedForOpenAI(_ pcm: Data) -> EncodedAudio? {
    compressedM4A(pcm)
  }

  /// Returns M4A/AAC audio only when strictly smaller than an equivalent WAV payload.
  public static func compressedM4A(_ pcm: Data) -> EncodedAudio? {
    // Skip container overhead for sub-half-second clips.
    guard pcm.count >= 16_000, pcm.count.isMultiple(of: 2) else { return nil }
    #if canImport(AudioToolbox)
      guard let encoded = encodeM4A(pcm), encoded.count < 44 + pcm.count else { return nil }
      return EncodedAudio(data: encoded, filename: "voice.m4a", mimeType: "audio/mp4")
    #else
      return nil
    #endif
  }

  #if canImport(AudioToolbox)
    private static let readProc: AudioFile_ReadProc = { client, position, requestCount, buffer, actualCount in
      let sink = Unmanaged<MemorySink>.fromOpaque(client).takeUnretainedValue()
      let offset = Int(position)
      guard offset >= 0 else {
        actualCount.pointee = 0
        return kAudioFileInvalidFileError
      }
      if offset >= sink.data.count {
        actualCount.pointee = 0
        return noErr
      }
      let available = min(Int(requestCount), sink.data.count - offset)
      sink.data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        memcpy(buffer, base.advanced(by: offset), available)
      }
      actualCount.pointee = UInt32(available)
      return noErr
    }

    private static let writeProc: AudioFile_WriteProc = { client, position, requestCount, buffer, actualCount in
      let sink = Unmanaged<MemorySink>.fromOpaque(client).takeUnretainedValue()
      let offset = Int(position)
      let length = Int(requestCount)
      guard offset >= 0, length >= 0 else {
        actualCount.pointee = 0
        return kAudioFileInvalidFileError
      }
      let end = offset + length
      if end > sink.data.count {
        sink.data.count = end
      }
      sink.data.withUnsafeMutableBytes { raw in
        guard let base = raw.baseAddress else { return }
        memcpy(base.advanced(by: offset), buffer, length)
      }
      actualCount.pointee = requestCount
      return noErr
    }

    private static let getSizeProc: AudioFile_GetSizeProc = { client in
      let sink = Unmanaged<MemorySink>.fromOpaque(client).takeUnretainedValue()
      return Int64(sink.data.count)
    }

    private static let setSizeProc: AudioFile_SetSizeProc = { client, size in
      let sink = Unmanaged<MemorySink>.fromOpaque(client).takeUnretainedValue()
      guard size >= 0 else { return kAudioFileInvalidFileError }
      sink.data.count = Int(size)
      return noErr
    }

    fileprivate static func makeExtAudioFile(sink: MemorySink) -> (AudioFileID, ExtAudioFileRef)? {
      var outputFormat = AudioStreamBasicDescription(
        mSampleRate: 16_000,
        mFormatID: kAudioFormatMPEG4AAC,
        mFormatFlags: 0,
        mBytesPerPacket: 0,
        mFramesPerPacket: 1024,
        mBytesPerFrame: 0,
        mChannelsPerFrame: 1,
        mBitsPerChannel: 0,
        mReserved: 0
      )
      var clientFormat = AudioStreamBasicDescription(
        mSampleRate: 16_000,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 2,
        mFramesPerPacket: 1,
        mBytesPerFrame: 2,
        mChannelsPerFrame: 1,
        mBitsPerChannel: 16,
        mReserved: 0
      )

      let ref = Unmanaged.passUnretained(sink).toOpaque()
      var audioFile: AudioFileID?
      let initStatus = AudioFileInitializeWithCallbacks(
        ref, readProc, writeProc, getSizeProc, setSizeProc,
        kAudioFileM4AType, &outputFormat, AudioFileFlags(), &audioFile
      )
      guard initStatus == noErr, let audioFile else { return nil }

      var extFile: ExtAudioFileRef?
      let wrapStatus = ExtAudioFileWrapAudioFileID(audioFile, true, &extFile)
      guard wrapStatus == noErr, let extFile else {
        AudioFileClose(audioFile)
        return nil
      }

      let formatStatus = ExtAudioFileSetProperty(
        extFile,
        kExtAudioFileProperty_ClientDataFormat,
        UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
        &clientFormat
      )
      guard formatStatus == noErr else {
        ExtAudioFileDispose(extFile)
        AudioFileClose(audioFile)
        return nil
      }

      // 24 kbps mono at 16 kHz preserves clear speech while reducing upload size ~90%.
      var converter: AudioConverterRef?
      var converterSize = UInt32(MemoryLayout<AudioConverterRef?>.size)
      if ExtAudioFileGetProperty(
        extFile, kExtAudioFileProperty_AudioConverter, &converterSize, &converter) == noErr,
        let converter
      {
        var bitRate: UInt32 = 24_000
        _ = AudioConverterSetProperty(
          converter, kAudioConverterEncodeBitRate, UInt32(MemoryLayout<UInt32>.size), &bitRate)
      }
      return (audioFile, extFile)
    }

    fileprivate static func writePCM(_ pcm: Data, to extFile: ExtAudioFileRef) -> Bool {
      var ok = true
      let chunkBytes = 65_536
      pcm.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else {
          ok = false
          return
        }
        var offset = 0
        while offset < raw.count {
          let length = min(chunkBytes, raw.count - offset)
          let frames = UInt32(length / 2)
          var bufferList = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(
              mNumberChannels: 1,
              mDataByteSize: UInt32(length),
              mData: UnsafeMutableRawPointer(mutating: base.advanced(by: offset))
            )
          )
          if ExtAudioFileWrite(extFile, frames, &bufferList) != noErr {
            ok = false
            break
          }
          offset += length
        }
      }
      return ok
    }

    private static func encodeM4A(_ pcm: Data) -> Data? {
      let sink = MemorySink(capacity: max(4096, pcm.count / 8))
      return withExtendedLifetime(sink) {
        guard let refs = makeExtAudioFile(sink: sink) else { return nil }
        let audioFile = refs.0
        let extFile = refs.1

        let ok = writePCM(pcm, to: extFile)

        // Dispose ExtAudioFile before closing AudioFile so AAC packets and the M4A moov atom flush.
        let disposeStatus = ExtAudioFileDispose(extFile)
        let closeStatus = AudioFileClose(audioFile)
        guard ok, disposeStatus == noErr, closeStatus == noErr, !sink.data.isEmpty else { return nil }
        return sink.data
      }
    }
  #endif
}

/// Incrementally encodes 16 kHz mono Int16 PCM to a 24 kbps AAC-LC M4A container in memory.
/// Can be fed frames while recording and finished in one step when recording stops.
public final class StreamingM4AEncoder: @unchecked Sendable {
  #if canImport(AudioToolbox)
    private let lock = NSLock()
    private let sink: MemorySink
    private var audioFile: AudioFileID? = nil
    private var extFile: ExtAudioFileRef? = nil
    private var pcmBytes = 0
    private var pending = Data()
    private var failed = false
    private var finished = false
    private var finishedResult: EncodedAudio? = nil

    public init?() {
      let sink = MemorySink(capacity: 4096)
      self.sink = sink
      guard let refs = AudioEncoder.makeExtAudioFile(sink: sink) else { return nil }
      self.audioFile = refs.0
      self.extFile = refs.1
    }

    deinit {
      lock.lock()
      disposeLocked()
      lock.unlock()
    }

    /// Appends PCM bytes. Incomplete trailing samples are held until the next append.
    public func append(_ pcm: Data) {
      lock.lock()
      defer { lock.unlock() }
      guard !finished, !failed, !pcm.isEmpty, let extFile else { return }

      var data: Data
      if pending.isEmpty {
        data = pcm
      } else {
        var combined = Data(capacity: pending.count + pcm.count)
        combined.append(pending)
        combined.append(pcm)
        pending.removeAll(keepingCapacity: true)
        data = combined
      }

      if data.count % 2 == 1, let leftover = data.last {
        pending = Data([leftover])
        _ = data.removeLast()
      }
      guard !data.isEmpty else { return }

      if AudioEncoder.writePCM(data, to: extFile) {
        pcmBytes += data.count
      } else {
        failed = true
      }
    }

    /// Finishes the stream and returns the encoded M4A when it is valid and smaller than WAV.
    /// Safe to call more than once; later calls return the same result.
    public func finish() -> EncodedAudio? {
      lock.lock()
      defer { lock.unlock() }
      if finished { return finishedResult }
      finished = true

      guard !failed, let extFile, let audioFile else {
        disposeLocked()
        return nil
      }

      // Dispose ExtAudioFile before closing AudioFile so AAC packets and the M4A moov atom flush.
      let disposeStatus = ExtAudioFileDispose(extFile)
      self.extFile = nil
      let closeStatus = AudioFileClose(audioFile)
      self.audioFile = nil

      guard disposeStatus == noErr, closeStatus == noErr, !sink.data.isEmpty,
        pcmBytes >= 16_000, sink.data.count < 44 + pcmBytes
      else { return nil }

      let encoded = EncodedAudio(data: sink.data, filename: "voice.m4a", mimeType: "audio/mp4")
      finishedResult = encoded
      return encoded
    }

    /// Abandons the stream, releasing encoder resources without returning audio.
    public func cancel() {
      lock.lock()
      defer { lock.unlock() }
      finished = true
      finishedResult = nil
      disposeLocked()
    }

    private func disposeLocked() {
      if let extFile {
        _ = ExtAudioFileDispose(extFile)
        self.extFile = nil
      }
      if let audioFile {
        _ = AudioFileClose(audioFile)
        self.audioFile = nil
      }
    }
  #else
    public init?() { return nil }
    public func append(_ pcm: Data) {}
    public func finish() -> EncodedAudio? { nil }
    public func cancel() {}
  #endif
}
