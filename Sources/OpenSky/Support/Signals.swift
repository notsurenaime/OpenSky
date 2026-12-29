// SPDX-License-Identifier: AGPL-3.0-or-later
import EventKit
import OpenSkyCore
import UserNotifications

private actor Upcoming {
    private let store = EKEventStore()
    func reminders() -> [(String, Int)] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let now = Date()
        let p = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(600), calendars: nil)
        return store.events(matching: p).compactMap { e in
            guard !e.isAllDay, e.startDate > now, e.status != .canceled,
                e.attendees?.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) != true
            else { return nil }
            let key = String(Int(e.startDate.timeIntervalSince1970))
            return ("meeting-" + key, Int(ceil(e.startDate.timeIntervalSince(now) / 60)))
        }
    }
}

/// Quiet by default. No calendar contents in notification bodies, defaults or model context.
@MainActor final class Signals {
    private let calendar = Upcoming()
    private var timer: Task<Void, Never>?
    private var jobs: Task<Void, Never>?
    func start(_ engine: Engine) {
        jobs = Task {
            var known: Set<UUID>?
            for await rows in await engine.jobs.changes() {
                let ended = rows.filter { $0.state == .done || $0.state == .failed }
                if let known, Settings.current.notifyJobs {
                    for row in ended where !known.contains(row.id) {
                        await send(
                            "job-" + row.short, row.state == .done ? "Auftrag abgeschlossen" : "Auftrag benötigt Aufmerksamkeit",
                            "Öffne in Sky den Bereich Aufträge.")
                    }
                }
                known = Set(ended.map(\.id))
            }
        }
        refresh(engine)
    }
    func refresh(_ engine: Engine) {
        timer?.cancel()
        let s = Settings.current
        guard s.notifyBudget || s.notifyMeetings else { return }
        timer = Task {
            while !Task.isCancelled {
                let settings = Settings.current
                if settings.notifyBudget, settings.monthlyLimitUSD > 0 {
                    let usage = await engine.meter.current()
                    let ratio = usage.usage.cost / settings.monthlyLimitUSD
                    if ratio >= 0.8 {
                        await send(
                            "budget-\(usage.month)-\(ratio >= 1 ? 100 : 80)", "Monatsbudget",
                            "\(Int(ratio*100)) % des Sky-Budgets sind verbraucht.")
                    }
                }
                if settings.notifyMeetings {
                    for (id, m) in await calendar.reminders() where Settings.current.notifyMeetings {
                        await send(id, "Termin in \(m) Min.", "Details im Kalender.")
                    }
                }
                try? await Task.sleep(for: .seconds(45))
            }
        }
    }
    private func send(_ id: String, _ title: String, _ text: String) async {
        let defaults = UserDefaults.standard
        var sent = defaults.stringArray(forKey: "signalIDs") ?? []
        guard !Task.isCancelled, !sent.contains(id) else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            sent = defaults.stringArray(forKey: "signalIDs") ?? []
            defaults.set(Array((sent + [id]).suffix(120)), forKey: "signalIDs")
        } catch { Trace.event("signal_failed") }
    }
}
