import Foundation
import Observation
import Testing
@testable import StoreInspector

// MARK: - A fake store, shaped like an app store plus its adapter

struct Boom: Error, LocalizedError {
    var errorDescription: String? { "server said no" }
}

@MainActor
@Observable
final class CounterStore {
    private(set) var count = 0
    private(set) var label: String?
    private(set) var history: [Int] = []

    func increment() { count += 1 }

    /// Suspends before changing state, like a network call.
    func add(_ amount: Int) async {
        try? await Task.sleep(for: .milliseconds(20))
        count += amount
        history.append(amount)
    }

    func rename(_ label: String?) { self.label = label }

    func fail() async throws { throw Boom() }
}

extension CounterStore: InspectableStore {
    var inspectionName: String { "counter" }

    func inspectState() -> JSONValue {
        ["count": .number(Double(count)), "label": label.map(JSONValue.string) ?? .null, "history": try! JSONValue(encoding: history)]
    }

    struct AddArgs: Decodable { let amount: Int }
    struct RenameArgs: Decodable { let label: String? }

    var operations: [InspectionOperation] {
        [
            InspectionOperation("increment") { self.increment() },
            InspectionOperation(
                "add", args: AddArgs.self,
                input: JSONSchema.object(["amount": JSONSchema.integer], required: ["amount"])
            ) { await self.add($0.amount) },
            InspectionOperation(
                "rename", args: RenameArgs.self,
                input: JSONSchema.object(["label": JSONSchema.string])
            ) { self.rename($0.label) },
            InspectionOperation("fail") { try await self.fail() },
            InspectionOperation(name: "reject", input: JSONSchema.object([:])) { _ in
                throw InspectionError.badArgs("no such thing")
            },
        ]
    }
}

@MainActor
final class EmptyStore: InspectableStore {
    let inspectionName = "empty"
    func inspectState() -> JSONValue { [:] }
    var operations: [InspectionOperation] { [] }
}

@MainActor
func makeInspector(_ stores: [any InspectableStore]) -> Inspector {
    Inspector(stores: { stores })
}

@MainActor
func send(_ inspector: Inspector, _ line: String) async throws -> JSONValue {
    try JSONValue(parsing: await inspector.handle(line: line).line)
}

// MARK: - Commands

@MainActor
@Suite struct CommandTests {
    @Test func lsListsStoresWithStateAndOperations() async throws {
        let inspector = makeInspector([CounterStore(), EmptyStore()])
        let reply = await inspector.handle(line: #"{"id":1,"cmd":"ls"}"#)
        #expect(reply.line == #"{"id":1,"ok":true,"result":{"protocol":1,"stores":[{"name":"counter","operations":[{"input":{"properties":{},"type":"object"},"name":"increment"},{"input":{"properties":{"amount":{"type":"integer"}},"required":["amount"],"type":"object"},"name":"add"},{"input":{"properties":{"label":{"type":"string"}},"type":"object"},"name":"rename"},{"input":{"properties":{},"type":"object"},"name":"fail"},{"input":{"properties":{},"type":"object"},"name":"reject"}],"state":{"count":0,"history":[],"label":null}},{"name":"empty","operations":[],"state":{}}]}}"#)
        #expect(!reply.isQuit)
    }

    @Test func getReturnsNameAndState() async throws {
        let store = CounterStore()
        store.increment()
        let reply = await makeInspector([store]).handle(line: #"{"id":2,"cmd":"get","store":"counter"}"#)
        #expect(reply.line == #"{"id":2,"ok":true,"result":{"name":"counter","state":{"count":1,"history":[],"label":null}}}"#)
    }

    @Test func doAwaitsAsyncOperationThenReturnsStateAfter() async throws {
        let store = CounterStore()
        let response = try await send(makeInspector([store]), #"{"id":3,"cmd":"do","store":"counter","op":"add","args":{"amount":5}}"#)
        #expect(response["ok"] == true)
        #expect(response["result"]?["name"] == "counter")
        #expect(response["result"]?["state"]?["count"] == 5)
        #expect(response["result"]?["state"]?["history"] == [5])
        #expect(store.count == 5)
    }

    @Test func doWithoutArgsUsesEmptyObject() async throws {
        let store = CounterStore()
        let response = try await send(makeInspector([store]), #"{"id":4,"cmd":"do","store":"counter","op":"increment"}"#)
        #expect(response["result"]?["state"]?["count"] == 1)
    }

    @Test func doAcceptsOptionalFieldsAbsent() async throws {
        let response = try await send(makeInspector([CounterStore()]), #"{"id":5,"cmd":"do","store":"counter","op":"rename","args":{}}"#)
        #expect(response["ok"] == true)
        #expect(response["result"]?["state"]?["label"] == .null)
    }

    @Test func quitRepliesAndStops() async throws {
        let reply = await makeInspector([]).handle(line: #"{"id":6,"cmd":"quit"}"#)
        #expect(reply.line == #"{"id":6,"ok":true,"result":{}}"#)
        #expect(reply.isQuit)
    }

    @Test func storeSetIsReadOnEveryRequest() async throws {
        final class Registry { var stores: [any InspectableStore] = [] }
        let registry = Registry()
        let inspector = Inspector(stores: { registry.stores })
        #expect(try await send(inspector, #"{"id":1,"cmd":"get","store":"empty"}"#)["ok"] == false)
        registry.stores = [EmptyStore()]
        #expect(try await send(inspector, #"{"id":2,"cmd":"get","store":"empty"}"#)["ok"] == true)
    }

    @Test func idIsEchoedVerbatim() async throws {
        let inspector = makeInspector([])
        #expect(try await send(inspector, #"{"id":"abc","cmd":"ls"}"#)["id"] == "abc")
        #expect(try await send(inspector, #"{"cmd":"ls"}"#)["id"] == .null)
    }
}

// MARK: - Error codes

@MainActor
@Suite struct ErrorTests {
    func expectError(_ line: String, _ code: InspectionError.Code, id: JSONValue = 9) async throws -> String {
        let response = try await send(makeInspector([CounterStore()]), line)
        #expect(response["ok"] == false)
        #expect(response["id"] == id)
        #expect(response["result"] == nil)
        #expect(response["error"]?["code"]?.stringValue == code.rawValue)
        return try #require(response["error"]?["message"]?.stringValue)
    }

    @Test func badRequestForInvalidJSON() async throws {
        _ = try await expectError("not json", .badRequest, id: .null)
        _ = try await expectError("[1,2]", .badRequest, id: .null)
    }

    @Test func badRequestForMissingOrUnknownCmd() async throws {
        _ = try await expectError(#"{"id":9}"#, .badRequest)
        _ = try await expectError(#"{"id":9,"cmd":"dance"}"#, .badRequest)
    }

    @Test func badRequestForMissingStoreOrOp() async throws {
        _ = try await expectError(#"{"id":9,"cmd":"get"}"#, .badRequest)
        _ = try await expectError(#"{"id":9,"cmd":"do","store":"counter"}"#, .badRequest)
    }

    @Test func unknownStore() async throws {
        _ = try await expectError(#"{"id":9,"cmd":"get","store":"nope"}"#, .unknownStore)
        _ = try await expectError(#"{"id":9,"cmd":"do","store":"nope","op":"add"}"#, .unknownStore)
    }

    @Test func unknownOp() async throws {
        _ = try await expectError(#"{"id":9,"cmd":"do","store":"counter","op":"nope"}"#, .unknownOp)
    }

    @Test func badArgsWhenDecodingFails() async throws {
        let missing = try await expectError(#"{"id":9,"cmd":"do","store":"counter","op":"add","args":{}}"#, .badArgs)
        #expect(missing.contains("amount"))
        _ = try await expectError(#"{"id":9,"cmd":"do","store":"counter","op":"add","args":{"amount":"x"}}"#, .badArgs)
        _ = try await expectError(#"{"id":9,"cmd":"do","store":"counter","op":"add","args":[1]}"#, .badArgs)
    }

    @Test func badArgsThrownByOperation() async throws {
        let message = try await expectError(#"{"id":9,"cmd":"do","store":"counter","op":"reject"}"#, .badArgs)
        #expect(message == "no such thing")
    }

    @Test func opFailedForOtherErrors() async throws {
        let message = try await expectError(#"{"id":9,"cmd":"do","store":"counter","op":"fail"}"#, .opFailed)
        #expect(message == "server said no")
    }

    @Test func errorLineIsSortedAndCompact() async throws {
        let reply = await makeInspector([]).handle(line: #"{"id":9,"cmd":"get","store":"x"}"#)
        #expect(reply.line == #"{"error":{"code":"unknown_store","message":"no store named x"},"id":9,"ok":false}"#)
    }
}

// MARK: - The loop

@MainActor
@Suite struct RunTests {
    func lines(_ values: [String]) -> AsyncStream<String> {
        AsyncStream { continuation in
            values.forEach { continuation.yield($0) }
            continuation.finish()
        }
    }

    @Test func readyFirstThenOneResponsePerRequestUntilQuit() async throws {
        var output: [String] = []
        let store = CounterStore()
        try await makeInspector([store]).run(
            input: lines([
                #"{"id":1,"cmd":"do","store":"counter","op":"add","args":{"amount":2}}"#,
                "",
                #"{"id":2,"cmd":"quit"}"#,
                #"{"id":3,"cmd":"do","store":"counter","op":"increment"}"#,
            ]),
            output: { output.append($0) }
        )
        #expect(output.count == 3)
        #expect(output[0] == #"{"ready":true,"protocol":1}"#)
        #expect(try JSONValue(parsing: output[1])["result"]?["state"]?["count"] == 2)
        #expect(try JSONValue(parsing: output[2])["id"] == 2)
        #expect(store.count == 2)
    }

    @Test func stopsAtEndOfInput() async throws {
        var output: [String] = []
        try await makeInspector([]).run(input: lines([#"{"id":1,"cmd":"ls"}"#]), output: { output.append($0) })
        #expect(output == [Inspector.readyLine, #"{"id":1,"ok":true,"result":{"protocol":1,"stores":[]}}"#])
    }

    @Test func requestsAreHandledInOrder() async throws {
        var output: [String] = []
        let requests = (1...5).map { #"{"id":\#($0),"cmd":"do","store":"counter","op":"add","args":{"amount":\#($0)}}"# }
        try await makeInspector([CounterStore()]).run(input: lines(requests), output: { output.append($0) })
        let ids = try output.dropFirst().map { try JSONValue(parsing: $0)["id"]?.intValue }
        #expect(ids == [1, 2, 3, 4, 5])
        #expect(try JSONValue(parsing: output.last!)["result"]?["state"]?["history"] == [1, 2, 3, 4, 5])
    }
}

// MARK: - Determinism and JSONValue

@Suite struct JSONValueTests {
    @Test func sameStateSameBytes() async throws {
        let line = #"{"id":1,"cmd":"get","store":"counter"}"#
        let first = await makeInspector([CounterStore()]).handle(line: line).line
        let second = await makeInspector([CounterStore()]).handle(line: line).line
        #expect(first == second)
    }

    @Test func keysAreSortedAtEveryDepth() {
        let value: JSONValue = ["b": ["z": 1, "a": 2], "a": [["y": true, "x": nil]]]
        #expect(value.serialized() == #"{"a":[{"x":null,"y":true}],"b":{"a":2,"z":1}}"#)
    }

    @Test func numbersPrintIntegersWithoutFraction() {
        #expect(JSONValue.array([1, 1.5, -3, 0, .number(.nan)]).serialized() == "[1,1.5,-3,0,null]")
    }

    @Test func stringsAreEscaped() throws {
        let value: JSONValue = .string("a\"b\\c\nd\u{01}あ")
        #expect(value.serialized() == #""a\"b\\c\nd\u0001あ""#)
        #expect(try JSONValue(parsing: value.serialized()) == value)
    }

    @Test func roundTripsThroughCodable() throws {
        let text = #"{"a":[1,"x",true,null,{"b":2.25}],"c":false}"#
        let value = try JSONValue(parsing: text)
        #expect(value.serialized() == text)
        #expect(value["a"]?[1] == "x")
        #expect(value["a"]?[4]?["b"]?.doubleValue == 2.25)
        #expect(value["a"]?[9] == nil)
        #expect(value["c"]?.boolValue == false)
    }

    struct Sample: Codable, Equatable {
        let name: String
        let at: Date
        let tags: [String]
    }

    @Test func bridgesEncodableAndDecodable() throws {
        let sample = Sample(name: "run", at: Date(timeIntervalSince1970: 0), tags: ["a"])
        let value = try JSONValue(encoding: sample)
        #expect(value["at"] == "1970-01-01T00:00:00Z")
        #expect(try value.decode(Sample.self) == sample)
    }
}
