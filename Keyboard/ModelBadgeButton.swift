import UIKit
import YapperCore

/// Compact pill in the keyboard header: provider icon, mode icon, model name and a picker chevron.
@MainActor final class ModelBadgeButton: UIControl {
  private struct Configuration: Equatable {
    let choice: KeyboardChoice?
    let presetName: String?
    let canSwitch: Bool
    let pickerOpen: Bool
  }

  private let providerIconView = UIImageView()
  private let modeIconView = UIImageView()
  private let modelLabel = UILabel()
  private let chevronView = UIImageView()
  private var shownConfiguration: Configuration?
  private var canSwitch = false
  private var pickerOpen = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    setUp()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet { if oldValue != isHighlighted { updateBackground() } }
  }

  func configure(choice: KeyboardChoice?, presetName: String? = nil, canSwitch: Bool, pickerOpen: Bool) {
    let next = Configuration(
      choice: choice, presetName: presetName, canSwitch: canSwitch, pickerOpen: pickerOpen)
    guard next != shownConfiguration else { return }
    let labelChanged =
      next.choice != shownConfiguration?.choice || next.presetName != shownConfiguration?.presetName
    shownConfiguration = next
    self.canSwitch = canSwitch
    self.pickerOpen = pickerOpen
    let badge = choice.map(KeyboardBadge.init(choice:))
    if labelChanged {
      if let badge {
        providerIconView.image = KeyboardIcons.providerImage(for: badge.providerIcon)
        providerIconView.isHidden = false
        let modeImage = KeyboardIcons.modeImage(for: badge.mode)
        modeIconView.image = modeImage
        modeIconView.tintColor = KeyboardIcons.modeTintColor(for: badge.mode)
        modeIconView.isHidden = modeImage == nil
        if let presetName, !presetName.isEmpty {
          modelLabel.text = "\(badge.compactLabel) · \(presetName)"
        } else {
          modelLabel.text = badge.compactLabel
        }
      } else {
        providerIconView.image = nil
        providerIconView.isHidden = true
        modeIconView.image = nil
        modeIconView.isHidden = true
        modelLabel.text = "Yapperly"
      }
    }
    let showChevron = badge != nil && canSwitch
    chevronView.isHidden = !showChevron
    if showChevron {
      chevronView.image = UIImage(
        systemName: pickerOpen ? "chevron.up" : "chevron.down",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
    }
    isUserInteractionEnabled = canSwitch
    updateBackground()
    if let badge, let presetName, !presetName.isEmpty {
      accessibilityLabel = "\(badge.accessibilityLabel), preset \(presetName)"
    } else {
      accessibilityLabel = badge?.accessibilityLabel ?? "Yapperly"
    }
    accessibilityTraits = canSwitch ? .button : .staticText
    accessibilityHint = canSwitch ? "Choose a keyboard model or writing preset" : nil
    accessibilityValue = pickerOpen ? "Expanded" : nil
  }

  private func setUp() {
    layer.cornerRadius = 15
    layer.cornerCurve = .continuous
    isAccessibilityElement = true
    accessibilityIdentifier = "keyboardModel"
    accessibilityLabel = "Yapperly"
    accessibilityTraits = .staticText
    isUserInteractionEnabled = false

    Self.configureIcon(providerIconView, size: 15, tint: .label)
    Self.configureIcon(modeIconView, size: 12, tint: .secondaryLabel)
    Self.configureIcon(chevronView, size: 11, tint: .secondaryLabel)
    providerIconView.isHidden = true
    modeIconView.isHidden = true
    chevronView.isHidden = true

    modelLabel.font = UIFontMetrics(forTextStyle: .footnote)
      .scaledFont(for: .systemFont(ofSize: 13, weight: .medium))
    modelLabel.adjustsFontForContentSizeCategory = true
    modelLabel.numberOfLines = 1
    modelLabel.lineBreakMode = .byTruncatingMiddle
    modelLabel.textColor = .label
    modelLabel.text = "Yapperly"
    modelLabel.isUserInteractionEnabled = false
    modelLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let stack = UIStackView(arrangedSubviews: [providerIconView, modeIconView, modelLabel, chevronView])
    stack.axis = .horizontal
    stack.spacing = 5
    stack.alignment = .center
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 32)
    ])
    updateBackground()
  }

  private func updateBackground() {
    let color: UIColor
    if !canSwitch {
      color = .clear
    } else if isHighlighted || pickerOpen {
      color = .tertiarySystemFill
    } else {
      color = .secondarySystemFill
    }
    if backgroundColor != color { backgroundColor = color }
  }

  fileprivate static func configureIcon(_ view: UIImageView, size: CGFloat, tint: UIColor) {
    view.contentMode = .scaleAspectFit
    view.tintColor = tint
    view.isUserInteractionEnabled = false
    view.translatesAutoresizingMaskIntoConstraints = false
    // Below the fixed size (999), which stays below UIStackView's required zero width for hidden views.
    view.setContentHuggingPriority(UILayoutPriority(998), for: .horizontal)
    view.setContentCompressionResistancePriority(UILayoutPriority(998), for: .horizontal)
    let width = view.widthAnchor.constraint(equalToConstant: size)
    width.priority = UILayoutPriority(999)
    let height = view.heightAnchor.constraint(equalToConstant: size)
    height.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([width, height])
  }
}

/// One selectable model card inside the keyboard's model picker.
@MainActor final class ModelChoiceRow: UIControl {
  let choice: KeyboardChoice

  init(choice: KeyboardChoice, selected: Bool) {
    self.choice = choice
    super.init(frame: .zero)
    let badge = KeyboardBadge(choice: choice)

    backgroundColor = .secondarySystemFill
    layer.cornerRadius = 10
    layer.cornerCurve = .continuous

    let providerIcon = UIImageView(image: KeyboardIcons.providerImage(for: badge.providerIcon, pointSize: 16))
    ModelBadgeButton.configureIcon(providerIcon, size: 16, tint: .label)
    var leading: [UIView] = [providerIcon]
    if let modeImage = KeyboardIcons.modeImage(for: badge.mode) {
      let modeIcon = UIImageView(image: modeImage)
      ModelBadgeButton.configureIcon(modeIcon, size: 12, tint: KeyboardIcons.modeTintColor(for: badge.mode))
      leading.append(modeIcon)
    }

    let title = UILabel()
    title.text = badge.pickerTitle
    title.font = Self.font(.subheadline, weight: .semibold)
    title.adjustsFontForContentSizeCategory = true
    title.textColor = .label
    title.numberOfLines = 1
    let subtitle = UILabel()
    subtitle.text = choice.model
    subtitle.font = .preferredFont(forTextStyle: .caption1)
    subtitle.adjustsFontForContentSizeCategory = true
    subtitle.textColor = .secondaryLabel
    subtitle.numberOfLines = 1
    subtitle.lineBreakMode = .byTruncatingMiddle
    subtitle.isHidden = badge.mode == .onDevice
    let text = UIStackView(arrangedSubviews: [title, subtitle])
    text.axis = .vertical
    text.spacing = 1
    text.alignment = .leading
    text.setContentHuggingPriority(.defaultLow, for: .horizontal)
    text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let spacer = UIView()
    spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)

    let check = UIImageView(image: UIImage(
      systemName: selected ? "checkmark.circle.fill" : "circle",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)))
    ModelBadgeButton.configureIcon(check, size: 22, tint: selected ? .systemIndigo : .tertiaryLabel)

    let stack = UIStackView(arrangedSubviews: leading + [text, spacer, check])
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 8
    stack.setCustomSpacing(10, after: leading.last ?? providerIcon)
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    for view in stack.arrangedSubviews { view.isUserInteractionEnabled = false }
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 7),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
    ])

    isAccessibilityElement = true
    accessibilityIdentifier = "keyboardModel." + choice.route.rawValue
    accessibilityLabel = badge.accessibilityLabel
    accessibilityTraits = selected ? [.button, .selected] : .button
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      backgroundColor = isHighlighted ? .tertiarySystemFill : .secondarySystemFill
      alpha = isHighlighted ? 0.85 : 1
    }
  }

  private static func font(_ style: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
    let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
    return UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: base.pointSize, weight: weight))
  }
}

/// One selectable writing preset card inside the keyboard's model & preset picker.
@MainActor final class PresetChoiceRow: UIControl {
  init(name: String, subtitle: String, selected: Bool, identifier: String) {
    super.init(frame: .zero)
    backgroundColor = .secondarySystemFill
    layer.cornerRadius = 10
    layer.cornerCurve = .continuous

    let icon = UIImageView(
      image: UIImage(
        systemName: "textformat",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)))
    ModelBadgeButton.configureIcon(icon, size: 16, tint: .label)

    let title = UILabel()
    title.text = name
    title.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
      for: .systemFont(ofSize: 15, weight: .semibold))
    title.adjustsFontForContentSizeCategory = true
    title.textColor = .label
    title.numberOfLines = 1

    let detail = UILabel()
    detail.text = subtitle
    detail.font = .preferredFont(forTextStyle: .caption1)
    detail.adjustsFontForContentSizeCategory = true
    detail.textColor = .secondaryLabel
    detail.numberOfLines = 1
    detail.lineBreakMode = .byTruncatingTail

    let text = UIStackView(arrangedSubviews: [title, detail])
    text.axis = .vertical
    text.spacing = 1
    text.alignment = .leading
    text.setContentHuggingPriority(.defaultLow, for: .horizontal)
    text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let spacer = UIView()
    spacer.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)

    let check = UIImageView(
      image: UIImage(
        systemName: selected ? "checkmark.circle.fill" : "circle",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)))
    ModelBadgeButton.configureIcon(check, size: 22, tint: selected ? .systemIndigo : .tertiaryLabel)

    let stack = UIStackView(arrangedSubviews: [icon, text, spacer, check])
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 10
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    for view in stack.arrangedSubviews { view.isUserInteractionEnabled = false }
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 7),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])

    isAccessibilityElement = true
    accessibilityIdentifier = "keyboardPreset." + identifier
    accessibilityLabel = "\(name), \(subtitle)"
    accessibilityTraits = selected ? [.button, .selected] : .button
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet {
      guard oldValue != isHighlighted else { return }
      backgroundColor = isHighlighted ? .tertiarySystemFill : .secondarySystemFill
      alpha = isHighlighted ? 0.85 : 1
    }
  }
}
