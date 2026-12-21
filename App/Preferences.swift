#if os(iOS)
import SwiftUI
import YapperCore

/// The settings sheet. The root lists each group once, in the order a take flows:
/// models, how dictation listens, what happens to the text, the keyboard, then permissions.
/// Everything that belongs to one model (provider, model ID, endpoint and key) is on that
/// model's page.
struct Preferences: View {
  @Environment(\.scenePhase) private var scenePhase
  let recorder: Recorder
  @State var options: Options
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var keys: [String: String] = [:]
  @State private var stored: Set<String> = []
  @State private var checkedKeys = false
  @State private var message = ""
  @State private var checking = false
  @State private var failed = false
  /// Why the last Save did not go through. Shown first on the root, above everything else.
  @State private var saveProblem = ""
  /// Why a key could not be removed. Shown beside the key on its model page.
  @State private var keyProblem = ""
  @State private var showingCursorContextInfo = false
  @State private var keyboardNotice: KeyboardNotice?
  /// Whether the keyboard currently holds a translation setup, read when Settings opens.
  @State private var translationPublished = false
  /// Whether the keyboard currently holds a cleanup setup, read when Settings opens.
  @State private var cleanupPublished = false
  /// Whether the keyboard currently holds any speech setup, read when Settings opens.
  @State private var keyboardPublished = false
  @State private var holdSpacebarToDictate = Bridge.holdSpacebarToDictate
  @State private var autoInsertHandoff = Bridge.autoInsertHandoff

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

  var body: some View {
    NavigationStack {
      Form {
        models
        connection
        dictation
        cursorContext
        cleanup
        translation
        writingRules
        keyboard
        Section("Access") {
          ExtrasGuide(showSpeech: options.usesAppleSpeech, part: .permissions)
        }
      }
      .formStyle(.grouped)
      .disabled(checking)
      .navigationTitle("Settings")
      // A sheet with Cancel and Save. The inline title also leaves room for the notice below.
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(checking) }
      }
      // Save is in the toolbar, so its failure is pinned under the bar wherever the list is.
      .safeAreaInset(edge: .top, spacing: 0) {
        if !saveProblem.isEmpty {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
              .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
              Text("Not saved").font(.subheadline.weight(.semibold))
              Text(saveProblem).font(.subheadline)
            }
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 20).padding(.vertical, 10)
          .background(.bar)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("saveProblem")
        }
      }
    }
    // Applied to the stack so the pushed pages inherit them too.
    .autocorrectionDisabled()
    .textInputAutocapitalization(.never)
    .presentationSizing(.page)
    .onAppear { refresh() }
    .sheet(isPresented: $showingCursorContextInfo) {
      CursorContextInfoSheet()
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { recorder.prepareKeyboardSpeech(for: options) }
    }
    .onChange(of: options) { old, new in
      clearReports()
      if old.keyboardPreparationLocale != new.keyboardPreparationLocale
        || (new.route.isLocal && old.model != new.model) {
        recorder.prepareKeyboardSpeech(for: new)
      }
    }
    .onDisappear {
      if options.keyboardPreparationLocale != recorder.options.keyboardPreparationLocale {
        recorder.prepareKeyboardSpeech()
      }
    }
    .onChange(of: keys) { clearReports() }
    .onChange(of: accounts) {
      keys = keys.filter { accounts.contains($0.key) }
      refresh()
    }
  }

  // MARK: Root sections

  private var models: some View {
    Section {
      NavigationLink {
        SpeechModelPage(
          options: $options, keys: $keys, stored: $stored, problem: $keyProblem,
          read: { try key($0) }, forget: { remove($0) },
          sharesVocabulary: recorder.style.sharesVocabulary)
      } label: {
        SettingSummary(title: "Speech model", detail: speechSummary, warning: speechWarning)
      }
      .accessibilityIdentifier("speechModelSettings")
      if options.usesTextProvider {
        NavigationLink {
          textModelPage
        } label: {
          SettingSummary(title: "Text model", detail: textSummary, warning: textWarning)
        }
        .accessibilityIdentifier("textModelSettings")
      } else {
        SettingSummary(title: "Text model", detail: textIdle, dimmed: true)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("textModelSettings")
      }
    } header: {
      Text("Models")
    } footer: {
      Text(effectiveDisclosure)
    }
  }

  /// Where audio and text go for a take as it would run now. A writing preset without
  /// instructions turns cleanup off for the take, so the text model receives nothing for it.
  private var effectiveDisclosure: String {
    guard let preset = skippingPreset else { return options.deviceDisclosure }
    var effective = options
    effective.polish = false
    return effective.deviceDisclosure + " The " + preset.name
      + " writing preset skips cleanup, so your transcript isn’t sent to the text model for cleanup."
  }

  private var textModelPage: some View {
    TextModelPage(
      options: $options, keys: $keys, stored: $stored, problem: $keyProblem,
      skippingPreset: skippingPreset?.name,
      read: { try key($0) }, forget: { remove($0) })
  }
  /// Repeated under each toggle that uses the text model, so who receives the transcript
  /// and what is still missing are visible where the choice is made. The Models section is
  /// usually off screen by then.
  private var textModelReminder: some View {
    NavigationLink {
      textModelPage
    } label: {
      SettingSummary(title: "Text model", detail: textSummary, warning: textWarning)
    }
    .accessibilityIdentifier("textModelReminder")
  }

  /// A custom provider is a protocol, so its summary also names the server that receives.
  private var endpointHost: String? {
    (try? options.compatibleAccount).flatMap { URL(string: $0)?.host() }
  }
  private func summary(_ provider: String, custom: Bool, model: String) -> String {
    var text = provider
    if custom, let endpointHost { text += " (" + endpointHost + ")" }
    let id = model.trimmingCharacters(in: .whitespacesAndNewlines)
    return id.isEmpty ? text : text + ": " + id
  }
  private var speechSummary: String {
    if options.route.isLocal { return options.route.label }
    return summary(
      options.route.label, custom: options.route == .compatible, model: options.model)
  }
  /// Everything the speech model still lacks, in the order the page asks for it.
  private var speechGaps: [Missing] {
    guard !options.route.isLocal else { return [] }
    var gaps = [Missing]()
    if let account = try? options.account {
      if let gap = keyGap(account) { gaps.append(gap) }
    } else {
      gaps.append(.endpoint)
    }
    if options.model.isBlank { gaps.append(.model) }
    return gaps
  }
  private var speechMissing: Missing? { speechGaps.first }
  private var speechWarning: String? { warning(speechMissing) }
  /// An address that was typed but is not accepted is not missing, so it is named as invalid.
  private func warning(_ gap: Missing?) -> String? {
    gap == .endpoint && !options.base.isBlank ? "Valid HTTPS endpoint address needed" : gap?.warning
  }
  private var endpointNeed: String {
    options.base.isBlank ? "endpoint address" : "corrected endpoint address"
  }
  private var textSummary: String {
    summary(
      options.editor.label, custom: options.editor == .compatible, model: options.textModel)
  }
  private var textGaps: [Missing] {
    var gaps = [Missing]()
    if let account = try? options.editorAccount {
      if let gap = keyGap(account) { gaps.append(gap) }
    } else {
      gaps.append(.endpoint)
    }
    if options.textModel.isBlank { gaps.append(.model) }
    return gaps
  }
  private var textMissing: Missing? { textGaps.first }
  private var textWarning: String? { warning(textMissing) }
  private var textIdle: String {
    if #available(iOS 26.0, *) {
      return "Not in use until cleanup or keyboard translation is on."
    }
    return "Not in use until cleanup is on."
  }
  private func needsKey(_ account: String) -> Bool {
    checkedKeys && !stored.contains(account) && (keys[account] ?? "").isEmpty
  }
  /// A key field that was typed in and emptied again still stops Save, also when a saved
  /// key exists, so the row has to say where.
  private func keyGap(_ account: String) -> Missing? {
    if needsKey(account) { return .key }
    guard let typed = keys[account], typed.isBlank else { return nil }
    return stored.contains(account) ? .replacement : .key
  }

  private var dictation: some View {
    Section {
      DictationLanguages(selection: $options.languageChoices, onDevice: options.route.isLocal)
      VoiceIsolationRows(isOn: $options.voiceIsolation, showsNote: false)
    } header: {
      Text("Dictation")
    } footer: {
      Text(VoiceIsolationRows.note)
    }
  }

  private var cursorContext: some View {
    Section {
      Toggle("Include cursor context", isOn: $options.cursorContext)
      // In a row of their own, so the switch stays beside its title at large text sizes.
      if options.cursorContext, !cursorContextNotes.isEmpty {
        VStack(alignment: .leading, spacing: 3) {
          ForEach(cursorContextNotes, id: \.self) { Text($0) }
        }
        .font(.footnote).foregroundStyle(.secondary)
      }
      Button("How providers use it", systemImage: "info.circle") {
        showingCursorContextInfo = true
      }
      .accessibilityIdentifier("cursorContextInfo")
    } header: {
      Text("Cursor context")
    } footer: {
      if #available(iOS 26.0, *) {
        Text(
          "When this is on and you dictate on the Yapperly keyboard, the speech model in use gets a short snippet from before the cursor or a few terms from around it, where it supports that. Password fields are always skipped."
        )
      } else {
        Text(
          "Only dictation on the Yapperly keyboard reads the text around the cursor, and that needs iOS 26 or later. This setting has no effect on this device."
        )
      }
    }
  }

  /// On iPhone and iPad only direct keyboard dictation reads the cursor, and it passes the
  /// context to speech alone. Recorder gives cleanup none here and translation never
  /// includes it. The keyboard can be on another model than the one chosen above.
  private var cursorContextNotes: [String] {
    guard #available(iOS 26.0, *) else { return [] }
    var name = options.route.label
    let model = options.model.trimmingCharacters(in: .whitespacesAndNewlines)
    if options.route.provider == "Deepgram", !model.isEmpty { name += " (" + model + ")" }
    var notes = ["Keyboard dictation with " + name + ": " + options.keyboardCursorUse]
    if keyboardCursorUseVaries {
      notes.append("Switching speech models on the keyboard can change what cursor context is sent.")
    }
    if options.polish { notes.append("Cleanup: never included on this device.") }
    if options.translate { notes.append("Keyboard translation: never included.") }
    return notes
  }
  /// Whether a model the keyboard can switch to treats cursor context differently.
  private var keyboardCursorUseVaries: Bool {
    guard !options.route.isLocal else { return false }
    // Without a usable speech model the keyboard is given no models to switch between.
    guard speechMissing == nil || speechMissing == .replacement else { return false }
    return Route.allCases.contains { route in
      guard route != options.route, !route.isLocal else { return false }
      var candidate = options
      candidate.route = route
      // The keyboard only offers a route whose model resolves.
      guard (try? route.resolve(candidate.model)) != nil else { return false }
      if route.provider != options.route.provider {
        guard let account = try? candidate.account, stored.contains(account),
          options.hasKeyboardShortcut(route)
        else { return false }
      }
      return candidate.keyboardCursorUse != options.keyboardCursorUse
    }
  }

  private var cleanup: some View {
    Section {
      Toggle("Clean up after dictation", isOn: $options.polish)
      if options.polish {
        textModelReminder
        if let preset = skippingPreset {
          Attention(text: "The " + preset.name + " writing preset is active. This preset skips cleanup.")
        }
        VStack(alignment: .leading, spacing: 4) {
          Text("Instructions").font(.caption).foregroundStyle(.secondary)
          TextField("Cleanup instructions", text: $options.instruction, axis: .vertical)
            .lineLimit(typeSize.isAccessibilitySize ? 3...24 : 3...7)
          if let preset = activePreset, !preset.instruction.isEmpty {
            Text("The " + preset.name + " writing preset is active and replaces these instructions.")
              .font(.footnote).foregroundStyle(.secondary)
          }
        }
        Button("Reset instructions") { options.instruction = Options().instruction }
          .disabled(options.instruction == Options().instruction)
        NavigationLink("Placeholders") { PlaceholdersPage() }
          .accessibilityIdentifier("cleanupPlaceholders")
      }
    } header: {
      Text("Cleanup")
    } footer: {
      Text(cleanupNote)
    }
  }

  /// The preset chosen under Writing presets and dictionary. An active one replaces the
  /// instructions here, and one without instructions turns cleanup off for the take.
  private var activePreset: WritingPreset? { recorder.style.selected(for: nil) }
  /// The active preset when it turns cleanup off for a take although cleanup is on here.
  private var skippingPreset: WritingPreset? {
    guard options.polish, let preset = activePreset, preset.skipsCleanup else { return nil }
    return preset
  }
  private var cleanupKeyNote: String {
    guard #available(iOS 26.0, *) else { return "" }
    guard options.polish else {
      guard cleanupPublished else { return "" }
      let staysForSpeech =
        (try? recorder.options.editorAccount).map(keyboardSpeechAccounts(options).contains) == true
      let sameEditorAccount: Bool = {
        guard let oldAccount = try? recorder.options.editorAccount,
          let newAccount = try? options.editorAccount
        else { return false }
        return oldAccount == newAccount
      }()
      let staysForTranslation = options.translate && sameEditorAccount
      switch (staysForSpeech, staysForTranslation) {
      case (true, true):
        return " The keyboard can still run cleanup until you save. It keeps this key for speech and translation."
      case (true, false):
        return " The keyboard can still run cleanup until you save. It keeps this key for speech."
      case (false, true):
        return " The keyboard can still run cleanup until you save. It keeps this key for translation."
      case (false, false):
        return " The keyboard still has your text provider’s key for cleanup. Save to stop sharing it."
      }
    }
    if cleanupPublished, let account = try? options.editorAccount,
      (try? recorder.options.editorAccount) == account, (keys[account] ?? "").isEmpty,
      textGaps.isEmpty, speechGaps.isEmpty
    {
      return " Your text provider’s key is shared with the keyboard through Keychain for cleanup."
    }
    return " Saving shares your text provider’s key with the keyboard through Keychain for cleanup."
  }

  private var cleanupNote: String {
    let keyboard =
      " When cleanup is on, the keyboard can also apply it using the writing preset chosen in the keyboard picker."
    guard options.polish else {
      return
        "When this is on, a text model edits each finished transcript, for example to fix punctuation and spoken corrections."
        + cleanupKeyNote
    }
    guard let preset = activePreset else {
      return "Your text model edits each finished transcript with these instructions." + keyboard
        + cleanupKeyNote
    }
    let change = " Change the preset under Writing presets and dictionary on the main screen."
    if preset.skipsCleanup {
      return "While the " + preset.name
        + " writing preset is active, your transcript isn’t sent to the text model for cleanup. Word replacements still apply."
        + change + keyboard + cleanupKeyNote
    }
    if preset.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return "Your text model edits each finished transcript with these instructions while the "
        + preset.name + " writing preset is active." + change + keyboard + cleanupKeyNote
    }
    return "Your text model edits each finished transcript with the " + preset.name
      + " writing preset’s instructions instead of these." + change + keyboard + cleanupKeyNote
  }

  @ViewBuilder private var translation: some View {
    if #available(iOS 26.0, *) {
      Section {
        Toggle("Offer translation on the keyboard", isOn: $options.translate)
        if options.translate {
          textModelReminder
          Picker("Translate to", selection: $options.translationTarget) {
            ForEach(TranslationTarget.allCases, id: \.self) { Text($0.name).tag($0) }
          }
        }
      } header: {
        Text("Translation")
      } footer: {
        Text(
          "While you dictate on the keyboard, a second button finishes and inserts the text in the language you choose. Translation also tidies the wording, with or without cleanup. "
            + translationKeyNote
        )
      }
    }
  }

  /// Accounts whose keys the given settings give the keyboard for speech, once saved.
  private func keyboardSpeechAccounts(_ settings: Options) -> Set<String> {
    guard !settings.route.isLocal else { return [] }
    var routes = settings.optionalKeyboardRoutes.filter { settings.hasKeyboardShortcut($0) }
    routes.append(settings.route)
    return Set(
      routes.compactMap { route in
        var candidate = settings
        candidate.route = route
        return try? candidate.account
      })
  }
  /// Everything both models still lack before the keyboard can translate. Without a usable
  /// speech model the keyboard is given nothing at all, so both are prerequisites, and Save
  /// would stop at the next gap. Shared requirements are named once.
  private func translationNeeds(text: [Missing], speech: [Missing]) -> String? {
    var needs = [String]()
    // Custom speech and custom text use one endpoint address, and one account can serve both.
    if text.contains(.endpoint), speech.contains(.endpoint) {
      needs.append("the " + endpointNeed + " that both models use")
    } else if text.contains(.endpoint) {
      needs.append("your text provider’s " + endpointNeed)
    } else if speech.contains(.endpoint) {
      needs.append("your speech provider’s " + endpointNeed)
    }
    let sameAccount = (try? options.account) == (try? options.editorAccount)
    if text.contains(.key), speech.contains(.key), sameAccount {
      needs.append("the API key that your speech and text models share")
    } else {
      if text.contains(.key) { needs.append("your text provider’s API key") }
      if speech.contains(.key) { needs.append("your speech provider’s API key") }
    }
    if text.contains(.replacement), speech.contains(.replacement), sameAccount {
      needs.append("the replacement key that your speech and text models share")
    } else {
      if text.contains(.replacement) { needs.append("your text provider’s replacement key") }
      if speech.contains(.replacement) { needs.append("your speech provider’s replacement key") }
    }
    if text.contains(.model) { needs.append("a text model ID") }
    if speech.contains(.model) { needs.append("a speech model ID") }
    guard let last = needs.last else { return nil }
    return needs.count > 1 ? needs.dropLast().joined(separator: ", ") + " and " + last : last
  }
  /// The sheet edits a draft, and the keyboard is given nothing before Save. The note says
  /// what saving will share, and separately what the keyboard holds now where that differs.
  private var translationKeyNote: String {
    guard options.translate else {
      // Switched off here but not saved yet: the keyboard keeps what it was given.
      if translationPublished {
        let staysForSpeech =
          (try? recorder.options.editorAccount).map(keyboardSpeechAccounts(options).contains)
          == true
        let sameEditorAccount: Bool = {
          guard let oldAccount = try? recorder.options.editorAccount,
            let newAccount = try? options.editorAccount
          else { return false }
          return oldAccount == newAccount
        }()
        let staysForCleanup = options.polish && sameEditorAccount
        switch (staysForSpeech, staysForCleanup) {
        case (true, true):
          return "The keyboard can still translate until you save. It keeps this key for speech and cleanup."
        case (true, false):
          return "The keyboard can still translate until you save. It keeps this key for speech."
        case (false, true):
          return "The keyboard can still translate until you save. It keeps this key for cleanup."
        case (false, false):
          return "The keyboard still has your text provider’s key for translation. Save to stop sharing it."
        }
      }
      let needs = translationNeeds(text: textGaps, speech: speechGaps)
      // The keyboard may hold the same key already, for speech.
      if keyboardPublished, let account = try? options.editorAccount,
        keyboardSpeechAccounts(recorder.options).contains(account)
      {
        let note =
          (keys[account] ?? "").isBlank
          ? "Your text model uses a key that the keyboard already holds for speech, through Keychain. Turning this on and saving also lets the keyboard translate with it."
          : "The keyboard still has your previous key for speech. Turning this on and saving shares the replacement for translation through Keychain."
        return needs.map { note + " Keyboard translation also needs " + $0 + "." } ?? note
      }
      // Nothing is shared while something is missing, so that comes before the promise.
      if let needs {
        return "Keyboard translation needs " + needs
          + ". With that in place, turning this on and saving shares your text provider’s key with the keyboard through Keychain."
      }
      return "Turning this on and saving shares your text provider’s key with the keyboard through Keychain."
    }
    if let needs = translationNeeds(text: textGaps, speech: speechGaps) {
      // Already translating: the keyboard keeps its last saved setup while the draft has gaps.
      return translationPublished
        ? "The keyboard still translates with the setup you last saved. To change it, add "
          + needs
          + " and save. Saving shares your text provider’s key with the keyboard through Keychain."
        : "Add " + needs
          + " and save to enable keyboard translation. Saving then shares your text provider’s key with the keyboard through Keychain."
    }
    // Present tense only for what the keyboard already holds: translation is published and
    // this draft would publish the same text provider with the same key.
    if translationPublished, let account = try? options.editorAccount,
      (try? recorder.options.editorAccount) == account, (keys[account] ?? "").isEmpty
    {
      return "The text provider’s key is shared with the keyboard through Keychain."
    }
    if keyboardPublished, let account = try? options.editorAccount,
      keyboardSpeechAccounts(recorder.options).contains(account), (keys[account] ?? "").isEmpty
    {
      return
        "The keyboard already holds your text model’s key for speech, through Keychain. Saving also lets the keyboard translate with it."
    }
    return "Saving shares your text provider’s key with the keyboard through Keychain."
  }

  @ViewBuilder private var writingRules: some View {
    if options.usesTextProvider {
      Section {
        TextField("Optional", text: $options.writingRules, axis: .vertical)
          .lineLimit(typeSize.isAccessibilitySize ? 1...12 : 1...5)
          .accessibilityLabel("Your writing rules")
      } header: {
        Text("Writing rules")
      } footer: {
        Text(
          "Added to cleanup and translation, for example “Never use em dashes.” Empty by default. "
            + writingRulesRecipient
        )
      }
    }
  }

  private var writingRulesRecipient: String {
    let translation =
      "The text provider receives your transcript and writing rules when you choose translation."
    guard options.polish else { return translation }
    guard let preset = skippingPreset else {
      return "The text provider receives your transcript, instructions and writing rules."
    }
    let skipped = "The " + preset.name + " writing preset skips cleanup"
    return options.translate
      ? translation + " " + skipped + "."
      : skipped + ", so these rules aren’t sent during dictation."
  }

  private var connection: some View {
    Section {
      Button("Test connection", systemImage: "network") { Task { await check() } }
      if checking { ProgressView() }
      if !message.isEmpty {
        Text(message).foregroundStyle(failed ? Color.red : Color.secondary)
      }
    } footer: {
      Text(connectionNote)
    }
  }
  /// The check runs on the draft as entered. It does not apply a writing preset, so the
  /// cleanup check sends the instructions shown here even while a preset replaces them.
  private var connectionNote: String {
    var note =
      options.route.isLocal
      ? options.localCheckNote
      : options.route.isLive ? "Tests Live setup." : "Uploads one second of silence."
    if options.polish && options.translate {
      note +=
        " Cleanup and translation each send a sample sentence and any writing rules to your text provider. The cleanup check also sends the instructions entered here, whatever writing preset is active."
    } else if options.polish {
      note +=
        " Cleanup sends a sample sentence, the instructions entered here and any writing rules to your text provider, whatever writing preset is active."
    } else if options.translate {
      note += " Translation sends a sample sentence and any writing rules to your text provider."
    }
    if !options.route.isLocal || options.usesTextProvider { note += " Provider charges may apply." }
    return note
  }

  private var keyboard: some View {
    Section {
      if #available(iOS 26.0, *) {
        if options.route.isLocal {
          KeyboardSetup(languages: options.languageChoices, inSettings: true)
        } else {
          NavigationLink {
            KeyboardModelsPage(
              options: $options, stored: $stored,
              warning: speechMissing == .replacement ? nil : speechWarning,
              clears: speechGapClearsKeyboard)
          } label: {
            SettingSummary(title: "Models on the keyboard", detail: keyboardModelsSummary)
          }
          .accessibilityIdentifier("keyboardModelsSettings")
        }
      }
      Toggle("Hold spacebar to dictate", isOn: $holdSpacebarToDictate)
        .onChange(of: holdSpacebarToDictate) { _, value in Bridge.holdSpacebarToDictate = value }
      Toggle("Auto-insert from Action Button", isOn: $autoInsertHandoff)
        .onChange(of: autoInsertHandoff) { _, value in Bridge.autoInsertHandoff = value }
      NavigationLink {
        Form { ExtrasGuide(part: .keyboard) }
          .formStyle(.grouped)
          .navigationTitle("Keyboard setup")
          .navigationBarTitleDisplayMode(.inline)
      } label: {
        SettingSummary(
          title: "Keyboard setup",
          detail: keyboardNotice.map { "Last keyboard status: " + $0.localizedDescription }
            ?? "Optional. Turn on the Yapperly keyboard and Full Access.")
      }
      .accessibilityIdentifier("keyboardSetupGuide")
    } header: {
      Text("Keyboard")
    } footer: {
      Text(
        "Hold Dictate for push-to-talk, or turn on Hold spacebar to dictate (dragging the spacebar horizontally still moves the cursor). Auto-insert places finished Action Button or app recordings into standard fields when you return to the keyboard; password fields still require tapping Insert."
      )
    }
  }

  /// Only a speech key that was never entered lets Save through, and that save leaves the
  /// keyboard with nothing. A field typed in and emptied, or any other gap, stops Save.
  private var speechGapClearsKeyboard: Bool {
    guard speechGaps == [.key], let account = try? options.account else { return false }
    return keys[account] == nil
  }
  private var keyboardModelsSummary: String {
    // Without a usable speech model the keyboard is given nothing, extra providers included.
    // An emptied replacement only stops Save and leaves the keyboard as it is.
    if let gap = speechMissing, gap != .replacement {
      return "Finish setting up your speech model to enable keyboard models."
    }
    let extra = options.keyboardCandidates.filter { candidate in
      guard let account = try? candidate.account, stored.contains(account) else { return false }
      return options.hasKeyboardShortcut(candidate.route)
    }.count
    switch extra {
    case 0: return "Your provider’s models only"
    case 1: return "Your provider’s models and 1 more"
    default: return "Your provider’s models and \(extra) more"
    }
  }

  // MARK: Actions

  private func refresh() {
    var candidates = Set(accounts)
    candidates.formUnion(options.keyboardCandidates.compactMap { try? $0.account })
    // Also while the text model is idle, so the translation note can say what it would need.
    if let editor = try? options.editorAccount { candidates.insert(editor) }
    stored = candidates.filter { Vault.contains($0) }
    checkedKeys = true
    keyboardNotice = Bridge.keyboardNotice
    translationPublished = Bridge.keyboardMenu?.translation != nil
    cleanupPublished = Bridge.keyboardMenu?.cleans == true
    keyboardPublished = Bridge.hasPublishedKeyboard
  }
  private func clearReports() {
    message = ""
    saveProblem = ""
    keyProblem = ""
  }
  /// Names which model a problem is about, since the two are edited on separate pages.
  private func checkModels() throws {
    do { _ = try options.route.resolve(options.model) } catch {
      throw Problem(
        options.model.isBlank
          ? "Enter a speech model ID." : "Speech model: " + error.localizedDescription)
    }
    guard options.usesTextProvider else { return }
    do { _ = try Route.compatible.resolve(options.textModel) } catch {
      throw Problem(
        options.textModel.isBlank
          ? "Enter a text model ID." : "Text model: " + error.localizedDescription)
    }
  }
  private func remove(_ account: String) {
    do {
      try Vault.save("", for: account)
      options.revokeKeyboardShortcuts(for: account)
      var saved = recorder.options
      saved.revokeKeyboardShortcuts(for: account)
      if saved != recorder.options { try recorder.save(saved) }
      recorder.refreshAccess()
      keys[account] = nil
      refresh()
    } catch {
      keyProblem = error.localizedDescription
    }
  }
  /// Says which model page holds the emptied key field, since both rows can look complete.
  private func emptyKeyProblem(_ account: String) -> String {
    var pages = [String]()
    if !options.route.isLocal, (try? options.account) == account { pages.append("Speech model") }
    if options.usesTextProvider, (try? options.editorAccount) == account {
      pages.append("Text model")
    }
    let place = pages.isEmpty ? "" : " under " + pages.joined(separator: " and ")
    return stored.contains(account)
      ? "The replacement key" + place
        + " is empty. Type the new key there, or tap Cancel to keep the saved key and discard your other changes."
      : "Enter a valid key" + place + "."
  }
  private func key(_ account: String) throws -> String {
    let field = keys[account] ?? ""
    return try field.isEmpty ? Vault.read(account) : field
  }
  private func save() {
    do {
      if !usesOther { options.base = recorder.options.base }
      try checkModels()
      try options.validate()
      for account in accounts {
        if let value = keys[account] {
          guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Problem(emptyKeyProblem(account))
          }
        }
      }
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
      recorder.notice = ""
      dismiss()
    } catch {
      saveProblem = error.localizedDescription
      AccessibilityNotification.Announcement("Not saved. " + saveProblem).post()
    }
  }
  private func check() async {
    checking = true
    message = ""
    defer { checking = false }
    do {
      try checkModels()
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
              try await OnDeviceSpeech.check(currentOptions)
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

extension Editor {
  fileprivate var label: String { self == .google ? "Google Gemini" : "OpenAI compatible" }
}

extension String {
  fileprivate var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

extension Options {
  /// The disclosure as it applies to speech alone, for the speech model page.
  fileprivate var speechDisclosure: String {
    var speech = self
    speech.polish = false
    speech.translate = false
    return speech.deviceDisclosure
  }
  /// The shared disclosure says cursor context is included where supported, which holds for
  /// Mac cursor dictation. On iPhone and iPad only dictation on the keyboard reads the
  /// cursor, from iOS 26, and only the speech model gets it, so the sentence is replaced.
  fileprivate var deviceDisclosure: String {
    var plain = self
    plain.cursorContext = false
    guard cursorContext, #available(iOS 26.0, *) else { return plain.disclosure }
    return plain.disclosure
      + (route.isLocal
        ? " When you dictate on the Yapperly keyboard, cursor context stays on this device."
        : " When you dictate on the Yapperly keyboard, text from around your cursor is included where the speech model supports it.")
  }
  /// The disclosure without its audio sentence, for the text model page.
  /// The root shows the complete text. On iPhone and iPad the text model never receives
  /// cursor context, so the shared sentence about it is replaced.
  fileprivate var textDisclosure: String {
    var text = self
    text.cursorContext = false
    var speech = self
    speech.polish = false
    speech.translate = false
    speech.cursorContext = false
    let all = text.disclosure
    let audio = speech.disclosure
    guard all.hasPrefix(audio), all.count > audio.count else { return all }
    var rest = String(all.dropFirst(audio.count)).trimmingCharacters(in: .whitespaces)
    if cursorContext { rest += " Cursor context is never sent to the text model on this device." }
    return rest
  }

  /// What direct keyboard dictation does with cursor context for this route and model.
  /// It reads text before and after the cursor only. Mirrors `Wire` and the Live transports.
  fileprivate var keyboardCursorUse: String {
    guard route.usesCursorContext(model: model) else {
      return
        "this speech model doesn’t use cursor context. With Deepgram it applies to nova-3 and nova-3-general only."
    }
    return switch route {
    case .openAILive, .openAIBatch:
      "a short snippet from before the cursor is sent as a transcription prompt."
    case .compatible:
      "a short snippet from before the cursor is sent in the prompt field."
    case .live, .batch:
      "terms from around the cursor are sent as custom vocabulary."
    case .xaiLive, .xaiBatch, .deepgramLive, .deepgramBatch:
      "terms from around the cursor are sent as keyterms."
    case .apple:
      "terms from around the cursor may be used as hints on this device. Nothing is uploaded."
    }
  }

  /// Other providers' routes that the keyboard's model switcher could offer.
  fileprivate var keyboardCandidates: [Options] {
    optionalKeyboardRoutes.compactMap { route in
      var candidate = self
      candidate.route = route
      guard (try? route.resolve(candidate.model)) != nil else { return nil }
      return candidate
    }
  }
}

/// What a model still lacks before it can be used.
private enum Missing {
  case endpoint, key, replacement, model
  var warning: String {
    switch self {
    case .endpoint: "Endpoint address needed"
    case .key: "API key needed"
    case .replacement: "Replacement key is empty"
    case .model: "Model ID needed"
    }
  }
}

/// A row that names a group of settings and shows its current choice underneath.
private struct SettingSummary: View {
  let title: String
  let detail: String
  var warning: String?
  /// For a row that only reports a state and leads nowhere.
  var dimmed = false

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title).foregroundStyle(dimmed ? .secondary : .primary)
      Text(detail).font(.footnote).foregroundStyle(.secondary)
      if let warning { Attention(text: warning) }
    }
  }
}

/// Something the user still has to supply, such as a key or a model ID.
private struct Attention: View {
  let text: String

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        .accessibilityHidden(true)
      Text(text)
    }
    .font(.footnote)
  }
}

/// A text field with its name above it, so the name stays visible once the field is filled.
private struct NamedField<Field: View>: View {
  let name: String
  let field: Field

  init(name: String, @ViewBuilder field: () -> Field) {
    self.name = name
    self.field = field()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(name).font(.caption).foregroundStyle(.secondary)
      field
    }
  }
}

/// Provider, endpoint, key and model for speech, in the order they depend on each other:
/// the model list needs the key, and a custom provider needs its address first.
private struct SpeechModelPage: View {
  @Binding var options: Options
  @Binding var keys: [String: String]
  @Binding var stored: Set<String>
  @Binding var problem: String
  let read: (String) throws -> String
  let forget: (String) -> Void
  let sharesVocabulary: Bool

  private var account: String? { options.route.isLocal ? nil : try? options.account }

  var body: some View {
    Form {
      Section {
        Picker("Provider", selection: $options.route) {
          ForEach(Route.allCases, id: \.self) { route in Text(route.label).tag(route) }
        }
      } footer: {
        Text(
          options.route.isLocal
            ? "On-device speech keeps audio on this device. "
              + (options.usesAppleSpeech
                ? "Availability depends on the selected language and installed speech assets. " : "")
              + options.speechHintSupport
            // The dictionary goes to the speech provider only when its own switch, under
            // Writing presets and dictionary, is on. Then the page that names the provider says so.
            : options.speechDisclosure
              + (sharesVocabulary ? " " + options.route.speechHintSupport : ""))
      }
      ProviderAccess(
        account: account, endpoint: options.route == .compatible,
        shared: options.usesTextProvider && account != nil && (try? options.editorAccount) == account
          ? "Also used for the text model." : nil,
        options: $options, keys: $keys, stored: $stored, problem: $problem, forget: forget)
      if options.route.isLocal {
        LocalModelsSection(options: $options)
      } else {
        Section("Model") {
          TextField("Speech model", text: $options.model)
          if options.model.isBlank { Attention(text: "Model ID needed") }
          ModelBrowser(options: options, model: $options.model) { try read(options.account) }
        }
      }
    }
    .formStyle(.grouped)
    .navigationTitle("Speech model")
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// Provider, endpoint, key and model for cleanup and keyboard translation.
private struct TextModelPage: View {
  @Binding var options: Options
  @Binding var keys: [String: String]
  @Binding var stored: Set<String>
  @Binding var problem: String
  /// Name of the active writing preset when it turns cleanup off for a take. It is chosen
  /// outside Settings, so it cannot change while this page is open.
  let skippingPreset: String?
  let read: (String) throws -> String
  let forget: (String) -> Void

  private var account: String? { try? options.editorAccount }
  private var hasKey: Bool {
    guard let account else { return false }
    return stored.contains(account) || !(keys[account] ?? "").isBlank
  }
  /// Where the transcript goes for a take as it would run now.
  private var disclosure: String {
    guard let skippingPreset, options.polish else { return options.textDisclosure }
    let note =
      "The " + skippingPreset
      + " writing preset skips cleanup, so your transcript isn’t sent to this provider for cleanup."
    var effective = options
    effective.polish = false
    return effective.usesTextProvider ? effective.textDisclosure + " " + note : note
  }

  var body: some View {
    Form {
      Section {
        Picker("Provider", selection: $options.editor) {
          Text(Editor.google.label).tag(Editor.google)
          Text(Editor.compatible.label).tag(Editor.compatible)
        }
      } footer: {
        Text(disclosure)
      }
      ProviderAccess(
        account: account, endpoint: options.editor == .compatible,
        shared: !options.route.isLocal && account != nil && (try? options.account) == account
          ? "Also used for the speech model." : nil,
        options: $options, keys: $keys, stored: $stored, problem: $problem, forget: forget)
      Section("Model") {
        TextModelPicker(
          options: options, model: $options.textModel, hasKey: hasKey, needsEndpoint: account == nil
        ) {
          try read(options.editorAccount)
        }
        if options.textModel.isBlank { Attention(text: "Model ID needed") }
      }
    }
    .formStyle(.grouped)
    .navigationTitle("Text model")
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// The endpoint and key of the provider chosen on a model page.
private struct ProviderAccess: View {
  let account: String?
  let endpoint: Bool
  let shared: String?
  @Binding var options: Options
  @Binding var keys: [String: String]
  @Binding var stored: Set<String>
  @Binding var problem: String
  let forget: (String) -> Void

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
    if endpoint {
      Section {
        TextField("API base (include /v1)", text: $options.base)
          .keyboardType(.URL)
        // The key belongs to the address, so its field is only there for a valid one.
        if account == nil, !options.base.isBlank {
          Attention(
            text:
              "This address can’t be used. Enter an HTTPS address without credentials, a query or a fragment. The API key field appears once the address is valid."
          )
        }
      } header: {
        Text("Endpoint")
      } footer: {
        Text(
          "Use only a trusted HTTPS endpoint. Custom requests send your endpoint key to this address. Custom speech and text use the same address."
        )
      }
    }
    if let account {
      // A custom endpoint's account is its address, which is in the field above the key.
      let provider = endpoint ? "endpoint" : name(account)
      let saved = stored.contains(account)
      Section {
        SecureField(
          saved
            ? "Replace saved \(provider) key"
            : endpoint ? "Endpoint API key" : "\(provider) API key",
          text: Binding(get: { keys[account] ?? "" }, set: { keys[account] = $0 }))
        if saved {
          if let typed = keys[account], typed.isBlank {
            Attention(
              text:
                "The replacement is empty. Type the new key, or tap Cancel in Settings to keep the saved key."
            )
          }
          Button("Forget \(provider) key", role: .destructive) { forget(account) }
        } else if (keys[account] ?? "").isBlank {
          Attention(text: "API key needed")
        }
        if !problem.isEmpty {
          Text(problem).foregroundStyle(.red)
        }
      } header: {
        Text("Key on this device")
      } footer: {
        let notes = [shared, saved ? "Forget removes the key right away, without Save." : nil]
          .compactMap { $0 }
        if !notes.isEmpty { Text(notes.joined(separator: " ")) }
      }
    }
  }
}

/// Which other saved providers the keyboard's model switcher offers.
private struct KeyboardModelsPage: View {
  @Binding var options: Options
  @Binding var stored: Set<String>
  /// What the current speech model still lacks. It cannot change while this page is open.
  let warning: String?
  /// Whether Save still goes through with that gap. It then leaves the keyboard with nothing.
  /// Any other gap stops Save, and the keyboard keeps what it was last given.
  let clears: Bool

  private var saved: [Options] {
    options.keyboardCandidates.filter { candidate in
      guard let account = try? candidate.account else { return false }
      return stored.contains(account)
    }
  }
  private var included: String {
    Route.allCases.filter { $0.provider == options.route.provider }.map(\.label)
      .joined(separator: ", ")
  }

  var body: some View {
    Form {
      Section {
        Text(included)
        if let warning {
          Attention(
            text: warning
              + (clears
                ? ". Saving like this leaves the keyboard with no models."
                : ". Settings can’t be saved until this is fixed, so the keyboard keeps the models it has now."
              ))
        }
      } header: {
        Text("Current speech provider")
      } footer: {
        Text(
          "When the keyboard has two or more models, tap the model name there before recording to switch. Your current provider includes Live and batch where available."
        )
      }
      Section {
        if saved.isEmpty {
          Text(
            "No other provider has a saved key. To add one, choose it under Speech model, save its key, then switch back."
          )
          .foregroundStyle(.secondary)
        } else {
          // Stated before the first switch, so it is read before a key is shared.
          Text(
            (warning == nil
              ? "When you save, each switch that is on shares that provider’s saved key with the keyboard through Keychain."
              : clears
                ? "Saving without a usable speech model leaves the keyboard with no models, including the ones below. Once it is set up, saving shares each enabled provider’s saved key with the keyboard through Keychain."
                : "Settings can’t be saved until the speech model is complete. After that, saving shares each enabled provider’s saved key with the keyboard through Keychain.")
              + " Only the provider selected on the keyboard receives your recording."
          )
          .font(.footnote).foregroundStyle(.secondary)
        }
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
      } header: {
        Text("Other saved providers")
      }
    }
    .formStyle(.grouped)
    .navigationTitle("Models on the keyboard")
    .navigationBarTitleDisplayMode(.inline)
  }
}

struct DictationLanguages: View {
  @Binding var selection: [String]
  let onDevice: Bool
  @State private var presented = false
  @Environment(\.locale) private var locale
  @Environment(\.dynamicTypeSize) private var typeSize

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
        if typeSize.isAccessibilitySize {
          // Side by side, large text breaks both the label and the languages mid-word.
          VStack(alignment: .leading, spacing: 3) {
            Text(onDevice ? "Language" : "Languages")
            Text(summary).foregroundStyle(.secondary)
          }
          Spacer(minLength: 8)
        } else {
          Text(onDevice ? "Language" : "Languages")
          Spacer(minLength: 8)
          Text(summary).multilineTextAlignment(.trailing).foregroundStyle(.secondary)
        }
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
            : "Choose up to two languages. Tap a checked language to remove it. Models that can’t use both detect the language or fall back to their default. To be sure of one language, select it alone.")
        }
        Section("More languages") {
          ForEach(others, id: \.self) { id in row(id) }
        }
      }
      .navigationTitle("Dictation languages")
      .searchable(
        text: $search, placement: .navigationBarDrawer(displayMode: .always),
        prompt: "Find a language")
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
  /// Whether a key is saved or typed. Without one there is nothing to load the list with.
  var hasKey = true
  /// A custom provider without a valid address has no key field yet.
  var needsEndpoint = false
  let key: () throws -> String
  @State private var catalog: TextCatalog?
  @State private var loading = false
  @State private var problem: String?
  @State private var manual = false
  @State private var showAll = false
  @State private var refresh = 0
  /// The provider answered with an empty list. There is nothing to pick from, so the field
  /// stays, with a note that says why.
  @State private var empty = false
  private static let other = "\u{1}other"

  /// The provider and address a loaded list belongs to.
  private var source: String { options.textCatalogSource }
  private var loadID: String { "\(source)|\(refresh)" }
  private var choices: [String] {
    catalog?.choices(current: model, showAll: showAll) ?? []
  }

  var body: some View {
    Group {
      if catalog != nil {
        Picker(
          "Selected model",
          selection: Binding(
            get: { manual ? Self.other : model },
            set: { choice in
              if choice == Self.other { manual = true } else { manual = false; model = choice }
            })
        ) {
          ForEach(choices, id: \.self) { Text($0).tag($0) }
          Text("Other…").tag(Self.other)
        }
        .accessibilityIdentifier("textModelPicker")
        // A saved ID stays selectable even when the provider's list does not have it. The
        // note is a line of its own because a suffix in the picker is cut off at large sizes.
        if let catalog, !manual, !model.isBlank, !catalog.containsModel(model) {
          Text("This model ID isn’t in the provider’s catalog.")
            .font(.footnote).foregroundStyle(.secondary)
        }
      }
      if catalog == nil {
        TextField("Text model", text: $model).accessibilityIdentifier("textModelField")
      } else if manual {
        NamedField(name: "Other model ID") {
          TextField("Text model", text: $model).accessibilityIdentifier("textModelField")
        }
      }
      if let catalog, catalog.hasExtraModels {
        Toggle("Show all models", isOn: $showAll)
      }
      if hasKey {
        Button(
          catalog == nil ? "Load models" : "Refresh models", systemImage: "arrow.clockwise"
        ) { refresh += 1 }
        .disabled(loading)
        .accessibilityIdentifier("loadTextModels")
      }
      if loading { ProgressView("Loading models…") }
      if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
      else if catalog == nil && !loading {
        Text(
          needsEndpoint
            ? "Enter a valid HTTPS endpoint above to add its API key. You can also type a model ID."
            : !hasKey
              ? "Add the key to browse your provider’s catalog. You can also type a model ID."
              : empty
                ? "The provider returned no models. Type a model ID."
                : "Tap Load models to browse your provider’s catalog, or type a model ID."
        )
        .font(.footnote).foregroundStyle(.secondary)
      } else if catalog != nil, !loading {
        Text("The list is your provider’s catalog. Access and suitability for text can vary.")
          .font(.footnote).foregroundStyle(.secondary)
      }
    }
    .task(id: loadID) { await load() }
    .onChange(of: source) {
      // A list from another provider or address says nothing about this one.
      catalog = nil
      manual = false
      showAll = false
      empty = false
    }
    .onChange(of: hasKey) {
      // A list fetched with a key that is gone no longer describes what can be used.
      guard !hasKey else { return }
      catalog = nil
      manual = false
      showAll = false
      problem = nil
      empty = false
    }
  }

  private func load() async {
    problem = nil
    empty = false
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
      empty = loaded.all.isEmpty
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
          Section(matches.count == 1 ? "1 model" : "\(matches.count) models") {
            if matches.isEmpty {
              Text(
                !query.isEmpty
                  ? "No matching models."
                  : scope == .all
                    ? "The provider returned no models. Close and type a model ID."
                    : "No candidates found. Try All models, or close and type a model ID."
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
          // Also reached from first-run setup, where the key field is behind this sheet.
          guard options.route.provider == "Deepgram" || !secret.isBlank else {
            problem = "Enter your API key first, then discover models."
            return
          }
          results = try await Client.catalog(options, key: secret)
        } catch {
          problem =
            error is Problem
            ? error.localizedDescription : "Couldn’t load models. Check your connection."
        }
      }
    }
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
          // The shared overview describes Mac cursor dictation, which also reads selected text.
          Text(
            "When Include cursor context is on, dictation on the Yapperly keyboard reads up to \(CursorContext.maxBeforeCharacters) characters before the cursor and \(CursorContext.maxAfterCharacters) after it on iPhone and iPad. Mac cursor dictation can also read up to \(CursorContext.maxSelectedCharacters) selected characters. Secure password fields are always skipped, and surrounding text is never saved in history or logs."
          )
          .font(.subheadline)
        }
        Section("How it works") {
          Text(
            "Cleanup and keyboard translation: On iPhone and iPad the text model never receives cursor context. Cleanup uses it only in Mac cursor dictation."
          )
          .font(.subheadline)
          Text(CursorContextInfo.keyboardNote)
            .font(.subheadline)
        }
        Section("Provider support") {
          // The cleanup row describes Mac cursor dictation, which this device does not do.
          ForEach(CursorContextInfo.providerRows.filter { $0.id != "cleanup" }) { row in
            VStack(alignment: .leading, spacing: 4) {
              HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.id == "apple" ? Route.apple.label : row.provider)
                  .font(.subheadline.weight(.semibold))
                Spacer(minLength: 4)
                Text(row.support)
                  .font(.caption.weight(.medium))
                  .foregroundStyle(.secondary)
                  .padding(.horizontal, 8)
                  .padding(.vertical, 2)
                  .background(Color.secondary.opacity(0.14), in: Capsule())
              }
              // Only one of the two on-device recognizers takes hints.
              Text(
                row.id == "apple"
                  ? "Supported on-device recognizers may use terms as local hints (stays on device)."
                  : row.detail
              )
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

/// Lists the placeholders cleanup instructions can use and where each one has a value.
struct PlaceholdersPage: View {
  var body: some View {
    Form {
      Section {
        ForEach(PromptToken.allCases.filter { !$0.filledOnMacOnly }) { row($0) }
      } header: {
        Text("Filled in on this device")
      } footer: {
        Text(
          "Type a placeholder into the cleanup instructions and Yapperly replaces it with its value when cleanup runs. Wrap text in {{#name}} and {{/name}} to keep it only when that value exists."
        )
      }
      Section {
        ForEach(PromptToken.allCases.filter(\.filledOnMacOnly)) { row($0) }
      } header: {
        Text("Filled in on the Mac")
      } footer: {
        Text(
          "On iPhone and iPad these stay empty, because cleanup here never receives text from around the cursor or the name of an app."
        )
      }
    }
    .navigationTitle("Placeholders")
    .navigationBarTitleDisplayMode(.inline)
  }

  private func row(_ token: PromptToken) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(token.label)
      Text(verbatim: token.placeholder)
        .font(.footnote.monospaced())
        .textSelection(.enabled)
      Text(token.summary).font(.footnote).foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .combine)
  }
}
#endif
