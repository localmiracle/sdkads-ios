import SwiftUI
import UIKit

/// An SDK Ads slot for SwiftUI (ТЗ 4.1 `AdSlot(key)`): an `SDKAdsBannerView` that loads itself
/// once it is on screen and again when `placementKey` or `format` changes.
///
/// ```swift
/// SDKAdsSlot(placementKey: "match_details_top")
/// SDKAdsSlot(placementKey: "match_mrec", format: .mrec, reserveHeight: true)
/// ```
///
/// It takes the width it is offered and the height of its format while it shows an ad, 0 before
/// that; with `reserveHeight` it keeps that height from the start, so the layout never moves.
public struct SDKAdsSlot: UIViewRepresentable {
    public let placementKey: String
    public let format: SDKAdsBannerView.Format
    public let reserveHeight: Bool
    public let delegate: SDKAdsBannerViewDelegate?

    public init(
        placementKey: String,
        format: SDKAdsBannerView.Format = .banner,
        reserveHeight: Bool = false,
        delegate: SDKAdsBannerViewDelegate? = nil
    ) {
        self.placementKey = placementKey
        self.format = format
        self.reserveHeight = reserveHeight
        self.delegate = delegate
    }

    public final class Coordinator {
        /// The banner view holds its delegate weakly; the slot's delegate lives as long as the slot.
        fileprivate var delegate: SDKAdsBannerViewDelegate?
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeUIView(context: Context) -> SDKAdsBannerView {
        let view = SDKAdsBannerView()
        view.placement = placementKey
        view.format = format
        view.reserveHeight = reserveHeight
        // The width comes from SwiftUI, the height from the slot itself.
        view.setContentHuggingPriority(.required, for: .vertical)
        view.setContentCompressionResistancePriority(.required, for: .vertical)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.delegate = delegate
        view.delegate = delegate
        return view
    }

    public func updateUIView(_ view: SDKAdsBannerView, context: Context) {
        context.coordinator.delegate = delegate
        view.delegate = delegate
        view.reserveHeight = reserveHeight
        guard view.placement != placementKey || view.format != format else { return }
        view.placement = placementKey
        view.format = format
        view.placementChanged()
    }

    public static func dismantleUIView(_ view: SDKAdsBannerView, coordinator: Coordinator) {
        view.delegate = nil
        coordinator.delegate = nil
    }

    @available(iOS 16.0, *)
    public func sizeThatFits(_ proposal: ProposedViewSize, uiView view: SDKAdsBannerView, context: Context) -> CGSize? {
        let width = proposal.width ?? view.window?.bounds.width ?? view.bounds.width
        return CGSize(width: width, height: view.isOpen ? view.slotHeight(width: width) : 0)
    }
}
