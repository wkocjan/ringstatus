import Observation
import ServiceManagement

/// Starts the app when the user logs in, through the system Login Items list.
@MainActor
@Observable
final class LoginItem {
    static let shared = LoginItem()
    private(set) var isEnabled = SMAppService.mainApp.status == .enabled

    func set(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            // The switch reflects the real state below; System Settings › Login Items has the details.
        }
        isEnabled = SMAppService.mainApp.status == .enabled
    }
}
