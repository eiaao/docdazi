import AppKit

/// Pictures of formulas and diagrams, by what they show. The latest are kept, and an older one as long as a
/// document still shows it: one that is on a page and dropped would be drawn again, and the page with it,
/// which dropped another, without end.
final class PictureCache<Value> {
    private struct Older {
        weak var picture: NSImage?
        let value: (NSImage) -> Value
    }

    private let limit: Int
    private var latest: [String: Value] = [:]
    private var pictures: [(key: String, picture: NSImage, value: (NSImage) -> Value)] = []
    private var older: [String: Older] = [:]

    init(limit: Int) { self.limit = limit }

    subscript(key: String) -> Value? { latest[key] ?? older[key].flatMap { older in older.picture.map(older.value) } }

    /// `value` makes the same again from the picture alone.
    func keep(_ picture: NSImage, for key: String, value: @escaping (NSImage) -> Value) {
        latest[key] = value(picture)
        pictures.append((key, picture, value))
    }

    /// What could not be drawn is a few words, and trying again would not help.
    func keepFailure(_ value: Value, for key: String) { latest[key] = value }

    /// Lets go of the oldest beyond the limit. Called when no picture is on its way to a page.
    func trim() {
        for (key, picture, value) in pictures.dropLast(limit) {
            latest[key] = nil
            older[key] = Older(picture: picture, value: value)
        }
        pictures = pictures.suffix(limit)
        older = older.filter { $0.value.picture != nil }
    }
}
