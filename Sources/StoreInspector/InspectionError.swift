/// A failure reported to the client as `{"ok":false,"error":{"code","message"}}`.
///
/// Operations may throw it to choose the code (e.g. `.badArgs("no habit with id x")`).
/// Any other error thrown by an operation is reported as `op_failed`.
public struct InspectionError: Error, Sendable, Equatable {
    public enum Code: String, Sendable, CaseIterable {
        case badRequest = "bad_request"
        case unknownStore = "unknown_store"
        case unknownOp = "unknown_op"
        case badArgs = "bad_args"
        case opFailed = "op_failed"
    }

    public let code: Code
    public let message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    public static func badRequest(_ message: String) -> Self { .init(.badRequest, message) }
    public static func unknownStore(_ message: String) -> Self { .init(.unknownStore, message) }
    public static func unknownOp(_ message: String) -> Self { .init(.unknownOp, message) }
    public static func badArgs(_ message: String) -> Self { .init(.badArgs, message) }
    public static func opFailed(_ message: String) -> Self { .init(.opFailed, message) }
}
