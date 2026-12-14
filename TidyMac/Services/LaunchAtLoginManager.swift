import AppKit
import Foundation
import ServiceManagement

/// Manages "Launch at Login" via `SMAppService.mainApp` and Dock icon visibility via `NSApplication.ActivationPolicy`.
@MainActor
final class LaunchAtLoginManager: ObservableObject {
    @Published private(set) var launchAtLoginEnabled: Bool = false
    @Published private(set) var statusMessage: String?

    init() {
        refreshStatus()
    }

    func refreshStatus() {
        let status = SMAppService.mainApp.status
        switch status {
        case .enabled:
            launchAtLoginEnabled = true
            statusMessage = "Enabled"
        case .requiresApproval:
            launchAtLoginEnabled = false
            statusMessage = "Requires approval in System Settings > Login Items"
        case .notRegistered:
            launchAtLoginEnabled = false
            statusMessage = nil
        case .notFound:
            launchAtLoginEnabled = false
            statusMessage = "Move AgentTidy to /Applications to enable Launch at Login"
        @unknown default:
            launchAtLoginEnabled = false
            statusMessage = nil
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshStatus()
        } catch {
            refreshStatus()
            statusMessage = "Could not update Login Item: \(error.localizedDescription)"
        }
    }

    /// Toggles Dock icon visibility dynamically at runtime.
    static func applyDockIconVisibility(showInDock: Bool) {
        let desiredPolicy: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
        if NSApp.activationPolicy() != desiredPolicy {
            NSApp.setActivationPolicy(desiredPolicy)
        }
    }
}
