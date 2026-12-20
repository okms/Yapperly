import FluidAudio
import Foundation
import YapperCore

/// Runs a downloaded Core ML speech model on this device. Audio and text stay here: nothing in
/// this file opens a network connection, and the model is loaded only from the given folder.
actor ModelSpeech {
  static let shared = ModelSpeech()

  private var loaded: (key: String, manager: AsrManager, models: AsrModels, folder: URL)?
  /// The same model with its language prompt, built when a take first needs it.
  private var prompted: PromptedParakeet?
  private var last: Task<Void, Never>?

  /// Loads the model so the first dictation does not pay for it. Core ML compiles the model for
  /// this device on first load, which can take several seconds.
  func prepare(_ model: LocalModel, directory: URL) async throws {
    try await inTurn { _ = try await self.manager(for: model, directory: directory) }
  }

  /// Mono 16 kHz signed 16-bit PCM in, text out. `language` is the dictation language: a model
  /// with a language prompt writes that language, for example Nynorsk instead of Bokmål.
  func transcribe(_ pcm: Data, model: LocalModel, directory: URL, language: String) async throws
    -> String
  {
    guard !pcm.isEmpty, pcm.count.isMultiple(of: 2) else {
      throw Problem("On-device speech could not read this recording.")
    }
    return try await inTurn {
      if let prompt = model.promptIndex(for: language) {
        return try await self.recognize(pcm, model: model, directory: directory, prompt: prompt)
      }
      return try await self.recognize(pcm, model: model, directory: directory)
    }
  }

  /// Frees the loaded model, for example under memory pressure or after its files are deleted.
  /// Work that is already running or waiting finishes first.
  func unload() async {
    try? await inTurn { await self.drop() }
  }

  /// Runs one piece of work at a time, in call order. An actor alone does not give that: its
  /// methods interleave at every await, so a memory warning could free the model in the middle of
  /// a transcription and a warm-up could race the first take into loading the model twice.
  private func inTurn<Value: Sendable>(
    _ work: @escaping @Sendable () async throws -> Value
  ) async throws -> Value {
    let previous = last
    let task = Task {
      await previous?.value
      try Task.checkCancellation()
      return try await work()
    }
    last = Task { _ = try? await task.value }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  /// The user's dictionary is deliberately not passed as bias terms. With FluidAudio 0.18.7,
  /// twenty or more terms appended a stray fragment of one of them to a Norwegian transcript.
  private func recognize(_ pcm: Data, model: LocalModel, directory: URL) async throws -> String {
    let manager = try await manager(for: model, directory: directory)
    let samples = Self.samples(pcm)
    let result: ASRResult
    do {
      let layers = await manager.decoderLayerCount
      var state = try TdtDecoderState(decoderLayers: layers)
      result = try await manager.transcribe(samples, decoderState: &state)
    } catch ASRError.invalidAudioData {
      // Less than 300 ms of audio.
      throw Problem("No speech was recognized.", reason: .noSpeech)
    } catch let error as CancellationError {
      throw error
    } catch {
      throw Problem("On-device recognition failed. \(error.localizedDescription)")
    }
    let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw Problem("No speech was recognized.", reason: .noSpeech) }
    return text
  }

  /// The same recognition with the model's language prompt. FluidAudio cannot run that step, so
  /// the recording is cut at pauses into pieces the encoder takes whole, and each piece is decoded
  /// on its own.
  private func recognize(_ pcm: Data, model: LocalModel, directory: URL, prompt: Int) async throws
    -> String
  {
    _ = try await manager(for: model, directory: directory)
    // FluidAudio's own lower limit, so both paths answer a tap the same way.
    guard pcm.count >= 9_600 else { throw Problem("No speech was recognized.", reason: .noSpeech) }
    var parts = [String]()
    do {
      let recognizer = try promptedModel()
      // The encoder takes fifteen seconds. A leftover under one second joins the window before
      // it: on its own it could be too short for the model to measure.
      for range in AudioSegments.ranges(in: pcm, seconds: 14, absorbingTailUnder: 1) {
        try Task.checkCancellation()
        let text = try recognizer.transcribe(Self.samples(pcm[range]), promptIndex: prompt)
        if !text.isEmpty { parts.append(text) }
      }
    } catch let error as CancellationError {
      throw error
    } catch let problem as Problem {
      throw problem
    } catch {
      throw Problem("On-device recognition failed. \(error.localizedDescription)")
    }
    guard !parts.isEmpty else { throw Problem("No speech was recognized.", reason: .noSpeech) }
    return parts.joined(separator: " ")
  }

  private func promptedModel() throws -> PromptedParakeet {
    if let prompted { return prompted }
    guard let loaded else { throw Problem("On-device recognition failed. No model is loaded.") }
    let recognizer = try PromptedParakeet(models: loaded.models, folder: loaded.folder)
    prompted = recognizer
    return recognizer
  }

  private static func samples(_ pcm: Data) -> [Float] {
    var samples = [Float](repeating: 0, count: pcm.count / 2)
    pcm.withUnsafeBytes { bytes in
      for index in samples.indices {
        let value = bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)
        samples[index] = Float(Int16(littleEndian: value)) / 32768
      }
    }
    return samples
  }

  private func drop() async {
    await loaded?.manager.cleanup()
    loaded = nil
    prompted = nil
  }

  private func manager(for model: LocalModel, directory: URL) async throws -> AsrManager {
    let key = model.id + "@" + model.revision
    if let loaded, loaded.key == key { return loaded.manager }
    await drop()
    let models: AsrModels
    do {
      switch model.runtime {
      case .parakeetV3: models = try AsrModels.loadLocal(from: directory, version: .v3)
      }
    } catch {
      throw Problem(
        "\(model.title) could not be loaded. Download it again in Settings. \(error.localizedDescription)")
    }
    let manager = AsrManager()
    do {
      try await manager.loadModels(models)
    } catch {
      throw Problem("\(model.title) could not be loaded. \(error.localizedDescription)")
    }
    loaded = (key, manager, models, directory)
    return manager
  }
}
