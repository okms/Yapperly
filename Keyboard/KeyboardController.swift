import UIKit
import YapperCore

@MainActor final class KeyboardController: UIInputViewController {
  private let action = UIButton(type: .system)
  private let caption = UILabel()
  private var poll: Task<Void, Never>?
  private var current: Handoff?

  override func viewDidLoad() {
    super.viewDidLoad()
    let globe = UIButton(type: .system)
    globe.setImage(UIImage(systemName: "globe"), for: .normal)
    globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
    let erase = UIButton(type: .system)
    erase.setImage(UIImage(systemName: "delete.left"), for: .normal)
    erase.addAction(
      UIAction { [weak self] _ in self?.textDocumentProxy.deleteBackward() }, for: .touchUpInside)
    caption.font = .preferredFont(forTextStyle: .subheadline)
    caption.numberOfLines = 2
    caption.textAlignment = .center
    action.configuration = .filled()
    action.configuration?.cornerStyle = .capsule
    action.configuration?.baseBackgroundColor = .systemIndigo
    action.addTarget(self, action: #selector(tap), for: .touchUpInside)
    let row = UIStackView(arrangedSubviews: [globe, action, erase])
    row.spacing = 18
    let stack = UIStackView(arrangedSubviews: [caption, row])
    stack.axis = .vertical
    stack.spacing = 16
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    let height = view.heightAnchor.constraint(equalToConstant: 168)
    height.priority = .defaultHigh
    NSLayoutConstraint.activate([
      height, stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
      globe.widthAnchor.constraint(equalToConstant: 44),
      erase.widthAnchor.constraint(equalToConstant: 44),
      action.heightAnchor.constraint(equalToConstant: 50),
    ])
  }
  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    poll?.cancel()
    poll = Task { [weak self] in
      while !Task.isCancelled {
        self?.refresh()
        try? await Task.sleep(for: .milliseconds(300))
      }
    }
  }
  override func viewWillDisappear(_ animated: Bool) {
    poll?.cancel()
    current = nil
    caption.text = nil
    super.viewWillDisappear(animated)
  }
  private func refresh() {
    current = hasFullAccess ? Bridge.read() : nil
    action.isEnabled = false
    switch current?.action {
    case .recording:
      caption.text = "Yapperly is listening"
      action.setTitle("Finish dictation", for: .normal)
      action.isEnabled = true
    case .stop, .waiting:
      caption.text = "Yapperly"
      action.setTitle("Transcribing…", for: .normal)
    case .deliver:
      caption.text = current?.text
      action.setTitle("Insert transcript", for: .normal)
      action.isEnabled = true
    default:
      caption.text =
        hasFullAccess
        ? "Start Keyboard recording in Yapperly, then return here."
        : "Allow Full Access to share a transcript with Yapperly."
      action.setTitle("Yapperly", for: .normal)
    }
  }
  @objc private func tap() {
    guard let current, let fresh = Bridge.read(), fresh.id == current.id,
      fresh.action == current.action
    else {
      refresh()
      return
    }
    switch current.action {
    case .recording: try? Bridge.send(Handoff(id: current.id, action: .stop))
    case .deliver:
      textDocumentProxy.insertText(current.text)
      Bridge.clear()
    default: break
    }
    refresh()
  }
}
