import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One HTTP request to an owner-configured endpoint (the hosting provider probe, `ProviderProbe`). Never throws: what went
/// wrong is `error`. Plan S Task S9b moved it out of `Preview/` (spec §6.8.2's `loopbackHTTP` zero scope): no preview
/// (S9) and no deployed-site smoke (S9b, `DeploySmoke` through the helper) sends through it.
public protocol HTTPProbing: Sendable {
    func send(method: String, url: URL, body: Data?, timeout: Duration) async -> (status: Int?, contentType: String?, body: Data, error: String?)
}

/// `HTTPProbing` over an ephemeral `URLSession` per request: no cookies, no cache, **no redirect followed** (a 3xx is the
/// answer, so a probe never leaves the URL it was given), at most `maxBody` bytes of the body kept.
public struct URLSessionHTTPProbe: HTTPProbing {
    public static let maxBody = 65_536

    public init() {}

    final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    public func send(method: String, url: URL, body: Data?, timeout: Duration) async -> (status: Int?, contentType: String?, body: Data, error: String?) {
        let seconds = max(0.1, Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = seconds
        config.timeoutIntervalForResource = seconds
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: seconds)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        do {
            #if canImport(Darwin)
            let (bytes, response) = try await session.bytes(for: request)
            var data = Data()
            for try await byte in bytes {
                if data.count >= Self.maxBody { break }
                data.append(byte)
            }
            #else
            let (whole, response) = try await session.data(for: request)
            let data = whole.prefix(Self.maxBody)
            #endif
            let http = response as? HTTPURLResponse
            return (http?.statusCode, http?.value(forHTTPHeaderField: "Content-Type"), Data(data), http == nil ? "not an HTTP response" : nil)
        } catch {
            return (nil, nil, Data(), (error as? URLError).map { "\($0.code.rawValue): \($0.localizedDescription)" } ?? "\(error)")
        }
    }
}
