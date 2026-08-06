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
    let controllerReportsHaptics: Bool
    let hapticLocalities: [String]
    let hapticsStatus: String
    let pendingApprovalID: String?
    let rumbleAvailable: Bool
    let rumbleStatus: String
    let alertChannel: String
    let soundStatus: String

    // Swift omits nil optionals by default, which would make the response shape
    // change depending on state. Adapters poll this endpoint, so always emit
    // every key and use null for absent values.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(status, forKey: .status)
        try container.encode(controllerConnected, forKey: .controllerConnected)
        try container.encode(controllerName, forKey: .controllerName)
        try container.encode(controllerReportsHaptics, forKey: .controllerReportsHaptics)
        try container.encode(hapticLocalities, forKey: .hapticLocalities)
        try container.encode(hapticsStatus, forKey: .hapticsStatus)
        try container.encode(pendingApprovalID, forKey: .pendingApprovalID)
        try container.encode(rumbleAvailable, forKey: .rumbleAvailable)
        try container.encode(rumbleStatus, forKey: .rumbleStatus)
        try container.encode(alertChannel, forKey: .alertChannel)
        try container.encode(soundStatus, forKey: .soundStatus)
    }
}

struct SweepResponse: Codable {
    let localities: [String]
    let secondsEach: Double
}

struct ControllerDiagnostic: Codable {
    let vendorName: String?
    let productCategory: String
    let isBound: Bool
    let isExtendedGamepad: Bool
    let reportsHaptics: Bool
    let localities: [String]
    let batteryLevel: Float?
    let lastButtonPressed: String?
}

struct ErrorResponse: Codable {
    let error: String
}
