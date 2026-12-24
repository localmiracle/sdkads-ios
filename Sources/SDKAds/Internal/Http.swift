import Foundation

struct HttpResponse {
    let code: Int
    let body: Data
    private let response: HTTPURLResponse

    init(response: HTTPURLResponse, body: Data) {
        self.code = response.statusCode
        self.body = body
        self.response = response
    }

    /// Header value; the name is case-insensitive.
    func header(_ name: String) -> String? {
        response.value(forHTTPHeaderField: name)
    }

    var text: String { String(decoding: body, as: UTF8.self) }
}

enum HttpError: Error {
    case notHttps
    case unexpectedHost
    case tooLarge
    case notHttp
    /// A signed request was answered with a redirect, which it does not follow.
    case redirected
}

/// HTTPS only, to one expected host, with a cap on the body size. No cookies, no cache.
enum Http {
    static let defaultTimeout: TimeInterval = 12

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = defaultTimeout
        // A server that trickles bytes must not hold a request (and the ads waiting on it) for long.
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()

    /// GET that follows up to three redirects, all to `allowedHost` over HTTPS. A redirect
    /// anywhere else, or any redirect without `followRedirects`, is not followed: the 3xx itself
    /// comes back as the response.
    static func get(
        _ url: URL,
        headers: [String: String] = [:],
        maxBytes: Int,
        allowedHost: String,
        timeout: TimeInterval = defaultTimeout,
        followRedirects: Bool = true
    ) async throws -> HttpResponse {
        try await send(request(url, method: "GET", headers: headers, allowedHost: allowedHost, timeout: timeout), maxBytes: maxBytes, guard: RedirectGuard(allowedHost: allowedHost, follow: followRedirects))
    }

    /// POSTs a JSON body. Redirects are not followed: the request must reach `allowedHost` directly.
    static func postJson(
        _ url: URL,
        body: Data,
        headers: [String: String] = [:],
        maxBytes: Int,
        allowedHost: String,
        timeout: TimeInterval = defaultTimeout
    ) async throws -> HttpResponse {
        var request = try request(url, method: "POST", headers: headers, allowedHost: allowedHost, timeout: timeout)
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return try await send(request, maxBytes: maxBytes, guard: RedirectGuard(allowedHost: allowedHost, follow: false))
    }

    /// The SDK only talks to the standard HTTPS port: a token for the delivery host must not reach
    /// another service on another port of the same host.
    static func hasDefaultPort(_ url: URL) -> Bool {
        url.port == nil || url.port == 443
    }

    private static func request(_ url: URL, method: String, headers: [String: String], allowedHost: String, timeout: TimeInterval) throws -> URLRequest {
        guard url.scheme?.lowercased() == "https" else { throw HttpError.notHttps }
        guard url.host?.lowercased() == allowedHost.lowercased(), hasDefaultPort(url) else { throw HttpError.unexpectedHost }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("SDKAds-iOS/\(SDKAds.version)", forHTTPHeaderField: "User-Agent")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    private static func send(_ request: URLRequest, maxBytes: Int, guard redirectGuard: RedirectGuard) async throws -> HttpResponse {
        let (bytes, response) = try await session.bytes(for: request, delegate: redirectGuard)
        guard let http = response as? HTTPURLResponse else { throw HttpError.notHttp }
        if http.expectedContentLength > Int64(maxBytes) { throw HttpError.tooLarge }
        var body = Data()
        for try await byte in bytes {
            body.append(byte)
            if body.count > maxBytes { throw HttpError.tooLarge }
        }
        return HttpResponse(response: http, body: body)
    }
}

private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    private static let maxRedirects = 3

    private let allowedHost: String
    private let follow: Bool
    private let lock = NSLock()
    private var redirects = 0

    init(allowedHost: String, follow: Bool) {
        self.allowedHost = allowedHost.lowercased()
        self.follow = follow
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        redirects += 1
        let count = redirects
        lock.unlock()
        guard follow, count <= Self.maxRedirects,
              let url = request.url, url.scheme?.lowercased() == "https", url.host?.lowercased() == allowedHost,
              Http.hasDefaultPort(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
