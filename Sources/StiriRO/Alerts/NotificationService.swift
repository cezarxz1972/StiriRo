import AppKit
import Observation
import StiriCore
@preconcurrency import UserNotifications

/// Native macOS notifications for alert matches. `UNUserNotificationCenter.current()` traps
/// outside a real `.app` bundle (e.g. `swift run`, unit tests), so every call is guarded.
@Observable
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    enum Permission: Equatable {
        /// Not running from NewsRo.app (CLI / `swift run`): notifications are unavailable.
        case unavailable
        case notDetermined
        case denied
        case authorized

        var label: String {
            switch self {
            case .unavailable: "Indisponibile în afara \(Brand.name).app"
            case .notDetermined: "Nesolicitată încă"
            case .denied: "Refuzată în Setări sistem"
            case .authorized: "Permise"
            }
        }
    }

    private(set) var permission: Permission = .unavailable

    /// Opens one article (notification click).
    @ObservationIgnored var onOpenArticle: ((Article) -> Void)?
    /// Opens the grouped summary (notification click).
    @ObservationIgnored var onOpenSummary: (() -> Void)?

    nonisolated private static let threadID = "newsro.alerts"
    nonisolated private static let articleKey = "article"
    nonisolated private static let summaryKey = "summary"

    /// Only a real bundle (NewsRo.app) has a notification identity.
    static var isAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private var center: UNUserNotificationCenter? {
        Self.isAvailable ? UNUserNotificationCenter.current() : nil
    }

    /// Sets the delegate so clicks open the article (call early, before launch finishes).
    func installDelegate() {
        center?.delegate = self
    }

    /// Installs the delegate and reads the current permission.
    func activate() async {
        guard let center else { permission = .unavailable; return }
        center.delegate = self
        await refreshPermission()
    }

    func refreshPermission() async {
        guard let center else { permission = .unavailable; return }
        let settings = await center.notificationSettings()
        permission = switch settings.authorizationStatus {
        case .authorized, .provisional: .authorized
        case .denied: .denied
        case .notDetermined: .notDetermined
        @unknown default: .denied
        }
    }

    /// Asks macOS for permission (the system prompt appears once); true when granted.
    func requestPermission() async -> Bool {
        guard let center else { return false }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        await refreshPermission()
        return permission == .authorized
    }

    // MARK: Delivery

    func deliver(_ delivery: AlertDelivery) async {
        guard let center, permission == .authorized else { return }
        switch delivery {
        case .none:
            return
        case .individual(let items):
            for item in items {
                try? await center.add(request(for: item))
            }
        case .summary(let count, let items):
            let content = UNMutableNotificationContent()
            content.title = AlertDelivery.summaryTitle(count: count)
            content.body = items.prefix(3).map { "• " + HeadlineCleaner.clean($0.article.title) }.joined(separator: "\n")
            content.sound = .default
            content.threadIdentifier = Self.threadID
            content.userInfo = [Self.summaryKey: true]
            try? await center.add(UNNotificationRequest(identifier: "summary-\(UUID().uuidString)", content: content, trigger: nil))
        }
    }

    /// "Trimite notificare de test": asks for permission first if needed.
    func sendTest(sample: Article?) async {
        guard let center else { return }
        if permission != .authorized, !(await requestPermission()) { return }
        let content = UNMutableNotificationContent()
        content.title = "\(Brand.name) · notificare de test"
        content.subtitle = "Alertele funcționează"
        content.body = sample.map { HeadlineCleaner.clean($0.title) } ?? "Vei primi aici știrile pe subiectele tale."
        content.sound = .default
        content.threadIdentifier = Self.threadID
        if let sample, let data = try? JSONEncoder().encode(sample) { content.userInfo = [Self.articleKey: data] }
        try? await center.add(UNNotificationRequest(identifier: "test-\(UUID().uuidString)", content: content, trigger: nil))
    }

    private func request(for item: AlertItem) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = item.article.source.displayName
        content.subtitle = item.reasonText
        content.body = HeadlineCleaner.clean(item.article.title)
        content.sound = .default
        content.threadIdentifier = Self.threadID
        // The article itself travels with the notification, so a click opens it even after a relaunch.
        if let data = try? JSONEncoder().encode(item.article) { content.userInfo = [Self.articleKey: data] }
        return UNNotificationRequest(identifier: "article-\(item.article.id)", content: content, trigger: nil)
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Show banners even while NewsRo is frontmost.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// A click activates NewsRo and opens the article in the reader.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        let data = info[Self.articleKey] as? Data
        let isSummary = info[Self.summaryKey] as? Bool ?? false
        await handleClick(articleData: data, isSummary: isSummary)
    }

    private func handleClick(articleData: Data?, isSummary: Bool) {
        NSApp.activate()
        if let articleData, let article = try? JSONDecoder().decode(Article.self, from: articleData) {
            onOpenArticle?(article)
        } else if isSummary {
            onOpenSummary?()
        }
    }
}
