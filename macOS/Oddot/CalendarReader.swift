import EventKit
import Foundation

enum CalendarReader {
    static func start(_ args: [String]) {
        func emit(_ result: [String: Any]) {
            if let data = try? JSONSerialization.data(withJSONObject: result) {
                FileHandle.standardOutput.write(data)
            }
        }
        func state() -> String {
            switch EKEventStore.authorizationStatus(for: .event) {
            case .notDetermined: return "not_determined"
            case .fullAccess: return "full"
            case .writeOnly: return "write_only"
            case .denied: return "denied"
            default: return "restricted"
            }
        }
        let eventStore = EKEventStore()

        func run() {
            let access = state()
            if args.first == "authorize" && (access == "not_determined" || access == "write_only") {
                eventStore.requestFullAccessToEvents { granted, error in
                    emit(["authorization": state(), "granted": granted])
                    exit(0)
                }
                dispatchMain()
            }
            guard access == "full", args.first != "authorize" else {
                emit(["authorization": access])
                return
            }
            if args.first == "state" {
                emit(["authorization": access])
                return
            }
            let calendars = eventStore.calendars(for: .event)
            if args.first == "list" {
                emit([
                    "authorization": access,
                    "calendars": calendars.map {
                        ["id": $0.calendarIdentifier, "name": $0.title]
                    },
                ])
                return
            }
            guard args.first == "read", args.count >= 4, let from = Double(args[1]), let to = Double(args[2]),
                to > from, to - from < 367 * 86400
            else {
                emit(["authorization": access])
                return
            }
            let ids = Set(args.dropFirst(3))
            let selected = calendars.filter { ids.contains("*") || ids.contains($0.calendarIdentifier) }
            if selected.isEmpty || (!ids.contains("*") && ids.count != selected.count) {
                emit(["error": "calendar_unavailable"])
                return
            }
            let predicate = eventStore.predicateForEvents(
                withStart: Date(timeIntervalSince1970: from), end: Date(timeIntervalSince1970: to),
                calendars: selected)
            var rows = [[String: Any]]()
            for event in eventStore.events(matching: predicate) where event.status != .canceled {
                guard let cal = event.calendar, let start = event.startDate, let end = event.endDate else { continue }
                let row: [String: Any] = [
                    "calendar": cal.calendarIdentifier, "name": cal.title,
                    "id": event.calendarItemIdentifier, "series": event.eventIdentifier ?? "",
                    "instance": (event.occurrenceDate ?? start).timeIntervalSince1970,
                    "start": start.timeIntervalSince1970, "end": end.timeIntervalSince1970,
                    "modified": (event.lastModifiedDate ?? start).timeIntervalSince1970,
                    "all_day": event.isAllDay, "title": event.title ?? "", "location": event.location ?? "",
                    "timezone": event.timeZone?.identifier ?? TimeZone.current.identifier,
                    "status": event.status.rawValue, "recurring": event.hasRecurrenceRules || event.isDetached,
                ]
                rows.append(row)
            }
            emit(["authorization": access, "events": rows, "calendar_count": selected.count])
        }
        run()

    }
}
