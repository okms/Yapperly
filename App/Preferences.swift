import SwiftUI
import YapperCore

struct Preferences: View {
  let recorder: Recorder
  @State var options: Options
  @Environment(\.dismiss) private var dismiss
  @State private var google = ""
  @State private var other = ""
  @State private var loadedBase = ""
  @State private var message = ""
  @State private var checking = false
  @State private var failed = false
  @State private var hasGoogle = false
  @State private var hasOther = false

  private var usesGoogle: Bool {
    options.route != .compatible || (options.polish && options.editor == .google)
  }
  private var usesOther: Bool {
    options.route == .compatible || (options.polish && options.editor == .compatible)
  }
  var body: some View {
    NavigationStack {
      Form {
        Section("Voice") {
          Picker("Provider", selection: $options.route) {
            ForEach(Route.allCases, id: \.self) { route in Text(route.label).tag(route) }
          }
          TextField("Speech model", text: $options.model)
          Button("Use recommended model") {
            var defaults = Options()
            defaults.route = options.route
            options.model = defaults.model
          }
          TextField(
            "Language (blank for auto)", text: $options.language, prompt: Text("e.g. nb-NO"))
          Text(
            options.route == .live
              ? "Audio streams to Google as you speak." : "Audio is uploaded when you finish."
          ).font(.footnote).foregroundStyle(.secondary)
        }
        Section("Text") {
          Toggle("Clean up after dictation", isOn: $options.polish)
          if options.polish {
            Picker("Text provider", selection: $options.editor) {
              Text("Google Gemini").tag(Editor.google)
              Text("OpenAI compatible").tag(Editor.compatible)
            }
            TextField("Text model", text: $options.textModel)
            TextField("Instructions", text: $options.instruction, axis: .vertical).lineLimit(3...7)
            Button("Reset instructions") { options.instruction = Options().instruction }
            Text("The text provider receives your transcript and instructions.").font(.footnote)
              .foregroundStyle(.secondary)
          }
        }
        Section("Keys on this device") {
          if usesGoogle {
            SecureField(hasGoogle ? "Replace saved Google key" : "Google API key", text: $google)
            if hasGoogle { Button("Forget Google key", role: .destructive) { remove("google") } }
          }
          if usesOther {
            TextField("API base (include /v1)", text: $options.base)
              .onChange(of: options.base) {
                other = ""
                refresh()
              }
            SecureField(hasOther ? "Replace saved endpoint key" : "Endpoint API key", text: $other)
            if hasOther { Button("Forget endpoint key", role: .destructive) { remove(loadedBase) } }
            Text(
              "Audio or text and this endpoint’s key will go to \(options.base). Use a trusted HTTPS server."
            ).font(.footnote).foregroundStyle(.secondary)
          }
        }
        Section {
          Button("Test connection", systemImage: "network") { Task { await check() } }
          Text(
            "Tests Live setup or uploads one second of silence. Cleanup uses a sample sentence if enabled. Provider charges may apply."
          ).font(.footnote).foregroundStyle(.secondary)
          if checking { ProgressView() }
          if !message.isEmpty {
            Text(message).foregroundStyle(failed ? Color.red : Color.secondary)
          }
        }
        #if os(macOS)
          Section("At the cursor") {
            Text(
              "Press Control–Option–Space twice to start and finish. Allow Accessibility for direct insertion. Otherwise the result goes to the clipboard."
            )
            Button("Open Accessibility settings") {
              NSWorkspace.shared.open(
                URL(
                  string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
              )
            }
          }
        #else
          Section("Keyboard") {
            Text(
              "Add Yapperly under Settings → General → Keyboard → Keyboards and enable Full Access. Start keyboard recording in Yapperly, switch apps, then finish and insert using the globe key. Only the app contacts providers."
            )
          }
        #endif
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
    .onChange(of: options) { message = "" }
    .onChange(of: google) { message = "" }
    .onChange(of: other) { message = "" }
    #if os(macOS)
      .frame(width: 510, height: 610)
    #endif
  }
  private func refresh() {
    loadedBase = (try? options.compatibleAccount) ?? ""
    hasGoogle = (try? Vault.read("google").isEmpty) == false
    hasOther = !loadedBase.isEmpty && (try? Vault.read(loadedBase).isEmpty) == false
  }
  private func remove(_ account: String) {
    do {
      try Vault.save("", for: account)
      if account == "google" { google = "" } else { other = "" }
      refresh()
    } catch {
      failed = true
      message = error.localizedDescription
    }
  }
  private func key(_ account: String) throws -> String {
    let field = account == "google" ? google : (loadedBase == account ? other : "")
    return try field.isEmpty ? Vault.read(account) : field
  }
  private func save() {
    do {
      if !usesOther { options.base = recorder.options.base }
      try options.validate()
      if usesOther && !other.isEmpty {
        guard try options.compatibleAccount == loadedBase else {
          throw Problem("Re-enter the key for this endpoint.")
        }
        try Vault.save(other, for: loadedBase)
      }
      if usesGoogle && !google.isEmpty { try Vault.save(google, for: "google") }
      try recorder.save(options)
      recorder.notice = ""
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
      _ = try options.route.resolve(options.model)
      if options.polish { _ = try options.cleanupRequest("") }
      let secret = try key(options.account)
      if options.route == .live {
        _ = try options.route.resolve(options.model)
        let connection = try StreamSession(key: secret)
        do { try await connection.open(options) } catch {
          await connection.close()
          throw error
        }
        await connection.close()
      } else {
        _ = try await Client.batch(
          options, key: secret, pcm: Data(repeating: 0, count: 32000), check: true)
      }
      if options.polish {
        _ = try await Client.polish(
          "Testing one two three.", options: options, key: key(options.editorAccount))
      }
      failed = false
      message = "Connection successful. Save to use these settings."
    } catch {
      failed = true
      message = error.localizedDescription
    }
  }
}
