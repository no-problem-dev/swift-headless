import Foundation

/// One callable operation of a store: a name, a JSON Schema for its `args`, and the work.
public struct InspectionOperation: Sendable {
    public let name: String
    /// JSON Schema of `args`. Published by `ls`; not enforced (decoding is the check).
    public let input: JSONValue
    public let perform: @MainActor @Sendable (JSONValue) async throws -> Void

    /// Raw form: receives `args` as JSON (`{}` when the request omits it).
    public init(
        name: String,
        input: JSONValue,
        perform: @escaping @MainActor @Sendable (JSONValue) async throws -> Void
    ) {
        self.name = name
        self.input = input
        self.perform = perform
    }

    /// Decodes `args` into `Args` before calling `perform`. A decoding failure is `bad_args`.
    public init<Args: Decodable>(
        _ name: String,
        args: Args.Type,
        input: JSONValue,
        perform: @escaping @MainActor @Sendable (Args) async throws -> Void
    ) {
        self.init(name: name, input: input) { json in
            let decoded: Args
            do {
                decoded = try json.decode(Args.self)
            } catch {
                throw InspectionError.badArgs(Self.describe(error))
            }
            try await perform(decoded)
        }
    }

    /// An operation without arguments. Its schema is an empty object.
    public init(
        _ name: String,
        perform: @escaping @MainActor @Sendable () async throws -> Void
    ) {
        self.init(name: name, input: JSONSchema.object([:])) { _ in
            try await perform()
        }
    }

    private static func describe(_ error: any Error) -> String {
        switch error as? DecodingError {
        case .keyNotFound(let key, _)?:
            return "missing \(key.stringValue)"
        case .typeMismatch(_, let context)?, .valueNotFound(_, let context)?, .dataCorrupted(let context)?:
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
        default:
            return String(describing: error)
        }
    }
}

/// Builds the small subset of JSON Schema the protocol needs.
public enum JSONSchema {
    public static let string: JSONValue = ["type": "string"]
    public static let integer: JSONValue = ["type": "integer"]
    public static let number: JSONValue = ["type": "number"]
    public static let boolean: JSONValue = ["type": "boolean"]

    public static func array(_ items: JSONValue) -> JSONValue {
        ["type": "array", "items": items]
    }

    /// An object schema. `required` is omitted from the output when empty.
    public static func object(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "object", "properties": .object(properties)]
        if !required.isEmpty {
            schema["required"] = .array(required.map(JSONValue.string))
        }
        return .object(schema)
    }
}
