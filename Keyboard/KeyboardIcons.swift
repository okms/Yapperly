import UIKit
import YapperCore

@MainActor
enum KeyboardIcons {
    private static let bundle = Bundle(for: KeyboardController.self)

    static func providerImage(for icon: KeyboardBadge.ProviderIcon, pointSize: CGFloat = 15) -> UIImage? {
        switch icon {
        case .gemini:
            return UIImage(named: "ProviderGemini", in: bundle, compatibleWith: nil)?
                .withRenderingMode(.alwaysTemplate)
        case .openAI:
            return UIImage(named: "ProviderOpenAI", in: bundle, compatibleWith: nil)?
                .withRenderingMode(.alwaysTemplate)
        case .grok:
            return UIImage(named: "ProviderGrok", in: bundle, compatibleWith: nil)?
                .withRenderingMode(.alwaysTemplate)
        case .deepgram:
            return UIImage(named: "ProviderDeepgram", in: bundle, compatibleWith: nil)?
                .withRenderingMode(.alwaysTemplate)
        case .custom:
            return UIImage(
                systemName: "server.rack",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize - 1, weight: .medium)
            )
        case .onDevice:
            return UIImage(
                systemName: "cpu",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize - 1, weight: .medium)
            )
        }
    }

    static func modeImage(for mode: KeyboardBadge.Mode, pointSize: CGFloat = 12) -> UIImage? {
        switch mode {
        case .live:
            return UIImage(
                systemName: "record.circle.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            )
        case .batch:
            return UIImage(
                systemName: "square.stack.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            )
        case .onDevice:
            return nil
        }
    }

    static func modeTintColor(for mode: KeyboardBadge.Mode) -> UIColor {
        switch mode {
        case .live:
            return .systemIndigo
        case .batch:
            return .secondaryLabel
        case .onDevice:
            return .secondaryLabel
        }
    }
}
