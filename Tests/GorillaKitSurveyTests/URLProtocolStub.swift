import Foundation

// In-process URLProtocol shim used by every HTTP-touching test in
// this target. Instead of registering a single response, callers push
// a closure `dispatch` that takes the captured request and returns a
// `StubResponse` (status, headers, body) — or throws a `URLError` to
// drive the transport-error path. Captured requests accumulate in
// `URLProtocolStub.requests` so tests can assert on the
// Idempotency-Key, If-None-Match, etc.
final class URLProtocolStub: URLProtocol, @unchecked Sendable {
    struct StubResponse {
        var status: Int
        var headers: [String: String] = [:]
        var body: Data = Data()
    }

    enum StubResult {
        case response(StubResponse)
        case transportError(URLError)
    }

    private static let queue = DispatchQueue(label: "URLProtocolStub.queue")
    nonisolated(unsafe) private static var _requests: [URLRequest] = []
    nonisolated(unsafe) private static var _dispatch: ((URLRequest) -> StubResult)?

    static var requests: [URLRequest] {
        queue.sync { _requests }
    }

    static func reset(dispatch: @escaping (URLRequest) -> StubResult) {
        queue.sync {
            _requests = []
            _dispatch = dispatch
        }
    }

    static func clear() {
        queue.sync {
            _requests = []
            _dispatch = nil
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let request = self.request
        let result: StubResult = URLProtocolStub.queue.sync {
            URLProtocolStub._requests.append(request)
            guard let dispatch = URLProtocolStub._dispatch else {
                return .response(.init(status: 500))
            }
            return dispatch(request)
        }
        switch result {
        case .response(let stub):
            let url = request.url ?? URL(string: "stub://localhost")!
            let response = HTTPURLResponse(
                url: url,
                statusCode: stub.status,
                httpVersion: "HTTP/1.1",
                headerFields: stub.headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: stub.body)
            client?.urlProtocolDidFinishLoading(self)
        case .transportError(let error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
