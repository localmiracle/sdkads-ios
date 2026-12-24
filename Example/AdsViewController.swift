import UIKit
import SDKAds

/// Initialize SDKAds once at launch with the test configuration from Connect.
final class AdsViewController: UIViewController {
    private let status = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.text = "SDK Ads " + SDKAds.version
        status.numberOfLines = 0
        status.textAlignment = .center
        let stack = UIStackView(arrangedSubviews: [status, SDKAdsBannerView(frame: .zero)])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: guide.centerYAnchor)
        ])
        func addButton(_ title: String, _ action: @escaping (AdsViewController) -> Void) {
            let button = UIButton(type: .system)
            button.setTitle(title, for: .normal)
            button.addAction(UIAction { [weak self] _ in
                if let self { action(self) }
            }, for: .touchUpInside)
            stack.addArrangedSubview(button)
        }
        addButton("Interstitial") { controller in
            SDKAds.showInterstitial(from: controller) { [weak controller] result in
                controller?.report(result, rewardRequested: false)
            }
        }
        addButton("Watch for a test reward") { controller in
            SDKAds.showRewarded(from: controller) { [weak controller] result in
                controller?.report(result, rewardRequested: true)
            }
        }
        addButton("Diagnostics") { SDKAds.presentDebugPanel(from: $0) }
    }

    private func report(_ result: SDKAdsShowResult, rewardRequested: Bool) {
        switch result {
        case .noFill: status.text = "No ad available"
        case .network: status.text = "Pass this slot to your configured network"
        case .finished(let rewarded, _):
            status.text = rewardRequested && rewarded ? "Test reward earned" : "Ad closed"
        }
    }
}
