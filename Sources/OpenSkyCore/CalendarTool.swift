// SPDX-License-Identifier: AGPL-3.0-or-later
import EventKit
import Foundation

/// Calendar and reminders through EventKit, so every account set up on the Mac works.
/// It never invites anyone and never deletes entries.
public final class CalendarTool: Tool, @unchecked Sendable {
    private let store = EKEventStore()
    public init() {}
    public let name = "calendar"
    public let summary = "The Mac's calendars and reminders. Times are local ISO 8601 (2026-01-31T15:00). list needs from and to. Adding an event or reminder only on request."
    public var parameters: JSON {
        Schema.object(["action": Schema.choice(["list", "add_event", "add_reminder", "list_reminders"]), "from": Schema.text(), "to": Schema.text(),
                       "title": ["type": "string", "maxLength": 200], "location": ["type": "string", "maxLength": 200], "more": moreField], ["action"])
    }
    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for p in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] { f.dateFormat = p; if let d = f.date(from: s) { return d } }
        return ISO8601DateFormatter().date(from: s)
    }
    static func short(_ d: Date, allDay: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: Settings.language == .german ? "de_DE" : "en_US")
        f.setLocalizedDateFormatFromTemplate(allDay ? "EEE d MMM" : "EEE d MMM HH:mm")
        return f.string(from: d)
    }
    private func allow(_ reminders: Bool) async throws {
        let ok = try await reminders ? store.requestFullAccessToReminders() : store.requestFullAccessToEvents()
        if !ok { throw SkyError(L("Erlaube OpenSky den Zugriff unter Datenschutz & Sicherheit → \(reminders ? "Erinnerungen" : "Kalender").", "Allow OpenSky under Privacy & Security → \(reminders ? "Reminders" : "Calendars")."), .auth) }
    }
    public func run(_ a: JSON, _ x: ToolContext) async throws -> ToolOutput {
        let from = Self.date(a["from"].string), to = Self.date(a["to"].string)
        let title = (a["title"].string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch a["action"].string {
        case "list":
            try await allow(false)
            let start = from ?? Date(), end = to ?? Calendar.current.date(byAdding: .day, value: 1, to: start)!
            guard end > start, end.timeIntervalSince(start) < 370 * 86400 else { throw SkyError("Invalid range", .invalid) }
            let e = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil)).sorted { $0.startDate < $1.startDate }
            return ToolOutput(e.isEmpty ? "No events." : e.prefix(40).map { "\(Self.short($0.startDate, allDay: $0.isAllDay))\($0.isAllDay ? "" : "–" + $0.endDate.formatted(date: .omitted, time: .shortened)): \(($0.title ?? "").clipped(100))\($0.location.map { $0.isEmpty ? "" : " @ " + $0.clipped(60) } ?? "")" }.joined(separator: "\n"))
        case "add_event":
            guard let from, !title.isEmpty else { throw SkyError("title and from are required", .invalid) }
            try await allow(false)
            let e = EKEvent(eventStore: store)
            e.title = title; e.startDate = from; e.endDate = to.map { $0 > from ? $0 : from.addingTimeInterval(3600) } ?? from.addingTimeInterval(3600)
            e.location = a["location"].string; e.calendar = store.defaultCalendarForNewEvents
            guard e.calendar != nil else { throw SkyError(L("Es gibt keinen Standardkalender.", "There is no default calendar.")) }
            try store.save(e, span: .thisEvent)
            return .done("\(title) · \(Self.short(from))")
        case "add_reminder":
            guard !title.isEmpty else { throw SkyError("title is required", .invalid) }
            try await allow(true)
            let r = EKReminder(eventStore: store)
            r.title = title; r.calendar = store.defaultCalendarForNewReminders()
            guard r.calendar != nil else { throw SkyError(L("Es gibt keine Standardliste.", "There is no default list.")) }
            if let from { r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: from); r.addAlarm(EKAlarm(absoluteDate: from)) }
            try store.save(r, commit: true)
            return .done(title + (from.map { " · " + Self.short($0) } ?? ""))
        case "list_reminders":
            try await allow(true)
            let p = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: to, calendars: nil)
            let rows: [String] = await withCheckedContinuation { k in
                store.fetchReminders(matching: p) { r in
                    k.resume(returning: (r ?? []).prefix(40).map { i in
                        (i.title ?? "").clipped(100) + (i.dueDateComponents.flatMap { Calendar.current.date(from: $0) }.map { " (" + Self.short($0) + ")" } ?? "")
                    })
                }
            }
            return ToolOutput(rows.isEmpty ? "No open reminders." : rows.joined(separator: "\n"))
        default: throw SkyError("Unknown action", .invalid)
        }
    }
}
