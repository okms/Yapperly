import AppKit
import YapperCore

@MainActor
final class MacUpdates: NSObject {
  private var available: String?
  private var checking = false
  private var timer: Timer?

  func start() {
    check(manual: false)
    timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.check(manual: false) }
    }
    timer?.tolerance = 60
  }

  func addItem(to menu: NSMenu) {
    let title = available.map { "Yapperly \($0) available…" }
      ?? (checking ? "Checking for Updates…" : "Check for Updates…")
    let item = NSMenuItem(title: title, action: #selector(selected), keyEquivalent: "")
    item.target = self
    item.isEnabled = !checking || available != nil
    if available != nil { item.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil) }
    menu.addItem(item)
  }

  @objc private func selected() {
    if let available {
      openRelease(available)
    } else {
      check(manual: true)
    }
  }

  private func openRelease(_ version: String) {
    if let url = URL(string: "https://github.com/okms/Yapperly/releases/tag/v\(version)") {
      NSWorkspace.shared.open(url)
    }
  }

  private func check(manual: Bool) {
    guard !checking, let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
          let url = URL(string: "https://api.github.com/repos/okms/Yapperly/releases/latest") else { return }
    checking = true
    Task {
      defer { checking = false }
      do {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Yapperly-Mac", forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        available = try MacRelease.available(in: data, current: current)
        if manual {
          if let available { openRelease(available) }
          else { show("Yapperly is up to date", "You’re running \(BuildIdentity.label).") }
        }
      } catch {
        if manual { show("Couldn’t check for updates", "Try again later or check GitHub Releases.") }
      }
    }
  }

  private func show(_ title: String, _ message: String) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.runModal()
  }
}
