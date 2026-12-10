import Foundation
import Library

extension QueueEntry {
    /// Тот же элемент (то же место в очереди) со свежими данными трека библиотеки: обложка, название, альбом.
    /// Поток и трек, которого нет в `fresh`, остаются как были.
    func refreshed(with fresh: [String: LibraryTrack]) -> QueueEntry {
        guard case .track(let old) = content, let new = fresh[old.id], new != old else { return self }
        return QueueEntry(.track(new), slot: slot)
    }
}
