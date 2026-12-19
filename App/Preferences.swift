#if os(iOS)
import SwiftUI
import YapperCore

struct Preferences: View {
  let recorder: Recorder
  @State var options: Options
  @Environment(\.dismiss) private var dismiss
  @State private var keys: [String: String] = [:]
  @State private var stored: Set<String> = []
  @State private var message = ""
  @State private var checking = false
  @State private var failed = false
  @State private var showingCursorContextInfo = false

  #if os(macOS)
    @State private var shortcutKey =
      DictationKey(rawValue: UserDefaults.standard.string(forKey: "dictationKey") ?? "") ?? .command
    @State private var shortcutMode =
      DictationMode(rawValue: UserDefaults.standard.string(forKey: "dictationMode") ?? "") ?? .both
    @State private var pasteFallback = MacAccess.pasteFallback
    @State private var playSoundEffects = UserDefaults.standard.object(forKey: "playSoundEffects") as? Bool ?? true
    @State private var launchAtLogin = MacAccess.launchAtLogin
  #endif

  private var usesOther: Bool {
    options.route == .compatible || (options.usesTextProvider && options.editor == .compatible)
  }
  private var accounts: [String] {
    var list: [String] = []
    if !options.route.isLocal, let speech = try? options.account { list.append(speech) }
    if options.usesTextProvider, let editor = try? options.editorAccount, !list.contains(editor) {
      list.append(editor)
    }
    return list
  }
  private func name(_ account: String) -> String {
    switch account {
    case "google": "Google"
    case "deepgram": "Deepgram"
    case "xai": "xAI"
    case "https://api.openai.com/v1": "OpenAI"
    default: account
    }
  }
  var body: some View {
    NavigationStack {
      Form {
        #if os(macOS)
          Section("Dictation shortcut") {
            Picker("Key", selection: $shortcutKey) {
              ForEach(DictationKey.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Activation", selection: $shortcutMode) {
              ForEach(DictationMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if shortcutMode != .push {
              Text("Tap once to start. Tap again to finish.").font(.caption)
            }
            if shortcutMode != .toggle {
              Text("Hold until Listening, speak, then release to finish.").font(.caption)
            }
            if shortcutKey.modifier != nil {
              Text(
                "For a single modifier in other apps, allow Accessibility under Access below. Or choose ⌃⌥Space to use the clipboard without permission."
              ).font(.caption)
            }
            if shortcutKey == .command {
              Text("While Right Command dictation is active, press Shift + Right Command to paste and send with Enter.")
                .font(.caption)
            }
            Toggle("Allow automatic paste", isOn: $pasteFallback)
            Text("Uses ⌘V in the original text field for web and Electron editors such as Teams and T3 Code, or when other apps reject direct insertion. After a confirmed paste, Yapperly restores the previous clipboard when it can read it and you haven’t copied something else.")
              .font(.caption)
            Toggle("Play recording sounds", isOn: $playSoundEffects)
            Toggle("Launch at login", isOn: $launchAtLogin)
          }
        #endif
        Section("Voice") {
          Picker("Provider", selection: $options.route) {
            ForEach(Route.allCases, id: \.self) { route in Text(route.label).tag(route) }
          }
          DictationLanguages(selection: $options.languageChoices, onDevice: options.route.isLocal)
          if options.route.isLocal {
            Text("On-device speech keeps audio on this device. Availability depends on the selected language and installed speech assets.")
              .font(.footnote).foregroundStyle(.secondary)
            #if os(iOS)
              if #available(iOS 26.0, *) {
                KeyboardSetup(languages: options.languageChoices).id(options.localLanguage)
              }
            #endif
          } else {
            TextField("Speech model", text: $options.model)
            ModelBrowser(options: options, model: $options.model) { try key(options.account) }
          }
          Label(options.route.cursorContextSupport.badge, systemImage: "text.cursor")
            .font(.footnote)
            .foregroundStyle(.secondary)
          Text(options.disclosure).font(.footnote).foregroundStyle(.secondary)
        }
        Section("Keys on this device") {
          if usesOther {
            TextField("API base (include /v1)", text: $options.base)
            Text(
              "Use only a trusted HTTPS endpoint. Custom requests send your endpoint key to this address."
            ).font(.footnote).foregroundStyle(.secondary)
          }
          ForEach(accounts, id: \.self) { account in keyControls(account) }
        }
        #if os(iOS)
          if #available(iOS 26.0, *), !options.route.isLocal {
            Section {
              DisclosureGroup("Keyboard shortcuts") {
                keyboardShortcuts
              }
            }
          }
        #endif
        Section("Text") {
          Toggle("Clean up after dictation", isOn: $options.polish)
          #if os(iOS)
            if #available(iOS 26.0, *) {
              Toggle("Offer translation on the keyboard", isOn: $options.translate)
              if options.translate {
                Picker("Translate to", selection: $options.translationTarget) {
                  ForEach(TranslationTarget.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                Text(
                  "While you dictate on the keyboard, a second button finishes and inserts the text in this language. Translation also tidies the wording, with or without cleanup. The text provider’s key is shared with the keyboard through Keychain."
                ).font(.footnote).foregroundStyle(.secondary)
              }
            }
          #endif
          if options.usesTextProvider {
            Picker("Text provider", selection: $options.editor) {
              Text("Google Gemini").tag(Editor.google)
              Text("OpenAI compatible").tag(Editor.compatible)
            }
            TextModelPicker(options: options, model: $options.textModel) { try key(options.editorAccount) }
          }
          if options.polish {
            TextField("Cleanup instructions", text: $options.instruction, axis: .vertical).lineLimit(3...7)
            Button("Reset cleanup instructions") { options.instruction = Options().instruction }
          }
          if options.usesTextProvider {
            TextField("Your writing rules (optional)", text: $options.writingRules, axis: .vertical)
              .lineLimit(1...5)
            Text(
              "Added to cleanup and translation, for example “Never use em dashes.” Empty by default."
            ).font(.footnote).foregroundStyle(.secondary)
            Text(
              options.polish
                ? "The text provider receives your transcript, instructions and writing rules."
                : "The text provider receives your transcript and writing rules when you choose translation."
            ).font(.footnote).foregroundStyle(.secondary)
          }
          HStack(spacing: 6) {
            Text("Include cursor context")
            Button {
              showingCursorContextInfo = true
            } label: {
              Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Cursor context info")
            Spacer(minLength: 8)
            Toggle("Include cursor context", isOn: $options.cursorContext)
              .labelsHidden()
          }
          Text(
            "Sends a small window of surrounding text around the cursor to providers that support it. Password fields are always skipped."
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
        }
        Section {
          Button("Test connection", systemImage: "network") { Task { await check() } }
          Text(
            options.route.isLocal
              ? (options.usesTextProvider
                ? "Checks on-device speech and sends a sample sentence to your text provider. Charges may apply."
                : "Checks Speech Recognition access and on-device language support.")
              : "Tests Live setup or uploads one second of silence. Cleanup and translation use a sample sentence if enabled. Provider charges may apply."
          ).font(.footnote).foregroundStyle(.secondary)
          if checking { ProgressView() }
          if !message.isEmpty {
            Text(message).foregroundStyle(failed ? Color.red : Color.secondary)
          }
        }
        Section("Access") { ExtrasGuide(showSpeech: options.route.isLocal) }
      }
      .formStyle(.grouped)
      .autocorrectionDisabled()
      #if os(iOS)
        .textInputAutocapitalization(.never)
      #endif
      .disabled(checking)
      .navigationTitle("Settings")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(checking) }
      }
    }
    .onAppear { refresh() }
    .sheet(isPresented: $showingCursorContextInfo) {
      CursorContextInfoSheet()
    }
    .onChange(of: options) { message = "" }
    .onChange(of: keys) { message = "" }
    .onChange(of: accounts) {
      keys = keys.filter { accounts.contains($0.key) }
      refresh()
    }
    #if os(macOS)
      .frame(width: 510, height: 610)
    #endif
  }
  @ViewBuilder private func keyControls(_ account: String) -> some View {
    let provider = name(account)
    let saved = stored.contains(account)
    let label: String = saved ? "Replace saved \(provider) key" : "\(provider) API key"
    SecureField(label, text: Binding(get: { keys[account] ?? "" }, set: { keys[account] = $0 }))
    if saved {
      Button("Forget \(provider) key", role: .destructive) { remove(account) }
    }
  }

  #if os(iOS)
    private var shortcutSettings: [Options] {
      options.optionalKeyboardRoutes.compactMap { route in
        var candidate = options
        candidate.route = route
        guard (try? route.resolve(candidate.model)) != nil else { return nil }
        return candidate
      }
    }

    @ViewBuilder private var keyboardShortcuts: some View {
      let saved = shortcutSettings.filter { candidate in
        guard let account = try? candidate.account else { return false }
        return stored.contains(account)
      }
      Text("Tap the model on the keyboard to switch before recording. Your current provider includes Live and batch where available.")
        .font(.footnote).foregroundStyle(.secondary)
      if saved.isEmpty {
        Text("Save a key for another provider to add more shortcuts.")
          .font(.footnote).foregroundStyle(.secondary)
      } else {
        Text("Each switch shares that provider’s saved key with the keyboard through Keychain. Only the provider selected on the keyboard receives your recording.")
          .font(.footnote).foregroundStyle(.secondary)
        ForEach(saved, id: \.route) { candidate in
          Toggle(isOn: Binding(
            get: { options.hasKeyboardShortcut(candidate.route) },
            set: { options.setKeyboardShortcut(candidate.route, enabled: $0) }
          )) {
            VStack(alignment: .leading) {
              Text(candidate.route.label)
              Text(candidate.model).font(.caption).foregroundStyle(.secondary)
              if candidate.route == .compatible {
                Text(candidate.base).font(.caption).foregroundStyle(.secondary)
              }
            }
          }
        }
      }
    }
  #endif

  private func refresh() {
    var candidates = Set(accounts)
    #if os(iOS)
      candidates.formUnion(shortcutSettings.compactMap { try? $0.account })
    #endif
    stored = candidates.filter { Vault.contains($0) }
  }
  private func remove(_ account: String) {
    do {
      try Vault.save("", for: account)
      #if os(iOS)
        options.revokeKeyboardShortcuts(for: account)
        var saved = recorder.options
        saved.revokeKeyboardShortcuts(for: account)
        if saved != recorder.options { try recorder.save(saved) }
      #endif
      recorder.refreshAccess()
      keys[account] = nil
      refresh()
    } catch {
      failed = true
      message = error.localizedDescription
    }
  }
  private func key(_ account: String) throws -> String {
    let field = keys[account] ?? ""
    return try field.isEmpty ? Vault.read(account) : field
  }
  private func save() {
    do {
      if !usesOther { options.base = recorder.options.base }
      try options.validate()
      for account in accounts {
        if let value = keys[account] {
          guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Problem("Enter a valid key.")
          }
        }
      }
      #if os(macOS)
        let oldKey = DictationKey(rawValue: UserDefaults.standard.string(forKey: "dictationKey") ?? "") ?? .command
        let oldMode = DictationMode(rawValue: UserDefaults.standard.string(forKey: "dictationMode") ?? "") ?? .both
        let oldOptions = recorder.options
        let oldKeys = try Dictionary(uniqueKeysWithValues: accounts.map { ($0, try Vault.read($0)) })
        let oldLaunch = MacAccess.launchAtLogin
        let oldPaste = UserDefaults.standard.object(forKey: "pasteFallback") as? Bool
        let oldSounds = UserDefaults.standard.object(forKey: "playSoundEffects") as? Bool ?? true
        var operations: [() throws -> Void] = [
          {
            guard MacAccess.configure(shortcutKey, mode: shortcutMode) else {
              throw Problem("That shortcut is unavailable. Choose another key.")
            }
            UserDefaults.standard.set(shortcutKey.rawValue, forKey: "dictationKey")
            UserDefaults.standard.set(shortcutMode.rawValue, forKey: "dictationMode")
          },
          { try recorder.save(options) },
        ]
        var rollback: [() throws -> Void] = [
          {
            guard MacAccess.configure(oldKey, mode: oldMode) else {
              throw Problem("Could not restore the previous dictation shortcut.")
            }
            UserDefaults.standard.set(oldKey.rawValue, forKey: "dictationKey")
            UserDefaults.standard.set(oldMode.rawValue, forKey: "dictationMode")
          },
          { try recorder.save(oldOptions) },
        ]
        for account in accounts {
          guard let value = keys[account], !value.isEmpty else { continue }
          let previous = oldKeys[account] ?? ""
          operations.append { try Vault.save(value, for: account) }
          rollback.append { try Vault.save(previous, for: account) }
        }
        operations.append { try MacAccess.setLaunchAtLogin(launchAtLogin) }
        rollback.append { try MacAccess.setLaunchAtLogin(oldLaunch) }
        operations.append {
          UserDefaults.standard.set(pasteFallback, forKey: "pasteFallback")
          UserDefaults.standard.set(playSoundEffects, forKey: "playSoundEffects")
        }
        rollback.append {
          UserDefaults.standard.set(oldPaste, forKey: "pasteFallback")
          UserDefaults.standard.set(oldSounds, forKey: "playSoundEffects")
        }
        try TransactionalCommit.run(operations: operations, rollback: rollback)
      #else
        let oldOptions = recorder.options
        let editedAccounts = accounts.filter { !(keys[$0] ?? "").isEmpty }
        let oldKeys = try Dictionary(uniqueKeysWithValues: editedAccounts.map { ($0, try Vault.read($0)) })
        var operations: [() throws -> Void] = []
        var rollback: [() throws -> Void] = []
        for account in editedAccounts {
          guard let value = keys[account], !value.isEmpty else { continue }
          let previous = oldKeys[account] ?? ""
          operations.append { try Vault.save(value, for: account) }
          rollback.append { try Vault.save(previous, for: account) }
        }
        operations.append { try recorder.save(options) }
        rollback.append { try recorder.save(oldOptions) }
        try TransactionalCommit.run(operations: operations, rollback: rollback)
      #endif
      recorder.notice = ""
      #if os(macOS)
        recorder.refreshAccess()
      #endif
      dismiss()
    } catch {
      failed = true
      message = error.localizedDescription
    }
  }
  private func check() async {
    checking = true
    message = ""
    defer { checking = false }
    do {
      try options.validate()
      let checks = options.connectionChecks
      let currentOptions = options
      let speechKey = currentOptions.route.isLocal ? "" : try key(currentOptions.account)
      let editorKey = currentOptions.usesTextProvider ? try key(currentOptions.editorAccount) : ""
      try await withThrowingTaskGroup(of: Void.self) { group in
        for check in checks {
          group.addTask {
            switch check {
            case .localSpeech:
              try await LocalSpeech.preflight(language: currentOptions.localLanguage)
            case .live:
              let connection = try Client.live(currentOptions.route, key: speechKey)
              do { try await connection.open(currentOptions) { _ in } } catch {
                await connection.close()
                throw error
              }
              await connection.close()
            case .batch:
              _ = try await Client.batch(
                currentOptions, key: speechKey, pcm: Data(repeating: 0, count: 32000), check: true)
            case .cleanup:
              _ = try await Client.polish(
                "Testing one two three.", options: currentOptions, key: editorKey)
            case .translation:
              _ = try await Client.translate(
                "Testing one two three.", options: currentOptions, key: editorKey)
            }
          }
        }
        try await group.waitForAll()
      }
      failed = false
      message = options.route.isLocal && !options.usesTextProvider
        ? "On-device speech is available on this device."
        : "Connection successful. Save to use these settings."
    } catch {
      failed = true
      message = error.localizedDescription
    }
  }
}

struct DictationLanguages: View {
  @Binding var selection: [String]
  let onDevice: Bool
  @State private var presented = false
  @Environment(\.locale) private var locale

  private func name(_ id: String) -> String {
    switch id {
    case "nb-NO": return locale.localizedString(forLanguageCode: "nb") ?? "Norwegian Bokmål"
    case "en-US": return locale.localizedString(forLanguageCode: "en") ?? "English"
    default: return locale.localizedString(forIdentifier: id) ?? id
    }
  }

  private var summary: String {
    guard let first = selection.first else { return "Auto" }
    if onDevice { return name(first) }
    return selection.map(name).joined(separator: " + ")
  }

  var body: some View {
    Button {
      presented = true
    } label: {
      HStack {
        Text(onDevice ? "Language" : "Languages")
        Spacer(minLength: 8)
        Text(summary).multilineTextAlignment(.trailing).foregroundStyle(.secondary)
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(onDevice ? "Language" : "Languages")
    .accessibilityValue(summary)
    .accessibilityIdentifier("dictationLanguages")
    .sheet(isPresented: $presented) {
      LanguageList(selection: $selection, onDevice: onDevice)
    }
  }
}

private struct LanguageList: View {
  @Binding var selection: [String]
  let onDevice: Bool
  @Environment(\.dismiss) private var dismiss
  @Environment(\.locale) private var locale
  @State private var search = ""
  @State private var catalog: [(code: String, label: String)] = []

  private let pinned = ["nb-NO", "en-US"]
  private var visibleChoices: [String] {
    onDevice ? Array(selection.prefix(1)) : selection
  }
  private var featured: [String] {
    pinned + visibleChoices.filter { !pinned.contains($0) }
  }
  private func name(_ id: String) -> String {
    locale.localizedString(forIdentifier: id) ?? id
  }
  private static let locales: Set<String> = Set(
    Locale.availableIdentifiers.compactMap { identifier -> String? in
      let language = Locale(identifier: identifier).language
      guard let code = language.languageCode?.identifier, code.count == 2,
        let region = language.region?.identifier, region.count == 2 else { return nil }
      return code + "-" + region
    }
  )

  private var others: [String] {
    let excluded = Set(featured)
    return catalog.compactMap { entry in
      guard !excluded.contains(entry.code) else { return nil }
      if !search.isEmpty && !entry.label.localizedCaseInsensitiveContains(search) { return nil }
      return entry.code
    }
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          row(nil)
          ForEach(featured, id: \.self) { id in
            if visibleChoices.contains(id) || search.isEmpty || name(id).localizedCaseInsensitiveContains(search) {
              row(id)
            }
          }
        } footer: {
          Text(onDevice
            ? "On-device dictation uses one language. Auto uses your device language."
            : "Choose up to two languages. Tap a checked language to remove it. Providers without support for two languages use automatic detection.")
        }
        Section("More languages") {
          ForEach(others, id: \.self) { id in row(id) }
        }
      }
      .navigationTitle("Dictation languages")
      .searchable(text: $search, prompt: "Find a language")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
      }
      .onAppear {
        if catalog.isEmpty {
          catalog = Self.locales
            .map { (code: $0, label: name($0)) }
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        }
      }
    }
    #if os(macOS)
      .frame(width: 420, height: 480)
    #endif
  }

  private func row(_ id: String?) -> some View {
    let checked = id.map { visibleChoices.contains($0) } ?? visibleChoices.isEmpty
    return Button {
      if let id {
        if onDevice { selection = [id] }
        else if checked { selection.removeAll { $0 == id } }
        else if selection.count < 2 { selection.append(id) }
      } else {
        selection = []
      }
    } label: {
      HStack {
        Text(id.map(name) ?? "Auto")
        Spacer()
        if checked { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!onDevice && id != nil && !checked && selection.count >= 2)
    .accessibilityAddTraits(checked ? .isSelected : [])
    .accessibilityIdentifier("spokenLanguage." + (id ?? "auto"))
  }
}

/// Text model chooser fed by the text provider's own model list for the saved or typed key,
/// so a key restricted to a few models only offers those. Free text stays available.
struct TextModelPicker: View {
  let options: Options
  @Binding var model: String
  let key: () throws -> String
  @State private var catalog: TextCatalog?
  @State private var loading = false
  @State private var problem: String?
  @State private var manual = false
  @State private var showAll = false
  @State private var refresh = 0
  private static let other = "\u{1}other"

  private var loadID: String {
    "\(options.editor.rawValue)|\(options.editor == .compatible ? options.base : "")|\(refresh)"
  }
  private var choices: [String] {
    guard let catalog else { return [] }
    var list = showAll ? catalog.all : catalog.preferred
    if !model.isEmpty, !list.contains(model) { list.insert(model, at: 0) }
    return list
  }

  var body: some View {
    Group {
      if catalog != nil {
        Picker(
          "Text model",
          selection: Binding(
            get: { manual ? Self.other : model },
            set: { choice in
              if choice == Self.other { manual = true } else { manual = false; model = choice }
            })
        ) {
          ForEach(choices, id: \.self) { Text($0).tag($0) }
          Text("Other…").tag(Self.other)
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("textModelPicker")
      }
      if catalog == nil || manual {
        TextField("Text model", text: $model).accessibilityIdentifier("textModelField")
      }
      if let catalog, catalog.preferred.count != catalog.all.count {
        Toggle("Show all models", isOn: $showAll)
      }
      Button(
        catalog == nil ? "Load models" : "Refresh models", systemImage: "arrow.clockwise"
      ) { refresh += 1 }
      .disabled(loading)
      .accessibilityIdentifier("loadTextModels")
      if loading { ProgressView("Loading models…") }
      if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
      else if catalog == nil && !loading {
        Text("Add the key to list the models it can use. You can also type a model ID.")
          .font(.footnote).foregroundStyle(.secondary)
      } else if let catalog, catalog.all.isEmpty {
        Text("The provider returned no models. Type a model ID.")
          .font(.footnote).foregroundStyle(.secondary)
      }
    }
    .task(id: loadID) { await load() }
  }

  private func load() async {
    problem = nil
    guard let secret = try? key(), !secret.isEmpty else {
      catalog = nil
      return
    }
    loading = true
    defer { loading = false }
    do {
      let loaded = try await Client.textCatalog(options, key: secret)
      guard !Task.isCancelled else { return }
      catalog = loaded.all.isEmpty ? nil : loaded
      manual = false
    } catch is CancellationError {
      return
    } catch {
      catalog = nil
      problem = error is Problem
        ? error.localizedDescription : "Couldn’t load models. Check your connection or type a model ID."
    }
  }
}

struct ModelBrowser: View {
  let options: Options
  @Binding var model: String
  let key: () throws -> String
  @State private var presented = false

  var body: some View {
    Button("Browse models", systemImage: "list.bullet.magnifyingglass") { presented = true }
      .accessibilityIdentifier("browseModels")
      .sheet(isPresented: $presented) {
        Catalog(options: options, model: $model, key: key)
      }
  }
}

private struct Catalog: View {
  let options: Options
  @Binding var model: String
  let key: () throws -> String
  @Environment(\.dismiss) private var dismiss
  @State private var results: SpeechCatalog?
  @State private var scope = CatalogView.recommended
  @State private var warningID: String?
  private var catalog: SpeechCatalog { results ?? SpeechCatalog(route: options.route) }
  @State private var query = ""
  @State private var loading = false
  @State private var problem: String?
  @State private var refresh = 0

  var body: some View {
    NavigationStack {
      List {
        Section {
          Picker("Model list", selection: $scope) {
            ForEach(CatalogView.allCases, id: \.self) { view in
              Text(view.rawValue).tag(view)
            }
          }.pickerStyle(.segmented)
          Button(
            results == nil ? "Discover models" : "Refresh models", systemImage: "arrow.clockwise"
          ) {
            if scope == .recommended { scope = .compatible }
            refresh += 1
          }
          .disabled(loading)
          if loading { ProgressView("Loading catalog…") }
          if let problem { Text(problem).foregroundStyle(.red) }
        } footer: {
          Text(hint)
        }
        if results != nil || scope == .recommended {
          let matches = catalog.matches(scope, query: query)
          Section("\(matches.count) models") {
            if matches.isEmpty {
              Text(
                query.isEmpty
                  ? "No candidates found. Try All models or enter an ID manually."
                  : "No matching models."
              )
              .foregroundStyle(.secondary)
            }
            ForEach(matches, id: \.self) { row($0) }
          }
        }
      }
      .searchable(text: $query, prompt: "Search model IDs")
      .alert(
        "Check model compatibility",
        isPresented: Binding(
          get: { warningID != nil }, set: { if !$0 { warningID = nil } }
        ), presenting: warningID
      ) { id in
        if (try? options.route.resolve(id)) != nil {
          Button("Use anyway") { select(id) }
        }
        Button("Back", role: .cancel) {}
      } message: { id in
        Text(catalog.warning(id) ?? "")
      }
      .navigationTitle(options.route.label)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
      .task(id: refresh) {
        guard refresh > 0 else { return }
        loading = true
        problem = nil
        defer { loading = false }
        do {
          let secret = options.route.provider == "Deepgram" ? "" : try key()
          results = try await Client.catalog(options, key: secret)
        } catch {
          problem =
            error is Problem
            ? error.localizedDescription : "Couldn’t load models. Check your connection."
        }
      }
    }
    #if os(macOS)
      .frame(width: 450, height: 460)
    #endif
  }
  private var hint: String {
    if scope == .recommended {
      return "Available offline. Discover models queries your provider without sending audio."
    }
    if results == nil { return "Choose Discover models to load the catalog. No audio is sent." }
    if scope == .all {
      return "Every ID returned by the provider, including models for other tasks."
    }
    return "Based on API capabilities and speech model names. Support and access can vary."
  }
  private func select(_ id: String) {
    model = id
    dismiss()
  }
  private func row(_ id: String) -> some View {
    let warning = catalog.warning(id)
    return Button {
      if warning != nil { warningID = id } else { select(id) }
    } label: {
      HStack {
        VStack(alignment: .leading, spacing: 5) {
          Text(id).font(.body.monospaced())
          if let warning {
            Label(warning, systemImage: "exclamationmark.triangle")
              .font(.caption).foregroundStyle(.secondary)
          }
        }.fixedSize(horizontal: false, vertical: true)
        Spacer()
        if id == model { Image(systemName: "checkmark") }
      }.contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}

struct CursorContextInfoSheet: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section {
          Text(CursorContextInfo.overview)
            .font(.subheadline)
        }
        Section("How it works") {
          Text(CursorContextInfo.cleanupNote)
            .font(.subheadline)
          Text(CursorContextInfo.keyboardNote)
            .font(.subheadline)
        }
        Section("Provider support") {
          ForEach(CursorContextInfo.providerRows) { row in
            VStack(alignment: .leading, spacing: 4) {
              HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.provider)
                  .font(.subheadline.weight(.semibold))
                Spacer(minLength: 4)
                Text(row.support)
                  .font(.caption.weight(.medium))
                  .foregroundStyle(.secondary)
                  .padding(.horizontal, 8)
                  .padding(.vertical, 2)
                  .background(Color.secondary.opacity(0.14), in: Capsule())
              }
              Text(row.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
          }
        }
      }
      .navigationTitle(CursorContextInfo.title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
  }
}
#endif
