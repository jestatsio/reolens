import Foundation
import Network
import Testing

/// A made-up camera on 127.0.0.1. `answer` gets each request as text. An empty
/// answer is silence, and `nil` closes the connection.
@MainActor
func localCamera(answer: @escaping @Sendable (String) -> String?) async throws -> (NWListener, UInt16) {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    let listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { connection in
        connection.start(queue: .main)
        reply(on: connection, answer)
    }
    let ready = AsyncStream<UInt16?> { continuation in
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready: continuation.yield(listener?.port?.rawValue)
            case .failed, .cancelled: continuation.finish()
            default: break
            }
        }
    }
    listener.start(queue: .main)
    for await port in ready { return (listener, try #require(port)) }
    throw CancellationError()
}

private func reply(on connection: NWConnection, _ answer: @escaping @Sendable (String) -> String?) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
        guard let data, !isComplete, error == nil else { return connection.cancel() }
        guard let text = answer(String(decoding: data, as: UTF8.self)) else { return connection.cancel() }
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
        reply(on: connection, answer)
    }
}
