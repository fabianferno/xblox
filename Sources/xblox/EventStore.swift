import Foundation

final class EventStore {
    private let lock = NSLock()
    private var events: [AgentEvent] = []
    private var decisions: [String: ApprovalDecision] = [:]
    private var pendingIDs: [String] = []

    func publish(_ request: EventRequest) -> AgentEvent {
        let event = AgentEvent(source: request.source, type: request.type, id: request.id, message: request.message, priority: request.priority)
        lock.lock()
        events.append(event)
        if request.type == .approvalRequired, let id = request.id, !id.isEmpty {
            pendingIDs.removeAll { $0 == id }
            pendingIDs.append(id)
        }
        lock.unlock()
        return event
    }

    func allEvents() -> [AgentEvent] {
        lock.lock(); defer { lock.unlock() }
        return events
    }

    func newestPendingID() -> String? {
        lock.lock(); defer { lock.unlock() }
        return pendingIDs.last
    }

    @discardableResult
    func decide(id: String, value: DecisionValue, source: String) -> ApprovalDecision {
        let decision = ApprovalDecision(id: id, value: value, source: source, decidedAt: Date())
        lock.lock()
        decisions[id] = decision
        pendingIDs.removeAll { $0 == id }
        lock.unlock()
        return decision
    }

    func decision(id: String) -> ApprovalDecision? {
        lock.lock(); defer { lock.unlock() }
        return decisions[id]
    }
}
