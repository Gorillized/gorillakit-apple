import Foundation
@testable import GorillaKitAuth

// URLProtocolStub installs a per-test request dispatcher into a custom
// URLSession. The dispatcher returns synthesised
// `(HTTPURLResponse, Data)` pairs based on the incoming `URLRequest`.
//
// Per AGENT_NOTES 2026-04-28 #57 the static state is `nonisolated(unsafe)`
// and serialised through a serial DispatchQueue — Swift 6 strict
// concurrency rejects raw `static var` without the qualifier.
final class URLProtocolStub: URLProtocol {
    typealias Dispatcher = @Sendable (URLRequest) -> StubbedResponse

    struct StubbedResponse: Sendable {
        let statusCode: Int
        let data: Data
        let headers: [String: String]

        init(statusCode: Int, data: Data, headers: [String: String] = ["Content-Type": "application/json"]) {
            self.statusCode = statusCode
            self.data = data
            self.headers = headers
        }
    }

    private static let queue = DispatchQueue(label: "com.gorillakit.auth.URLProtocolStub")
    nonisolated(unsafe) private static var dispatcher: Dispatcher?
    nonisolated(unsafe) private static var requests: [URLRequest] = []

    static func reset(_ dispatcher: @escaping Dispatcher) {
        queue.sync {
            self.dispatcher = dispatcher
            self.requests = []
        }
    }

    static func clear() {
        queue.sync {
            self.dispatcher = nil
            self.requests = []
        }
    }

    static func recordedRequests() -> [URLRequest] {
        queue.sync { requests }
    }

    static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [URLProtocolStub.self]
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: cfg)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let dispatched: StubbedResponse = URLProtocolStub.queue.sync {
            URLProtocolStub.requests.append(request)
            guard let d = URLProtocolStub.dispatcher else {
                return StubbedResponse(statusCode: 500, data: Data())
            }
            // Read the body bytes from BodyStream when present (URLSession
            // passes the body via stream rather than `httpBody` once it
            // hits this layer). Surface a request copy with `httpBody`
            // populated so dispatchers can assert on the JSON.
            var copy = request
            if copy.httpBody == nil, let stream = copy.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var data = Data()
                let bufferSize = 4096
                let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
                defer { buffer.deallocate() }
                while stream.hasBytesAvailable {
                    let read = stream.read(buffer, maxLength: bufferSize)
                    if read <= 0 { break }
                    data.append(buffer, count: read)
                }
                copy.httpBody = data
                URLProtocolStub.requests[URLProtocolStub.requests.count - 1] = copy
            }
            return d(copy)
        }

        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: dispatched.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: dispatched.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: dispatched.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { }
}
