import Foundation

/// Once a day after a successful load, tells ringstatus.app this install is in use: a random install ID and the macOS version, nothing else.
@MainActor
enum InstallPing {
    private static let idKey = "installID"
    private static let lastDayKey = "installPingDay"
    private static var isSending = false

    static func sendIfDue() {
        guard !isSending, TestHooks.fixture == nil,
              let url = (Bundle.main.object(forInfoDictionaryKey: "RingStatusPingURL") as? String).flatMap(URL.init(string:))
        else { return }
        let defaults = UserDefaults.standard
        // A UTC day, like the one the Worker stores.
        let today = Date.now.formatted(.iso8601.year().month().day())
        guard defaults.string(forKey: lastDayKey) != today else { return }

        let id = defaults.string(forKey: idKey) ?? UUID().uuidString.lowercased()
        defaults.set(id, forKey: idKey)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["id": id, "os": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"])

        isSending = true
        Task {
            defer { isSending = false }
            guard let (_, response) = try? await URLSession.shared.data(for: request),
                  let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status)
            else { return }
            UserDefaults.standard.set(today, forKey: lastDayKey)
        }
    }
}
