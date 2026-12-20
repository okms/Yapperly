#if os(macOS)
  import AppKit
  import YapperCore

  /// Records a meeting beside dictation. Audio lives in a temporary folder until the transcript is
  /// saved, then it is removed. An interrupted recording stays on disk and is offered again.
  @MainActor
  final class MacMeetingSession {
    static let shared = MacMeetingSession()
    enum Mode: Int { case manual, ask, automatic }
    static var mode: Mode {
      get {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "meetingAutoRecord") { return .automatic }
        return defaults.bool(forKey: "meetingOffer") ? .ask : .manual
      }
      set {
        UserDefaults.standard.set(newValue == .automatic, forKey: "meetingAutoRecord")
        UserDefaults.standard.set(newValue == .ask, forKey: "meetingOffer")
      }
    }
    static let voicesKey = "meetingVoices"
    static var identifyVoices: Bool {
      UserDefaults.standard.object(forKey: voicesKey) as? Bool ?? true
    }
    static let summaryKey = "meetingSummary"
    static let summaryTemplateKey = "meetingSummaryTemplate"
    static var summaryTemplate: MeetingSummaryTemplate {
      get {
        MeetingSummaryTemplate(
          rawValue: UserDefaults.standard.string(forKey: summaryTemplateKey) ?? "") ?? .standard
      }
      set {
        UserDefaults.standard.set(newValue.rawValue, forKey: summaryTemplateKey)
      }
    }
    private static let disclosureKey = "meetingDisclosureSeen"
    /// A forgotten recording stops here. Its audio is kept until the user decides.
    private static let longestRecording = 4 * 3_600

    private enum Phase {
      case idle
      case confirming(app: String?)
      case offering(app: String)
      case starting
      case recording(MeetingRecord, since: Date, hint: String?)
      case finishing(String)
      case processing(MeetingRecord, String, Double? = nil)
      case ready(URL, text: String, note: String?)
      case kept(MeetingRecord, String)
      case notice(String)
    }

    private struct Job: Sendable {
      let record: MeetingRecord
      let store: MeetingStore
      let transcripts: URL
      let config: Options
      let key: String
      let identifyVoices: Bool
      let rules: WritingRules?
      let summary: Options?
      let summaryKey: String
      let template: MeetingSummaryTemplate
      let privateNotes: String
    }

    private struct Outcome: Sendable {
      let file: URL
      let text: String
      let note: String?
    }

    /// Turn texts are saved as they arrive, so a failed meeting resumes where it stopped.
    private actor Progress {
      private var texts: [String: String]
      private let store: MeetingStore
      private let record: MeetingRecord
      init(_ texts: [String: String], store: MeetingStore, record: MeetingRecord) {
        self.texts = texts
        self.store = store
        self.record = record
      }
      func add(_ key: String, _ text: String) {
        texts[key] = text
        try? store.saveProgress(texts, for: record)
      }
    }

    var onChange: (() -> Void)?
    var showSetup: (() -> Void)?

    private let recorder = Recorder.shared
    private let pill = MeetingPill()
    private let watcher = MacCallWatcher()
    private var phase = Phase.idle {
      didSet {
        confirmingDiscard = false
        if case .recording = oldValue, !isRecording {
          linkedApp = nil
          microphoneName = nil
          revealInputUntil = nil
          applyOfferSetting()
        }
        render()
        onChange?()
      }
    }
    private var linkedApp: String?
    private var microphoneName: String?
    private var revealInputUntil: Date?
    private var prefersCompact: Bool {
      get { UserDefaults.standard.bool(forKey: "meetingIndicatorCompact") }
      set { UserDefaults.standard.set(newValue, forKey: "meetingIndicatorCompact") }
    }

    private func indicator(hint: String?) -> MeetingIndicator {
      MeetingIndicator(prefersCompact: prefersCompact, hasWarning: hint != nil || revealInputUntil != nil)
    }
    private var transcription: Task<Void, Never>?
    private var jobs = MeetingJobs<Phase>()
    private var confirmingDiscard = false
    private var ticker: Task<Void, Never>?
    private var offerTimeout: Task<Void, Never>?
    private var activePrivateNotes = ""
    private var notesPanel: NSPanel?
    private weak var notesTextView: NSTextView?

    private static var support: URL {
      URL.applicationSupportDirectory
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Yapperly")
    }
    private let store = MeetingStore(
      folder: MacMeetingSession.support.appendingPathComponent("MeetingAudio"))
    let transcriptsFolder = MacMeetingSession.support.appendingPathComponent("Meetings")

    // MARK: State for menus

    var isRecording: Bool {
      if case .recording = phase { return true }
      return false
    }
    var isBusy: Bool {
      switch phase {
      case .starting, .recording, .finishing, .processing: true
      default: false
      }
    }
    var menuTitle: String {
      switch phase {
      case .recording: "Stop meeting and transcribe"
      case .starting: "Starting meeting recording…"
      case .finishing: "Finishing recording…"
      case .processing: "Record new meeting"
      default: "Record meeting"
      }
    }
    var menuEnabled: Bool {
      switch phase {
      case .starting, .finishing: false
      default: true
      }
    }
    var hasTranscripts: Bool {
      FileManager.default.fileExists(atPath: transcriptsFolder.path)
    }
    /// The newest recording whose audio is still waiting for a transcript.
    var unfinished: MeetingRecord? {
      guard !isBusy else { return nil }
      return store.unfinished().first { !jobs.contains($0.id) }
    }

    // MARK: Launch

    func launch() {
      applyOfferSetting()
      guard case .idle = phase, let record = store.unfinished().first else { return }
      phase = .kept(record, "A meeting recording from \(Self.when(record.started)) was not transcribed.")
    }

    func applyOfferSetting() {
      if Self.mode != .manual || linkedApp != nil {
        watcher.onEvent = { [weak self] in self?.call($0) }
        watcher.start()
      } else {
        watcher.stop()
      }
      if case .offering = phase, Self.mode != .ask { showBackgroundWork() }
    }

    private func call(_ event: CallWatch.Event) {
      switch event {
      case .started(let app):
        guard Self.mode != .manual else { return }
        switch phase {
        case .idle, .ready, .notice, .kept, .processing: break
        default: return
        }
        guard recorder.consent.next != .provider else { return }
        if Self.mode == .automatic {
          start(app: app)
          return
        }
        phase = .offering(app: app)
        offerTimeout?.cancel()
        offerTimeout = Task { [weak self] in
          try? await Task.sleep(for: .seconds(20))
          guard !Task.isCancelled, let self, case .offering = self.phase else { return }
          self.showBackgroundWork()
        }
      case .ended(let app):
        switch phase {
        case .offering(let offered) where offered == app:
          showBackgroundWork()
        case .recording(let record, let since, _) where linkedApp == app:
          if !confirmingDiscard {
            phase = .recording(record, since: since, hint: "Call ended? Stopping in about 20 seconds.")
          }
        default: break
        }
      case .resumed(let app):
        if !confirmingDiscard, linkedApp == app, case .recording(let record, let since, _) = phase {
          phase = .recording(record, since: since, hint: nil)
        }
      case .finished(let app):
        guard linkedApp == app else { return }
        if case .starting = phase {
          linkedApp = nil
        } else if confirmingDiscard {
          linkedApp = nil
          applyOfferSetting()
        } else {
          stop()
        }
      }
    }

    // MARK: Actions

    func toggle() {
      switch phase {
      case .recording: stop()
      case .starting, .finishing: break
      default: begin(app: nil)
      }
    }

    private func begin(app: String?) {
      offerTimeout?.cancel()
      recorder.refreshAccess()
      guard recorder.consent.next != .provider else {
        showBackgroundWork()
        recorder.showingSetup = true
        showSetup?()
        return
      }
      if UserDefaults.standard.bool(forKey: Self.disclosureKey) {
        start(app: app)
      } else {
        phase = .confirming(app: app)
      }
    }

    private func start(app: String?) {
      UserDefaults.standard.set(true, forKey: Self.disclosureKey)
      activePrivateNotes = ""
      closeNotesPanel()
      linkedApp = app
      phase = .starting
      Task {
        var created: MeetingRecord?
        do {
          guard await AccessGuide.requestMicrophone() == .allowed else {
            throw Problem("Allow microphone access for Yapperly in System Settings, then try again.")
          }
          let source = app ?? MacCallWatcher.currentCall()
          if app != nil, linkedApp == nil { throw Problem("The call ended before recording started.") }
          linkedApp = source
          applyOfferSetting()
          let subject = source == "Teams" ? MacCallWatcher.teamsTitle() : nil
          let record = try store.create(app: source, subject: subject)
          created = record
          let id = record.id
          microphoneName = try await MacExtrasLoader.startMeetingCapture(
            system: store.audio(.them, for: record), microphone: store.audio(.me, for: record),
            onLevel: { mic, system in
              Task { @MainActor in
                let session = MacMeetingSession.shared
                guard case .recording(let active, _, _) = session.phase, active.id == id else { return }
                session.pill.append(mic: mic, system: system)
              }
            },
            onMicrophoneChanged: { name in
              Task { @MainActor in
                let session = MacMeetingSession.shared
                guard case .recording(let active, _, _) = session.phase, active.id == id else { return }
                session.microphoneName = name
                if session.prefersCompact { session.revealInputUntil = Date().addingTimeInterval(4) }
                session.render()
              }
            }
          ) { message in
            Task { @MainActor in MacMeetingSession.shared.interrupted(id, message) }
          }
          if source != nil, linkedApp == nil {
            await MacExtrasLoader.stopMeetingCapture()
            throw Problem("The call ended before recording started.")
          }
          MacAccess.play("Tink")
          phase = .recording(record, since: Date(), hint: nil)
          startTicker()
        } catch {
          linkedApp = nil
          applyOfferSetting()
          if let created { try? store.remove(created) }
          phase = .notice(error.localizedDescription)
        }
      }
    }

    func stop() {
      guard case .recording(let record, _, _) = phase else { return }
      ticker?.cancel()
      phase = .finishing("Finishing recording…")
      Task {
        await MacExtrasLoader.stopMeetingCapture()
        transcribe(record)
      }
    }

    /// The capture ended by itself. Whatever reached the disk is transcribed.
    private func interrupted(_ id: UUID, _ message: String) {
      guard case .recording(let record, _, _) = phase, record.id == id else { return }
      ticker?.cancel()
      MacAccess.play("Basso")
      recorder.notice = message
      phase = .finishing("Recording stopped early…")
      Task {
        await MacExtrasLoader.stopMeetingCapture()
        transcribe(record)
      }
    }

    private func stopAtLimit() {
      guard case .recording(let record, _, _) = phase else { return }
      ticker?.cancel()
      phase = .finishing("Finishing recording…")
      Task {
        await MacExtrasLoader.stopMeetingCapture()
        MacAccess.play("Basso")
        phase = .kept(record, "Recording stopped after four hours.")
      }
    }

    private func discardRecording() {
      guard case .recording(let record, _, _) = phase else { return }
      ticker?.cancel()
      activePrivateNotes = ""
      closeNotesPanel()
      phase = .finishing("Discarding…")
      Task {
        await MacExtrasLoader.stopMeetingCapture()
        try? store.remove(record)
        showBackgroundWork()
      }
    }

    func transcribeUnfinished() {
      guard let record = unfinished else { return }
      transcribe(record)
    }

    private func transcribe(_ record: MeetingRecord) {
      let job: Job
      do {
        var config = recorder.style.configured(recorder.options)
        config.route = config.route.recorded
        _ = try config.route.resolve(config.model)
        let key = config.route.isLocal ? "" : try Vault.read(config.account)
        guard config.route.isLocal || !key.isEmpty else {
          throw Problem("Add your API key in Settings to transcribe this meeting.")
        }
        var summary: Options?
        var summaryKey = ""
        let template = Self.summaryTemplate
        let capturedNotes = currentPrivateNotes().trimmingCharacters(in: .whitespacesAndNewlines)
        activePrivateNotes = ""
        closeNotesPanel()
        if UserDefaults.standard.bool(forKey: Self.summaryKey),
          let saved = try? Vault.read(config.editorAccount), !saved.isEmpty
        {
          var options = config
          options.instruction = template.instruction(privateNotes: capturedNotes)
          options.cursorContext = false
          summary = options
          summaryKey = saved
        }
        job = Job(
          record: record, store: store, transcripts: transcriptsFolder, config: config, key: key,
          identifyVoices: Self.identifyVoices, rules: try? WritingRules(recorder.style.rules),
          summary: summary, summaryKey: summaryKey, template: template, privateNotes: capturedNotes)
      } catch {
        phase = .kept(record, error.localizedDescription)
        return
      }
      let id = record.id
      guard !jobs.contains(id) else { return }
      let previous = transcription
      jobs.enqueue(id, .processing(record, "Preparing audio…"))
      showBackgroundWork()
      transcription = Task {
        await previous?.value
        do {
          let outcome = try await Self.run(job) { status, fraction in
            Task { @MainActor in MacMeetingSession.shared.progress(id, status, fraction) }
          }
          // The transcript is on disk. Only now does the audio go.
          try? store.remove(record)
          archive(outcome.text)
          if !recorder.busy, recorder.text.isEmpty {
            recorder.original = outcome.text
            recorder.text = outcome.text
          }
          jobs.finish(id, .ready(outcome.file, text: outcome.text, note: outcome.note))
        } catch {
          jobs.finish(id, .kept(record, error.localizedDescription))
        }
        if jobs.current == nil { transcription = nil }
        // Never replace an offer, a live recording or its discard confirmation.
        if case .processing = phase {
          showBackgroundWork()
          switch phase {
          case .ready: MacAccess.play("Glass")
          case .kept: MacAccess.play("Basso")
          default: break
          }
        }
      }
    }

    private func showBackgroundWork() {
      phase = jobs.current ?? jobs.nextResult() ?? .idle
    }

    private func progress(_ id: UUID, _ status: String, _ fraction: Double?) {
      guard case .processing(let record, _, let last) = jobs.state(for: id) else { return }
      jobs.update(id, .processing(record, status, fraction ?? last))
      if case .processing = phase { showBackgroundWork() }
    }

    /// History keeps the words when it is on. Meeting audio is never kept.
    private func archive(_ text: String) {
      guard recorder.library.mode != .off else { return }
      let history = recorder.library.store
      Task.detached(priority: .utility) {
        do {
          try history.save(text, audio: Data(), mode: .text)
        } catch {
          await MainActor.run {
            Recorder.shared.notice = "Couldn’t save history. The meeting transcript file is saved."
          }
        }
      }
    }

    // MARK: Transcription

    nonisolated private static func run(
      _ job: Job, status: @escaping @Sendable (String, Double?) -> Void
    ) async throws -> Outcome {
      let record = job.record
      var decoded: [URL] = []
      defer { for file in decoded { try? FileManager.default.removeItem(at: file) } }
      var tracks: [MeetingSpeaker: Data] = [:]
      var unreadable: Error?
      for speaker in MeetingSpeaker.allCases {
        tracks[speaker] = Data()
        let source = job.store.audio(speaker, for: record)
        guard FileManager.default.fileExists(atPath: source.path) else { continue }
        let target = source.deletingPathExtension().appendingPathExtension("pcm")
        decoded.append(target)
        do {
          try await MacExtrasLoader.decodeMedia(fileAt: source, toPCMFile: target)
          tracks[speaker] = try Data(contentsOf: target, options: .alwaysMapped)
        } catch {
          unreadable = unreadable ?? error
        }
      }
      let mine = tracks[.me] ?? Data()
      let theirs = tracks[.them] ?? Data()
      guard mine.count + theirs.count > 0 else {
        throw unreadable ?? Problem("This recording has no audio.")
      }

      // Each track starts when its first sound arrived. Put both on one timeline.
      let starts = MeetingSpeaker.allCases.compactMap { job.store.start($0, for: record) }
      let earliest = starts.min() ?? 0
      func lead(_ speaker: MeetingSpeaker) -> Int {
        let bytes = MeetingAudio.leadingSilence(
          start: job.store.start(speaker, for: record), earliest: earliest)
        return (bytes / 2 + MeetingAudio.frameSamples / 2) / MeetingAudio.frameSamples
      }
      let leads = [MeetingSpeaker.me: lead(.me), .them: lead(.them)]
      let myLevels = [Float](repeating: 0, count: lead(.me)) + MeetingAudio.levels(mine)
      let theirLevels = [Float](repeating: 0, count: lead(.them)) + MeetingAudio.levels(theirs)
      var turns = MeetingTurns.detect(me: myLevels, them: theirLevels)
      guard !turns.isEmpty else { throw Problem("No speech was found in this recording.") }

      let known = job.store.progress(for: record)
      // Reuse the original segmentation on retry. Changing boundaries would resend paid work.
      let voiceFile = job.store.folder(record).appendingPathComponent("voices.json")
      var note: String?
      if let data = try? Data(contentsOf: voiceFile),
        let voices = try? JSONDecoder().decode([MeetingVoice].self, from: data)
      {
        turns = MeetingVoice.assign(voices, to: turns, lead: lead(.them))
      } else if job.identifyVoices, known.isEmpty, turns.contains(where: { $0.speaker == .them }) {
        status("Distinguishing speakers…", nil)
        let data = await MacExtrasLoader.identifyVoices(theirs) { fraction in
          status("Distinguishing speakers…", fraction)
        }
        if let data,
          let voices = try? JSONDecoder().decode([MeetingVoice].self, from: data), !voices.isEmpty,
          (try? data.write(to: voiceFile, options: .atomic)) != nil
        {
          turns = MeetingVoice.assign(voices, to: turns, lead: lead(.them))
        } else {
          note = "Couldn’t distinguish remote speakers. Use Speakers to label them."
        }
      }
      let progress = Progress(known, store: job.store, record: record)
      let batches = MeetingBatch.plan(turns, known: known)
      let byTurn = Dictionary(uniqueKeysWithValues: batches.map { ($0.turn.key, $0) })
      let total = batches.count
      let config = job.config
      let key = job.key
      let audio = tracks
      let saved = batches.filter { known[$0.turn.key] != nil }.count
      status("Transcribing", Double(saved) / Double(total))
      let parts = try await MeetingTranscriber.run(
        batches.map(\.turn), known: known, concurrent: 1,
        pause: { seconds in
          if seconds >= 10 { status("Provider busy · retrying in \(seconds)s", nil) }
          try await Task.sleep(for: .seconds(seconds))
          if seconds >= 10 { status("Retrying transcription…", nil) }
        },
        finished: { turn, text, done in
          await progress.add(turn.key, text)
          status("Transcribing", Double(done) / Double(total))
        }
      ) { turn in
        let track = audio[turn.speaker] ?? Data()
        let offset = leads[turn.speaker] ?? 0
        guard let batch = byTurn[turn.key] else { throw Problem("Missing meeting audio range.") }
        let pcm = batch.audio(from: track, lead: offset)
        guard !pcm.isEmpty else { return "" }
        do {
          if config.route.isLocal {
            return try await OnDeviceSpeech.transcribe(pcm, options: config, terms: [])
          }
          // Verbatim: words spoken in a meeting are never instructions to an editor.
          return try await Client.batch(config, key: key, pcm: pcm, smart: false)
        } catch let problem as Problem where problem.reason == .noSpeech {
          return ""
        }
      }

      var lines = MeetingTranscript.lines(parts)
      if let rules = job.rules {
        lines = lines.map { line in
          let corrected = rules.apply(line.text)
          return corrected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? line : MeetingLine(
              speaker: line.speaker, seconds: line.seconds, text: corrected, voice: line.voice)
        }
      }
      guard !lines.isEmpty else { throw Problem("No speech was recognized in this recording.") }
      let recorder = NSFullUserName()
      let plain = MeetingTranscript.plain(lines, recorder: recorder)

      var topic: String?
      var summary: String?
      if let options = job.summary {
        status("Summarizing…", 1)
        do {
          let reply = try await Client.polish(plain, options: options, key: job.summaryKey)
          (topic, summary) = MeetingTranscript.parseSummary(reply)
        } catch {
          note = [note, "The summary failed. " + error.localizedDescription].compactMap { $0 }.joined(separator: " ")
        }
      }

      topic = record.subject ?? topic
      let minutes = max(1, max(myLevels.count, theirLevels.count) / 600)
      var markdown = MeetingTranscript.markdown(
        title: topic ?? MeetingTranscript.title(app: record.app),
        details: [when(record.started) + " · \(minutes) min"], summary: summary, lines: lines, recorder: recorder)
      if let summary, (!job.privateNotes.isEmpty || job.template != .standard) {
        markdown = MeetingMarkdownDocument.replaceSummary(
          in: markdown, newSummary: summary, templateTitle: job.template.title,
          privateNotes: job.privateNotes.isEmpty ? nil : job.privateNotes)
      } else if !job.privateNotes.isEmpty {
        markdown = markdown.replacingOccurrences(
          of: "\n## Transcript\n",
          with: "\n## Private Notes\n\n\(job.privateNotes)\n\n## Transcript\n")
      }
      try FileManager.default.createDirectory(
        at: job.transcripts, withIntermediateDirectories: true)
      let name = MeetingTranscript.fileName(started: record.started, app: record.app, topic: topic)
      let file = MeetingTranscript.availableFile(name, in: job.transcripts)
      try Data(markdown.utf8).write(to: file, options: .atomic)
      let text = [topic, summary.map { "Summary\n" + $0 }, plain].compactMap { $0 }.joined(separator: "\n\n")
      return Outcome(file: file, text: text, note: note)
    }

    nonisolated private static func when(_ date: Date) -> String {
      let formatter = DateFormatter()
      formatter.dateStyle = .medium
      formatter.timeStyle = .short
      return formatter.string(from: date)
    }

    // MARK: Indicator

    private func startTicker() {
      ticker?.cancel()
      ticker = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(1))
          guard !Task.isCancelled, let self, case .recording(_, let since, let hint) = self.phase
          else { return }
          let elapsed = Int(Date().timeIntervalSince(since))
          if elapsed >= Self.longestRecording {
            self.stopAtLimit()
            return
          }
          if let until = self.revealInputUntil, Date() >= until {
            self.revealInputUntil = nil
            self.render()
          } else if !self.confirmingDiscard {
            self.pill.setTitle(self.indicator(hint: hint).title(seconds: elapsed))
          }
        }
      }
    }

    private var disclosure: String {
      let options = recorder.options
      let destination =
        options.route.isLocal
        ? "then transcribes it on this Mac"
        : "then sends the audio to \(options.route.provider) for transcription"
      return
        "Yapperly records your microphone and your Mac’s sound, \(destination). Get everyone’s permission first. The audio is deleted once the transcript is saved."
    }

    private func currentPrivateNotes() -> String {
      if let text = notesTextView?.string {
        activePrivateNotes = text
      }
      return activePrivateNotes
    }

    private func closeNotesPanel() {
      if let text = notesTextView?.string {
        activePrivateNotes = text
      }
      notesPanel?.orderOut(nil)
      notesPanel = nil
      notesTextView = nil
    }

    func openPrivateNotesEditor() {
      if let panel = notesPanel {
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return
      }
      let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 380, height: 240),
        styleMask: [.titled, .closable, .resizable, .utilityWindow],
        backing: .buffered, defer: false)
      panel.title = "Meeting Private Notes"
      panel.isFloatingPanel = true
      panel.isReleasedWhenClosed = false
      let content = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
      let hint = makeMacLabel(
        "Private notes stay on this Mac and are included when generating the meeting summary.",
        font: .systemFont(ofSize: 11), color: .secondaryLabelColor, wrapping: true)
      hint.translatesAutoresizingMaskIntoConstraints = false
      let (scroll, textView) = makeLeanTextView(font: .systemFont(ofSize: 13))
      textView.string = activePrivateNotes
      content.addSubview(hint)
      content.addSubview(scroll)
      NSLayoutConstraint.activate([
        hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
        hint.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
        hint.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
        scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
        scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
        scroll.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 8),
        scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
      ])
      panel.contentView = content
      panel.center()
      panel.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      notesPanel = panel
      notesTextView = textView
    }

    func savePrivateNotes(_ notes: String, for file: URL) throws {
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      let data = try handle.read(upToCount: MeetingArchiveSearch.maxFileBytes + 1) ?? Data()
      guard data.count <= MeetingArchiveSearch.maxFileBytes else {
        throw Problem("Meeting file is too large to edit.")
      }
      let markdown = String(decoding: data, as: UTF8.self)
      let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
      let updated: String
      if markdown.range(of: "\n## Summary", options: .caseInsensitive) != nil {
        let lines = markdown.components(separatedBy: "\n")
        var summaryBody: [String] = []
        var summaryHeadingTitle: String?
        var inSummary = false
        for line in lines {
          let t = line.trimmingCharacters(in: .whitespaces)
          if !inSummary {
            if t.lowercased().hasPrefix("## summary") {
              inSummary = true
              if let open = t.firstIndex(of: "("), let close = t.lastIndex(of: ")"), open < close {
                summaryHeadingTitle = String(t[t.index(after: open)..<close])
              }
            }
            continue
          }
          if t.hasPrefix("## ") { break }
          summaryBody.append(line)
        }
        updated = MeetingMarkdownDocument.replaceSummary(
          in: markdown,
          newSummary: summaryBody.joined(separator: "\n"),
          templateTitle: summaryHeadingTitle,
          privateNotes: trimmed)
      } else {
        let withoutOld = markdown.replacingOccurrences(
          of: #"(?s)\n## Private Notes\n.*?(?=\n## |\z)"#, with: "", options: .regularExpression)
        if trimmed.isEmpty {
          updated = withoutOld
        } else if withoutOld.contains("\n## Transcript\n") {
          updated = withoutOld.replacingOccurrences(
            of: "\n## Transcript\n",
            with: "\n## Private Notes\n\n\(trimmed)\n\n## Transcript\n")
        } else {
          updated = withoutOld.trimmingCharacters(in: .whitespacesAndNewlines)
            + "\n\n## Private Notes\n\n\(trimmed)\n"
        }
      }
      try Data(updated.utf8).write(to: file, options: .atomic)
    }

    func regenerateSummary(
      for file: URL, template: MeetingSummaryTemplate, privateNotes: String?
    ) async throws -> String {
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      let data = try handle.read(upToCount: MeetingArchiveSearch.maxFileBytes + 1) ?? Data()
      guard data.count <= MeetingArchiveSearch.maxFileBytes else {
        throw Problem("Meeting file is too large to summarize.")
      }
      let markdown = String(decoding: data, as: UTF8.self)
      let transcript = MeetingMarkdownDocument.extractTranscriptBody(from: markdown)
      guard !transcript.isEmpty else {
        throw Problem("This meeting file has no transcript text to summarize.")
      }
      var config = recorder.style.configured(recorder.options)
      let editorKey = try Vault.read(config.editorAccount)
      guard !editorKey.isEmpty else {
        throw Problem("Add your text provider API key in Settings to regenerate summaries.")
      }
      config.polish = true
      config.cursorContext = false
      config.instruction = template.instruction(privateNotes: privateNotes)
      let reply = try await Client.polish(transcript, options: config, key: editorKey)
      let (_, summary) = MeetingTranscript.parseSummary(reply)
      let updated = MeetingMarkdownDocument.replaceSummary(
        in: markdown, newSummary: summary, templateTitle: template.title, privateNotes: privateNotes)
      try Data(updated.utf8).write(to: file, options: .atomic)
      return updated
    }

    private func discard(_ record: MeetingRecord) {
      activePrivateNotes = ""
      closeNotesPanel()
      try? store.remove(record)
      showBackgroundWork()
    }

    func editSpeakers(_ file: URL) {
      if let revised = MeetingSpeakerEditor.edit(file),
        case .ready(let current, _, let note) = phase, current == file
      {
        phase = .ready(file, text: revised, note: note)
      }
    }

    private func move(_ file: URL, text: String, note: String?) {
      let panel = NSOpenPanel()
      panel.canChooseFiles = false
      panel.canChooseDirectories = true
      panel.canCreateDirectories = true
      panel.prompt = "Move"
      panel.message = "Choose a folder for " + file.lastPathComponent
      NSApp.activate(ignoringOtherApps: true)
      guard panel.runModal() == .OK, let folder = panel.url else { return }
      do {
        let moved = try MeetingTranscript.move(file, to: folder)
        if case .ready(let current, _, _) = phase, current == file {
          phase = .ready(moved, text: text, note: note)
          pill.setTitle("Transcript moved")
        }
      } catch {
        NSAlert(error: error).runModal()
      }
    }

    private func render() {
      typealias Action = MeetingPill.Action
      switch phase {
      case .idle:
        pill.hide()
      case .confirming(let app):
        pill.show(
          title: "Record this meeting?", detail: disclosure,
          actions: [
            Action("Record", .primary) { [weak self] in self?.start(app: app) },
            Action("Cancel", .plain) { [weak self] in self?.showBackgroundWork() },
          ])
      case .offering(let app):
        let seen = UserDefaults.standard.bool(forKey: Self.disclosureKey)
        pill.show(
          title: app == "Browser" ? "Call in your browser" : "\(app) call",
          detail: seen
            ? "Record and transcribe it? Get everyone’s permission first."
            : "Record and transcribe it? " + disclosure,
          actions: [
            Action("Record", .primary) { [weak self] in
              self?.offerTimeout?.cancel()
              self?.start(app: app)
            },
            Action("Not now", .plain) { [weak self] in
              self?.offerTimeout?.cancel()
              self?.showBackgroundWork()
            },
          ])
      case .starting:
        pill.show(lead: .spinner, title: "Starting meeting recording…")
      case .recording(let record, let since, let hint):
        let keep = Action("Keep recording", .plain) { [weak self] in
          guard let self else { return }
          if hint != nil {
            self.linkedApp = nil
            self.applyOfferSetting()
          }
          self.phase = .recording(record, since: since, hint: nil)
        }
        let display = indicator(hint: hint)
        let title = display.title(seconds: Int(Date().timeIntervalSince(since)))
        let stop = Action("Stop", .stop) { [weak self] in self?.stop() }
        let notesAction = Action("Notes", .plain) { [weak self] in
          self?.openPrivateNotesEditor()
        }
        let toggle: () -> Void = { [weak self] in
          self?.revealInputUntil = nil
          self?.prefersCompact = !display.isCompact
          self?.render()
        }
        if confirmingDiscard {
          pill.show(
            lead: .dot, title: "Discard this recording?",
            detail: "The audio is deleted and nothing is transcribed.",
            actions: [
              Action("Discard", .stop) { [weak self] in self?.discardRecording() },
              keep,
            ])
        } else if display.isCompact {
          pill.show(lead: .dot, title: title, actions: [notesAction, stop], compact: true, toggle: toggle)
        } else {
          pill.show(
            lead: .dot, title: title,
            detail: [microphoneName.map { "Mic · " + $0 }, hint].compactMap { $0 }.joined(separator: " · "),
            actions: [notesAction, stop] + (hint == nil ? [] : [keep]),
            toggle: hint == nil ? toggle : nil,
            closeLabel: "Discard meeting recording",
            close: { [weak self] in
              self?.confirmingDiscard = true
              self?.render()
            })
        }
      case .finishing(let status):
        pill.show(lead: .spinner, title: status)
      case .processing(_, let status, let fraction):
        pill.show(
          lead: fraction == nil ? .spinner : .none, title: status, progress: fraction,
          actions: [Action("Record new meeting", .plain) { [weak self] in self?.toggle() }])
      case .ready(let file, let text, let note):
        pill.show(
          title: "Meeting transcript saved",
          detail: [file.lastPathComponent, note].compactMap { $0 }.joined(separator: "\n"),
          actions: [
            Action("Open", .primary) { NSWorkspace.shared.open(file) },
            Action("Copy", .plain) { [weak self] in
              copyText(text)
              self?.pill.setTitle("Copied")
            },
            Action("Speakers…", .plain) { [weak self] in
              self?.editSpeakers(file)
            },
            Action("Move…", .plain) { [weak self] in
              self?.move(file, text: text, note: note)
            },
            Action("Show in Finder", .plain) {
              NSWorkspace.shared.activateFileViewerSelecting([file])
            },
          ],
          closeLabel: "Close", close: { [weak self] in self?.showBackgroundWork() })
      case .kept(let record, let message):
        if confirmingDiscard {
          pill.show(
            title: "Delete this meeting’s audio?", detail: "It cannot be transcribed afterwards.",
            actions: [
              Action("Delete", .stop) { [weak self] in self?.discard(record) },
              Action("Keep", .plain) { [weak self] in
                self?.confirmingDiscard = false
                self?.render()
              },
            ])
        } else {
          pill.show(
            title: "Meeting not transcribed yet",
            detail: message + " The audio is kept on this Mac until it is transcribed or deleted.",
            actions: [
              Action("Transcribe", .primary) { [weak self] in self?.transcribe(record) },
              Action("Delete audio", .plain) { [weak self] in
                self?.confirmingDiscard = true
                self?.render()
              },
            ],
            closeLabel: "Later", close: { [weak self] in self?.showBackgroundWork() })
        }
      case .notice(let message):
        pill.show(
          title: "Meeting recording", detail: message,
          closeLabel: "Close", close: { [weak self] in self?.showBackgroundWork() })
      }
    }
  }

  /// A small floating panel. It never takes focus, so dictation keeps its insertion point.
  @MainActor
  private final class MeetingPill: NSObject, NSWindowDelegate {
    override init() {
      super.init()
      NotificationCenter.default.addObserver(
        self, selector: #selector(refit(_:)), name: NSApplication.didChangeScreenParametersNotification,
        object: nil)
    }

    @objc private func refit(_ notification: Notification?) {
      if panel?.isVisible == true { fit() }
    }

    func windowDidMove(_ notification: Notification) {
      // Don't fight a drag across displays. Recheck after the last movement.
      NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(refit(_:)), object: nil)
      perform(#selector(refit(_:)), with: nil, afterDelay: 0.25)
    }

    enum Lead { case none, dot, spinner }
    enum Style { case primary, stop, plain }
    struct Action {
      let title: String
      let style: Style
      let run: () -> Void
      init(_ title: String, _ style: Style, _ run: @escaping () -> Void) {
        self.title = title
        self.style = style
        self.run = run
      }
    }

    private final class Background: NSView {
      override var mouseDownCanMoveWindow: Bool { true }
      override var isOpaque: Bool { false }
    }

    private var insets = NSEdgeInsets()
    private var panel: NSPanel?
    private var row: NSStackView?
    private var titleLabel: NSTextField?
    private var spinner: MacSpinnerView?
    private var meters: (mic: MacWaveformView, system: MacWaveformView)?
    private static let meterHeight: CGFloat = 58

    func append(mic: Float, system: Float) {
      meters?.mic.history.append(rms: mic, scale: .meeting)
      meters?.system.history.append(rms: system, scale: .meeting)
    }

    private func makePanel() -> NSPanel {
      let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
      panel.delegate = self
      panel.colorSpace = .sRGB
      panel.hidesOnDeactivate = false
      panel.becomesKeyOnlyIfNeeded = true
      panel.isOpaque = false
      panel.backgroundColor = MacTheme.clear
      panel.hasShadow = true
      panel.level = .floating
      panel.isMovableByWindowBackground = true
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      panel.appearance = NSAppearance(named: .darkAqua)
      panel.setAccessibilityLabel("Yapperly meeting")
      return panel
    }

    func setTitle(_ text: String) {
      guard let titleLabel, titleLabel.stringValue != text else { return }
      titleLabel.stringValue = text
      fit()
    }

    private var expand: (() -> Void)?
    @objc private func expandTimer() { expand?() }

    func hide() {
      expand = nil
      spinner?.stopAnimating()
      spinner = nil
      meters = nil
      titleLabel = nil
      row = nil
      panel?.orderOut(nil)
      panel?.contentView = nil
    }

    func show(
      lead: Lead = .none, title: String, detail: String? = nil, progress: Double? = nil, actions: [Action] = [],
      compact: Bool = false, toggle: (() -> Void)? = nil,
      closeLabel: String = "Close", close: (() -> Void)? = nil
    ) {
      insets = compact
        ? NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 8)
        : NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 12)
      let panel = self.panel ?? makePanel()
      self.panel = panel
      spinner?.stopAnimating()
      spinner = nil

      let background = Background()
      background.wantsLayer = true
      background.layer?.backgroundColor = MacTheme.notchFillCG
      background.layer?.borderColor = MacTheme.notchBorderCG
      background.layer?.borderWidth = 1
      background.layer?.cornerRadius = 16

      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = 10
      row.translatesAutoresizingMaskIntoConstraints = false

      switch lead {
      case .none: break
      case .dot:
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = MacTheme.hudRecordingDotCG(dark: true)
        dot.layer?.cornerRadius = 5
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 10).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 10).isActive = true
        dot.setAccessibilityLabel("Recording")
        row.addArrangedSubview(dot)
      case .spinner:
        let view = MacSpinnerView(color: MacTheme.whiteAlphaCG(0.9))
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: 14).isActive = true
        view.heightAnchor.constraint(equalToConstant: 14).isActive = true
        view.startAnimating()
        spinner = view
        row.addArrangedSubview(view)
      }

      let text = NSStackView()
      text.orientation = .vertical
      text.alignment = .leading
      text.spacing = 2
      let heading = makeMacLabel(
        title, font: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
        color: MacTheme.hudPrimary(dark: true))
      heading.lineBreakMode = .byTruncatingTail
      heading.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true
      text.addArrangedSubview(heading)
      titleLabel = heading
      if let detail, !detail.isEmpty {
        let font = NSFont.systemFont(ofSize: 11)
        let body = makeMacLabel(
          detail, font: font, color: MacTheme.hudSecondary(dark: true), wrapping: true)
        // A wrapping label reports its height for the wrong width. Ask its cell instead.
        let width = min(300, MacTextMeasure.singleLine(detail, font: font).width + 6)
        let fitted =
          body.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000))
          ?? MacTextMeasure.wrapped(detail, font: font, maxWidth: width)
        body.preferredMaxLayoutWidth = width
        body.widthAnchor.constraint(equalToConstant: width).isActive = true
        body.heightAnchor.constraint(equalToConstant: ceil(fitted.height)).isActive = true
        text.addArrangedSubview(body)
      }
      if let progress {
        let bar = NSProgressIndicator()
        bar.style = .bar
        bar.isIndeterminate = false
        bar.maxValue = 1
        bar.doubleValue = progress
        bar.controlSize = .small
        bar.setAccessibilityLabel("Meeting transcription")
        bar.widthAnchor.constraint(equalToConstant: 180).isActive = true
        text.addArrangedSubview(bar)
      }
      row.addArrangedSubview(text)

      if let toggle {
        let label = compact ? "Expand meeting recording" : "Collapse meeting recording"
        let button = MacClickButton(
          title: compact ? "⌃" : "⌄", font: .systemFont(ofSize: 16, weight: .medium),
          textColor: { _, _ in MacTheme.hudSecondary(dark: true) },
          fill: { _, active in active ? MacTheme.hudControlFillCG(dark: true, active: true) : MacTheme.clearCG },
          cornerRadius: 9, useAutoLayout: true, onClick: toggle)
        button.toolTip = label
        button.accessibilityText = label
        button.widthAnchor.constraint(equalToConstant: 18).isActive = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        row.addArrangedSubview(button)
        if compact {
          heading.toolTip = label
          text.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(expandTimer)))
        }
      }
      self.expand = compact ? toggle : nil

      for action in actions {
        let button = MacClickButton(
          title: action.title, font: .systemFont(ofSize: 12, weight: .medium),
          textColor: { _, _ in MacTheme.white },
          fill: { _, active in
            switch action.style {
            case .primary: active ? MacTheme.songCG : MacTheme.songDeepCG
            case .stop:
              active
                ? MacTheme.hudRecordingDotCG(dark: true)
                : CGColor(srgbRed: 0.80, green: 0.20, blue: 0.19, alpha: 1)
            case .plain: MacTheme.hudControlFillCG(dark: true, active: active)
            }
          },
          cornerRadius: 11, horizontalPadding: 11, verticalPadding: 4, useAutoLayout: true,
          onClick: action.run)
        let size = button.measuredSize()
        button.widthAnchor.constraint(equalToConstant: ceil(size.width)).isActive = true
        button.heightAnchor.constraint(equalToConstant: max(22, ceil(size.height))).isActive = true
        row.addArrangedSubview(button)
      }

      if let close {
        let glyph = MacAssets.glyphCircleXCG(
          size: 18, fill: MacTheme.hudControlFillCG(dark: true, active: false),
          stroke: MacTheme.hudSecondaryCG(dark: true))
        let button = MacClickButton(
          fill: { _, active in
            active ? MacTheme.hudControlFillCG(dark: true, active: false) : MacTheme.clearCG
          },
          cornerRadius: 9, iconPointSize: 18, iconResolver: { _ in glyph }, useAutoLayout: true,
          onClick: close)
        button.toolTip = closeLabel
        button.accessibilityText = closeLabel
        button.widthAnchor.constraint(equalToConstant: 18).isActive = true
        button.heightAnchor.constraint(equalToConstant: 18).isActive = true
        row.addArrangedSubview(button)
      }

      // A centered stack does not reliably grow for its tallest or widest view.
      for view in row.arrangedSubviews {
        view.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor).isActive = true
        view.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor).isActive = true
      }
      for view in text.arrangedSubviews {
        view.trailingAnchor.constraint(lessThanOrEqualTo: text.trailingAnchor).isActive = true
      }
      // The window sizes the background. The row follows it once the frame is set.
      background.addSubview(row)
      let extra: CGFloat = lead == .dot && !compact ? Self.meterHeight : 0
      if extra > 0 {
        let pair = meters ?? (mic: MacWaveformView(), system: MacWaveformView())
        meters = pair
        pair.mic.barColor = CGColor(srgbRed: 0.39, green: 0.88, blue: 0.78, alpha: 1)
        for (label, view, offset) in [("Mic", pair.mic, 6.0), ("Mac", pair.system, 34.0)] {
          let source = makeMacLabel(label, font: .systemFont(ofSize: 11, weight: .medium),
            color: MacTheme.hudSecondary(dark: true))
          view.translatesAutoresizingMaskIntoConstraints = false
          view.setAccessibilityLabel(label == "Mic" ? "Microphone level" : "Mac audio level")
          background.addSubview(source)
          background.addSubview(view)
          NSLayoutConstraint.activate([
            source.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            source.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            view.topAnchor.constraint(equalTo: row.bottomAnchor, constant: offset),
            view.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 32),
            view.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            view.heightAnchor.constraint(equalToConstant: 24),
          ])
        }
      } else {
        meters = nil
      }
      let trailing = row.trailingAnchor.constraint(
        equalTo: background.trailingAnchor, constant: -insets.right)
      let bottom = row.bottomAnchor.constraint(
        equalTo: background.bottomAnchor, constant: -insets.bottom - extra)
      trailing.priority = .defaultHigh
      bottom.priority = .defaultHigh
      NSLayoutConstraint.activate([
        row.leadingAnchor.constraint(
          equalTo: background.leadingAnchor, constant: insets.left),
        row.topAnchor.constraint(equalTo: background.topAnchor, constant: insets.top),
        trailing, bottom,
      ])
      self.row = row
      let wasVisible = panel.isVisible
      panel.contentView = nil
      fit(initial: !wasVisible)
      panel.contentView = background
      if !wasVisible { panel.orderFrontRegardless() }
    }

    /// Resizes around the top right corner, so the panel stays where the user put it.
    private func fit(initial: Bool = false) {
      guard let panel, let row else { return }
      let content = row.fittingSize
      let size = NSSize(
        width: content.width + insets.left + insets.right,
        height: content.height + insets.top + insets.bottom + (meters == nil ? 0 : Self.meterHeight))
      let pointer = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
      guard let screen = (initial ? pointer : panel.screen) ?? NSScreen.main ?? pointer else { return }
      let visible = screen.visibleFrame
      let anchor = initial
        ? NSPoint(x: visible.maxX - 16, y: visible.maxY - 12)
        : NSPoint(x: panel.frame.maxX, y: panel.frame.maxY)
      let frame = MacPanelGeometry.meetingFrame(size: size, corner: anchor, visible: visible)
      guard panel.frame != frame else { return }
      panel.setFrame(frame, display: true)
      panel.invalidateShadow()
    }
  }
#endif
