import Foundation

extension Options {
  /// The downloadable model selected for on-device speech. Nil for Apple Speech and for cloud routes.
  public var localModel: LocalModel? {
    route == .apple ? LocalModels.model(model) : nil
  }
  /// True when the on-device route uses Apple's recognizer rather than a downloaded model.
  public var usesAppleSpeech: Bool { route == .apple && localModel == nil }
  /// The model as menus and the dictation panel name it: a downloaded model's title, otherwise the model id.
  public var modelTitle: String { localModel?.title ?? model }
  /// The language a downloaded model is asked to write: the on-device dictation language, or on
  /// Auto the first of the device's preferred languages that the model covers, else the first of
  /// them. Empty when neither is known.
  public func modelLanguage(device preferred: [String]) -> String {
    guard localLanguage.isEmpty else { return localLanguage }
    if let localModel, let covered = preferred.first(where: localModel.supports(language:)) {
      return covered
    }
    return preferred.first ?? ""
  }
  /// Longest stretch of audio, in seconds, sent to the recognizer in one request after recording: 45 for Apple Speech, 300 otherwise.
  public var segmentSeconds: Int { usesAppleSpeech ? 45 : 300 }
  /// A sentence for settings when a downloaded model is selected and it covers none of `languageChoices`, e.g. "Pianissimo Danish does not cover Norwegian Bokmål or English." Nil otherwise, and nil when `languageChoices` is empty (Auto).
  public var localModelLanguageNote: String? {
    guard let localModel, !languageChoices.isEmpty,
      !languageChoices.contains(where: localModel.supports(language:))
    else { return nil }
    let locale = Locale(identifier: "en")
    let names = languageChoices.map { tag in
      locale.localizedString(forIdentifier: tag) ?? tag
    }
    let joined: String
    switch names.count {
    case 1: joined = names[0]
    case 2: joined = names[0] + " or " + names[1]
    default:
      joined = names.dropLast().joined(separator: ", ") + ", or " + (names.last ?? "")
    }
    return "\(localModel.title) does not cover \(joined)."
  }
}

extension Options {
  /// True when the keyboard cannot run the selected on-device model and uses Apple speech instead.
  /// The keyboard extension does not link the model runtime, so only dictation that runs in the
  /// app uses a downloaded model.
  public var keyboardUsesAppleSpeechInstead: Bool { localModel != nil }

  /// The keyboard uses Apple Speech for every local model, including downloaded ones.
  public var keyboardPreparationLocale: Locale? {
    guard route.isLocal else { return nil }
    return languageChoices.first.map { Locale(identifier: $0) } ?? .current
  }

  /// These settings as the keyboard runs them.
  var forKeyboard: Options {
    guard keyboardUsesAppleSpeechInstead else { return self }
    var settings = self
    settings.model = LocalModels.appleSpeech
    return settings
  }
}

extension Options {
  /// What happens to the user's dictionary terms on the selected speech route.
  public var speechHintSupport: String {
    localModel == nil
      ? route.speechHintSupport : "A downloaded model does not use dictionary terms as hints."
  }
}

extension Options {
  /// The recognizer that runs on this device for the On-device route, as notes name it.
  public var localRecognizerName: String { localModel?.title ?? "Apple Speech" }

  /// How the selected speech route and model use opt-in cursor context.
  public var cursorContextSupport: ProviderContextSupport {
    guard localModel != nil else { return route.cursorContextSupport }
    return ProviderContextSupport(
      level: .unused,
      badge: "Cursor context: not used by this model",
      summary: "A downloaded model takes no hints, so cursor context changes nothing for speech.")
  }
}

extension Options {
  /// What the settings check does for the On-device route, as the note beside its button says.
  public var localCheckNote: String {
    guard let localModel else {
      return "Checks Speech Recognition access and on-device language support."
    }
    return "Loads \(localModel.title) to check that it runs on this device."
  }
  /// What setup says about the On-device route.
  public var localSetupNote: String {
    guard let localModel else {
      return
        "No API key is needed. Speech Recognition permission is requested when you start. Audio stays on this device."
    }
    return
      "No API key is needed. \(localModel.title) recognizes speech on this device. Audio stays on this device."
  }
  /// The permissions setup says it will ask for.
  public var accessPromptNote: String {
    usesAppleSpeech
      ? "We’ll ask for microphone and Speech Recognition access when you start."
      : "We’ll ask for microphone access when you start dictating."
  }
  /// The privacy sentence under the model chooser while a downloaded model is selected. It speaks
  /// only for the audio: cleanup, translation and summaries can still send the text.
  public var localAudioNote: String? {
    localModel.map { "\($0.title) recognizes speech on this device. Audio is not uploaded." }
  }
}
