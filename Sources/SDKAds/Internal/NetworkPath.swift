import Foundation
import Network

/// Whether the device is on Wi-Fi or another network that is neither expensive (cellular,
/// a personal hotspot) nor constrained (Low Data Mode): only then a video creative is preloaded.
/// Also the network type of SDK events.
enum NetworkPath {
    private static let queue = DispatchQueue(label: "online.sdkads.network-path", qos: .utility)
    private static let lock = NSLock()
    private static var monitor: NWPathMonitor?
    private static var unmetered: Bool?
    private static var networkType: String?
    private static var waiting: [(Bool) -> Void] = []

    /// Calls `completion` on a background queue once the current path is known.
    static func isUnmetered(completion: @escaping (Bool) -> Void) {
        lock.lock()
        if let unmetered {
            lock.unlock()
            completion(unmetered)
            return
        }
        waiting.append(completion)
        startLocked()
        lock.unlock()
    }

    /// wifi, cellular, ethernet, offline or other; nil until the monitor's first answer.
    static func type() -> String? {
        lock.lock()
        defer { lock.unlock() }
        startLocked()
        return networkType
    }

    private static func startLocked() {
        guard monitor == nil else { return }
        let created = NWPathMonitor()
        created.pathUpdateHandler = { update($0) }
        monitor = created
        created.start(queue: queue)
    }

    private static func update(_ path: NWPath) {
        let value = path.status == .satisfied && !path.isExpensive && !path.isConstrained
        let type: String
        if path.status != .satisfied {
            type = "offline"
        } else if path.usesInterfaceType(.wifi) {
            type = "wifi"
        } else if path.usesInterfaceType(.cellular) {
            type = "cellular"
        } else if path.usesInterfaceType(.wiredEthernet) {
            type = "ethernet"
        } else {
            type = "other"
        }
        lock.lock()
        unmetered = value
        networkType = type
        let callbacks = waiting
        waiting = []
        lock.unlock()
        callbacks.forEach { $0(value) }
    }
}
