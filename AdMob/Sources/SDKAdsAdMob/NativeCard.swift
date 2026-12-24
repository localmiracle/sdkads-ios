import GoogleMobileAds
import UIKit

/// An AdMob native ad drawn as SDK Ads' own native card (ТЗ 2): icon, title and text, the picture or
/// video, the button, and the ad label. The slot's height is made for exactly this (core BannerSlot).
@MainActor
enum NativeCard {
    private static let ink = UIColor(red: 0x17 / 255, green: 0x18 / 255, blue: 0x1C / 255, alpha: 1)
    private static let muted = UIColor(red: 0x5F / 255, green: 0x61 / 255, blue: 0x5C / 255, alpha: 1)
    private static let placeholder = UIColor(red: 0xF1 / 255, green: 0xF1 / 255, blue: 0xEC / 255, alpha: 1)

    static func make(_ ad: NativeAd) -> NativeAdView {
        let card = NativeAdView()
        card.backgroundColor = .white

        let title = text(.systemFont(ofSize: 15, weight: .bold), ink, ad.headline)
        let body = text(.systemFont(ofSize: 12), muted, ad.body)
        body.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let label = InsetLabel()
        label.font = .systemFont(ofSize: 11)
        label.textColor = muted
        label.text = adLabel()
        label.backgroundColor = placeholder
        label.layer.cornerRadius = 4
        label.clipsToBounds = true
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)

        let line = UIStackView(arrangedSubviews: [label, body])
        line.spacing = 6
        line.alignment = .center
        let texts = UIStackView(arrangedSubviews: [title, line])
        texts.axis = .vertical
        texts.spacing = 4
        let header = UIStackView(arrangedSubviews: [texts])
        header.spacing = 10
        header.alignment = .center
        if let image = ad.icon?.image {
            let icon = UIImageView(image: image)
            icon.contentMode = .scaleAspectFill
            icon.backgroundColor = placeholder
            icon.layer.cornerRadius = 10
            icon.clipsToBounds = true
            header.insertArrangedSubview(icon, at: 0)
            NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 44), icon.heightAnchor.constraint(equalToConstant: 44)])
            card.iconView = icon
        }

        let media = MediaView()
        media.contentMode = .scaleAspectFill
        media.backgroundColor = placeholder
        media.layer.cornerRadius = 10
        media.clipsToBounds = true

        let column = UIStackView(arrangedSubviews: [header, media])
        column.axis = .vertical
        column.spacing = 10
        if let action = ad.callToAction {
            let button = text(.systemFont(ofSize: 14, weight: .bold), .white, action)
            button.textAlignment = .center
            button.backgroundColor = ink
            button.layer.cornerRadius = 10
            button.clipsToBounds = true
            column.addArrangedSubview(button)
            button.heightAnchor.constraint(equalToConstant: 40).isActive = true
            card.callToActionView = button
        }
        column.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(column)
        // While the slot is still closed the card has no height: the bottom gives way, not the console.
        let bottom = column.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        bottom.priority = .defaultHigh
        let trailing = column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12)
        trailing.priority = .defaultHigh
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 52),
            column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            column.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            trailing,
            bottom,
        ])

        card.headlineView = title
        card.bodyView = body
        card.mediaView = media
        media.mediaContent = ad.mediaContent
        // Google handles the taps itself.
        card.callToActionView?.isUserInteractionEnabled = false
        card.nativeAd = ad
        return card
    }

    private static func text(_ font: UIFont, _ color: UIColor, _ value: String?) -> UILabel {
        let label = UILabel()
        label.font = font
        label.textColor = color
        label.text = value
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    /// The ad mark in the language of the app's interface.
    private static func adLabel() -> String {
        switch Bundle.main.preferredLocalizations.first?.prefix(2) {
        case "ru": return "Реклама"
        case "uk": return "Реклама"
        case "es": return "Anuncio"
        case "pt": return "Anúncio"
        default: return "Ad"
        }
    }
}

private final class InsetLabel: UILabel {
    private let insets = UIEdgeInsets(top: 2, left: 5, bottom: 2, right: 5)

    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }
}
