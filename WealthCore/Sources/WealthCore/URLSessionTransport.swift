#if os(iOS)
    import Foundation
    import Security

    /// Sends the API requests over mTLS: answers the backend's client-certificate challenge with the Keychain identity.
    /// Server trust is left to the system (`performDefaultHandling`): no pinning, no bypass. The identity is offered to the
    /// backend host only, and redirects are refused, so the certificate never goes to another server. iOS only, like
    /// `KeychainIdentityStore`; built on the Mac (`xcodebuild … -destination 'generic/platform=iOS Simulator'`).
    public final class URLSessionTransport: NSObject, Transport, URLSessionTaskDelegate, @unchecked Sendable {
        private let identity: @Sendable () -> SecIdentity?
        private let backendHost: String
        private let session: URLSession
        private let timeout: TimeInterval

        /// - Parameter identity: the client identity, read at each challenge (e.g. from `KeychainIdentityStore().load()`).
        public init(backend: BackendURL, timeout: TimeInterval = 30, identity: @escaping @Sendable () -> SecIdentity?) {
            self.identity = identity
            backendHost = backend.url.host?.lowercased() ?? ""
            self.timeout = timeout
            // Ephemeral: no disk cache, no cookie store, no credential storage. Bank data never lands on disk here.
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            session = URLSession(configuration: config)
            super.init()
        }

        /// Identity from the Keychain store, the default for the app.
        public convenience init(
            backend: BackendURL, store: KeychainIdentityStore = KeychainIdentityStore(), timeout: TimeInterval = 30
        ) {
            self.init(backend: backend, timeout: timeout) {
                guard let ref = store.load()?.reference, CFGetTypeID(ref) == SecIdentityGetTypeID() else { return nil }
                return (ref as! SecIdentity)  // force cast: type id checked above
            }
        }

        public func send(_ request: URLRequestSpec) async throws(APIError) -> HTTPReply {
            var r = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            r.httpMethod = request.method
            r.setValue("application/json", forHTTPHeaderField: "Accept")
            if let body = request.body {
                r.httpBody = body
                r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: r, delegate: self)
            } catch let error as URLError {
                throw APIError(error)
            } catch is CancellationError {
                throw .cancelled
            } catch {
                throw .unreachable
            }
            guard let http = response as? HTTPURLResponse else { throw .unreachable }
            return HTTPReply(status: http.statusCode, body: data)
        }

        public func urlSession(
            _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge
        )
            async -> (URLSession.AuthChallengeDisposition, URLCredential?)
        {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodClientCertificate,
                challenge.protectionSpace.host.lowercased() == backendHost,
                let identity = identity()
            else { return (.performDefaultHandling, nil) }
            // Without an identity the handshake goes on without a certificate and the backend answers 403
            // (`certificateRefused`); APIClient does not send at all when none is installed.
            return (.useCredential, URLCredential(identity: identity, certificates: nil, persistence: .forSession))
        }

        /// The backend never redirects; a 3xx is returned as is (`APIError.server`) instead of being followed.
        public func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            nil
        }
    }
#endif
