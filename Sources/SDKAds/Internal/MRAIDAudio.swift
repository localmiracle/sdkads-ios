import AVFAudio
import WebKit

/// Created only while the ad listens for audioVolumeChange. Never activate, reconfigure or
/// acquire audio focus for the app's session just to take a measurement (MRAID 3.0 §7.6).
@MainActor
final class MRAIDAudio {
    private let session = AVAudioSession.sharedInstance()
    private var volume: NSKeyValueObservation?
    private var interruption: NSObjectProtocol?
    private var interrupted = false
    private var playing = false
    private var nextProbe: TimeInterval = 0
    private let changed: () -> Void

    init(changed: @escaping () -> Void) {
        self.changed = changed
        volume = session.observe(\.outputVolume) { [weak self] _, _ in
            DispatchQueue.main.async { self?.changed() }
        }
        interruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
            MainActor.assumeIsolated {
                self?.interrupted = AVAudioSession.InterruptionType(rawValue: raw) != .ended
                self?.playing = false
                self?.changed()
            }
        }
    }

    deinit {
        volume?.invalidate()
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
    }

    /// There is no public session-is-active getter. Check WebKit playback and interruptions
    /// before sampling the output. An unknown volume is distinct from a measured zero.
    func sample(_ webView: WKWebView, active: Bool) -> Float? {
        guard active, !interrupted else {
            playing = false
            return nil
        }
        let now = ProcessInfo.processInfo.systemUptime
        if now >= nextProbe {
            nextProbe = now + 0.4
            webView.requestMediaPlaybackState { [weak self] state in
                guard let self, !self.interrupted, self.playing != (state == .playing) else { return }
                self.playing = state == .playing
                self.changed()
            }
        }
        guard playing, !session.secondaryAudioShouldBeSilencedHint else { return nil }
        #if compiler(>=6.2) && !targetEnvironment(macCatalyst)
        if #available(iOS 26, *), session.isOutputMuted { return 0 }
        #endif
        let outputs = session.currentRoute.outputs
        guard !outputs.isEmpty else { return nil }
        // With the built-in speaker and an ambient session the silent switch is unknowable.
        if (session.category == .ambient || session.category == .soloAmbient),
           outputs.contains(where: { $0.portType == .builtInSpeaker }) { return nil }
        return session.outputVolume
    }
}
