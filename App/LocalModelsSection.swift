import SwiftUI
import YapperCore

/// The On-device part of the speech model page: Apple speech or a downloaded model, with download,
/// progress, removal and the model's credit.
struct LocalModelsSection: View {
  @Binding var options: Options
  @State private var pendingAutoSelect: Set<String> = []

  private var library: LocalModelLibrary { OnDeviceSpeech.library }

  private var orderedModels: [LocalModel] {
    let matching = LocalModels.matching(languages: options.languageChoices)
    let matchingIDs = Set(matching.map(\.id))
    return matching + LocalModels.all.filter { !matchingIDs.contains($0.id) }
  }

  private var footerSentences: [String] {
    // Said before the first request, so the size, the host and the connection are known up front.
    var sentences = [
      "Models download from Hugging Face over your current connection, including mobile data."
    ]
    if orderedModels.contains(where: isDownloading) {
      sentences.append(
        "The download continues if you leave Yapperly or lock the screen. Without a connection it waits for one.")
    }
    if let note = options.localModelLanguageNote { sentences.append(note) }
    if options.keyboardUsesAppleSpeechInstead, let selected = options.localModel {
      sentences.append("The Yapperly keyboard's own Dictate button still uses Apple speech. Dictation started in the app uses \(selected.shortTitle).")
    }
    if let note = options.localAudioNote { sentences.append(note) }
    return sentences
  }

  private func isDownloading(_ model: LocalModel) -> Bool {
    if case .downloading = library.status(of: model) { return true }
    return false
  }

  var body: some View {
    Section {
      Button {
        pendingAutoSelect.removeAll()
        options.model = LocalModels.appleSpeech
      } label: {
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            Text("Apple speech")
            Text("Built into iOS. No download.").font(.footnote).foregroundStyle(.secondary)
          }
          Spacer()
          if options.model == LocalModels.appleSpeech {
            Image(systemName: "checkmark").foregroundStyle(.secondary)
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Apple speech")
      .accessibilityAddTraits(options.model == LocalModels.appleSpeech ? .isSelected : [])

      ForEach(orderedModels) { model in
        ModelRow(
          model: model, options: $options, pendingAutoSelect: $pendingAutoSelect,
          onUserSelection: { pendingAutoSelect.removeAll() })
      }
    } header: {
      Text("Recognizer")
    } footer: {
      Text(footerSentences.joined(separator: " "))
    }
    .onAppear { library.refresh() }

    if !LocalModels.all.isEmpty {
      Section {
        ForEach(LocalModels.all) { model in
          VStack(alignment: .leading, spacing: 4) {
            Text(model.credit)
            HStack(spacing: 16) {
              Link("License", destination: model.licenseURL)
              Link("Source", destination: model.sourceURL)
            }
          }
        }
      } header: {
        Text("Credits")
      } footer: {
        Text(
          "Models are used as published, without changes. They run with FluidAudio by Fluid Inference, Apache License 2.0."
        )
      }
    }
  }
}

private struct ModelRow: View {
  let model: LocalModel
  @Binding var options: Options
  @Binding var pendingAutoSelect: Set<String>
  let onUserSelection: () -> Void
  @State private var showingRemoveConfirmation = false

  private var library: LocalModelLibrary { OnDeviceSpeech.library }
  private var status: LocalModelStatus { library.status(of: model) }
  private var isSelected: Bool { options.model == model.id }
  private var isSelectable: Bool { status == .installed }

  private var formattedSize: String {
    ByteCountFormatter.string(fromByteCount: model.bytes, countStyle: .file)
  }

  private var accessibilityLabel: String {
    switch status {
    case .missing: return "\(model.title), not downloaded"
    case .downloading(let fraction):
      return "\(model.title), downloading, \(Int((fraction * 100).rounded())) percent"
    case .installed:
      return isSelected ? "\(model.title), installed, selected" : "\(model.title), installed"
    case .failed(let message): return "\(model.title), \(message)"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text(model.title)
          Text(model.summary).font(.footnote).foregroundStyle(.secondary)
        }
        Spacer()
        if isSelected {
          Image(systemName: "checkmark").foregroundStyle(.secondary)
        }
      }
      // One VoiceOver element for the description. The buttons below stay separate elements.
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(accessibilityLabel)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
      .accessibilityAddTraits(isSelectable ? .isButton : [])
      .accessibilityAction { select() }
      .accessibilityActions {
        if status == .installed {
          Button("Remove", role: .destructive) { showingRemoveConfirmation = true }
        }
        if case .failed = status {
          Button("Remove", role: .destructive) {
            if OnDeviceSpeech.store.wasInstalled(model) {
              showingRemoveConfirmation = true
            } else {
              removeFiles()
            }
          }
        }
      }
      statusContent
    }
    .contentShape(Rectangle())
    .onTapGesture { select() }
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      if status == .installed {
        Button("Remove", role: .destructive) { showingRemoveConfirmation = true }
      }
    }
    .confirmationDialog(
      "Remove \(model.title)?", isPresented: $showingRemoveConfirmation, titleVisibility: .visible
    ) {
      Button("Remove", role: .destructive) { removeFiles() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Its files are deleted from this device. You can download it again.")
    }
    .onChange(of: library.status(of: model)) { _, newValue in
      // Picking any row clears the pending set, so a download that finishes after the user
      // chose something else never takes the selection back.
      if newValue == .installed, pendingAutoSelect.remove(model.id) != nil {
        options.model = model.id
        // Load it now, while the app is in front, so the first dictation does not wait for it.
        OnDeviceSpeech.warm(model)
      }
    }
  }

  /// Deletes the model's files. The choice goes back to Apple speech when this model was selected.
  private func removeFiles() {
    if isSelected { options.model = LocalModels.appleSpeech }
    library.remove(model)
    Task { await OnDeviceSpeech.unload() }
  }

  private func select() {
    guard isSelectable else { return }
    onUserSelection()
    options.model = model.id
  }

  @ViewBuilder
  private var statusContent: some View {
    switch status {
    case .missing:
      Button("Download · \(formattedSize)") {
        pendingAutoSelect.insert(model.id)
        library.download(model)
      }
      .buttonStyle(.borderless)
      .accessibilityLabel("Download \(model.title), \(formattedSize)")
    case .downloading(let fraction):
      HStack(spacing: 8) {
        ProgressView(value: fraction)
        Text("\(Int((fraction * 100).rounded()))%").font(.footnote).foregroundStyle(.secondary)
        Button("Cancel") { library.cancel(model) }
          .buttonStyle(.borderless)
          .accessibilityLabel("Cancel downloading \(model.title)")
      }
    case .installed:
      Button("Remove", role: .destructive) { showingRemoveConfirmation = true }
        .buttonStyle(.borderless)
        .accessibilityLabel("Remove \(model.title)")
    case .failed(let message):
      VStack(alignment: .leading, spacing: 4) {
        Text(message).font(.footnote).foregroundStyle(.red)
        HStack(spacing: 16) {
          Button("Try again") {
            pendingAutoSelect.insert(model.id)
            library.download(model)
          }
          .buttonStyle(.borderless)
          .accessibilityLabel("Try downloading \(model.title) again")
          // Deletes what an unfinished download left on disk. Nothing usable is lost, so no
          // confirmation, unless this was a complete model that an update added files to.
          Button("Remove", role: .destructive) {
            if OnDeviceSpeech.store.wasInstalled(model) {
              showingRemoveConfirmation = true
            } else {
              removeFiles()
            }
          }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove \(model.title)")
        }
      }
    }
  }
}
