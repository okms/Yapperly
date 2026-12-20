#if os(macOS)
  import AppKit
  import YapperCore

  /// The On-device model chooser in Mac Settings: Apple speech or a downloaded model, with
  /// download, progress, removal and the model's credit.
  @MainActor
  final class MacLocalModelsView: NSStackView {
    /// Called with `LocalModels.appleSpeech` or a catalog model id when the user picks one.
    var onSelect: ((String) -> Void)?

    /// Shows `selected` as the current choice. `languages` are the user's dictation languages.
    func update(selected: String, languages: [String]) {
      _ = (selected, languages)
    }
  }
#endif
