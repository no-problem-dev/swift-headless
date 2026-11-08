/// A store the headless host can read and drive.
///
/// Conform with an adapter over the store's public API: `headlessState()` returns what the
/// screen shows (public properties as they are, no recomputation), and each operation calls
/// one public method.
@MainActor
public protocol HeadlessStore: AnyObject {
    /// Lowercase name used in requests (`home`, `rewards`, ...).
    var headlessName: String { get }
    /// Everything the screen shows, as JSON.
    func headlessState() -> JSONValue
    /// What a client may call on this store.
    var operations: [HeadlessOperation] { get }
}
