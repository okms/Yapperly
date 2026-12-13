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

/// Hardware-backed in-memory AAC/M4A encoding for OpenAI batch uploads (16 kHz mono PCM16 input).
/// Cuts transmitted bytes by ~88–90% compared to raw WAV with zero temporary disk I/O.
public enum AudioEncoder {
  /// Returns M4A/AAC audio only when strictly smaller than an equivalent WAV payload.
  public static func compressedForOpenAI(_ pcm: Data) -> EncodedAudio? {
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
    private final class MemorySink {
      var data: Data
      init(capacity: Int) {
        data = Data()
        data.reserveCapacity(capacity)
      }
    }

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

    private static func encodeM4A(_ pcm: Data) -> Data? {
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

      let sink = MemorySink(capacity: max(4096, pcm.count / 8))
      return withExtendedLifetime(sink) {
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

        // Dispose ExtAudioFile before closing AudioFile so AAC packets and the M4A moov atom flush.
        let disposeStatus = ExtAudioFileDispose(extFile)
        let closeStatus = AudioFileClose(audioFile)
        guard ok, disposeStatus == noErr, closeStatus == noErr, !sink.data.isEmpty else { return nil }
        return sink.data
      }
    }
  #endif
}
