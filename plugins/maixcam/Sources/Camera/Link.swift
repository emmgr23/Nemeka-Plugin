import Foundation
import NemekaKit
import Network

nonisolated final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

/// Why it did not work, in a sentence for the person.
nonisolated struct MaixFailure: Error, Equatable, Sendable { var message: String }

/// THE LINK WITH THE CAMERA. Its pictures are kept aside, the last one only: a slow reader never builds up a delay.
nonisolated final class MaixLink: @unchecked Sendable {
    /// Another one only in the tests, which play the camera.
    nonisolated(unsafe) static var port: UInt16 = 7899

    let said: AsyncStream<MaixFrame>
    let pictures = MaixPictures()

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "nemeka.maixcam", qos: .userInitiated)
    private let out: AsyncStream<MaixFrame>.Continuation
    private var reader = MaixReader()

    private init?(address: String) {
        let host = address.contains(":") ? "[\(address)]" : address
        guard let url = URL(string: "ws://\(host):\(Self.port)/") else { return nil }
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 64_000_000
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 5
        tcp.noDelay = true
        let how = NWParameters(tls: nil, tcp: tcp)
        how.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        connection = NWConnection(to: .url(url), using: Relay.through(how))
        (said, out) = AsyncStream.makeStream(of: MaixFrame.self)
    }

    static func open(_ addresses: [String]) async -> Result<MaixLink, MaixFailure> {
        var refused = false
        for a in addresses {
            guard let link = MaixLink(address: a) else { continue }
            switch await link.start(within: 6) {
            case nil: return .success(link)
            case .some(let why): refused = refused || why == .refused
            }
            link.close()
        }
        return .failure(MaixFailure(message: refused
            ? "is on, but its service does not answer (port \(port)). Restart the camera and try again."
            : "does not answer. Is it on, and plugged in or on this Wi-Fi? If it is on, restart it."))
    }

    private enum Why: Sendable { case refused, silent }

    private func start(within seconds: Double) async -> Why? {
        await withCheckedContinuation { (cont: CheckedContinuation<Why?, Never>) in
            let once = Once()
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.listen()
                    if once.take() { cont.resume(returning: nil) }
                case .waiting(let e), .failed(let e):
                    if once.take() { cont.resume(returning: e == .posix(.ECONNREFUSED) ? .refused : .silent) }
                    self?.out.finish()
                case .cancelled:
                    if once.take() { cont.resume(returning: .silent) }
                    self?.out.finish()
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + seconds) { if once.take() { cont.resume(returning: .silent) } }
        }
    }

    private func listen() {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            for f in data.map({ self.reader.take($0) }) ?? [] {
                switch f.command {
                case .picture where f.payload.first == 1: pictures.add(f.payload.dropFirst())
                case .heartbeat: send(MaixFrame(.heartbeat))
                default: out.yield(f)
                }
            }
            if error == nil { listen() } else { out.finish() }
        }
    }

    func send(_ frame: MaixFrame) {
        let what = NWConnection.ContentContext(identifier: "frame", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])
        connection.send(content: frame.encoded, contentContext: what, isComplete: true, completion: .idempotent)
    }

    func close() {
        let bye = NWProtocolWebSocket.Metadata(opcode: .close)
        bye.closeCode = .protocolCode(.normalClosure)
        let c = connection
        c.send(content: nil, contentContext: .init(identifier: "close", metadata: [bye]), isComplete: true, completion: .contentProcessed { _ in c.cancel() })
        queue.asyncAfter(deadline: .now() + 1) { c.cancel() }
    }
}

/// The last picture, its number, and how many came in a second.
nonisolated final class MaixPictures: @unchecked Sendable {
    private let lock = NSLock()
    private var jpeg = Data()
    private var count = 0
    private var since = Date.distantPast
    private var inWindow = 0
    private var rate = 0.0

    func add(_ data: Data) {
        let now = Date()
        lock.withLock {
            jpeg = Data(data)
            count += 1
            inWindow += 1
            let gone = now.timeIntervalSince(since)
            if gone >= 1 {
                rate = since == .distantPast || gone > 3 ? 0 : Double(inWindow) / gone
                since = now
                inWindow = 0
            }
        }
    }

    func latest(after seen: Int = 0) -> (number: Int, jpeg: Data)? {
        lock.withLock { count > seen ? (count, jpeg) : nil }
    }
    var number: Int { lock.withLock { count } }

    var perSecond: Double {
        let now = Date()
        return lock.withLock { now.timeIntervalSince(since) > 2.5 ? 0 : rate }
    }
}
