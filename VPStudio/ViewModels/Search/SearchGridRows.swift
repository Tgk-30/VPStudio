/// A stable snapshot of the current result order without the separate
/// spotlight or comparison cards. Never copy or filter the media array.
struct SearchGridRows: RandomAccessCollection {
    private let results: [MediaPreview]
    private let offsets: Offsets

    enum Offsets {
        case all
        case one(Int)
        case pair(Int, Int)
        case remaining([Int])

        init(omitting offsets: Set<Int>, from indices: Range<Int>) {
            let omitted = offsets.filter { indices.contains($0) }
            guard let first = omitted.first else { self = .all; return }
            guard omitted.count > 1 else { self = .one(first); return }
            if omitted.count == 2, let other = omitted.first(where: { $0 != first }) {
                self = .pair(Swift.min(first, other), Swift.max(first, other))
            } else { self = .remaining(indices.filter { !omitted.contains($0) }) }
        }
    }

    init(_ results: [MediaPreview], omitting offset: Int?) {
        self.results = results
        if let offset, results.indices.contains(offset) { offsets = .one(offset) }
        else { offsets = .all }
    }

    init(_ results: [MediaPreview], offsets: Offsets) {
        self.results = results
        self.offsets = offsets
    }

    var startIndex: Int { 0 }
    var endIndex: Int {
        switch offsets {
        case .all: results.count
        case .one: results.count - 1
        case .pair: results.count - 2
        case .remaining(let indices): indices.count
        }
    }

    subscript(position: Int) -> MediaPreview {
        precondition(indices.contains(position), "Search grid index is out of bounds")
        switch offsets {
        case .all: return results[position]
        case .one(let offset): return results[position >= offset ? position + 1 : position]
        case .pair(let first, let second):
            let afterFirst = position >= first ? position + 1 : position
            return results[afterFirst >= second ? afterFirst + 1 : afterFirst]
        case .remaining(let indices): return results[indices[position]]
        }
    }
}
