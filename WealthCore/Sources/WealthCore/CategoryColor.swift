/// The chart colour of a user category: one of the seven series of the palette (docs/design/IDENTITY.md). It comes
/// from the category id alone, so it follows the category, not its rank, and is the same on every device without the
/// backend storing it. With more than seven categories two of them share a colour: the name is always beside it.
public enum CategoryColor {
    /// `CerneSeries1` … `CerneSeries7`.
    public static let count = 7

    /// 1 to `count`: FNV-1a (32 bits) of the id's UTF-8. Never change it: every category would be repainted.
    public static func slot(of id: String) -> Int {
        let hash = id.utf8.reduce(0x811C_9DC5 as UInt32) { ($0 ^ UInt32($1)) &* 0x0100_0193 }
        return Int(hash % UInt32(count)) + 1
    }

    /// An id for a new category whose colour is among the least used by `others`, the categories it is charted with.
    /// - Parameter make: gives a new unique id at each call. Asked again until the colour fits, 200 times at most.
    public static func newID(besides others: [String], make: () -> String) -> String {
        var uses = Array(repeating: 0, count: count)
        for id in others { uses[slot(of: id) - 1] += 1 }
        let least = uses.min() ?? 0
        var id = make()
        for _ in 0..<200 where uses[slot(of: id) - 1] != least { id = make() }
        return id
    }
}
