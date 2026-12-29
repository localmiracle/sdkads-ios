import AVKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// MRAID §§5.10, 8.4. The system player lives above the game, below the SDK's close button.
/// Never let AVFoundation fetch URLs supplied by a creative, including redirects or references
/// embedded in a movie. Only hand it a temporary, local copy from the original ZIP.
@MainActor
final class MRAIDVideo {
    let requestID: String
    private let deadline = ProcessInfo.processInfo.systemUptime + 15
    private var download: Task<Void, Never>?
    private var file: Movie?
    private var player: AVPlayer?
    private var controller: AVPlayerViewController?
    private var observers: [NSObjectProtocol] = []
    private var done = false

    init(id: String, url: URL, allowedHost: String) {
        requestID = id
        download = Task { [weak self] in
            do {
                let movie = try await Movie.fetch(url, host: allowedHost)
                try Task.checkCancellation()
                let asset = AVURLAsset(url: movie.file, options: [
                    AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
                ])
                guard try await asset.load(.isPlayable), try await !asset.loadTracks(withMediaType: .video).isEmpty else {
                    self?.done = true
                    return
                }
                try Task.checkCancellation()
                self?.prepare(movie, asset: asset)
            } catch {
                self?.done = true
            }
        }
    }

    private func prepare(_ movie: Movie, asset: AVURLAsset) {
        file = movie
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.allowsExternalPlayback = false
        self.player = player
        for name in [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.done = true }
            })
        }
    }

    var presented: Bool { controller != nil }
    var finished: Bool {
        done || player?.currentItem?.status == .failed || player?.status == .failed
            || (!presented && ProcessInfo.processInfo.systemUptime >= deadline)
    }

    func presentIfReady(in host: UIViewController, above game: UIView) -> Bool {
        guard !presented, let player, player.currentItem?.status == .readyToPlay, let parent = game.superview else { return false }
        let native = AVPlayerViewController()
        native.allowsPictureInPicturePlayback = false
        native.player = player
        native.view.translatesAutoresizingMaskIntoConstraints = false
        native.view.backgroundColor = .black
        controller = native
        host.addChild(native)
        parent.insertSubview(native.view, aboveSubview: game)
        NSLayoutConstraint.activate([
            native.view.topAnchor.constraint(equalTo: game.topAnchor),
            native.view.bottomAnchor.constraint(equalTo: game.bottomAnchor),
            native.view.leadingAnchor.constraint(equalTo: game.leadingAnchor),
            native.view.trailingAnchor.constraint(equalTo: game.trailingAnchor),
        ])
        native.didMove(toParent: host)
        // The native controls let the player start sound explicitly, as on Android.
        native.showsPlaybackControls = true
        return true
    }

    func stop() {
        download?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        player?.pause()
        controller?.willMove(toParent: nil)
        controller?.player = nil
        controller?.view.removeFromSuperview()
        controller?.removeFromParent()
        controller = nil
        player = nil
        file = nil
    }
}

private final class Movie {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
    deinit { try? FileManager.default.removeItem(at: file) }

    static func fetch(_ url: URL, host: String) async throws -> Movie {
        let response = try await Http.get(url, maxBytes: Int(CreativeCachePolicy.maxFileBytes),
                                          allowedHost: host, followRedirects: false)
        try Task.checkCancellation()
        guard response.code == 200,
              CreativeCachePolicy.acceptedMimeType(response.header("Content-Type")) == "video/mp4",
              CreativeMime.sniff(response.body) == "video/mp4" else { throw URLError(.cannotDecodeContentData) }
        let movie = Movie()
        try response.body.write(to: movie.file, options: .withoutOverwriting)
        return movie
    }
}
