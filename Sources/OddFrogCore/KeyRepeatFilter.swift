/// Runs a launcher shortcut once per press. An action can leave the launcher open with another row selected,
/// so a key held a little too long would otherwise delete or paste that row too.
public struct KeyRepeatFilter: Sendable {
    private static let returnKeys: Set<UInt16> = [36, 76]
    private var handled: UInt16?

    public init() {}

    /// A shortcut ran on this key; ignore the key until it is pressed again.
    public mutating func ran(_ key: UInt16) { handled = key }

    public mutating func ignores(_ key: UInt16, isRepeat: Bool) -> Bool {
        guard isRepeat else {
            handled = nil
            return false
        }
        return key == handled || Self.returnKeys.contains(key)
    }
}
