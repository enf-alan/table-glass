import Foundation
import Network

struct HTTPRequest: Sendable {
    var method: String
    var path: String
    /// What stands after the "?".
    var query = ""
    /// Names in lower case.
    var headers: [String: String]
    var body: Data
    /// The address it came from.
    var peer: String
}

struct HTTPResponse: Sendable {
    var status = 200
    var headers: [String: String] = [:]
    var body = Data()

    static func text(_ status: Int, _ text: String, _ headers: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "text/plain; charset=utf-8"].merging(headers) { $1 }, body: Data(text.utf8))
    }
    static func json(_ value: JSONValue, _ headers: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(headers: ["Content-Type": "application/json"].merging(headers) { $1 }, body: Data(value.text.utf8))
    }

    fileprivate var bytes: Data {
        let words = [200: "OK", 202: "Accepted", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 413: "Content Too Large", 431: "Request Header Fields Too Large"]
        var head = "HTTP/1.1 \(status) \(words[status] ?? "Error")\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) { head += "\(name): \(value)\r\n" }
        return Data((head + "\r\n").utf8) + body
    }
}

/// Takes requests apart as their bytes come in.
struct HTTPReader {
    enum Problem: Error { case tooLarge, headTooLarge, malformed }
    static let mostHead = 32_768, mostBody = 8_388_608

    private var buffer = Data()
    /// The client waits for a word before it sends the body.
    private(set) var wantsContinue = false

    mutating func add(_ data: Data) { buffer.append(data) }

    /// The next whole request, or `nil` until more bytes are here.
    mutating func next(from peer: String) throws -> HTTPRequest? {
        wantsContinue = false
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if buffer.count > Self.mostHead { throw Problem.headTooLarge }
            return nil
        }
        guard buffer.distance(from: buffer.startIndex, to: end.lowerBound) <= Self.mostHead else { throw Problem.headTooLarge }
        guard let head = String(data: buffer[..<end.lowerBound], encoding: .utf8) else { throw Problem.malformed }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { throw Problem.malformed }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), colon > line.startIndex else { throw Problem.malformed }
            let name = line[..<colon].lowercased()
            // Two of these would leave open where the body ends.
            guard headers[name] == nil || (name != "content-length" && name != "transfer-encoding" && name != "authorization") else { throw Problem.malformed }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        var rest = Data(buffer[end.upperBound...])
        let body: Data
        if let coding = headers["transfer-encoding"] {
            guard coding.lowercased() == "chunked", headers["content-length"] == nil else { throw Problem.malformed }
            guard let read = try Self.chunks(&rest) else { return waiting(headers) }
            body = read
        } else {
            let text = headers["content-length"] ?? "0"
            guard let length = Int(text), length >= 0, text.allSatisfy(\.isNumber) else { throw Problem.malformed }
            guard length <= Self.mostBody else { throw Problem.tooLarge }
            guard rest.count >= length else { return waiting(headers) }
            body = Data(rest.prefix(length))
            rest = Data(rest.dropFirst(length))
        }
        buffer = rest
        let target = first[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        return HTTPRequest(method: String(first[0]), path: target[0], query: target.count > 1 ? target[1] : "", headers: headers, body: body, peer: peer)
    }

    private mutating func waiting(_ headers: [String: String]) -> HTTPRequest? {
        wantsContinue = headers["expect"]?.lowercased() == "100-continue"
        return nil
    }

    private static func chunks(_ data: inout Data) throws -> Data? {
        var body = Data(), at = data.startIndex
        let line = Data("\r\n".utf8)
        while true {
            guard let end = data[at...].range(of: line) else {
                if data.count > mostBody + mostHead { throw Problem.tooLarge }
                return nil
            }
            let word = String(decoding: data[at..<end.lowerBound], as: UTF8.self).split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard let size = Int(word, radix: 16), size >= 0 else { throw Problem.malformed }
            guard body.count + size <= mostBody else { throw Problem.tooLarge }
            if size == 0 {
                // Trailers are not read; an empty line ends them.
                guard let done = data[end.lowerBound...].range(of: Data("\r\n\r\n".utf8)) else { return nil }
                data = Data(data[done.upperBound...])
                return body
            }
            guard data.distance(from: end.upperBound, to: data.endIndex) >= size + 2 else { return nil }
            let stop = data.index(end.upperBound, offsetBy: size)
            body.append(data[end.upperBound..<stop])
            guard data[stop..<data.index(stop, offsetBy: 2)] == line else { throw Problem.malformed }
            at = data.index(stop, offsetBy: 2)
        }
    }
}

/// A small web server for one path, on this Mac or, with TLS, for others too.
final class HTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    private let queue = DispatchQueue(label: "TableGlass.http")
    private let handler: Handler
    private var listener: NWListener?
    private var open: [ObjectIdentifier: Link] = [:]
    static let mostConnections = 100

    init(_ handler: @escaping Handler) { self.handler = handler }

    /// Starts on that port. Without an identity only programs of this Mac reach it.
    func start(port: UInt16, identity: SecIdentity?) async throws {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        let parameters: NWParameters
        if let identity, let secure = sec_identity_create(identity) {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secure)
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            parameters = NWParameters(tls: tls, tcp: tcp)
        } else {
            parameters = NWParameters(tls: nil, tcp: tcp)
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        }
        // The port is free again at once after a restart.
        parameters.allowLocalEndpointReuse = true
        let listener = identity == nil ? try NWListener(using: parameters) : try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { [weak self] in self?.take($0) }
        self.listener = listener
        try await withCheckedThrowingContinuation { (wait: CheckedContinuation<Void, Error>) in
            let answer = Once(wait)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: answer.give(.success(()))
                case .failed(let error), .waiting(let error):
                    listener.cancel()
                    answer.give(.failure(error))
                case .cancelled: answer.give(.failure(CancellationError()))
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// Answers one time; the states that follow are not asked about.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Void, Error>?
        init(_ waiting: CheckedContinuation<Void, Error>) { self.waiting = waiting }
        func give(_ result: Result<Void, Error>) {
            lock.withLock { let wait = waiting; waiting = nil; return wait }?.resume(with: result)
        }
    }

    func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
            for link in open.values { link.close() }
            open = [:]
        }
    }

    private func take(_ connection: NWConnection) {
        guard open.count < Self.mostConnections else { return connection.cancel() }
        let link = Link(connection, queue: queue, handler: handler)
        open[ObjectIdentifier(link)] = link
        link.onClose = { [weak self, weak link] in if let link { self?.open[ObjectIdentifier(link)] = nil } }
        link.start()
    }

    /// One client connection. Everything happens on the server's queue.
    private final class Link: @unchecked Sendable {
        let connection: NWConnection
        let queue: DispatchQueue
        let handler: Handler
        let peer: String
        var onClose: () -> Void = {}
        private var reader = HTTPReader()
        private var work: Task<Void, Never>?
        private var isClosed = false
        private var idle: DispatchWorkItem?

        init(_ connection: NWConnection, queue: DispatchQueue, handler: @escaping Handler) {
            self.connection = connection
            self.queue = queue
            self.handler = handler
            peer = if case .hostPort(let host, _) = connection.endpoint { "\(host)".split(separator: "%").first.map(String.init) ?? "" } else { "" }
        }

        func start() {
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: self?.close()
                default: break
                }
            }
            connection.start(queue: queue)
            rest()
            receive()
        }

        /// A connection on which nothing happens is not kept for ever.
        private func rest() {
            idle?.cancel()
            let item = DispatchWorkItem { [weak self] in if self?.work == nil { self?.close() } }
            idle = item
            queue.asyncAfter(deadline: .now() + 120, execute: item)
        }

        private func receive() {
            // Also while a request is worked on: that is how one learns that the client has gone.
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
                guard let self, !isClosed else { return }
                if let data { reader.add(data) }
                if done || error != nil { return close() }
                step()
                if !isClosed { receive() }
            }
        }

        private func step() {
            guard work == nil, !isClosed else { return }
            do {
                guard let request = try reader.next(from: peer) else {
                    if reader.wantsContinue { connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent) }
                    return
                }
                work = Task { [handler, weak self] in
                    let response = await handler(request)
                    self?.queue.async { [weak self] in self?.answer(response, last: request.headers["connection"]?.lowercased() == "close") }
                }
            } catch {
                let status = switch error as? HTTPReader.Problem { case .tooLarge: 413; case .headTooLarge: 431; default: 400 }
                answer(.text(status, "This request cannot be read."), last: true)
            }
        }

        private func answer(_ response: HTTPResponse, last: Bool) {
            guard !isClosed else { return }
            var response = response
            if last { response.headers["Connection"] = "close" }
            connection.send(content: response.bytes, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                work = nil
                if last || error != nil { return close() }
                rest()
                step()
            })
        }

        func close() {
            guard !isClosed else { return }
            isClosed = true
            idle?.cancel()
            work?.cancel()
            connection.cancel()
            onClose()
        }
    }
}
