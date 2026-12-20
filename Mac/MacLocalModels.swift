#if os(macOS)
  import AppKit
  import YapperCore

  /// The On-device model chooser in Mac Settings: Apple speech or a downloaded model, with
  /// download, progress, removal and the model's credit.
  @MainActor
  final class MacLocalModelsView: NSStackView {
    /// Called with `LocalModels.appleSpeech` or a catalog model id when the user picks one.
    var onSelect: ((String) -> Void)?

    private var selected: String?
    private var languages: [String]?
    private var initialized = false
    private var rows: [Row] = []
    private var pendingAutoSelect: Set<String> = []

    private let rowsStack = NSStackView()
    private let noteLabel = makeMacLabel(
      "", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
    private let creditsStack = NSStackView()

    override init(frame: NSRect) {
      super.init(frame: frame)
      setUp()
    }

    required init?(coder: NSCoder) {
      super.init(coder: coder)
      setUp()
    }

    private func setUp() {
      orientation = .vertical
      alignment = .leading
      spacing = 6
      translatesAutoresizingMaskIntoConstraints = false
      rowsStack.orientation = .vertical
      rowsStack.alignment = .leading
      rowsStack.spacing = 6
      rowsStack.translatesAutoresizingMaskIntoConstraints = false
      creditsStack.orientation = .vertical
      creditsStack.alignment = .leading
      creditsStack.spacing = 6
      creditsStack.translatesAutoresizingMaskIntoConstraints = false
      addArrangedSubview(rowsStack)
      addArrangedSubview(noteLabel)
      addArrangedSubview(creditsStack)
      rowsStack.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      noteLabel.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      creditsStack.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      buildCredits()
    }

    /// Shows `selected` as the current choice. `languages` are the user's dictation languages.
    func update(selected: String, languages: [String]) {
      let firstUse = !initialized
      let selectionChanged = self.selected != selected
      let languagesChanged = self.languages != languages
      self.selected = selected
      self.languages = languages
      if firstUse {
        initialized = true
        OnDeviceSpeech.library.onChange = { [weak self] in self?.render() }
        OnDeviceSpeech.library.refresh()
        rebuildRows()
      } else if languagesChanged {
        rebuildRows()
      }
      if firstUse || selectionChanged || languagesChanged {
        render()
      }
    }

    private func rebuildRows() {
      for view in rowsStack.arrangedSubviews {
        rowsStack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }
      rows = []
      let matched = LocalModels.matching(languages: languages ?? [])
      let rest = LocalModels.all.filter { !matched.contains($0) }
      var ordered: [LocalModel] = matched + rest
      // Deduplicate defensively, preserving order.
      var seen = Set<String>()
      ordered = ordered.filter { seen.insert($0.id).inserted }
      rows.append(Row(owner: self, id: LocalModels.appleSpeech, model: nil))
      for model in ordered {
        rows.append(Row(owner: self, id: model.id, model: model))
      }
      for row in rows {
        rowsStack.addArrangedSubview(row.view)
        row.view.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
      }
    }

    private func render() {
      guard initialized else { return }
      let library = OnDeviceSpeech.library
      var anyDownloading = false
      for row in rows {
        row.radio.state = (selected == row.id) ? .on : .off
        guard let model = row.model else {
          row.radio.isEnabled = true
          row.secondary.stringValue = "Built into macOS. No download."
          row.secondary.textColor = .secondaryLabelColor
          row.downloadButton.isHidden = true
          row.downloadControls.isHidden = true
          row.removeButton.isHidden = true
          row.tryAgainButton.isHidden = true
          continue
        }
        let status = library.status(of: model)
        let wasDownloading = row.wasDownloading
        row.wasDownloading = if case .downloading = status { true } else { false }
        switch status {
        case .missing:
          row.radio.isEnabled = false
          row.secondary.stringValue = model.summary
          row.secondary.textColor = .secondaryLabelColor
          row.downloadButton.isHidden = false
          row.downloadControls.isHidden = true
          row.removeButton.isHidden = true
          row.tryAgainButton.isHidden = true
        case .downloading(let fraction):
          anyDownloading = true
          row.radio.isEnabled = false
          row.secondary.stringValue = model.summary
          row.secondary.textColor = .secondaryLabelColor
          row.downloadButton.isHidden = true
          row.downloadControls.isHidden = false
          row.removeButton.isHidden = true
          row.tryAgainButton.isHidden = true
          row.progress.doubleValue = fraction
          row.percentLabel.stringValue = "\(Int((fraction * 100).rounded()))%"
        case .installed:
          row.radio.isEnabled = true
          row.secondary.stringValue = model.summary
          row.secondary.textColor = .secondaryLabelColor
          row.downloadButton.isHidden = true
          row.downloadControls.isHidden = true
          row.removeButton.isHidden = false
          row.tryAgainButton.isHidden = true
          if wasDownloading, pendingAutoSelect.contains(model.id), selected != model.id {
            pendingAutoSelect.remove(model.id)
            // Load it now so the first dictation does not wait for it.
            OnDeviceSpeech.warm(model)
            onSelect?(model.id)
            return
          }
        case .failed(let message):
          row.radio.isEnabled = false
          row.secondary.stringValue = message
          row.secondary.textColor = .systemRed
          row.downloadButton.isHidden = true
          row.downloadControls.isHidden = true
          // Deletes what an unfinished download left on disk.
          row.removeButton.isHidden = false
          row.tryAgainButton.isHidden = false
        }
      }
      updateNote(anyDownloading: anyDownloading)
    }

    private func updateNote(anyDownloading: Bool) {
      // Said before the first request, so the size and the host are known up front.
      var sentences = ["Models download from Hugging Face."]
      if anyDownloading {
        sentences.append("Keep Yapperly running until the download finishes.")
      }
      if let selected, let model = LocalModels.model(selected) {
        let chosen = languages ?? []
        if !chosen.isEmpty, !chosen.contains(where: { model.supports(language: $0) }) {
          sentences.append("\(model.title) does not cover the selected dictation language.")
        }
        // Only the audio: cleanup, translation and summaries can still send the text.
        sentences.append("\(model.title) recognizes speech on this Mac. Audio is not uploaded.")
      }
      let text = sentences.joined(separator: " ")
      noteLabel.stringValue = text
      noteLabel.isHidden = text.isEmpty
    }

    private func buildCredits() {
      for model in LocalModels.all {
        let line = makeMacLabel(
          model.credit,
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
        creditsStack.addArrangedSubview(line)
        let links = NSStackView()
        links.orientation = .horizontal
        links.alignment = .centerY
        links.spacing = 8
        links.translatesAutoresizingMaskIntoConstraints = false
        let licenseButton = LinkButton(
          title: "License", url: model.licenseURL, target: self, action: #selector(openLink(_:)))
        licenseButton.setAccessibilityLabel("\(model.title) license")
        let sourceButton = LinkButton(
          title: "Source", url: model.sourceURL, target: self, action: #selector(openLink(_:)))
        sourceButton.setAccessibilityLabel("\(model.title) source")
        links.addArrangedSubview(licenseButton)
        links.addArrangedSubview(sourceButton)
        creditsStack.addArrangedSubview(links)
      }
      creditsStack.addArrangedSubview(
        makeMacLabel(
          "Models are used as published, without changes. They run with FluidAudio by Fluid Inference, Apache License 2.0.",
          font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true))
    }

    // MARK: - Actions

    @objc private func radioPicked(_ sender: NSButton) {
      guard let row = (sender as? RowButton)?.row else { return }
      pendingAutoSelect.removeAll()
      onSelect?(row.id)
    }

    @objc private func downloadPicked(_ sender: NSButton) {
      guard let model = (sender as? RowButton)?.row?.model else { return }
      pendingAutoSelect.insert(model.id)
      OnDeviceSpeech.library.download(model)
      render()
    }

    @objc private func cancelPicked(_ sender: NSButton) {
      guard let model = (sender as? RowButton)?.row?.model else { return }
      OnDeviceSpeech.library.cancel(model)
      render()
    }

    private func confirmRemoval(of model: LocalModel) {
      let alert = NSAlert()
      alert.messageText = "Remove \(model.title)?"
      alert.informativeText = "Its files are deleted from this Mac. You can download it again."
      alert.addButton(withTitle: "Remove")
      alert.addButton(withTitle: "Cancel")
      if let window {
        alert.beginSheetModal(for: window) { [weak self] response in
          if response == .alertFirstButtonReturn { self?.remove(model) }
        }
      } else if alert.runModal() == .alertFirstButtonReturn {
        remove(model)
      }
    }

    @objc private func removePicked(_ sender: NSButton) {
      guard let model = (sender as? RowButton)?.row?.model else { return }
      // Nothing usable is lost when the download never finished, so no confirmation. A complete
      // model that an update added files to is a different matter.
      if case .failed = OnDeviceSpeech.library.status(of: model),
        !OnDeviceSpeech.store.wasInstalled(model)
      {
        remove(model)
        return
      }
      confirmRemoval(of: model)
    }

    private func remove(_ model: LocalModel) {
      if selected == model.id { onSelect?(LocalModels.appleSpeech) }
      OnDeviceSpeech.library.remove(model)
      Task { await OnDeviceSpeech.unload() }
      render()
    }

    @objc private func openLink(_ sender: NSButton) {
      guard let url = (sender as? LinkButton)?.url else { return }
      NSWorkspace.shared.open(url)
    }

    /// A borderless button drawn as a link.
    private final class LinkButton: NSButton {
      private(set) var url: URL?

      convenience init(title: String, url: URL, target: AnyObject?, action: Selector) {
        self.init(title: title, target: target, action: action)
        self.url = url
        isBordered = false
        attributedTitle = NSAttributedString(
          string: title,
          attributes: [
            .foregroundColor: NSColor.linkColor, .font: NSFont.systemFont(ofSize: 11),
            .underlineStyle: NSUnderlineStyle.single.rawValue,
          ])
      }
    }

    /// A button that knows which row it belongs to.
    private final class RowButton: NSButton {
      weak var row: Row?
    }

    // MARK: - Row

    @MainActor
    private final class Row {
      let id: String
      let model: LocalModel?
      /// The title line with its controls, and the description under it.
      let view = NSStackView()
      let radio: RowButton
      let secondary = makeMacLabel(
        "", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
      let downloadButton: RowButton
      let downloadControls = NSStackView()
      let progress = NSProgressIndicator()
      let percentLabel = makeMacLabel(
        "0%", font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
      let removeButton: RowButton
      let tryAgainButton: RowButton
      var wasDownloading = false

      init(owner: MacLocalModelsView, id: String, model: LocalModel?) {
        self.id = id
        self.model = model
        let title = model?.title ?? "Apple speech"
        radio = RowButton(
          radioButtonWithTitle: title, target: owner,
          action: #selector(MacLocalModelsView.radioPicked(_:)))
        let size = ByteCountFormatter.string(fromByteCount: model?.bytes ?? 0, countStyle: .file)
        downloadButton = RowButton(
          title: "Download · \(size)", target: owner,
          action: #selector(MacLocalModelsView.downloadPicked(_:)))
        let cancelButton = RowButton(
          title: "Cancel", target: owner, action: #selector(MacLocalModelsView.cancelPicked(_:)))
        removeButton = RowButton(
          title: "Remove", target: owner, action: #selector(MacLocalModelsView.removePicked(_:)))
        tryAgainButton = RowButton(
          title: "Try again", target: owner,
          action: #selector(MacLocalModelsView.downloadPicked(_:)))

        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.controlSize = .small
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.widthAnchor.constraint(equalToConstant: 120).isActive = true
        progress.setAccessibilityLabel("\(title) download")

        downloadControls.orientation = .horizontal
        downloadControls.alignment = .centerY
        downloadControls.spacing = 8
        downloadControls.addArrangedSubview(progress)
        downloadControls.addArrangedSubview(percentLabel)
        downloadControls.addArrangedSubview(cancelButton)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let line = NSStackView()
        line.orientation = .horizontal
        line.alignment = .centerY
        line.spacing = 8
        line.addArrangedSubview(radio)
        line.addArrangedSubview(spacer)
        for control in [downloadButton, downloadControls, removeButton, tryAgainButton] as [NSView] {
          control.isHidden = true
          line.addArrangedSubview(control)
        }

        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 2
        view.translatesAutoresizingMaskIntoConstraints = false
        view.addArrangedSubview(line)
        view.addArrangedSubview(secondary)
        line.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        // Line the description up with the radio's title.
        view.setCustomSpacing(2, after: line)
        secondary.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor).isActive = true

        for button in [radio, downloadButton, cancelButton, removeButton, tryAgainButton] {
          button.row = self
          if button !== radio { button.controlSize = .small }
        }
        // Every row has the same buttons, so VoiceOver needs the model's name on each.
        downloadButton.setAccessibilityLabel("Download \(title), \(size)")
        cancelButton.setAccessibilityLabel("Cancel downloading \(title)")
        removeButton.setAccessibilityLabel("Remove \(title)")
        tryAgainButton.setAccessibilityLabel("Try downloading \(title) again")
      }
    }
  }
#endif
