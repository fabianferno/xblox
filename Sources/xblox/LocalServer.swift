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
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                fputs("xblox: listening on http://127.0.0.1:\(port)\n", stderr)
                fputs("xblox: A approves and B rejects the newest pending request.\n", stderr)
            case .failed(let error):
                fputs("xblox: FATAL could not listen on 127.0.0.1:\(port): \(error)\n", stderr)
                fputs("xblox: another xblox is probably already running (check: lsof -nP -iTCP:\(port) -sTCP:LISTEN)\n", stderr)
                exit(1)
            case .cancelled:
                fputs("xblox: listener cancelled\n", stderr)
                exit(1)
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        listener.start(queue: .main)
        self.listener = listener
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: .main)
        receive(on: connection, buffer: Data())
    }

    /// Keeps reading until the headers and the full Content-Length body have
    /// arrived. A single receive() can return a partial request.
    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }

            if error != nil {
                connection.cancel()
                return
            }
            if self.isRequestComplete(buffer) || isComplete {
                let response = self.route(buffer)
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                return
            }
            self.receive(on: connection, buffer: buffer)
        }
    }

    private func isRequestComplete(_ buffer: Data) -> Bool {
        guard let raw = String(data: buffer, encoding: .utf8),
              let divider = raw.range(of: "\r\n\r\n") else { return false }
        let header = String(raw[..<divider.lowerBound])
        let declared = header
            .split(separator: "\r\n")
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
        return Data(raw[divider.upperBound...].utf8).count >= declared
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
            let capability = controllerManager?.hapticsCapability() ?? (reported: false, localities: [])
            return http(status: 200, body: HealthResponse(status: "ok", controllerConnected: controller != nil, controllerName: controller?.vendorName, controllerReportsHaptics: capability.reported, hapticLocalities: capability.localities, hapticsStatus: haptics.lastStatus, pendingApprovalID: store.newestPendingID(), rumbleAvailable: haptics.rumble.isAvailable, rumbleStatus: haptics.rumble.lastStatus, alertChannel: haptics.alertChannel, soundStatus: haptics.sound.lastStatus))
        case ("POST", "/v1/haptics/test"):
            let controller = controllerManager?.currentController
            haptics.playDiagnosticBuzz(on: controller)
            return http(status: 200, body: HealthResponse(status: "buzz sent", controllerConnected: controller != nil, controllerName: controller?.vendorName, controllerReportsHaptics: controller?.haptics != nil, hapticLocalities: [], hapticsStatus: haptics.lastStatus, pendingApprovalID: nil, rumbleAvailable: haptics.rumble.isAvailable, rumbleStatus: haptics.rumble.lastStatus, alertChannel: haptics.alertChannel, soundStatus: haptics.sound.lastStatus))
        case ("POST", "/v1/haptics/sweep"):
            guard let controller = controllerManager?.currentController, let deviceHaptics = controller.haptics else {
                return http(status: 400, body: ErrorResponse(error: "No controller with haptics connected"))
            }
            // Play a 2s buzz on each locality in turn so the user can report
            // which one, if any, they actually feel.
            let localities = Array(deviceHaptics.supportedLocalities)
            for (index, locality) in localities.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(index) * 3.0) { [weak self] in
                    guard let self else { return }
                    fputs("xblox haptics: sweep -> \(locality.rawValue)\n", stderr)
                    self.haptics.playDiagnosticBuzz(on: controller, locality: locality)
                }
            }
            return http(status: 200, body: SweepResponse(localities: localities.map(\.rawValue), secondsEach: 3.0))
        case ("GET", "/v1/controllers"):
            return http(status: 200, body: controllerManager?.diagnostics() ?? [])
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
            if event.type == .approvalRequired, let id = event.id {
                haptics.startRepeatingApproval(id: id, on: controllerManager?.currentController)
            } else {
                haptics.play(event.type, on: controllerManager?.currentController)
            }
            return http(status: 201, body: event)
        case ("POST", "/v1/decisions"):
            guard let request = try? decoder.decode(DecisionRequest.self, from: body) else {
                return http(status: 400, body: ErrorResponse(error: "id and value are required"))
            }
            let decision = store.decide(id: request.id, value: request.value, source: request.source ?? "local-adapter")
            haptics.stopRepeatingApproval(id: request.id)
            return http(status: 201, body: decision)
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
