import TOML

extension TOMLEncoder {
    /// Without sorting, each save would write the keys in a new order.
    static var sorted: TOMLEncoder {
        let encoder = TOMLEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }
}
