import AppKit
import CryptoKit
import Network

/// "Sign in with OpenRouter": the user approves in the browser, and OpenRouter hands over a key (OAuth with PKCE).
/// The key goes straight to whoever asked; nothing here stores or logs it.
@MainActor @Observable final class OpenRouterSignIn {
    static let shared = OpenRouterSignIn()

    private(set) var waiting = false
    /// What went wrong last time, in plain words.
    private(set) var note: String?

    @ObservationIgnored private let limit: TimeInterval
    @ObservationIgnored private let exchange: URL
    @ObservationIgnored private let open: (URL) -> Bool

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var connections: [ObjectIdentifier: NWConnection] = [:]
    @ObservationIgnored private var done: (@MainActor (String) -> Void)?
    @ObservationIgnored private var verifier = ""
    @ObservationIgnored private var port: UInt16 = 0
    @ObservationIgnored private var exchanging: Task<Void, Never>?
    /// Goes up with every try, so an answer to an older one is ignored.
    @ObservationIgnored private var attempt = 0

    init(limit: TimeInterval = 600,
         exchange: URL = URL(string: "https://openrouter.ai/api/v1/auth/keys")!,
         open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.limit = limit
        self.exchange = exchange
        self.open = open
    }

    func start(done: @escaping @MainActor (String) -> Void) {
        close()
        note = nil
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return fail(Self.failed) }
        verifier = Self.base64URL(Data(bytes))

        // This Mac only: nothing on the network can reach it.
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: parameters) else { return fail(Self.failed) }
        self.listener = listener
        self.done = done
        waiting = true
        let mine = attempt
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.attempt == mine else { return }
                switch state {
                case .ready: self.openPage()
                case .failed, .waiting: self.fail(Self.failed)
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self, self.attempt == mine, self.connections.count < 32 else { return connection.cancel() }
                self.accept(connection)
            }
        }
        listener.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.attempt == mine, self.waiting else { return }
                self.fail("Sign-in took too long. Try again.")
            }
        }
    }

    func cancel() {
        close()
        note = nil
    }

    private static let failed = "Sign-in didn't finish. Try again, or paste a key instead."

    private func fail(_ words: String) {
        close()
        note = words
    }

    /// Ends this try and forgets everything about it.
    private func close() {
        attempt += 1
        exchanging?.cancel()
        exchanging = nil
        listener?.cancel()
        listener = nil
        connections.values.forEach { $0.cancel() }
        connections = [:]
        done = nil
        verifier = ""
        port = 0
        waiting = false
    }

    private func openPage() {
        guard port == 0, let free = listener?.port?.rawValue, free != 0 else { return }
        port = free
        var page = URLComponents(string: "https://openrouter.ai/auth")!
        page.queryItems = [
            URLQueryItem(name: "callback_url", value: "http://localhost:\(free)/callback"),
            URLQueryItem(name: "code_challenge", value: Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        guard let url = page.url, open(url) else { return fail("Couldn't open your browser. Try again.") }
    }

    // MARK: The browser coming back

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.connections[id] = nil
                default: break
                }
            }
        }
        connection.start(queue: .main)
        read(connection, so: Data())
    }

    private func read(_ connection: NWConnection, so far: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, ended, error in
            MainActor.assumeIsolated {
                guard let self else { return connection.cancel() }
                let all = far + (data ?? Data())
                if all.range(of: Data("\r\n\r\n".utf8)) != nil {
                    self.answer(String(decoding: all, as: UTF8.self), on: connection)
                } else if ended || error != nil || all.count > 32_768 {
                    connection.cancel()
                } else {
                    self.read(connection, so: all)
                }
            }
        }
    }

    private func answer(_ request: String, on connection: NWConnection) {
        let lines = request.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        let host = lines.dropFirst().first { $0.lowercased().hasPrefix("host:") }?
            .dropFirst(5).trimmingCharacters(in: .whitespaces).lowercased()
        // Only the page we asked for, under our own name, once.
        guard first.count == 3, first[0] == "GET", waiting, exchanging == nil,
              host == "localhost:\(port)" || host == "127.0.0.1:\(port)",
              let address = URLComponents(string: "http://localhost" + first[1]), address.path == "/callback" else {
            return Self.reply("404 Not Found", "Nothing here.", on: connection)
        }
        guard let code = address.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            Self.reply("200 OK", "Sign-in was cancelled. Go back to Bubble.", on: connection)
            connections[ObjectIdentifier(connection)] = nil   // Let the page arrive.
            return fail("Sign-in was cancelled.")
        }
        let mine = attempt, verifier = verifier, exchange = exchange
        exchanging = Task { [weak self] in
            let key = await Self.key(for: code, verifier: verifier, at: exchange)
            guard let self, self.attempt == mine else { return }
            Self.reply("200 OK", key == nil ? "Sign-in didn't finish. Go back to Bubble and try again."
                                            : "You're signed in, go back to Bubble.", on: connection)
            self.connections[ObjectIdentifier(connection)] = nil
            guard let key else { return self.fail(Self.failed) }
            let done = self.done
            self.close()
            done?(key)
        }
    }

    private static func reply(_ status: String, _ words: String, on connection: NWConnection) {
        let page = """
        <!doctype html><meta charset="utf-8"><title>Bubble</title>\
        <body style="font:20px -apple-system,sans-serif;color-scheme:light dark;display:grid;place-items:center;height:90vh">\
        <p>\(words)</p></body>
        """
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\n"
            + "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + page).utf8), contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: Code for key

    private static func key(for code: String, verifier: String, at url: URL) async -> String? {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "code": code, "code_verifier": verifier, "code_challenge_method": "S256",
        ])
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let key = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["key"] as? String,
              !key.isEmpty, key.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return key
    }

    /// The code and the key go to OpenRouter and nowhere else.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
