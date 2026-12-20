@preconcurrency import CoreML
import FluidAudio
import Foundation
import YapperCore

/// Parakeet TDT recognition with a language prompt between the encoder and the decoder, as
/// Klang's Norwegian model uses to choose Bokmål or Nynorsk. FluidAudio decodes the encoder's own
/// output and has no step in between, so this runs the model's parts itself: preprocessor,
/// encoder, prompt, then the decoding loop in `Transducer`.
struct PromptedParakeet: @unchecked Sendable {
  /// Samples the encoder takes at once: 15 seconds at 16 kHz.
  static let window = 240_000
  /// The id after the last word piece of the Parakeet v3 vocabulary.
  private static let blank = 8192

  private let preprocessor: MLModel
  private let encoder: MLModel
  private let prompt: MLModel
  private let decoder: MLModel
  private let joint: MLModel
  private let vocabulary: [Int: String]

  /// `models` are the parts FluidAudio loaded from `folder`. The prompt model sits beside them.
  init(models: AsrModels, folder: URL) throws {
    guard let encoder = models.encoder else {
      throw Problem("This speech model cannot write the selected language.")
    }
    preprocessor = models.preprocessor
    self.encoder = encoder
    decoder = models.decoder
    joint = models.joint
    vocabulary = models.vocabulary
    prompt = try MLModel(
      contentsOf: folder.appendingPathComponent("Prompt.mlmodelc"),
      configuration: models.configuration)
  }

  /// Text for up to 15 seconds of mono 16 kHz samples. Longer input is cut off at 15 seconds, so
  /// the caller splits a recording first.
  func transcribe(_ samples: [Float], promptIndex: Int) throws -> String {
    let count = min(samples.count, Self.window)
    guard count > 0 else { return "" }

    // The encoder takes a fixed 15 seconds. The length tells it where the audio ends.
    let audio = try MLMultiArray(shape: [1, NSNumber(value: Self.window)], dataType: .float32)
    audio.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
      buffer.initialize(repeating: 0)
      for index in 0..<count { buffer[index] = samples[index] }
    }
    let features = try preprocessor.prediction(
      from: try provider(["audio_signal": audio, "audio_length": try integers([count])]))
    let encoded = try encoder.prediction(
      from: try provider([
        "mel": try value("mel", in: features), "mel_length": try value("mel_length", in: features),
      ]))
    let length = try array("encoder_length", in: encoded)[0].intValue
    let prompted = try prompt.prediction(
      from: try provider([
        "encoder_states": try value("encoder_states", in: encoded),
        "prompt_index": try integers([promptIndex]),
      ]))
    let states = try array("encoder", in: prompted)
    // [1, hidden, frames]
    guard states.shape.count == 3, states.dataType == .float32 else {
      throw Problem("On-device recognition failed. The speech model has an unexpected layout.")
    }
    let hidden = states.shape[1].intValue
    let frames = min(length, states.shape[2].intValue)
    let hiddenStride = states.strides[1].intValue
    let frameStride = states.strides[2].intValue

    let frame = try MLMultiArray(shape: [1, NSNumber(value: hidden), 1], dataType: .float32)
    let frameValue = MLFeatureValue(multiArray: frame)
    let zeros = try MLMultiArray(shape: [2, 1, 640], dataType: .float32)
    zeros.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
      buffer.initialize(repeating: 0)
    }
    let silence = Prediction(
      projection: MLFeatureValue(multiArray: zeros), hidden: MLFeatureValue(multiArray: zeros),
      cell: MLFeatureValue(multiArray: zeros))

    let tokens = try Transducer.decode(
      frames: frames, blank: Self.blank, start: try advance(Self.blank, from: silence),
      advance: { token, state in try advance(token, from: state) },
      joint: { index, state in
        states.withUnsafeBufferPointer(ofType: Float.self) { source in
          frame.withUnsafeMutableBufferPointer(ofType: Float.self) { target, _ in
            for unit in 0..<hidden {
              target[unit] = source[unit * hiddenStride + index * frameStride]
            }
          }
        }
        let decision = try joint.prediction(
          from: try provider(["encoder_step": frameValue, "decoder_step": state.projection]))
        return (
          token: try array("token_id", in: decision)[0].intValue,
          duration: try array("duration", in: decision)[0].intValue
        )
      })
    return Transducer.text(of: tokens, vocabulary: vocabulary)
  }

  /// The prediction network's output and memory after a token.
  private struct Prediction {
    let projection: MLFeatureValue
    let hidden: MLFeatureValue
    let cell: MLFeatureValue
  }

  private func advance(_ token: Int, from state: Prediction) throws -> Prediction {
    let targets = try MLMultiArray(shape: [1, 1], dataType: .int32)
    targets[0] = NSNumber(value: Int32(token))
    let output = try decoder.prediction(
      from: try provider([
        "targets": targets, "target_length": try integers([1]), "h_in": state.hidden,
        "c_in": state.cell,
      ]))
    return Prediction(
      projection: try value("decoder", in: output), hidden: try value("h_out", in: output),
      cell: try value("c_out", in: output))
  }

  private func integers(_ values: [Int]) throws -> MLMultiArray {
    let array = try MLMultiArray(shape: [NSNumber(value: values.count)], dataType: .int32)
    for (index, value) in values.enumerated() { array[index] = NSNumber(value: Int32(value)) }
    return array
  }

  private func provider(_ inputs: [String: Any]) throws -> MLDictionaryFeatureProvider {
    try MLDictionaryFeatureProvider(dictionary: inputs)
  }

  private func value(_ name: String, in output: any MLFeatureProvider) throws -> MLFeatureValue {
    guard let value = output.featureValue(for: name) else {
      throw Problem("On-device recognition failed. The speech model has no \(name) output.")
    }
    return value
  }

  private func array(_ name: String, in output: any MLFeatureProvider) throws -> MLMultiArray {
    guard let array = try value(name, in: output).multiArrayValue else {
      throw Problem("On-device recognition failed. The speech model has no \(name) output.")
    }
    return array
  }
}
