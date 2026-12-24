import Foundation
@preconcurrency import WebKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// Serves cached creatives to the ad page (ТЗ 10.2). WKWebView does not let an app answer https
/// requests, so the page asks for `sdkads-creative://<sha256 of the creative URL>` and falls back
/// to the https URL when this fails: a file not in the cache is an error at once. `Range`
/// requests get a 206 answer, which video playback needs.
@MainActor
final class CreativeSchemeHandler: NSObject, WKURLSchemeHandler {
    static let shared = CreativeSchemeHandler()

    private nonisolated static let chunkBytes = 256 * 1024
    private static let readQueue = DispatchQueue(label: "online.sdkads.creatives.read", qos: .userInitiated)

    private let store: CreativeStore
    /// Tasks WebKit has not stopped: calling a stopped task raises an Objective-C exception.
    private var running = Set<ObjectIdentifier>()

    init(store: CreativeStore = .shared) {
        self.store = store
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask)
        running.insert(id)
        let request = urlSchemeTask.request
        guard let url = request.url, let name = url.host?.lowercased(), request.httpMethod == nil || request.httpMethod == "GET" else {
            fail(urlSchemeTask)
            return
        }
        let range = request.value(forHTTPHeaderField: "Range")
        let boxed = SchemeTask(urlSchemeTask)
        store.file(named: name) { file in
            Self.readQueue.async {
                guard let file else {
                    Self.onMain { self.fail(boxed.task) }
                    return
                }
                self.serve(file, range: range, url: url, task: boxed.task)
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        running.remove(ObjectIdentifier(urlSchemeTask))
    }

    /// Runs on `readQueue`; hands the answer to WebKit chunk by chunk on the main thread.
    private nonisolated func serve(_ file: CachedFile, range: String?, url: URL, task: WKURLSchemeTask) {
        let size = file.size
        var headers = ["Content-Type": file.mimeType, "Accept-Ranges": "bytes", "Cache-Control": "no-store"]
        let status: Int
        let start: Int64
        let end: Int64
        switch ByteRangeRequest.parse(range, size: size) {
        case .whole:
            (status, start, end) = (200, 0, size - 1)
        case let .partial(from, to):
            (status, start, end) = (206, from, to)
            headers["Content-Range"] = "bytes \(from)-\(to)/\(size)"
        case .unsatisfiable:
            headers["Content-Range"] = "bytes */\(size)"
            headers["Content-Length"] = "0"
            guard let response = HTTPURLResponse(url: url, statusCode: 416, httpVersion: "HTTP/1.1", headerFields: headers) else {
                Self.onMain { self.fail(task) }
                return
            }
            Self.onMain { self.finish(task, response: response) }
            return
        }
        let length = max(0, end - start + 1)
        headers["Content-Length"] = String(length)
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: file.url)
            try handle.seek(toOffset: UInt64(start))
        } catch {
            Log.sdk.info("cached creative not read (\(String(describing: error), privacy: .public)), the page loads it from the network")
            Self.onMain { self.fail(task) }
            return
        }
        defer { try? handle.close() }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            Self.onMain { self.fail(task) }
            return
        }
        DispatchQueue.main.sync { MainActor.assumeIsolated { self.respond(task, response: response) } }
        var left = length
        while left > 0 {
            let data: Data
            do {
                data = try handle.read(upToCount: Int(min(Int64(Self.chunkBytes), left))) ?? Data()
            } catch {
                Self.onMain { self.fail(task) }
                return
            }
            guard !data.isEmpty else { break }
            left -= Int64(data.count)
            let stillRunning = DispatchQueue.main.sync { MainActor.assumeIsolated { self.send(task, data: data) } }
            if !stillRunning { return }
        }
        Self.onMain { self.finish(task, response: nil) }
    }

    private nonisolated static func onMain(_ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated(body) }
    }

    private func respond(_ task: WKURLSchemeTask, response: URLResponse) {
        guard running.contains(ObjectIdentifier(task)) else { return }
        task.didReceive(response)
    }

    private func send(_ task: WKURLSchemeTask, data: Data) -> Bool {
        guard running.contains(ObjectIdentifier(task)) else { return false }
        task.didReceive(data)
        return true
    }

    private func finish(_ task: WKURLSchemeTask, response: URLResponse?) {
        guard running.remove(ObjectIdentifier(task)) != nil else { return }
        if let response { task.didReceive(response) }
        task.didFinish()
    }

    private func fail(_ task: WKURLSchemeTask) {
        guard running.remove(ObjectIdentifier(task)) != nil else { return }
        task.didFailWithError(URLError(.fileDoesNotExist))
    }
}

/// Carries a scheme task to the main thread, the only place it is called.
private struct SchemeTask: @unchecked Sendable {
    let task: WKURLSchemeTask

    init(_ task: WKURLSchemeTask) {
        self.task = task
    }
}
