@preconcurrency import AVFoundation
import Speech
import YapperCore

@available(iOS 26.0, *)
enum KeyboardSpeech {
  // Only the containing app requests a download.
  static func prepare(locale: Locale) async throws {
    let module = try await select(locale: locale, allowMissing: true)
    try Task.checkCancellation()
    if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
      try Task.checkCancellation()
      let progress = request.progress
      try await withTaskCancellationHandler {
        try await request.downloadAndInstall()
      } onCancel: {
        progress.cancel()
      }
      try Task.checkCancellation()
    }
    try await check(locale: locale)
  }

  static func checkForCapture(locale: Locale) async throws {
    try await KeyboardSpeechAssets.ensureReady {
      try await check(locale: locale)
    } reserve: {
      // Only the containing app requests downloads. Reserve the existing assets for this process.
      do {
        let module = try await select(locale: locale, allowMissing: true)
        guard let language = module.selectedLocales.first else { throw KeyboardNotice.missingLanguage }
        _ = try await AssetInventory.reserve(locale: language)
      } catch {
        throw KeyboardNotice.missingLanguage
      }
    }
  }

  static func check(locale: Locale) async throws {
    _ = try await select(locale: locale, allowMissing: false)
  }

  private static func select(locale: Locale, allowMissing: Bool) async throws -> any LocaleDependentSpeechModule {
    var preferred: (any LocaleDependentSpeechModule)?
    if SpeechTranscriber.isAvailable,
      let language = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
      let module = SpeechTranscriber(locale: language, preset: .transcription)
      if await AssetInventory.status(forModules: [module]) == .installed { return module }
      preferred = module
    }
    if let language = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
      let module = DictationTranscriber(locale: language, preset: .longDictation)
      if await AssetInventory.status(forModules: [module]) == .installed { return module }
      if preferred == nil { preferred = module }
    }
    guard let preferred else {
      throw KeyboardNotice.unsupportedLanguage
    }
    guard allowMissing else { throw KeyboardNotice.missingLanguage }
    return preferred
  }

  static func transcribe(
    _ pcm: Data, locale: Locale, context: CursorContext? = nil, terms: [String] = []
  ) async throws -> String {
    try Task.checkCancellation()
    guard !pcm.isEmpty, pcm.count.isMultiple(of: 2) else { throw Problem("No audio captured.") }
    // Dictionary hints first, then opted-in cursor terms.
    let hints = CursorContext.speechKeyterms(for: context, extra: terms, limit: 100)
    let module = try await select(locale: locale, allowMissing: false)
    if let speech = module as? SpeechTranscriber {
      return try await analyze(pcm, with: speech) { $0.text }
    }
    guard let dictation = module as? DictationTranscriber else {
      throw Problem("On-device dictation is unavailable.")
    }
    return try await analyze(pcm, with: dictation, contextualStrings: hints) { $0.text }
  }

  private static func analyze<M: SpeechModule>(
    _ pcm: Data,
    with module: M,
    contextualStrings: [String] = [],
    text: @escaping @Sendable (M.Result) -> AttributedString
  ) async throws -> String {
    guard let source = AVAudioFormat(
      commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
      let target = await SpeechAnalyzer.bestAvailableAudioFormat(
        compatibleWith: [module], considering: source)
    else { throw Problem("The speech model has no usable audio format.") }
    let reader = try AudioReader(pcm, source: source, target: target)
    let input = AsyncThrowingStream<AnalyzerInput, Error>(unfolding: { try reader.next() })
    let analyzer = SpeechAnalyzer(modules: [module])
    return try await withTaskCancellationHandler {
      let transcript = Task {
        var output = ""
        for try await result in module.results where result.isFinal {
          try Task.checkCancellation()
          output += String(text(result).characters)
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
      }
      do {
        try Task.checkCancellation()
        if !contextualStrings.isEmpty {
          let analysisContext = AnalysisContext()
          analysisContext.contextualStrings[.general] = contextualStrings
          try await analyzer.setContext(analysisContext)
        }
        _ = try await analyzer.analyzeSequence(input)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        let output = try await transcript.value
        try Task.checkCancellation()
        guard !output.isEmpty else { throw KeyboardNotice.noSpeech }
        return output
      } catch {
        transcript.cancel()
        await analyzer.cancelAndFinishNow()
        throw error
      }
    } onCancel: {
      Task { await analyzer.cancelAndFinishNow() }
    }
  }

  // One analyzer consumes this sequence serially. The converter calls its input block
  // synchronously. Only the current chunk is converted, even for a ten-minute take.
  private final class AudioReader: @unchecked Sendable {
    private let pcm: Data
    private let source: AVAudioFormat
    private let converter: AVAudioConverter?
    private var scratch: AVAudioPCMBuffer?
    private var offset = 0
    private static let failure = Problem("Could not convert keyboard audio.")

    init(_ pcm: Data, source: AVAudioFormat, target: AVAudioFormat) throws {
      self.pcm = pcm
      self.source = source
      converter = source == target ? nil : AVAudioConverter(from: source, to: target)
      if source != target && converter == nil { throw Self.failure }
    }

    func next() throws -> AnalyzerInput? {
      try Task.checkCancellation()
      guard let converter else {
        guard offset < pcm.count else { return nil }
        guard let chunk = read(16_000) else { throw Self.failure }
        return AnalyzerInput(buffer: chunk)
      }
      let format = converter.outputFormat
      guard let chunk = AVAudioPCMBuffer(
        pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate))
      else { throw Self.failure }
      var error: NSError?
      let status = converter.convert(to: chunk, error: &error) { [self] count, state in
        guard offset < pcm.count else { state.pointee = .endOfStream; return nil }
        guard let samples = read(count, reuse: true) else { state.pointee = .noDataNow; return nil }
        state.pointee = .haveData
        return samples
      }
      guard status != .error && status != .inputRanDry else { throw Self.failure }
      if status == .endOfStream && chunk.frameLength == 0 { return nil }
      guard chunk.frameLength > 0 else { throw Self.failure }
      return AnalyzerInput(buffer: chunk)
    }

    private func read(_ requested: AVAudioFrameCount, reuse: Bool = false) -> AVAudioPCMBuffer? {
      let frames = min(Int(requested), (pcm.count - offset) / 2)
      guard frames > 0 else { return nil }
      let block: AVAudioPCMBuffer
      if reuse, let existing = scratch, existing.frameCapacity >= AVAudioFrameCount(frames) {
        block = existing
      } else {
        guard let created = AVAudioPCMBuffer(
          pcmFormat: source, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        if reuse { scratch = created }
        block = created
      }
      guard let samples = block.int16ChannelData?[0] else { return nil }
      let start = pcm.startIndex + offset
      pcm.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples, count: frames * 2),
        from: start..<(start + frames * 2))
      block.frameLength = AVAudioFrameCount(frames)
      offset += frames * 2
      return block
    }
  }
}
