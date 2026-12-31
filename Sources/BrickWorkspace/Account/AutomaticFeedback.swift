import Foundation

extension BrickLink {
    /// The seller's feedback, left by itself on received orders once they reach a point in the seller's flow.
    public struct AutomaticFeedback: Hashable, Codable, Sendable {
        public enum Trigger: String, Hashable, Codable, Sendable, CaseIterable {
            /// The order is shipped.
            case shipped
            /// The buyer marked the order received (or it's completed).
            case received
            /// The buyer left feedback.
            case buyerFeedback
        }

        public var trigger: Trigger
        public var rating: Order.Feedback.Rating
        public var comment: String
        /// Orders whose status last changed before this day are left alone, so turning this on doesn't rate the
        /// account's history.
        public var since: Day

        public init(trigger: Trigger, rating: Order.Feedback.Rating = .praise, comment: String, since: Day) {
            self.trigger = trigger
            self.rating = rating
            self.comment = comment
            self.since = since
        }

        /// How long after an order's last status change it's still looked at (BrickLink takes feedback for a while,
        /// and waiting for the buyer's feedback has to end somewhere).
        public static let window = 60
        /// How often an order waiting for the buyer's feedback is checked again.
        public static let recheckInterval: TimeInterval = 6 * 3600
        /// Orders looked at per run, so a backlog doesn't spend the day's API calls at once.
        public static let ordersPerRun = 20

        /// Whether `order` has reached the trigger (the buyer's feedback is checked separately).
        public func applies(to order: Order, today: Day = Day(.now)) -> Bool {
            guard order.kind == .received, let updated = order.lastUpdated, updated >= since,
                  updated >= today.adding(days: -Self.window) else { return false }
            switch trigger {
            case .shipped, .buyerFeedback: return order.status.isShippedOrLater
            case .received: return order.status == .received || order.status == .completed
            }
        }
    }

    /// Which orders automatic feedback is done with, and when it last looked at the others.
    struct AutomaticFeedbackLog: Codable, Sendable {
        var done: Set<String> = []
        var checked: [String: Date] = [:]

        mutating func markDone(_ id: String) {
            done.insert(id)
            checked[id] = nil
        }

        func isDue(_ id: String, now: Date = .now) -> Bool {
            !done.contains(id) && (checked[id].map { now.timeIntervalSince($0) >= AutomaticFeedback.recheckInterval } ?? true)
        }

        static func load(from url: URL) async -> Self {
            await Task.detached(priority: .utility) {
                guard let data = try? Data(contentsOf: url), let log = try? PropertyListDecoder().decode(Self.self, from: data) else { return Self() }
                return log
            }.value
        }

        func save(to url: URL) {
            guard let data = try? PropertyListEncoder().encode(self) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}

extension BrickLinkAccount {
    /// Leaves `automaticFeedback` on the received orders that reached its trigger, in the background (after each
    /// order download and status change). Each order is looked up first: one with the member's feedback (left here,
    /// on another device or on the website) is done. Runs one at a time; stops at the first error but a refusal.
    public func leaveAutomaticFeedback() {
        guard let settings = automaticFeedback, features.contains(.feedback), isSignedIn, feedbackTask == nil else { return }
        let due = orders(kind: .received)
            .filter { settings.applies(to: $0) && feedbackLog.isDue($0.id) }
            .sorted { ($0.lastUpdated ?? $0.date, $0.id) < ($1.lastUpdated ?? $1.date, $1.id) }
            .prefix(BrickLink.AutomaticFeedback.ordersPerRun)
        guard !due.isEmpty else { return }
        feedbackTask = Task {
            defer {
                feedbackTask = nil
                saveFeedbackLog()
            }
            for order in due {
                guard !Task.isCancelled else { return }
                do {
                    let feedback = try await self.feedback(for: order)
                    if feedback.contains(where: \.isMine) {
                        feedbackLog.markDone(order.id)
                    } else if settings.trigger == .buyerFeedback, !feedback.contains(where: { !$0.isMine }) {
                        feedbackLog.checked[order.id] = .now
                    } else {
                        try await leaveFeedback(settings.rating, comment: settings.comment, on: order)
                    }
                } catch BrickLink.AccountError.refused, BrickLink.AccountError.notFound {
                    feedbackLog.markDone(order.id) // BrickLink won't take it: don't ask again
                } catch {
                    return // offline or signed out: the next download tries again
                }
            }
        }
    }

    /// Waits for a running `leaveAutomaticFeedback()`.
    public func finishAutomaticFeedback() async { await feedbackTask?.value }
}
