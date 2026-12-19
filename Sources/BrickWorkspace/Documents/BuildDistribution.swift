import Foundation

/// Distributes an order into Build inventories and wanted-list working copies, with one undo step per changed
/// inventory. While the preview is open it can also undo the whole distribution in one action.
@MainActor public final class BuildDistribution {
    public let plan: BrickLink.BuildMatchPlan
    private let documents: [InventoryDocument]
    private var revisions: [Int]
    private var applied = false

    public init(order: [BrickLink.Lot], documents: [InventoryDocument]) {
        self.documents = documents
        revisions = documents.map(\.revision)
        plan = BrickLink.BuildMatchPlan(order: order, builds: documents.map { $0.inventory.lots })
    }

    public func apply() throws {
        try validate(undoing: false)
        let changes = Dictionary(grouping: plan.allocations, by: \.buildIndex)
        for (index, document) in documents.enumerated() {
            guard let allocations = changes[index] else { continue }
            document.modify(String(localized: "Distribute Order")) { inventory in
                for allocation in allocations {
                    inventory.lots[allocation.lotIndex].have += allocation.quantity
                }
            }
            revisions[index] = document.revision
        }
        applied = true
    }

    public func undo() throws {
        try validate(undoing: true)
        for index in Set(plan.allocations.map(\.buildIndex)) {
            documents[index].undo()
            revisions[index] = documents[index].revision
        }
        applied = false
    }

    /// No suspension or failable edit after this preflight: a stale preview never changes a subset.
    private func validate(undoing: Bool) throws {
        guard applied == undoing, Set(documents.map(\.id)).count == documents.count else { throw StalePreview() }
        let changed = Set(plan.allocations.map(\.buildIndex))
        for (index, document) in documents.enumerated() {
            switch document.id {
            case .library, .recent, .brickLink(.wantedList): break
            case .brickLink: throw StalePreview()
            }
            guard document.state == .ready, document.purpose == .build,
                  document.revision == revisions[index] else { throw StalePreview() }
            if changed.contains(index) {
                let manager = document.undoManager
                guard manager.isUndoRegistrationEnabled, !undoing || manager.canUndo else { throw StalePreview() }
            }
        }
    }

    private struct StalePreview: LocalizedError {
        var errorDescription: String? {
            String(localized: "A build changed or is no longer available. Review the distribution again.")
        }
    }
}
