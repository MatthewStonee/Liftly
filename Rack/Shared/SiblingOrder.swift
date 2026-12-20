import Foundation
import SwiftData

protocol OrderedSibling: AnyObject {
    var id: UUID { get }
    var orderIndex: Int { get set }
}

extension WorkoutTemplate: OrderedSibling {}
extension PlannedExercise: OrderedSibling {}

/// The persisted order includes items waiting out their Undo window.
enum SiblingOrder {
    static func sorted<Item: OrderedSibling>(_ items: [Item]) -> [Item] {
        items.sorted {
            $0.orderIndex == $1.orderIndex
                ? $0.id.uuidString < $1.id.uuidString
                : $0.orderIndex < $1.orderIndex
        }
    }

    static func normalize<Item: OrderedSibling>(_ items: [Item]) {
        assignIndices(to: sorted(items))
    }

    private static func assignIndices<Item: OrderedSibling>(to items: [Item]) {
        for (index, item) in items.enumerated() where item.orderIndex != index {
            item.orderIndex = index
        }
    }

    /// Reject partial, stale or duplicated moves before entering the save command.
    static func reorder<Item: OrderedSibling>(
        _ items: [Item], orderedIDs: [UUID], in context: ModelContext, using runner: PersistenceCommandRunner
    ) -> Result<Void, PersistenceCommandError> {
        guard isCompleteOrder(orderedIDs, of: items.map(\.id)) else { return .failure(.invalidInput) }
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        return runner.perform(in: context) { _ in
            assignIndices(to: orderedIDs.compactMap { byID[$0] })
        }
    }

    /// The order after moving `sources`, in the order given, to just before `destination`,
    /// or to the end when it's nil. Returns nil when the move no longer fits `ids`, such as
    /// when a sync removed every source or the destination during the drag.
    static func moving<ID: Hashable>(_ sources: [ID], before destination: ID?, in ids: [ID]) -> [ID]? {
        let existing = Set(ids)
        var moved = Set<ID>()
        let moving = sources.filter { existing.contains($0) && moved.insert($0).inserted }
        guard !moving.isEmpty else { return nil }

        var result = ids.filter { !moved.contains($0) }
        var insertion = result.endIndex
        if let destination {
            guard let anchor = ids.firstIndex(of: destination) else { return nil }
            // A destination that is itself moving means before the next item that stays.
            if let next = ids[anchor...].first(where: { !moved.contains($0) }),
               let index = result.firstIndex(of: next) {
                insertion = index
            }
        }
        result.insert(contentsOf: moving, at: insertion)
        return result
    }

    static func isCompleteOrder(_ orderedIDs: [UUID], of existingIDs: [UUID]) -> Bool {
        orderedIDs.count == existingIDs.count
            && Set(orderedIDs).count == existingIDs.count
            && Set(orderedIDs) == Set(existingIDs)
    }
}
