import Foundation

/// Serves the headless protocol (NDJSON: one request line in, one response line out).
///
/// Requests: `ls`, `get` (store), `do` (store, op, args), `quit`. Every response echoes the
/// request `id`. `do` awaits the operation, then answers with the store's state afterwards.
@MainActor
public final class HeadlessHost {
    public nonisolated static let protocolVersion = 1
    /// Printed once before any response.
    public nonisolated static let readyLine = #"{"ready":true,"protocol":1}"#

    /// The response to one request line.
    public struct Reply: Sendable, Equatable {
        /// One JSON line, without the trailing newline.
        public let line: String
        /// The request was `quit`: stop reading after writing `line`.
        public let isQuit: Bool
    }

    private let stores: @MainActor () -> [any HeadlessStore]

    /// - Parameter stores: Read on every request, so the set may change (e.g. after sign-in).
    ///   When two stores share a name, the first one answers `get` and `do`.
    public init(stores: @escaping @MainActor () -> [any HeadlessStore]) {
        self.stores = stores
    }

    /// Handles one request line. Never throws: every failure becomes an error response.
    public func handle(line: String) async -> Reply {
        let request: JSONValue
        do {
            request = try JSONValue(parsing: line)
        } catch {
            return reply(id: .null, failure: .badRequest("not JSON"))
        }
        guard case .object = request else {
            return reply(id: .null, failure: .badRequest("request must be a JSON object"))
        }
        let id = request["id"] ?? .null
        guard let cmd = request["cmd"]?.stringValue else {
            return reply(id: id, failure: .badRequest("missing cmd"))
        }
        do {
            switch cmd {
            case "ls":
                return reply(id: id, result: list())
            case "get":
                let store = try findStore(request)
                return reply(id: id, result: snapshot(of: store))
            case "do":
                let store = try findStore(request)
                try await perform(request, on: store)
                return reply(id: id, result: snapshot(of: store))
            case "quit":
                return Reply(line: success(id: id, result: .object([:])), isQuit: true)
            default:
                throw HeadlessError.badRequest("unknown cmd \(cmd)")
            }
        } catch {
            return reply(id: id, failure: error as? HeadlessError ?? .opFailed(Self.describe(error)))
        }
    }

    /// Writes the ready line, then answers each line of `input` until `quit` or the end of input.
    /// Blank lines are skipped without a response.
    ///
    /// Nonisolated so that any sequence can be iterated; each request is still handled, and its
    /// response written, on the main actor, one at a time, in order.
    public nonisolated func run<Lines: AsyncSequence>(
        input: Lines,
        output: @MainActor (String) -> Void
    ) async throws where Lines.Element == String {
        await output(Self.readyLine)
        for try await line in input {
            guard !line.allSatisfy(\.isWhitespace) else { continue }
            let reply = await handle(line: line)
            await output(reply.line)
            if reply.isQuit { return }
        }
    }

    /// `run` over stdin and stdout. Each line is written unbuffered, so the client sees it at once.
    /// Write logs to stderr: stdout carries responses only.
    public nonisolated func runStandardIO() async throws {
        let stdout = FileHandle.standardOutput
        try await run(input: Self.standardInputLines()) { line in
            stdout.write(Data((line + "\n").utf8))
        }
    }

    private nonisolated static func standardInputLines() -> AsyncStream<String> {
        AsyncStream { continuation in
            Thread.detachNewThread {
                while let line = readLine() { continuation.yield(line) }
                continuation.finish()
            }
        }
    }

    // MARK: - Commands

    private func list() -> JSONValue {
        let entries: [JSONValue] = stores().map { store in
            [
                "name": .string(store.headlessName),
                "state": store.headlessState(),
                "operations": .array(store.operations.map { ["name": .string($0.name), "input": $0.input] }),
            ]
        }
        return ["protocol": .number(Double(Self.protocolVersion)), "stores": .array(entries)]
    }

    private func snapshot(of store: any HeadlessStore) -> JSONValue {
        ["name": .string(store.headlessName), "state": store.headlessState()]
    }

    private func findStore(_ request: JSONValue) throws -> any HeadlessStore {
        guard let name = request["store"]?.stringValue else {
            throw HeadlessError.badRequest("missing store")
        }
        guard let store = stores().first(where: { $0.headlessName == name }) else {
            throw HeadlessError.unknownStore("no store named \(name)")
        }
        return store
    }

    private func perform(_ request: JSONValue, on store: any HeadlessStore) async throws {
        guard let name = request["op"]?.stringValue else {
            throw HeadlessError.badRequest("missing op")
        }
        guard let operation = store.operations.first(where: { $0.name == name }) else {
            throw HeadlessError.unknownOp("\(store.headlessName) has no op \(name)")
        }
        let args = request["args"] ?? .object([:])
        guard case .object = args else {
            throw HeadlessError.badArgs("args must be a JSON object")
        }
        try await operation.perform(args)
    }

    // MARK: - Encoding

    private func reply(id: JSONValue, result: JSONValue) -> Reply {
        Reply(line: success(id: id, result: result), isQuit: false)
    }

    private func reply(id: JSONValue, failure: HeadlessError) -> Reply {
        let body: JSONValue = [
            "id": id,
            "ok": false,
            "error": ["code": .string(failure.code.rawValue), "message": .string(failure.message)],
        ]
        return Reply(line: body.serialized(), isQuit: false)
    }

    private func success(id: JSONValue, result: JSONValue) -> String {
        JSONValue.object(["id": id, "ok": true, "result": result]).serialized()
    }

    private static func describe(_ error: any Error) -> String {
        (error as? any LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
