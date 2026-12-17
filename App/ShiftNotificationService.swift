import Foundation
import UserNotifications
import ApartmentCore

/// Delivers hands-free interactive Lock-Screen / banner notifications the moment lightweight background
/// GPS verifies a non-apartment multi-package house, letting the driver confirm "1 Paid (1 Photo)" vs.
/// "2+ Paid (Multi Photo)" vs. "Unpaid" in 1 tap without leaving OnTrac.
final class ShiftNotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ShiftNotificationService()

    private static let category2 = "SHIFT_MULTI_PKG_2"
    private static let category3 = "SHIFT_MULTI_PKG_3"
    private static let categoryMulti = "SHIFT_MULTI_PKG_MULTI"
    private static let actionSingle = "ACTION_SINGLE_PAID"
    private static let actionMulti = "ACTION_MULTI_PAID"
    private static let actionUnpaid = "ACTION_UNPAID"
    private static let notifiedStorageKey = "shiftMultiPkgNotifiedKeys_v1"

    private var onResolve: (@MainActor (String, MultiPackageResolution, Int) -> Void)?
    private var configured = false
    private var requestedAuthorization = false
    private var notifiedKeys: Set<String> = []

    private static var isAutomatedTestEnvironment: Bool {
        let args = ProcessInfo.processInfo.arguments
        let env = ProcessInfo.processInfo.environment
        return args.contains("--uitesting") ||
            env["XCTestConfigurationFilePath"] != nil ||
            env["XCTestBundlePath"] != nil ||
            NSClassFromString("XCTestCase") != nil
    }

    private override init() {
        super.init()
        if let saved = UserDefaults.standard.stringArray(forKey: Self.notifiedStorageKey) {
            notifiedKeys = Set(saved)
        }
    }

    /// Configures interactive notification categories and binds the background response handler.
    func configure(onResolve: @escaping @MainActor (String, MultiPackageResolution, Int) -> Void) {
        self.onResolve = onResolve
        guard !Self.isAutomatedTestEnvironment else { return }
        guard !configured else { return }
        configured = true

        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let singleAction = UNNotificationAction(
            identifier: Self.actionSingle,
            title: "1 Paid (1 Photo)",
            options: []
        )
        let twoPaidAction = UNNotificationAction(
            identifier: Self.actionMulti,
            title: "2 Paid (2 Photos)",
            options: []
        )
        let threePaidAction = UNNotificationAction(
            identifier: Self.actionMulti,
            title: "3 Paid (3 Photos)",
            options: []
        )
        let multiPaidAction = UNNotificationAction(
            identifier: Self.actionMulti,
            title: "Multi-Paid (Separate Photos)",
            options: []
        )
        let unpaidAction = UNNotificationAction(
            identifier: Self.actionUnpaid,
            title: "Unpaid",
            options: [.destructive]
        )

        let cat2 = UNNotificationCategory(
            identifier: Self.category2,
            actions: [singleAction, twoPaidAction, unpaidAction],
            intentIdentifiers: [],
            options: []
        )
        let cat3 = UNNotificationCategory(
            identifier: Self.category3,
            actions: [singleAction, threePaidAction, unpaidAction],
            intentIdentifiers: [],
            options: []
        )
        let catMulti = UNNotificationCategory(
            identifier: Self.categoryMulti,
            actions: [singleAction, multiPaidAction, unpaidAction],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([cat2, cat3, catMulti])
    }

    /// Lazily requests banner + sound permission once so interactive multi-package prompts can appear.
    func requestAuthorizationIfNeeded() {
        guard !Self.isAutomatedTestEnvironment, !requestedAuthorization else { return }
        requestedAuthorization = true
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    /// Posts at most one interactive prompt per `(manifestID, addressKey)` when GPS verifies
    /// an unresolved multi-package non-apartment house.
    func notifyPendingMultiPackageHouse(_ item: MultiPackageReviewItem, manifestID: String) {
        guard !Self.isAutomatedTestEnvironment else { return }
        guard item.resolution == .pendingReview else { return }

        let dedupeKey = "\(manifestID)|\(item.id)"
        guard !notifiedKeys.contains(dedupeKey) else { return }
        notifiedKeys.insert(dedupeKey)
        persistNotifiedKeys()

        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            guard let self else { return }
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                if settings.authorizationStatus == .notDetermined {
                    self.requestAuthorizationIfNeeded()
                }
                return
            }

            let content = UNMutableNotificationContent()
            let stopText = item.stopLabels.count == 1
                ? "Stop \(item.stopLabels[0])"
                : "Stops \(item.stopLabels.joined(separator: ", "))"
            content.title = "Multi-Pkg House · \(stopText) (\(item.packageCount) pkgs)"
            if let dwell = item.gpsDwellSeconds, dwell >= 45 {
                content.body = "\(item.address) · \(Int(dwell.rounded()))s dwell. Hold or tap to mark 1 photo vs. separate photos."
            } else {
                content.body = "\(item.address) — 1 delivery photo (1 paid) or separate photos (\(item.packageCount) paid)?"
            }
            content.sound = .default
            content.interruptionLevel = .active
            content.categoryIdentifier = Self.categoryIdentifier(forPackageCount: item.packageCount)
            content.userInfo = [
                "addressKey": item.id,
                "packageCount": item.packageCount,
                "manifestID": manifestID
            ]

            let request = UNNotificationRequest(
                identifier: "shift-multipkg-\(item.id)",
                content: content,
                trigger: nil
            )
            center.add(request, withCompletionHandler: nil)
        }
    }

    private static func categoryIdentifier(forPackageCount count: Int) -> String {
        switch count {
        case 2: return category2
        case 3: return category3
        default: return categoryMulti
        }
    }

    private func persistNotifiedKeys() {
        var list = Array(notifiedKeys)
        if list.count > 200 {
            list = Array(list.suffix(200))
            notifiedKeys = Set(list)
        }
        UserDefaults.standard.set(list, forKey: Self.notifiedStorageKey)
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        guard let addressKey = info["addressKey"] as? String, !addressKey.isEmpty else {
            completionHandler()
            return
        }
        let pkgCount = max(2, (info["packageCount"] as? Int) ?? 2)

        let decision: (MultiPackageResolution, Int)?
        switch response.actionIdentifier {
        case Self.actionSingle:
            decision = (.singlePaidStop, 1)
        case Self.actionMulti:
            decision = (.multiPaidStops, pkgCount)
        case Self.actionUnpaid:
            decision = (.unpaid, 0)
        default:
            decision = nil
        }

        guard let (resolution, paidCount) = decision, let handler = onResolve else {
            completionHandler()
            return
        }
        Task { @MainActor in
            handler(addressKey, resolution, paidCount)
            completionHandler()
        }
    }
}
