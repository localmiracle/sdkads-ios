import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// Downloads one creative file into `CreativeStore`: HTTPS only (redirects too), an image or a
/// video, at most `CreativeCachePolicy.maxFileBytes` counted while reading, written to a
/// temporary file that is moved into the cache only once complete. The file's first bytes must
/// be the creative's type (`CreativeMime`), which is the type it is served with later. No
/// cookies, no URL cache.
final class CreativeDownloader: NSObject, URLSessionDataDelegate {
    private static let maxRedirects = 5
    private static let timeout: TimeInterval = 30

    private let url: URL
    private let creativeUrl: String
    private let creativeType: String
    private let store: CreativeStore
    private let temporary: URL
    private let completion: (Bool) -> Void
    private var handle: FileHandle?
    private var received: Int64 = 0
    private var head = Data()
    private var redirects = 0
    private var failure: String?

    /// Starts the download of `url`, cached under `creativeUrl`, the exact string of the preload
    /// answer. `completion` gets whether the file is now cached, on a background queue.
    static func start(_ url: URL, creativeUrl: String, creativeType: String, store: CreativeStore = .shared, completion: @escaping (Bool) -> Void) {
        let downloader = CreativeDownloader(url: url, creativeUrl: creativeUrl, creativeType: creativeType, store: store, completion: completion)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = 120
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        // The session keeps its delegate until it is invalidated after the task.
        let session = URLSession(configuration: configuration, delegate: downloader, delegateQueue: queue)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("SDKAds-iOS/\(SDKAds.version)", forHTTPHeaderField: "User-Agent")
        session.dataTask(with: request).resume()
        session.finishTasksAndInvalidate()
    }

    private init(url: URL, creativeUrl: String, creativeType: String, store: CreativeStore, completion: @escaping (Bool) -> Void) {
        self.url = url
        self.creativeUrl = creativeUrl
        self.creativeType = creativeType
        self.store = store
        self.temporary = store.temporaryFile()
        self.completion = completion
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard redirects <= Self.maxRedirects, let next = request.url, CreativeCachePolicy.downloadable(next) else {
            failure = "redirect to a non-HTTPS URL"
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            failure = "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"
            completionHandler(.cancel)
            return
        }
        guard CreativeCachePolicy.acceptedMimeType(http.value(forHTTPHeaderField: "Content-Type")) != nil else {
            failure = "not an image or a video"
            completionHandler(.cancel)
            return
        }
        guard CreativeCachePolicy.mayStart(expectedBytes: response.expectedContentLength) else {
            failure = "larger than \(CreativeCachePolicy.maxFileBytes) bytes"
            completionHandler(.cancel)
            return
        }
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil), let opened = try? FileHandle(forWritingTo: temporary) else {
            failure = "no temporary file"
            completionHandler(.cancel)
            return
        }
        handle = opened
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil, let handle else { return }
        received += Int64(data.count)
        if head.count < CreativeMime.headBytes { head.append(data.prefix(CreativeMime.headBytes - head.count)) }
        guard received <= CreativeCachePolicy.maxFileBytes else {
            failure = "larger than \(CreativeCachePolicy.maxFileBytes) bytes"
            dataTask.cancel()
            return
        }
        do {
            try handle.write(contentsOf: data)
        } catch {
            failure = "write failed"
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        handle = nil
        let sniffed = CreativeMime.sniff(head)
        if failure == nil, error == nil, received > 0, !CreativeCachePolicy.matchesType(creativeType, sniffedMime: sniffed) {
            failure = "the file is not a \(creativeType) creative"
        }
        if failure == nil, error == nil, let sniffed, received > 0 {
            store.store(temporary, for: creativeUrl, mimeType: sniffed, size: received)
            completion(true)
            return
        }
        try? FileManager.default.removeItem(at: temporary)
        let reason = failure ?? error.map { String(describing: type(of: $0)) } ?? "empty body"
        Log.sdk.info("creative not downloaded: \(reason, privacy: .public)")
        completion(false)
    }
}
