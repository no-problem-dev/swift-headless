/// A store the inspector can read and drive.
///
/// Conform with an adapter over the store's public API: `inspectState()` returns what the
/// screen shows (public properties as they are, no recomputation), and each operation calls
/// one public method.
@MainActor
public protocol InspectableStore: AnyObject {
    /// Lowercase name used in requests (`home`, `rewards`, ...).
    var inspectionName: String { get }
    /// Everything the screen shows, as JSON.
    func inspectState() -> JSONValue
    /// What a client may call on this store.
    var operations: [InspectionOperation] { get }
}
