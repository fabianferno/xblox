import Foundation

enum EventType: String, Codable, CaseIterable {
    case approvalRequired = "approval_required"
    case agentStarted = "agent_started"
    case agentCompleted = "agent_completed"
    case agentFailed = "agent_failed"
}

enum Priority: String, Codable {
    case normal
    case high
}

enum DecisionValue: String, Codable {
    case approved
    case rejected
}

struct AgentEvent: Codable {
    let source: String
    let type: EventType
    let id: String?
    let message: String
    let priority: Priority?
    let createdAt: Date

    init(source: String, type: EventType, id: String?, message: String, priority: Priority? = nil, createdAt: Date = Date()) {
        self.source = source
        self.type = type
        self.id = id
        self.message = message
        self.priority = priority
        self.createdAt = createdAt
    }
}

struct EventRequest: Codable {
    let source: String
    let type: EventType
    let id: String?
    let message: String
    let priority: Priority?
}

struct ApprovalDecision: Codable {
    let id: String
    let value: DecisionValue
    let source: String
    let decidedAt: Date
}

struct DecisionRequest: Codable {
    let id: String
    let value: DecisionValue
    let source: String?
}

struct HealthResponse: Codable {
    let status: String
    let controllerConnected: Bool
    let controllerName: String?
    let pendingApprovalID: String?
}

struct ErrorResponse: Codable {
    let error: String
}
