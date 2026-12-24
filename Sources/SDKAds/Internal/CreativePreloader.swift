import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// Loads a placement's ad ahead: for a full-screen placement the ad of its chain's first directly
/// asked network (`SlotDecisions.preload`), and the creative of our campaign.
///
/// Downloads the creative a placement would show now into the creative cache (ТЗ 5.2, 10.2), so
/// the ad page takes it from the device. Only the look-ahead answer is asked for, never the ad
/// page itself, which would count an impression. A video waits for an unmetered network.
@MainActor
enum CreativePreloader {
    private static var throttle = PreloadThrottle()

    static func preload(runtime: SdkRuntime, placement: String, format: SlotFormat) {
        guard throttle.begin(placement, now: ProcessInfo.processInfo.systemUptime) else { return }
        ViewerState.noteDevice()
        SlotDecisions.preload(runtime: runtime, placement: placement)
        let offer = AppodealProbe.offer(format)
        let pilotGroup = SDKAds.currentPilotGroup()
        Task.detached(priority: .utility) {
            do {
                guard let creative = try await DeliveryClient.preload(runtime: runtime, placement: placement, pilotGroup: pilotGroup, offer: offer) else {
                    await finish(placement)
                    return
                }
                download(creative.url, raw: creative.raw, type: creative.type, placement: placement)
            } catch {
                Log.sdk.info("preload for \(placement, privacy: .public) skipped (\(String(describing: type(of: error)), privacy: .public))")
                await finish(placement)
            }
        }
    }

    private nonisolated static func download(_ url: URL, raw: String, type: String, placement: String) {
        CreativeStore.shared.contains(raw) { cached in
            guard !cached else {
                Task { @MainActor in finish(placement) }
                return
            }
            NetworkPath.isUnmetered { unmetered in
                guard CreativeCachePolicy.mayDownload(creativeType: type, unmeteredNetwork: unmetered) else {
                    Log.sdk.info("preload for \(placement, privacy: .public): the video is not downloaded on a cellular, hotspot or Low Data Mode network")
                    Task { @MainActor in finish(placement) }
                    return
                }
                CreativeDownloader.start(url, creativeUrl: raw, creativeType: type) { _ in
                    Task { @MainActor in finish(placement) }
                }
            }
        }
    }

    private static func finish(_ placement: String) {
        throttle.finish(placement)
    }
}
