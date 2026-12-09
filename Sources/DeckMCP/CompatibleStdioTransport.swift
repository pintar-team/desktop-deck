import Darwin
import Foundation
import Logging
import MCP

/// Bridges experimental capability values that the pinned SDK cannot decode.
actor CompatibleStdioTransport: Transport {
    private let stdio = StdioTransport()
    private var messages = AsyncThrowingStream<Data, Error> { $0.finish() }
    private let idleTimeout: Duration
    private var lastActivity = ContinuousClock.now
    private var activeCalls = 0
    private var lifetime: Task<Void, Never>?

    nonisolated var logger: Logger { stdio.logger }

    init(idleTimeout: Duration) {
        self.idleTimeout = idleTimeout
    }

    func connect() async throws {
        try await stdio.connect()
        let reader = Reader(await stdio.receive())
        messages = AsyncThrowingStream(unfolding: { [weak self] in
            guard let message = try await reader.next() else { return nil }
            await self?.markActivity()
            return message
        })
        markActivity()
        lifetime = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
                guard await self?.checkLifetime() == true else { return }
            }
        }
    }

    func disconnect() async {
        lifetime?.cancel()
        lifetime = nil
        await stdio.disconnect()
    }
    func send(_ data: Data) async throws {
        try await stdio.send(data)
        markActivity()
    }
    func receive() -> AsyncThrowingStream<Data, Error> { messages }

    func duringToolCall<T: Sendable>(_ operation: @Sendable () async -> T) async -> T {
        activeCalls += 1
        defer { activeCalls -= 1; markActivity() }
        return await operation()
    }

    private func markActivity() { lastActivity = .now }

    private func checkLifetime() async -> Bool {
        // Darwin reports a closed pipe or socket while polling its write end.
        var output = pollfd(fd: STDOUT_FILENO, events: Int16(POLLOUT), revents: 0)
        let closed = poll(&output, 1, 0) > 0 && output.revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0
        let idle = activeCalls == 0 && lastActivity.duration(to: .now) >= idleTimeout
        guard closed || idle else { return true }
        await disconnect()
        return false
    }

    private actor Reader {
        private var iterator: AsyncThrowingStream<Data, Error>.Iterator

        init(_ stream: AsyncThrowingStream<Data, Error>) {
            iterator = stream.makeAsyncIterator()
        }

        func next() async throws -> Data? {
            // The SDK consumes this stream serially. Keep one iterator and pull
            // each message on demand, without adding a second buffer.
            var cursor = iterator
            let message = try await cursor.next(isolation: self)
            iterator = cursor
            return message.map(Self.normalizeInitialize)
        }

        private static func normalizeInitialize(_ data: Data) -> Data {
            guard var request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  request["method"] as? String == "initialize",
                  var params = request["params"] as? [String: Any],
                  var capabilities = params["capabilities"] as? [String: Any],
                  let experimental = capabilities["experimental"] as? [String: Any]
            else { return data }

            // Desktop Deck does not negotiate experimental extensions. Pass
            // through entries the SDK understands and leave all other fields intact.
            let supported = experimental.compactMapValues { $0 as? String }
            guard supported.count != experimental.count else { return data }
            capabilities["experimental"] = supported
            params["capabilities"] = capabilities
            request["params"] = params
            return (try? JSONSerialization.data(withJSONObject: request)) ?? data
        }
    }
}
