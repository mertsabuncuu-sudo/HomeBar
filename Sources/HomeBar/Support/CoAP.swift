import Foundation
import Network

enum CoAPError: Error { case timeout, badResponse }

struct CoAPMessage {
    static let con: UInt8 = 0, non: UInt8 = 1, ack: UInt8 = 2, rst: UInt8 = 3

    var type: UInt8
    var code: UInt8
    var messageID: UInt16
    var token: Data
    var options: [(number: Int, value: Data)] = []
    var payload = Data()

    var payloadString: String { String(decoding: payload, as: UTF8.self) }

    /// Options must already be in ascending order.
    func encode() -> Data {
        var d = Data([0x40 | (type << 4) | UInt8(token.count), code, UInt8(messageID >> 8), UInt8(messageID & 0xff)])
        d.append(token)
        var last = 0
        for (number, value) in options {
            let (dn, dx) = Self.nibble(number - last), (ln, lx) = Self.nibble(value.count)
            d.append(dn << 4 | ln)
            d.append(dx)
            d.append(lx)
            d.append(value)
            last = number
        }
        if !payload.isEmpty {
            d.append(0xff)
            d.append(payload)
        }
        return d
    }

    private static func nibble(_ x: Int) -> (UInt8, Data) {
        if x < 13 { return (UInt8(x), Data()) }
        if x < 269 { return (13, Data([UInt8(x - 13)])) }
        let v = x - 269
        return (14, Data([UInt8(v >> 8), UInt8(v & 0xff)]))
    }

    static func decode(_ data: Data) -> CoAPMessage? {
        let b = [UInt8](data)
        guard b.count >= 4, b[0] >> 6 == 1 else { return nil }
        let tkl = Int(b[0] & 0x0f)
        guard tkl <= 8, b.count >= 4 + tkl else { return nil }
        var m = CoAPMessage(type: (b[0] >> 4) & 3, code: b[1], messageID: UInt16(b[2]) << 8 | UInt16(b[3]), token: Data(b[4..<4 + tkl]))
        var i = 4 + tkl, number = 0

        func extended(_ v: Int) -> Int? {
            switch v {
            case 13:
                guard i < b.count else { return nil }
                defer { i += 1 }
                return Int(b[i]) + 13
            case 14:
                guard i + 1 < b.count else { return nil }
                defer { i += 2 }
                return (Int(b[i]) << 8 | Int(b[i + 1])) + 269
            case 15: return nil
            default: return v
            }
        }

        while i < b.count {
            if b[i] == 0xff {
                m.payload = Data(b[(i + 1)...])
                break
            }
            let head = b[i]
            i += 1
            guard let delta = extended(Int(head >> 4)), let length = extended(Int(head & 0x0f)), i + length <= b.count else { return nil }
            number += delta
            m.options.append((number, Data(b[i..<i + length])))
            i += length
        }
        return m
    }
}

/// Just enough CoAP-over-UDP for the Philips sync/status/control endpoints:
/// confirmable requests with retransmission, observe subscriptions, ACK/RST handling.
final class CoAPClient: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "homebar.coap")
    private var waiting: [Data: (CoAPMessage) -> Void] = [:]
    private var observers: [Data: (CoAPMessage) -> Void] = [:]
    private var messageID = UInt16.random(in: .min ... .max)

    init(host: String, port: UInt16 = 5683) {
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .udp)
        connection.start(queue: queue)
        receiveNext()
    }

    func close() {
        queue.async { self.observers.removeAll() }
        connection.cancel()
    }

    func request(_ code: UInt8, _ path: String, payload: Data = Data(), confirmable: Bool = true) async throws -> CoAPMessage {
        let token = Self.newToken()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<CoAPMessage, Error>) in
            queue.async {
                let msg = self.message(confirmable ? CoAPMessage.con : CoAPMessage.non, code: code, path: path, token: token, payload: payload)
                var finished = false
                var attempt = 0
                self.waiting[token] = { response in
                    guard !finished else { return }
                    finished = true
                    cont.resume(returning: response)
                }
                func transmit() {
                    guard !finished else { return }
                    guard attempt < 3 else {
                        finished = true
                        self.waiting[token] = nil
                        cont.resume(throwing: CoAPError.timeout)
                        return
                    }
                    attempt += 1
                    self.send(msg)
                    self.queue.asyncAfter(deadline: .now() + 1.2 * Double(attempt), execute: transmit)
                }
                transmit()
            }
        }
    }

    /// Registers an observation; every notification (including the first response) goes to `handler`.
    @discardableResult
    func observe(_ path: String, handler: @escaping (CoAPMessage) -> Void) -> Data {
        let token = Self.newToken()
        queue.async {
            self.observers[token] = handler
            self.send(self.message(CoAPMessage.non, code: 0x01, path: path, token: token, observe: true))
        }
        return token
    }

    /// Later notifications for this token get a RST, which makes the device drop the observer.
    func stopObserving(_ token: Data) {
        queue.async { self.observers[token] = nil }
    }

    // MARK: - Internals (all on `queue`)

    private func receiveNext() {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, let msg = CoAPMessage.decode(data) { self.dispatch(msg) }
            if error == nil {
                self.receiveNext()
            } else if case .ready = self.connection.state {
                self.queue.asyncAfter(deadline: .now() + 0.5) { self.receiveNext() }
            }
        }
    }

    private func dispatch(_ m: CoAPMessage) {
        let handler = m.code == 0 ? nil : (waiting.removeValue(forKey: m.token) ?? observers[m.token])
        if m.type == CoAPMessage.con || (m.type == CoAPMessage.non && handler == nil && m.code != 0) {
            let reset = handler == nil && m.code != 0
            send(CoAPMessage(type: reset ? CoAPMessage.rst : CoAPMessage.ack, code: 0, messageID: m.messageID, token: Data()))
        }
        handler?(m)
    }

    private func send(_ m: CoAPMessage) {
        connection.send(content: m.encode(), completion: .contentProcessed { _ in })
    }

    private func message(_ type: UInt8, code: UInt8, path: String, token: Data, payload: Data = Data(), observe: Bool = false) -> CoAPMessage {
        messageID &+= 1
        var options: [(number: Int, value: Data)] = observe ? [(6, Data())] : []
        options += path.split(separator: "/").map { (11, Data($0.utf8)) }
        return CoAPMessage(type: type, code: code, messageID: messageID, token: token, options: options, payload: payload)
    }

    private static func newToken() -> Data {
        Data((0..<4).map { _ in UInt8.random(in: .min ... .max) })
    }
}
