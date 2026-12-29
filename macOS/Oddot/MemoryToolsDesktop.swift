import Foundation

extension MemoryTools {
    /// Read only the projections needed here. Never expose chat history, task evidence,
    /// provider identifiers, or tracking settings into model-facing fields.
    private struct Desktop: Decodable {
        struct Tracking: Decodable {
            struct Result: Decodable {
                let date: Date
                let text: String
            }
            let results: [Result]
        }
        let todos: [JournalTodo]
        let todoNumbers: TodoNumbers?
        let taskPairs: [TaskPair]?
        let notes: [String: String]
        let tracking: Tracking?
    }
    private struct Brief: Decodable {
        let generated: Date
        let body: String
    }

    var desktopKinds: [String] {
        ["todos", "results"] + (includePrivate ? ["notes", "review", "guide"] : [])
    }

    func desktop(_ args: Arguments) throws -> Object {
        guard let kind = args.values["kind"] as? String, desktopKinds.contains(kind) else {
            throw Issue.invalidArguments
        }
        if kind == "todos", !TodoReference.privateMentions(in: args.query, scoped: true).isEmpty {
            return args.page([])
        }
        var rows: [Object] = []
        var skipped = 0
        func match(_ text: String, date: Date, attributes: Object = [:], exact: Bool = false) {
            guard exact || args.matches(text) else { return }
            if skipped < args.offset {
                skipped += 1
                return
            }
            var item = attributes
            item["date"] = Self.iso(date)
            item["excerpt"] = Self.snippet(text, query: args.query, size: 500)
            rows.append(item)
        }
        if kind == "review" || kind == "guide" {
            let folder = "desktop/briefings-v1"
            let path = try url(folder)
            let names: [String]
            do { names = try FileManager.default.contentsOfDirectory(atPath: path.path) } catch let error
                as CocoaError where error.code == .fileReadNoSuchFile
            { return args.page([]) }
            let suffix = "-\(kind).json"
            let day = args.values["day"] as? String
            for name in names.sorted(by: >) where name.hasSuffix(suffix) && name.count == 10 + suffix.count {
                let date = String(name.prefix(10))
                guard day == nil || day == date,
                    date.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil,
                    let page = try load(folder + "/" + name, as: Brief.self)
                else { continue }
                match(page.body, date: page.generated, attributes: ["day": date, "generated_by_ai": true])
                if rows.count > args.limit { break }
            }
        } else if let desk = try load("desktop/desk-v1.json", as: Desktop.self) {
            switch kind {
            case "todos":
                guard !DreamTransaction.hasPending(home: root.appendingPathComponent("desktop")) else { throw Issue.unavailable }
                let records = try load("memory/library-v1.json", as: [MemoryRecord].self) ?? []
                var snapshot = PersonalDesk(todos: desk.todos, todoNumbers: desk.todoNumbers, taskPairs: desk.taskPairs)
                snapshot.assignTodoNumbers()
                let references = Set(TodoReference.mentions(in: args.query, scoped: true))
                let matches = snapshot.chatTodos(in: records).filter { item in
                    references.isEmpty ? args.matches(item.text) : snapshot.todoNumber(item.id).map(references.contains) == true
                }
                for todo in matches.sorted(by: {
                    $0.created == $1.created ? $0.id.uuidString < $1.id.uuidString : $0.created > $1.created
                }) {
                    guard
                        [todo.created, todo.due, todo.finished].compactMap({ $0 }).contains(where: args.matches(day:))
                    else { continue }
                    var attrs: Object = [
                        "id": todo.id.uuidString, "priority": todo.priority, "done": todo.finished != nil,
                    ]
                    attrs["reference"] = snapshot.todoReference(todo)
                    if todo.actionGroup != nil { attrs["grouped"] = true }
                    attrs["taskDomain"] = todo.taskDomain
                    if includePrivate { attrs["revision"] = AssistantEdits.revision(todo) }
                    if let date = todo.finished { attrs["finished"] = Self.iso(date) }
                    if let date = todo.due { attrs["due"] = Self.iso(date) }
                    match(todo.text, date: todo.created, attributes: attrs, exact: true)
                    if rows.count > args.limit { break }
                }
            case "notes":
                for (key, note) in desk.notes.sorted(by: { $0.key > $1.key }) {
                    guard let epoch = Int(key), !note.isEmpty else { continue }
                    let date = Date(timeIntervalSince1970: Double(epoch))
                    if args.matches(day: date) { match(note, date: date) }
                    if rows.count > args.limit { break }
                }
            case "results":
                for result in (desk.tracking?.results ?? []).sorted(by: { $0.date > $1.date }) {
                    if args.matches(day: result.date) {
                        match(result.text, date: result.date, attributes: ["generated_by_ai": true])
                    }
                    if rows.count > args.limit { break }
                }
            default: throw Issue.invalidArguments
            }
        }
        return args.page(rows)
    }
}
