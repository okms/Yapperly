#if os(macOS)
  import AppKit
  import YapperCore

  @MainActor
  enum MeetingSpeakerEditor {
    static func edit(_ file: URL) -> String? {
      guard let source = try? String(contentsOf: file, encoding: .utf8),
        var document = MeetingSpeakers.parse(source)
      else {
        showError("This file could not be opened as a Yapperly meeting transcript.")
        return nil
      }

      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 700, height: 650),
        styleMask: [.titled, .closable], backing: .buffered, defer: false)
      window.title = "Edit Meeting Speakers"
      window.center()
      let delegate = EditorActions()
      window.delegate = delegate
      let wrapper = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 650))
      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = 12
      root.translatesAutoresizingMaskIntoConstraints = false
      let intro = NSTextField(wrappingLabelWithString:
        "Enter a name for each passage. If several people spoke, choose Split passage to label their words separately.")
      root.addArrangedSubview(intro)
      let scroll = NSScrollView()
      scroll.hasVerticalScroller = true
      scroll.borderType = .bezelBorder
      let rows = FlippedRows()
      rows.orientation = .vertical
      rows.alignment = .leading
      rows.spacing = 10
      rows.translatesAutoresizingMaskIntoConstraints = false
      scroll.documentView = rows
      scroll.translatesAutoresizingMaskIntoConstraints = false
      root.addArrangedSubview(scroll)
      let buttons = NSStackView()
      buttons.orientation = .horizontal
      buttons.alignment = .centerY
      buttons.spacing = 8
      buttons.addArrangedSubview(NSView())
      let cancel = NSButton(title: "Cancel", target: nil, action: nil)
      let save = NSButton(title: "Save Changes", target: nil, action: nil)
      save.keyEquivalent = "\r"
      buttons.addArrangedSubview(cancel)
      buttons.addArrangedSubview(save)
      root.addArrangedSubview(buttons)
      wrapper.addSubview(root)
      window.contentView = wrapper
      NSLayoutConstraint.activate([
        root.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 18),
        root.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -18),
        root.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 18),
        root.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -18),
        scroll.widthAnchor.constraint(equalTo: root.widthAnchor),
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
        buttons.widthAnchor.constraint(equalTo: root.widthAnchor),
      ])

      var nameFields = [NSTextField]()
      var textViews = [NSTextView]()
      func refreshRows() {
        rows.arrangedSubviews.forEach { rows.removeArrangedSubview($0); $0.removeFromSuperview() }
        nameFields.removeAll()
        textViews.removeAll()
        for (index, passage) in document.passages.enumerated() {
          let row = NSStackView()
          row.orientation = .vertical
          row.alignment = .leading
          row.spacing = 5
          let top = NSStackView()
          top.orientation = .horizontal
          top.alignment = .centerY
          top.spacing = 8
          let time = NSTextField(labelWithString: passage.timestamp)
          time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
          time.widthAnchor.constraint(equalToConstant: 58).isActive = true
          let name = NSTextField(string: passage.speaker)
          name.placeholderString = "Speaker name"
          name.widthAnchor.constraint(equalToConstant: 170).isActive = true
          nameFields.append(name)
          top.addArrangedSubview(time)
          top.addArrangedSubview(name)
          let split = NSButton(title: "Split passage…", target: nil, action: nil)
          split.target = delegate
          split.action = #selector(EditorActions.split(_:))
          split.tag = index
          split.toolTip = "Assign each line to a speaker"
          top.addArrangedSubview(split)
          if passage.speaker.wholeMatch(of: /Speaker [0-9]+/) != nil {
            let rename = NSButton(title: "Rename throughout…", target: delegate,
              action: #selector(EditorActions.rename(_:)))
            rename.tag = index
            top.addArrangedSubview(rename)
          }
          row.addArrangedSubview(top)
          let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 620, height: 62))
          view.string = passage.text
          view.font = .systemFont(ofSize: 13)
          view.isRichText = false
          view.drawsBackground = false
          view.textContainerInset = NSSize(width: 5, height: 5)
          view.minSize = NSSize(width: 0, height: 62)
          view.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
          view.isVerticallyResizable = true
          view.isHorizontallyResizable = false
          view.autoresizingMask = [.width]
          let bodyScroll = NSScrollView()
          bodyScroll.hasVerticalScroller = true
          bodyScroll.borderType = .bezelBorder
          bodyScroll.documentView = view
          bodyScroll.widthAnchor.constraint(equalToConstant: 630).isActive = true
          bodyScroll.heightAnchor.constraint(equalToConstant: 72).isActive = true
          textViews.append(view)
          row.addArrangedSubview(bodyScroll)
          rows.addArrangedSubview(row)
          let separator = NSBox()
          separator.boxType = .separator
          separator.widthAnchor.constraint(equalToConstant: 630).isActive = true
          rows.addArrangedSubview(separator)
        }
        let width = max(1, scroll.contentSize.width)
        let height = max(scroll.contentSize.height, rows.fittingSize.height)
        rows.frame = NSRect(x: 0, y: 0, width: width, height: height)
      }
      refreshRows()
      defer {
        delegate.onRename = nil
        delegate.onSplit = nil
        delegate.onSave = nil
        delegate.onCancel = nil
      }
      delegate.onRename = { index in
        let original = document.passages[index].speaker
        let alert = NSAlert()
        alert.messageText = "Rename " + original + " throughout this transcript"
        alert.informativeText = "Passages you already assigned to someone else will stay unchanged."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "Speaker name"
        field.stringValue = nameFields[index].stringValue == original ? "" : nameFields[index].stringValue
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        for i in document.passages.indices where i != index {
          document.passages[i].speaker = nameFields[i].stringValue
        }
        document.rename(original, to: field.stringValue)
        for i in document.passages.indices {
          nameFields[i].stringValue = document.passages[i].speaker
        }
      }
      delegate.onSplit = { index in
        guard document.passages.indices.contains(index) else { return }
        for current in document.passages.indices {
          document.passages[current].speaker = nameFields[current].stringValue
          document.passages[current].text = textViews[current].string
        }
        let alert = NSAlert()
        alert.messageText = "Split this passage by speaker"
        alert.informativeText = "Enter one line per speaker using Name: words. Each line keeps the original timestamp."
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 430, height: 150))
        editor.string = document.passages[index].text
        editor.font = .systemFont(ofSize: 13)
        let input = NSScrollView(frame: NSRect(x: 0, y: 0, width: 430, height: 150))
        input.hasVerticalScroller = true
        input.documentView = editor
        alert.accessoryView = input
        alert.addButton(withTitle: "Split")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
          try document.split(index, into: editor.string)
          refreshRows()
        } catch {
          showError("Enter each speaker on a separate line as Name: words.")
        }
      }
      var result: String?
      delegate.onSave = {
        for index in document.passages.indices {
          let speaker = nameFields[index].stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
          document.passages[index].speaker = speaker.isEmpty ? "Others" : speaker
          document.passages[index].text = textViews[index].string.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !document.passages.contains(where: { $0.text.isEmpty }),
          let data = document.markdown().data(using: .utf8)
        else {
          showError("Every passage needs transcript text.")
          return
        }
        guard (try? String(contentsOf: file, encoding: .utf8)) == source else {
          showError("The transcript changed in another app while you were editing. Open it again to preserve those changes.")
          return
        }
        do {
          try data.write(to: file, options: .atomic)
          result = document.plainText()
          NSApp.stopModal(withCode: .OK)
        } catch {
          showError("The updated transcript could not be saved. \(error.localizedDescription)")
        }
      }
      delegate.onCancel = { NSApp.stopModal(withCode: .cancel) }
      cancel.target = delegate
      cancel.action = #selector(EditorActions.cancel(_:))
      save.target = delegate
      save.action = #selector(EditorActions.save(_:))
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      let response = NSApp.runModal(for: window)
      window.orderOut(nil)
      return response == .OK ? result : nil
    }

    private static func showError(_ message: String) {
      let alert = NSAlert()
      alert.messageText = "Couldn’t edit meeting transcript"
      alert.informativeText = message
      alert.addButton(withTitle: "OK")
      alert.runModal()
    }
  }

  @MainActor
  private final class FlippedRows: NSStackView {
    override var isFlipped: Bool { true }
  }

  @MainActor
  private final class EditorActions: NSObject, NSWindowDelegate {
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?
    var onRename: ((Int) -> Void)?
    @objc func rename(_ sender: NSButton) { onRename?(sender.tag) }
    var onSplit: ((Int) -> Void)?
    func windowShouldClose(_ sender: NSWindow) -> Bool {
      onCancel?()
      return false
    }
    @objc func save(_ sender: Any?) { onSave?() }
    @objc func cancel(_ sender: Any?) { onCancel?() }
    @objc func split(_ sender: NSButton) { onSplit?(sender.tag) }
  }
#endif
