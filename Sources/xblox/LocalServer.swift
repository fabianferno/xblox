import Foundation
import Network

final class LocalServer {
    private let store: EventStore
    private let haptics: ControllerHaptics
    private var listener: NWListener?
    private weak var controllerManager: ControllerManager?
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    init(store: EventStore, haptics: ControllerHaptics) {
        self.store = store
        self.haptics = haptics
    }

    func setControllerManager(_ manager: ControllerManager) {
        controllerManager = manager
    }

    func start(port: UInt16 = 8765) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        listener.start(queue: .main)
        self.listener = listener
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            guard let self, let data else { connection.cancel(); return }
            let response = self.route(data)
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func route(_ data: Data) -> Data {
        guard let raw = String(data: data, encoding: .utf8), let divider = raw.range(of: "\r\n\r\n") else {
            return http(status: 400, body: ErrorResponse(error: "Malformed HTTP request"))
        }
        let header = String(raw[..<divider.lowerBound])
        let body = Data(raw[divider.upperBound...].utf8)
        let firstLine = header.split(separator: "\r\n").first?.split(separator: " ") ?? []
        guard firstLine.count >= 2 else { return http(status: 400, body: ErrorResponse(error: "Malformed request line")) }
        let method = String(firstLine[0])
        let path = String(firstLine[1]).split(separator: "?").first.map(String.init) ?? "/"

        switch (method, path) {
        case ("GET", "/health"):
            let controller = controllerManager?.currentController
            return http(status: 200, body: HealthResponse(status: "ok", controllerConnected: controller != nil, controllerName: controller?.vendorName, pendingApprovalID: store.newestPendingID()))
        case ("GET", "/v1/events"):
            return http(status: 200, body: store.allEvents())
        case ("POST", "/v1/events"):
            guard let request = try? decoder.decode(EventRequest.self, from: body), !request.source.isEmpty, !request.message.isEmpty else {
                return http(status: 400, body: ErrorResponse(error: "source, type, and message are required"))
            }
            if request.type == .approvalRequired && (request.id?.isEmpty ?? true) {
                return http(status: 400, body: ErrorResponse(error: "approval_required events need an id"))
            }
            let event = store.publish(request)
            haptics.play(event.type, on: controllerManager?.currentController)
            return http(status: 201, body: event)
        case ("POST", "/v1/decisions"):
            guard let request = try? decoder.decode(DecisionRequest.self, from: body) else {
                return http(status: 400, body: ErrorResponse(error: "id and value are required"))
            }
            return http(status: 201, body: store.decide(id: request.id, value: request.value, source: request.source ?? "local-adapter"))
        default:
            if method == "GET", path.hasPrefix("/v1/decisions/") {
                let id = String(path.dropFirst("/v1/decisions/".count))
                guard let decision = store.decision(id: id) else { return http(status: 404, body: ErrorResponse(error: "Decision not found")) }
                return http(status: 200, body: decision)
            }
            return http(status: 404, body: ErrorResponse(error: "Route not found"))
        }
    }

    private func http<T: Encodable>(status: Int, body: T) -> Data {
        let payload = (try? encoder.encode(body)) ?? Data("{\"error\":\"Encoding failure\"}".utf8)
        let header = "HTTP/1.1 \(status) \(reason(for: status))\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
        return Data(header.utf8) + payload
    }

    private func reason(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 400: return "Bad Request"
        case 404: return "Not Found"
        default: return "Internal Server Error"
        }
    }
}
