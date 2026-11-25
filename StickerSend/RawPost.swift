import Foundation
import Network

/// Minimal HTTP POST over a raw TCP connection to OpenStickers' receiver.
/// Using Network.framework directly avoids App Transport Security rules for plain-HTTP LAN addresses
/// and lets us connect straight to a Bonjour endpoint without resolving it first.
final class RawPost {
    struct Reply {
        let ok: Bool
        let added: Int
    }

    enum Failure: LocalizedError {
        case timeout
        case bad(String)

        var errorDescription: String? {
            switch self {
            case .timeout: return "Timed out. Is Receive from iPhone on in OpenStickers?"
            case .bad(let message): return message
            }
        }
    }

    private let connection: NWConnection
    private let payload: Data
    private let queue = DispatchQueue(label: "RawPost")
    private var buffer = Data()
    private var finished = false
    private let completion: (Result<Reply, Error>) -> Void

    static func send(_ body: Data, to endpoint: NWEndpoint, path: String = "/upload",
                     headers: [String: String] = [:],
                     completion: @escaping (Result<Reply, Error>) -> Void) {
        RawPost(body: body, endpoint: endpoint, path: path, headers: headers, completion: completion).start()
    }

    private init(body: Data, endpoint: NWEndpoint, path: String, headers: [String: String],
                 completion: @escaping (Result<Reply, Error>) -> Void) {
        connection = NWConnection(to: endpoint, using: .tcp)
        var head = "POST \(path) HTTP/1.1\r\n"
        head += "Host: openstickers\r\n"
        head += "Content-Type: application/octet-stream\r\n"
        head += "Content-Length: \(body.count)\r\n"
        for (name, value) in headers {
            head += "\(name): \(value)\r\n"
        }
        head += "Connection: close\r\n\r\n"
        var data = Data(head.utf8)
        data.append(body)
        payload = data
        self.completion = completion
    }

    private func start() {
        connection.stateUpdateHandler = { [self] state in
            switch state {
            case .ready:
                write()
            case .failed(let error):
                finish(.failure(error))
            default:
                break
            }
        }
        connection.start(queue: queue)
        // 20 s minimum, more for big files (assumes at least ~200 KB/s over Wi-Fi)
        let timeout = max(20.0, Double(payload.count) / 200_000.0)
        queue.asyncAfter(deadline: .now() + timeout) { [self] in
            finish(.failure(Failure.timeout))
        }
    }

    private func write() {
        connection.send(content: payload, completion: .contentProcessed { [self] error in
            if let error = error {
                finish(.failure(error))
            } else {
                read()
            }
        })
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            if let data = data {
                buffer.append(data)
            }
            if responseComplete() || isComplete {
                finish(parse())
            } else if let error = error {
                finish(.failure(error))
            } else {
                read()
            }
        }
    }

    private func split() -> (head: String, body: Data)? {
        guard let range = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[buffer.startIndex..<range.lowerBound], as: UTF8.self)
        let body = Data(buffer[range.upperBound..<buffer.endIndex])
        return (head, body)
    }

    private func responseComplete() -> Bool {
        guard let parts = split() else { return false }
        let lines = parts.head.components(separatedBy: "\r\n")
        guard let lengthLine = lines.first(where: { $0.lowercased().hasPrefix("content-length:") }),
              let length = Int(lengthLine.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces))
        else { return false }
        return parts.body.count >= length
    }

    private func parse() -> Result<Reply, Error> {
        guard let parts = split() else {
            return .failure(Failure.bad("No reply from the phone"))
        }
        let statusLine = parts.head.components(separatedBy: "\r\n").first ?? ""
        let status = statusLine.components(separatedBy: " ").dropFirst().first ?? ""
        let object = (try? JSONSerialization.jsonObject(with: parts.body)) as? [String: Any]
        if status == "200", let object = object {
            let ok = object["ok"] as? Bool ?? false
            let added = (object["added"] as? NSNumber)?.intValue ?? 0
            return .success(Reply(ok: ok, added: added))
        }
        let message = object?["error"] as? String ?? "Phone replied \(status)"
        return .failure(Failure.bad(message))
    }

    private func finish(_ result: Result<Reply, Error>) {
        guard !finished else { return }
        finished = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        let completion = self.completion
        DispatchQueue.main.async { completion(result) }
    }
}
