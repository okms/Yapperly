#if os(iOS)
import SwiftUI
import YapperCore

struct Welcome: View {
  let recorder: Recorder
  @State private var draft: ProviderDraft
  @State private var error: String?
  @State private var expanded = false
  @FocusState private var editing: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(recorder: Recorder) {
    self.recorder = recorder
    _draft = State(initialValue: ProviderDraft(recorder.options))
  }

  private var usesGoogle: Bool { draft.route == .live || draft.route == .batch }
  private var usesLocalSpeech: Bool { draft.route.isLocal }
  @State private var stored = false
  private func checkKeychain() {
    stored = (try? draft.options.account).map { Vault.contains($0) } ?? false
  }
  private var ink: Color { scheme == .dark ? .white : .song }
  private var hasCredential: Bool {
    !draft.secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || stored
  }
  var body: some View {
    GeometryReader { proxy in
      ScrollView {
        VStack(spacing: 0) {
          banner.clipShape(RoundedRectangle(cornerRadius: 25)).padding(.horizontal, 16).padding(
            .top, 10)
          VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
              Text("Set up dictation").font(.system(.title, design: .rounded, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 10) {
              HStack {
                Label("Provider", systemImage: "waveform").font(.headline)
                Spacer()
                Picker("Provider", selection: $draft.route) {
                  ForEach(Route.allCases, id: \.self) { route in Text(route.label).tag(route) }
                }.labelsHidden().fixedSize(horizontal: false, vertical: true).tint(ink)
              }
              Label(draft.route.cursorContextSupport.badge, systemImage: "text.cursor")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
              DictationLanguages(selection: $draft.languageChoices, onDevice: usesLocalSpeech)
                .font(.subheadline).frame(minHeight: 40)
              if draft.route == .compatible {
                TextField("HTTPS base URL including /v1", text: $draft.base).textFieldStyle(
                  .roundedBorder
                )
                .accessibilityLabel("API base URL")
              }
              if !usesLocalSpeech {
              DisclosureGroup(isExpanded: $expanded) {
                TextField("Speech model", text: $draft.model).textFieldStyle(.roundedBorder)
                  .padding(.top, 6)
                ModelBrowser(options: draft.options, model: $draft.model) {
                  try draft.secret.isEmpty ? Vault.read(draft.options.account) : draft.credential()
                }
              } label: {
                Text(draft.model.isEmpty ? "Choose a speech model" : draft.model)
                  .font(.callout.monospaced()).foregroundStyle(ink).lineLimit(2)
              }.tint(ink)
              }
              Divider()
              if !usesLocalSpeech {
              HStack {
                Image(systemName: "key.fill").foregroundStyle(ink).accessibilityHidden(true)
                SecureField(
                  stored
                    ? "Saved in Keychain" : "\(draft.route.provider) API key",
                  text: $draft.secret
                )
                .textFieldStyle(.plain).focused($editing).onSubmit { save() }
                .accessibilityIdentifier("setupKey")
                if stored && draft.secret.isEmpty {
                  Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
              }.frame(minHeight: 44)
              } else {
                Label(
                  "No API key is needed. Speech Recognition permission is requested when you start. Audio stays on this device.",
                  systemImage: "iphone.and.arrow.forward"
                )
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
              }
              if let error {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(
                  horizontal: false, vertical: true)
              }
              if usesGoogle {
                Link(destination: URL(string: "https://aistudio.google.com/apikey")!) {
                  Label("Get a Gemini key", systemImage: "arrow.up.right.square")
                }.font(.subheadline.weight(.medium)).accessibilityIdentifier("providerKeyHelp")
              }
            }
            .padding(16)
            .background(
              scheme == .dark ? Color(white: 0.16) : Color.white,
              in: RoundedRectangle(cornerRadius: 20)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 20).stroke(
                editing ? ink.opacity(0.7) : Color.secondary.opacity(0.15), lineWidth: 1))
            VStack(alignment: .leading, spacing: 9) {
              Label(
                draft.options.disclosure,
                systemImage: usesLocalSpeech ? "iphone.and.arrow.forward" : "paperplane")
              if !usesLocalSpeech {
                Label(
                  keyDisclosure,
                  systemImage: "lock")
              }
            }.foregroundStyle(.primary.opacity(0.8)).font(.subheadline).fixedSize(
              horizontal: false, vertical: true)
            VStack(spacing: 8) {
              Button(action: save) {
                HStack {
                  Text("Save and continue")
                  Image(systemName: "arrow.right")
                }
                .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(.white).background(Color.song, in: Capsule())
              }.buttonStyle(.plain)
                .accessibilityIdentifier("setupSave")
              Text(usesLocalSpeech
                ? "We’ll ask for microphone and Speech Recognition access when you start."
                : "We’ll ask for microphone access when you start dictating.").font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
          }.padding(22)
          Spacer(minLength: 0)
        }.frame(maxWidth: 560).frame(minHeight: proxy.size.height)
          .frame(maxWidth: .infinity)
      }.scrollDismissesKeyboard(.interactively)
    }
    .background(scheme == .dark ? Color(white: 0.09) : Color(red: 0.968, green: 0.967, blue: 0.95))
    .autocorrectionDisabled()
    #if os(iOS)
      .textInputAutocapitalization(.never)
    #endif
    .onAppear { checkKeychain() }
    .onChange(of: draft.options) {
      error = nil
    }
    .onChange(of: try? draft.options.account) {
      checkKeychain()
    }
    .onChange(of: draft.secret) { error = nil }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: draft.route)
  }

  private var keyDisclosure: String {
    #if os(iOS)
      // Nothing is stored before Save, and the keyboard is given the key from iOS 26 only.
      if #available(iOS 26.0, *) {
        return
          "Saving stores your key in Keychain. The app and keyboard use it to send audio to your provider. Usage may cost money."
      }
      return
        "Saving stores your key in Keychain. The app uses it to send audio to your provider. Usage may cost money."
    #else
      "Your key is saved in Keychain and sent only to your provider. Usage may cost money."
    #endif
  }

  private var banner: some View {
    HStack(spacing: 10) {
      Image("Songbird").resizable().frame(width: 68, height: 68)
        .clipShape(RoundedRectangle(cornerRadius: 19)).accessibilityHidden(true)
      Text("Yapperly").font(.system(.title2, design: .rounded, weight: .bold))
      Spacer()
      Button {
        recorder.exitSetup()
      } label: {
        Text("Later").font(.subheadline.weight(.medium))
          .padding(.horizontal, 15).frame(minHeight: 44)
          .background(.white.opacity(0.17), in: Capsule())
      }.buttonStyle(.plain)
        .accessibilityHint("Explore Yapperly without adding a key")
    }.foregroundStyle(.white).padding(.horizontal, 20).frame(minHeight: 94)
      .background {
        ZStack {
          LinearGradient(
            colors: [.song, Color(red: 0.12, green: 0.15, blue: 0.65)], startPoint: .topLeading,
            endPoint: .bottomTrailing)
          Canvas { context, size in
            for i in 0..<9 {
              var wave = Path()
              wave.move(to: CGPoint(x: 0, y: size.height))
              wave.addCurve(
                to: CGPoint(x: size.width, y: 20 + CGFloat(i) * 10),
                control1: CGPoint(x: size.width * 0.4, y: size.height - CGFloat(i) * 9),
                control2: CGPoint(x: size.width * 0.68, y: size.height + 70))
              context.stroke(wave, with: .color(.white.opacity(0.18)), lineWidth: 1)
            }
          }.clipped()
        }
      }
  }

  private func save() {
    guard hasCredential || usesLocalSpeech else {
      error = "Enter your API key to continue."
      editing = true
      return
    }
    do {
      let settings = try draft.options.forStorage()
      if !usesLocalSpeech && (!draft.secret.isEmpty || !stored) {
        try Vault.save(draft.credential(), for: settings.account)
      }
      recorder.notice = ""
      try recorder.save(settings)
      recorder.exitSetup()
    } catch {
      expanded = true
      self.error = error.localizedDescription
    }
  }
}
#endif
