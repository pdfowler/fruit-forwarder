import EventKit
import Foundation

private func trace(_ stage: String) {
    if ProcessInfo.processInfo.environment["BRIDGE_EVENTKIT_TRACE"] == "1" {
        FileHandle.standardError.write(Data("eventkit-stage: \(stage)\n".utf8))
    }
}

private struct WireItem: Codable {
    var uid: String = ""
    var summary: String = ""
    var status: String = "needs_action"
    var description: String = ""
    var due: String = ""
    var completed: String = ""
    var modified: String = ""
    var priority: Int? = nil
    var url: String? = nil

    enum CodingKeys: String, CodingKey {
        case uid, summary, status, description, due, completed, modified, priority, url
    }

    init(
        uid: String = "",
        summary: String = "",
        status: String = "needs_action",
        description: String = "",
        due: String = "",
        completed: String = "",
        modified: String = "",
        priority: Int? = nil,
        url: String? = nil
    ) {
        self.uid = uid
        self.summary = summary
        self.status = status
        self.description = description
        self.due = due
        self.completed = completed
        self.modified = modified
        self.priority = priority
        self.url = url
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        uid = try values.decodeIfPresent(String.self, forKey: .uid) ?? ""
        summary = try values.decodeIfPresent(String.self, forKey: .summary) ?? ""
        status = try values.decodeIfPresent(String.self, forKey: .status) ?? "needs_action"
        description = try values.decodeIfPresent(String.self, forKey: .description) ?? ""
        due = try values.decodeIfPresent(String.self, forKey: .due) ?? ""
        completed = try values.decodeIfPresent(String.self, forKey: .completed) ?? ""
        modified = try values.decodeIfPresent(String.self, forKey: .modified) ?? ""
        priority = try values.decodeIfPresent(Int.self, forKey: .priority)
        url = try values.decodeIfPresent(String.self, forKey: .url)
    }
}

private struct WireList: Codable {
    let id: String
    let name: String
    let source: String
    let readOnly: Bool
    var items: [WireItem]

    enum CodingKeys: String, CodingKey {
        case id, name, source, items
        case readOnly = "read_only"
    }
}

private struct WireEvent: Codable {
    let uid: String
    let summary: String
    let start: String
    let end: String
    let all_day: Bool
    let time_zone: String
    let description: String
    let location: String
}

private struct WireCalendar: Codable {
    let id: String
    let name: String
    let source: String
    let events: [WireEvent]
}

private struct Request: Codable {
    let action: String
    var listIDs: [String] = []
    var listID: String = ""
    var item: WireItem = WireItem()
    var calendarIDs: [String] = []
    var start: String = ""
    var end: String = ""

    enum CodingKeys: String, CodingKey {
        case action, item
        case listIDs = "list_ids"
        case listID = "list_id"
        case calendarIDs = "calendar_ids"
        case start, end
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        action = try values.decode(String.self, forKey: .action)
        listIDs = try values.decodeIfPresent([String].self, forKey: .listIDs) ?? []
        listID = try values.decodeIfPresent(String.self, forKey: .listID) ?? ""
        item = try values.decodeIfPresent(WireItem.self, forKey: .item) ?? WireItem()
        calendarIDs = try values.decodeIfPresent([String].self, forKey: .calendarIDs) ?? []
        start = try values.decodeIfPresent(String.self, forKey: .start) ?? ""
        end = try values.decodeIfPresent(String.self, forKey: .end) ?? ""
    }
}

private struct Response: Codable {
    var lists: [WireList]? = nil
    var item: WireItem? = nil
    var calendars: [WireCalendar]? = nil
    var authorization: WireAuthorization? = nil
}

private struct WireAuthorization: Codable {
    let reminders: String
    let calendars: String
}

private enum HelperError: LocalizedError {
    case accessDenied
    case invalidRequest(String)
    case listUnavailable(String)
    case listReadOnly(String)
    case reminderUnavailable(String)
    case reminderOutOfScope

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "Reminders access was not granted"
        case .invalidRequest(let detail):
            return "Invalid request: \(detail)"
        case .listUnavailable(let id):
            return "Reminder list is unavailable: \(id)"
        case .listReadOnly(let id):
            return "Reminder list is read-only: \(id)"
        case .reminderUnavailable(let id):
            return "Reminder is unavailable: \(id)"
        case .reminderOutOfScope:
            return "Reminder does not belong to the requested list"
        }
    }
}

private final class EventKitService {
    private let store = EKEventStore()
    private let iso8601 = ISO8601DateFormatter()
    private let dateOnly: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    func requestAccess() async throws {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        trace("authorization-status-\(status.rawValue)")
        switch status {
        case .fullAccess:
            return
        case .denied, .restricted:
            throw HelperError.accessDenied
        default:
            break
        }
        let granted = try await store.requestFullAccessToReminders()
        guard granted else { throw HelperError.accessDenied }
    }

    func lists() -> [WireList] {
        store.calendars(for: .reminder)
            .map {
                WireList(
                    id: $0.calendarIdentifier,
                    name: $0.title,
                    source: $0.source.title,
                    readOnly: !$0.allowsContentModifications,
                    items: []
                )
            }
            .sorted { ($0.source, $0.name, $0.id) < ($1.source, $1.name, $1.id) }
    }

    func requestCalendarAccess() async throws {
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .fullAccess { return }
        if status == .denied || status == .restricted {
            throw HelperError.invalidRequest("Calendar access denied; check macOS Calendar permissions")
        }
        guard try await store.requestFullAccessToEvents() else {
            throw HelperError.invalidRequest("Calendar access was not granted")
        }
    }

    func authorizationStatus() -> WireAuthorization {
        WireAuthorization(
            reminders: Self.authorizationName(EKEventStore.authorizationStatus(for: .reminder)),
            calendars: Self.authorizationName(EKEventStore.authorizationStatus(for: .event))
        )
    }

    private static func authorizationName(_ status: EKAuthorizationStatus) -> String {
        switch status {
        case .notDetermined:
            return "not_determined"
        case .restricted:
            return "restricted"
        case .denied:
            return "denied"
        case .authorized:
            return "authorized"
        case .fullAccess:
            return "full_access"
        case .writeOnly:
            return "write_only"
        @unknown default:
            return "unknown"
        }
    }

    func eventCalendars() -> [WireCalendar] {
        store.calendars(for: .event).map {
            WireCalendar(id: $0.calendarIdentifier, name: $0.title,
                         source: $0.source.title, events: [])
        }.sorted { ($0.source, $0.name, $0.id) < ($1.source, $1.name, $1.id) }
    }

    static func eventWindow(_ request: Request) throws -> (Date, Date) {
        let formatter = ISO8601DateFormatter()
        guard let start = formatter.date(from: request.start),
              let end = formatter.date(from: request.end), end > start,
              end.timeIntervalSince(start) <= 366 * 24 * 60 * 60 else {
            throw HelperError.invalidRequest("calendar window must be RFC3339, positive, and at most 366 days")
        }
        guard request.calendarIDs.count <= 100,
              Set(request.calendarIDs).count == request.calendarIDs.count,
              request.calendarIDs.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw HelperError.invalidRequest("calendar_ids must contain at most 100 unique non-empty IDs")
        }
        return (start, end)
    }

    func eventSnapshot(_ request: Request) throws -> [WireCalendar] {
        let (start, end) = try Self.eventWindow(request)
        // An empty scope never means all calendars.
        if request.calendarIDs.isEmpty { return [] }
        let calendars = try request.calendarIDs.map { id in
            guard let calendar = store.calendar(withIdentifier: id),
                  calendar.allowedEntityTypes.contains(.event) else {
                throw HelperError.invalidRequest("Configured event calendar is unavailable")
            }
            return calendar
        }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
        let events = store.events(matching: predicate).filter { $0.endDate > start && $0.startDate < end }
        guard events.count <= 10000 else {
            throw HelperError.invalidRequest("Too many calendar events; use a smaller time window")
        }
        return calendars.map { calendar in
            let items = events.filter { $0.calendar.calendarIdentifier == calendar.calendarIdentifier }.map { event in
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = event.timeZone ?? TimeZone.current
                formatter.dateFormat = "yyyy-MM-dd"
                return WireEvent(
                    uid: event.calendarItemIdentifier + "/" + iso8601.string(from: event.startDate),
                    summary: event.title ?? "",
                    start: event.isAllDay ? formatter.string(from: event.startDate) : iso8601.string(from: event.startDate),
                    end: event.isAllDay ? formatter.string(from: event.endDate) : iso8601.string(from: event.endDate),
                    all_day: event.isAllDay, time_zone: (event.timeZone ?? TimeZone.current).identifier,
                    description: event.notes ?? "", location: event.location ?? "")
            }.sorted { ($0.start, $0.uid) < ($1.start, $1.uid) }
            return WireCalendar(id: calendar.calendarIdentifier, name: calendar.title,
                                source: calendar.source.title, events: items)
        }
    }

    func snapshot(listIDs: [String]) async throws -> [WireList] {
		guard !listIDs.isEmpty else { return [] }
        let calendars = try listIDs.map { try calendar(id: $0, writable: false) }
        let reminders = await fetchReminders(calendars: calendars)
        let grouped = Dictionary(grouping: reminders, by: { $0.calendar.calendarIdentifier })
        return calendars.map { calendar in
            var list = WireList(
                id: calendar.calendarIdentifier,
                name: calendar.title,
                source: calendar.source.title,
                readOnly: !calendar.allowsContentModifications,
                items: (grouped[calendar.calendarIdentifier] ?? []).map(wireItem)
            )
            list.items.sort { ($0.status, $0.summary, $0.uid) < ($1.status, $1.summary, $1.uid) }
            return list
        }
    }

    func create(listID: String, item: WireItem) throws -> WireItem {
        guard !item.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HelperError.invalidRequest("summary is required")
        }
        let reminder = EKReminder(eventStore: store)
        reminder.calendar = try calendar(id: listID, writable: true)
        reminder.title = item.summary
        reminder.notes = item.description.isEmpty ? nil : item.description
        reminder.dueDateComponents = try dueComponents(item.due)
        try applyMetadata(item, to: reminder)
        reminder.isCompleted = item.status == "completed"
        try store.save(reminder, commit: true)
        return wireItem(reminder)
    }

    func update(listID: String, item: WireItem) throws -> WireItem {
        guard !item.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HelperError.invalidRequest("summary is required")
        }
        let reminder = try scopedReminder(id: item.uid, listID: listID)
        reminder.title = item.summary
        reminder.notes = item.description.isEmpty ? nil : item.description
        reminder.dueDateComponents = try dueComponents(item.due)
        try applyMetadata(item, to: reminder)
        reminder.isCompleted = item.status == "completed"
        try store.save(reminder, commit: true)
        return wireItem(reminder)
    }

    func setCompleted(listID: String, itemID: String, completed: Bool) throws -> WireItem {
        let reminder = try scopedReminder(id: itemID, listID: listID)
        reminder.isCompleted = completed
        try store.save(reminder, commit: true)
        return wireItem(reminder)
    }

    private func calendar(id: String, writable: Bool) throws -> EKCalendar {
        guard let calendar = store.calendar(withIdentifier: id),
              calendar.allowedEntityTypes.contains(.reminder) else {
            throw HelperError.listUnavailable(id)
        }
        if writable && !calendar.allowsContentModifications {
            throw HelperError.listReadOnly(id)
        }
        return calendar
    }

    private func scopedReminder(id: String, listID: String) throws -> EKReminder {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw HelperError.reminderUnavailable(id)
        }
        guard reminder.calendar.calendarIdentifier == listID else {
            throw HelperError.reminderOutOfScope
        }
        _ = try calendar(id: listID, writable: true)
        return reminder
    }

    private func fetchReminders(calendars: [EKCalendar]) async -> [EKReminder] {
        let predicate = store.predicateForReminders(in: calendars)
        return await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: reminders ?? [])
            }
        }
    }

    private func applyMetadata(_ item: WireItem, to reminder: EKReminder) throws {
        if let priority = item.priority {
            guard (0...9).contains(priority) else { throw HelperError.invalidRequest("priority must be between 0 and 9") }
            reminder.priority = priority
        }
        if let url = item.url {
            if url.isEmpty {
                reminder.url = nil
            } else {
                guard let value = URL(string: url), value.scheme != nil else { throw HelperError.invalidRequest("url must be absolute") }
                reminder.url = value
            }
        }
    }

    private func wireItem(_ reminder: EKReminder) -> WireItem {
        WireItem(
            uid: reminder.calendarItemIdentifier,
            summary: reminder.title ?? "",
            status: reminder.isCompleted ? "completed" : "needs_action",
            description: reminder.notes ?? "",
            due: wireDue(reminder.dueDateComponents),
            completed: wireDate(reminder.completionDate),
            modified: wireDate(reminder.lastModifiedDate),
            priority: reminder.priority,
            url: reminder.url?.absoluteString ?? ""
        )
    }

    private func wireDue(_ components: DateComponents?) -> String {
        guard let components else { return "" }
        if components.hour == nil && components.minute == nil && components.second == nil,
           let date = components.calendar?.date(from: components) ?? Calendar.current.date(from: components) {
            return dateOnly.string(from: date)
        }
        guard let date = components.calendar?.date(from: components) ?? Calendar.current.date(from: components) else {
            return ""
        }
        return iso8601.string(from: date)
    }

    private func wireDate(_ date: Date?) -> String {
        date.map(iso8601.string) ?? ""
    }

    private func dueComponents(_ value: String) throws -> DateComponents? {
        if value.isEmpty { return nil }
        if value.count == 10, let date = dateOnly.date(from: value) {
            var components = Calendar.current.dateComponents([.year, .month, .day], from: date)
            components.calendar = Calendar.current
            components.timeZone = TimeZone.current
            return components
        }
        guard let date = iso8601.date(from: value) else {
            throw HelperError.invalidRequest("due must be YYYY-MM-DD or RFC3339")
        }
        var components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second, .timeZone], from: date
        )
        components.calendar = Calendar.current
        return components
    }
}

@main
private struct Main {
    static func main() async {
        do {
            trace("reading-request")
            let input = FileHandle.standardInput.readDataToEndOfFile()
            let request = try JSONDecoder().decode(Request.self, from: input)
            trace("request-decoded")
            let service = EventKitService()
            trace("event-store-created")
            if request.action == "authorization" {
                let response = Response(authorization: service.authorizationStatus())
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                FileHandle.standardOutput.write(try encoder.encode(response))
                return
            }
            if request.action == "calendar_snapshot" {
                _ = try EventKitService.eventWindow(request)
            }
            if request.action == "calendars" || request.action == "calendar_snapshot" {
                if request.action == "calendars" || !request.calendarIDs.isEmpty {
                    try await service.requestCalendarAccess()
                }
            } else {
                try await service.requestAccess()
            }
            trace("access-granted")
            let response: Response
            switch request.action {
            case "calendars":
                response = Response(calendars: service.eventCalendars())
            case "calendar_snapshot":
                response = Response(calendars: try service.eventSnapshot(request))
            case "lists":
                response = Response(lists: service.lists(), item: nil)
            case "snapshot":
                response = Response(lists: try await service.snapshot(listIDs: request.listIDs), item: nil)
            case "create":
                response = Response(lists: nil, item: try service.create(listID: request.listID, item: request.item))
            case "update":
                response = Response(lists: nil, item: try service.update(listID: request.listID, item: request.item))
            case "complete":
                response = Response(lists: nil, item: try service.setCompleted(listID: request.listID, itemID: request.item.uid, completed: true))
            case "reopen":
                response = Response(lists: nil, item: try service.setCompleted(listID: request.listID, itemID: request.item.uid, completed: false))
            default:
                throw HelperError.invalidRequest("unsupported action")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            FileHandle.standardOutput.write(try encoder.encode(response))
        } catch {
            FileHandle.standardError.write(Data("eventkit-helper: \(error.localizedDescription)\n".utf8))
            Foundation.exit(1)
        }
    }
}
