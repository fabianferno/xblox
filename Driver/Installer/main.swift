import Foundation
import SystemExtensions

// Installs (or removes) the XbloxGamepad driver extension. A dext can only be
// submitted to the system by an application that embeds it, which is the only
// reason this program exists.
//
// Usage: XbloxDriverInstaller [install|uninstall]

final class Installer: NSObject, OSSystemExtensionRequestDelegate {
    private let identifier = "com.fabianferno.xblox.XbloxGamepad"

    func run(uninstall: Bool) {
        let request: OSSystemExtensionRequest = uninstall
            ? .deactivationRequest(forExtensionWithIdentifier: identifier, queue: .main)
            : .activationRequest(forExtensionWithIdentifier: identifier, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
        print("Submitted \(uninstall ? "deactivation" : "activation") request for \(identifier)…")
        RunLoop.main.run()
    }

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension replacement: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        print("Replacing version \(existing.bundleShortVersion) with \(replacement.bundleShortVersion)")
        return .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        print("Waiting for approval in System Settings > General > Login Items & Extensions.")
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        switch result {
        case .completed:
            print("Done. Replug the controller, then check: xblox /health -> rumbleAvailable")
        case .willCompleteAfterReboot:
            print("Done, but a reboot is required before it takes effect.")
        @unknown default:
            print("Finished with result \(result.rawValue)")
        }
        exit(0)
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        let nsError = error as NSError
        print("FAILED: \(nsError.domain) code=\(nsError.code) — \(nsError.localizedDescription)")
        // The two failures worth naming, because they are the expected ones.
        if nsError.domain == OSSystemExtensionErrorDomain {
            switch OSSystemExtensionError.Code(rawValue: nsError.code) {
            case .validationFailed:
                print("""

                The extension's entitlements are not authorised. DriverKit
                entitlements cannot be self-signed — the signing identity's
                provisioning profile has to carry them, which means requesting
                the DriverKit capability from Apple first:
                https://developer.apple.com/system-extensions/
                """)
            case .authorizationRequired:
                print("\nApprove it in System Settings > General > Login Items & Extensions.")
            default:
                break
            }
        }
        exit(1)
    }
}

// Unbuffered, so progress is visible even if the process is interrupted.
setvbuf(stdout, nil, _IONBF, 0)

let uninstall = CommandLine.arguments.contains("uninstall")
Installer().run(uninstall: uninstall)
