import Foundation
import UserNotifications

/// One notification: every item in one fridge that expires on the same day.
/// Grouping keeps it to a single "3 items expiring in your Kitchen" instead of
/// one notification per item.
struct ExpiryReminder: Equatable {
    /// Stable per fridge and day, so rescheduling replaces rather than duplicates.
    let id: String
    let fridgeID: String
    let fireDate: Date
    let title: String
    let body: String
}

/// Works out which expiry notifications should be scheduled. Pure, so it's
/// easy to reason about and test: no Firebase and no notification center.
enum ExpiryReminders {
    /// Reminders go out the morning before the expiration day, so there's time
    /// to plan a meal around the food.
    static let hour = 9
    /// iOS keeps at most 64 pending notifications per app; leave some room.
    static let maxPending = 60
    static let idPrefix = "expiry-"

    static func plan(
        fridges: [Fridge],
        items: (Fridge) -> [FoodItem],
        now: Date = .now,
        calendar: Calendar = .current
    ) -> [ExpiryReminder] {
        var reminders: [ExpiryReminder] = []
        for fridge in fridges {
            guard let fridgeID = fridge.id else { continue }
            // "Other" items have no date, so they never get a reminder.
            let byDay = Dictionary(grouping: items(fridge).filter { $0.expirationDate != nil }) {
                calendar.startOfDay(for: $0.expirationDate!)
            }
            for (day, dayItems) in byDay {
                guard let dayBefore = calendar.date(byAdding: .day, value: -1, to: day),
                      let fireDate = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: dayBefore),
                      fireDate > now else { continue }
                // Two cartons of milk are one thing to use up.
                var seen = Set<String>()
                let names = dayItems.map(\.name).filter { seen.insert($0.lowercased()).inserted }
                reminders.append(ExpiryReminder(
                    id: "\(idPrefix)\(fridgeID)-\(Self.dayKey(day, calendar: calendar))",
                    fridgeID: fridgeID,
                    fireDate: fireDate,
                    title: "Expiring tomorrow",
                    body: body(names: names, fridgeName: fridge.name)
                ))
            }
        }
        return Array(reminders.sorted { $0.fireDate < $1.fireDate }.prefix(maxPending))
    }

    /// "Milk in your Kitchen expires tomorrow." or
    /// "There are 5 items expiring in your Kitchen tomorrow: Milk, Eggs, Spinach, and 2 more."
    static func body(names: [String], fridgeName: String) -> String {
        guard names.count > 1 else {
            return "\(names.first ?? "Something") in your \(fridgeName) expires tomorrow."
        }
        let listed: String
        if names.count <= 3 {
            listed = ListFormatter.localizedString(byJoining: names)
        } else {
            listed = ListFormatter.localizedString(byJoining: names.prefix(3) + ["\(names.count - 3) more"])
        }
        return "There are \(names.count) items expiring in your \(fridgeName) tomorrow: \(listed)."
    }

    private static func dayKey(_ day: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// Keeps the scheduled notifications in step with the user's fridges.
///
/// Notifications are local: scheduled on this phone while the app is running,
/// with no server. Each update replaces every Frij reminder, so deleted or
/// redated items stop being mentioned. A change made on another device is only
/// picked up the next time this phone opens the app.
@MainActor
final class ExpiryReminderScheduler {
    private let center = UNUserNotificationCenter.current()
    private var applied: [ExpiryReminder]?
    private var pending: Task<Void, Never>?

    /// Schedules `plan`, replacing earlier reminders. Waits a moment first, so
    /// the burst of updates while fridges load turns into one reschedule.
    func schedule(_ plan: [ExpiryReminder]) {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, plan != applied else { return }
            await apply(plan)
        }
    }

    /// Removes every Frij reminder, e.g. on sign-out.
    func clear() {
        pending?.cancel()
        applied = nil
        Task { await removeAll() }
    }

    private func apply(_ plan: [ExpiryReminder]) async {
        // Only ask once there's something to remind about, so the permission
        // prompt makes sense to the user when it appears.
        if !plan.isEmpty, await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return }

        await removeAll()
        for (index, reminder) in plan.enumerated() {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default
            // Notification Center stacks reminders for the same fridge together.
            content.threadIdentifier = reminder.fridgeID
            let request = UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger(for: reminder, isFirst: index == 0))
            do {
                try await center.add(request)
            } catch {
                debugLog("reminder \(reminder.id) not scheduled: \(error)")
            }
        }
        applied = plan
        debugLog("scheduled \(plan.count) expiry reminders: \(plan.map { "\($0.fireDate.formatted()) \($0.body)" })")
    }

    private func trigger(for reminder: ExpiryReminder, isFirst: Bool) -> UNNotificationTrigger {
        #if DEBUG
        // Launch with `-FrijRemindersFireSoon YES` to have the first reminder
        // fire 10 seconds from now, to see one without waiting until 9 AM.
        if isFirst, UserDefaults.standard.bool(forKey: "FrijRemindersFireSoon") {
            return UNTimeIntervalNotificationTrigger(timeInterval: 10, repeats: false)
        }
        #endif
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.fireDate)
        return UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
    }

    private func removeAll() async {
        let ids = await center.pendingNotificationRequests()
            .map(\.identifier)
            .filter { $0.hasPrefix(ExpiryReminders.idPrefix) }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }
}

/// Shows reminders even while Frij is open (iOS hides them by default).
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
