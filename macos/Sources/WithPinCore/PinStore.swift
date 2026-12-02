import Foundation
import SQLite3

public struct PinSource: Codable, Equatable {
    public var app: String
    public var ref: String?
    public var excerpt: String?

    public init(app: String, ref: String? = nil, excerpt: String? = nil) {
        self.app = app
        self.ref = ref
        self.excerpt = excerpt
    }
}

public struct TaskDraft: Codable, Equatable {
    public var title: String
    public var notes: String
    public var due: Date?
    public var remind: Date?
    public var source: PinSource?

    public init(title: String = "", notes: String = "", due: Date? = nil, remind: Date? = nil, source: PinSource? = nil) {
        self.title = title
        self.notes = notes
        self.due = due
        self.remind = remind
        self.source = source
    }
}

public enum ReminderState: String, Codable, Sendable {
    case notRequested = "not_requested"
    case pending
    case scheduled
    case failed
}

public struct PinTask: Codable, Identifiable, Equatable {
    public var id: UUID
    public var createdAt: Date
    public var completedAt: Date?
    public var draft: TaskDraft
    public var reminderState: ReminderState
    public var snoozedFrom: Date?
    public var reminderError: String?
    public var reminderVersion: Int

    public init(id: UUID = UUID(), createdAt: Date = Date(), completedAt: Date? = nil, draft: TaskDraft,
                reminderState: ReminderState? = nil, snoozedFrom: Date? = nil, reminderError: String? = nil,
                reminderVersion: Int? = nil) {
        self.id = id
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.draft = draft
        self.reminderState = reminderState ?? (draft.remind == nil ? .notRequested : .pending)
        self.snoozedFrom = snoozedFrom
        self.reminderError = reminderError
        self.reminderVersion = reminderVersion ?? (draft.remind == nil ? 0 : 1)
    }

    private enum CodingKeys: String, CodingKey {
        case id, createdAt, completedAt, draft, reminderState, snoozedFrom, reminderError, reminderVersion
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let draft = try container.decode(TaskDraft.self, forKey: .draft)
        id = try container.decode(UUID.self, forKey: .id)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
        self.draft = draft
        reminderState = try container.decodeIfPresent(ReminderState.self, forKey: .reminderState)
            ?? (draft.remind == nil ? .notRequested : .pending)
        snoozedFrom = try container.decodeIfPresent(Date.self, forKey: .snoozedFrom)
        reminderError = try container.decodeIfPresent(String.self, forKey: .reminderError)
        reminderVersion = try container.decodeIfPresent(Int.self, forKey: .reminderVersion)
            ?? (draft.remind == nil ? 0 : 1)
    }

    /// Sort order: timed before untimed -> primary timestamp (due ?? remind) asc
    /// -> explicit due before remind-only -> remind asc -> createdAt desc -> id asc.
    public static func isBefore(_ lhs: PinTask, _ rhs: PinTask) -> Bool {
        let lhsPrimary = lhs.draft.due ?? lhs.draft.remind
        let rhsPrimary = rhs.draft.due ?? rhs.draft.remind
        switch (lhsPrimary, rhsPrimary) {
        case (.some, .none): return true
        case (.none, .some): return false
        case (.none, .none):
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        case (.some(let lTime), .some(let rTime)):
            if lTime != rTime { return lTime < rTime }
            let lhsHasDue = lhs.draft.due != nil
            let rhsHasDue = rhs.draft.due != nil
            if lhsHasDue != rhsHasDue { return lhsHasDue }
            let lRemind = lhs.draft.remind ?? .distantFuture
            let rRemind = rhs.draft.remind ?? .distantFuture
            if lRemind != rRemind { return lRemind < rRemind }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}

public struct PinNote: Codable, Identifiable, Equatable {
    public var id: UUID
    public var title: String
    public var text: String
    public var pinned: Bool
    public var updatedAt: Date
    public var folderId: UUID?
    public var format: String

    public init(id: UUID = UUID(), title: String = "", text: String = "", pinned: Bool = false,
                updatedAt: Date = Date(), folderId: UUID? = nil, format: String = "markdown") {
        self.id = id
        self.title = title
        self.text = text
        self.pinned = pinned
        self.updatedAt = updatedAt
        self.folderId = folderId
        self.format = format
    }

    private enum CodingKeys: String, CodingKey { case id, title, text, pinned, updatedAt, folderId, format }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        folderId = try container.decodeIfPresent(UUID.self, forKey: .folderId)
        format = try container.decodeIfPresent(String.self, forKey: .format) ?? "markdown"
    }

    public var label: String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? (text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "无标题便签") : name
    }
}

public struct PinFolder: Codable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum PinError: LocalizedError {
    case invalid(String)
    case database(String)
    case conflict
    case deleted

    public var errorDescription: String? {
        switch self {
        case .invalid(let message), .database(let message): return message
        case .conflict: return "这次提交已使用不同内容保存。"
        case .deleted: return "这条待办已删除。"
        }
    }
}

/// Owned by the app's main actor. Each connection uses the same task and request ledger.
public final class PinStore {
    private let db: OpaquePointer
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(url: URL, readOnly: Bool = false) throws {
        if !readOnly {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        var pointer: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(url.path, &pointer, flags, nil) == SQLITE_OK, let pointer else {
            sqlite3_close(pointer)
            throw PinError.database("无法打开 WithPin 数据。")
        }
        db = pointer
        sqlite3_busy_timeout(db, 2000)
        encoder.outputFormatting = [.sortedKeys]
        let version = Int(try scalar("PRAGMA user_version") ?? "0") ?? 0
        if version == 0 && !readOnly {
            try transaction {
                try run("CREATE TABLE items (kind TEXT NOT NULL, id TEXT NOT NULL, data TEXT NOT NULL, PRIMARY KEY (kind, id))")
                try run("CREATE TABLE requests (id TEXT PRIMARY KEY, task_id TEXT NOT NULL, payload TEXT NOT NULL)")
                try run("PRAGMA user_version = 2")
            }
        } else if version == 1 {
            if !readOnly { try run("PRAGMA user_version = 2") }
        } else if version != 2 {
            throw PinError.invalid("无法识别这份 WithPin 数据的版本。")
        }
    }

    deinit { sqlite3_close(db) }

    public func tasks() throws -> [PinTask] { try items("task") }
    public func notes() throws -> [PinNote] { try items("note") }
    public func folders() throws -> [PinFolder] { try items("folder") }
    public func task(_ id: UUID) throws -> PinTask? { try item("task", id) }
    public func note(_ id: UUID) throws -> PinNote? { try item("note", id) }

    public func create(_ draft: TaskDraft, requestID: UUID? = nil, now: Date = Date()) throws -> (task: PinTask, replayed: Bool) {
        var draft = draft
        draft.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = try encode(draft)
        return try transaction {
            if let requestID, let row = try rows("SELECT task_id, payload FROM requests WHERE id = ?", [requestID.uuidString.uppercased()]).first {
                guard row[1] == payload else { throw PinError.conflict }
                guard let id = UUID(uuidString: row[0]), let task = try task(id) else { throw PinError.deleted }
                return (task, true)
            }
            try validate(draft, now: now)
            let task = PinTask(createdAt: now, draft: draft)
            try put("task", task.id, task)
            if let requestID {
                try run("INSERT INTO requests (id,task_id,payload) VALUES (?,?,?)",
                        [requestID.uuidString.uppercased(), task.id.uuidString, payload])
            }
            return (task, false)
        }
    }

    public func update(_ task: PinTask, now: Date = Date()) throws -> PinTask {
        guard let previous = try self.task(task.id) else { throw PinError.deleted }
        var updated = task
        updated.draft.title = task.draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        try validate(updated.draft, now: updated.draft.remind == previous.draft.remind ? nil : now)
        if updated.draft.remind != previous.draft.remind {
            updated.reminderVersion = max(previous.reminderVersion, 0) + 1
            updated.reminderError = nil
            updated.snoozedFrom = nil
        }
        if updated.completedAt != nil || updated.draft.remind == nil {
            updated.reminderState = .notRequested
        } else if updated.draft.remind != previous.draft.remind {
            updated.reminderState = updated.draft.remind.map { $0 > now } == true ? .pending : previous.reminderState
        } else {
            updated.reminderState = previous.reminderState
        }
        try put("task", updated.id, updated)
        return updated
    }

    public func complete(_ id: UUID, completed: Bool, now: Date = Date()) throws -> PinTask {
        guard var task = try task(id) else { throw PinError.deleted }
        task.completedAt = completed ? now : nil
        if completed {
            task.draft.remind = nil
            task.reminderState = .notRequested
            task.reminderVersion = max(task.reminderVersion, 0) + 1
            task.reminderError = nil
        } else {
            task.reminderState = .notRequested
        }
        try put("task", task.id, task)
        return task
    }

    public func snooze(_ id: UUID, minutes: Int, now: Date = Date()) throws -> PinTask {
        guard [10, 30, 60].contains(minutes) else { throw PinError.invalid("稍后提醒时间无效。") }
        guard var task = try task(id) else { throw PinError.deleted }
        guard task.completedAt == nil else { throw PinError.invalid("已完成的待办不能再提醒。") }
        if task.snoozedFrom == nil, let previous = task.draft.remind { task.snoozedFrom = previous }
        task.draft.remind = now.addingTimeInterval(Double(minutes) * 60)
        task.reminderState = .pending
        task.reminderVersion = max(task.reminderVersion, 0) + 1
        task.reminderError = nil
        try put("task", task.id, task)
        return task
    }

    public func setReminderState(_ state: ReminderState, for id: UUID, matching draft: TaskDraft, error: String? = nil) throws {
        guard var task = try task(id), task.completedAt == nil, task.draft == draft else { return }
        task.reminderState = state
        if let error { task.reminderError = String(error.prefix(300)) }
        else if state != .failed { task.reminderError = nil }
        try put("task", id, task)
    }

    public func searchTasks(_ term: String) throws -> [PinTask] {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase
        return try tasks().filter { task in
            query.isEmpty || [task.draft.title, task.draft.notes, task.draft.source?.app, task.draft.source?.excerpt]
                .compactMap { $0 }.joined(separator: "\n").localizedLowercase.contains(query)
        }
    }

    public func review() throws -> [PinTask] {
        try tasks().filter { $0.completedAt != nil }.sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
    }

    public func save(_ note: PinNote) throws {
        guard note.title.count <= 300, note.text.utf8.count <= 200_000 else { throw PinError.invalid("便签太长，请缩短后重试。") }
        guard note.format == "markdown" else { throw PinError.invalid("便签格式无效。") }
        if let folderId = note.folderId, try item("folder", folderId) as PinFolder? == nil {
            throw PinError.invalid("便签文件夹无效。")
        }
        try put("note", note.id, note)
    }

    public func createFolder(_ name: String, now: Date = Date()) throws -> PinFolder {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 80, title.utf8.count <= 240 else {
            throw PinError.invalid("请输入 1–80 个字符的文件夹名称。")
        }
        guard try !folders().contains(where: { $0.name.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) else {
            throw PinError.invalid("已经有同名文件夹。")
        }
        let folder = PinFolder(name: title, createdAt: now, updatedAt: now)
        try put("folder", folder.id, folder)
        return folder
    }

    public func renameFolder(_ id: UUID, name: String, now: Date = Date()) throws -> PinFolder {
        guard var folder = try item("folder", id) as PinFolder? else { throw PinError.deleted }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 80, title.utf8.count <= 240 else {
            throw PinError.invalid("请输入 1–80 个字符的文件夹名称。")
        }
        guard try !folders().contains(where: { $0.id != folder.id && $0.name.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) else {
            throw PinError.invalid("已经有同名文件夹。")
        }
        folder.name = title
        folder.updatedAt = now
        try put("folder", folder.id, folder)
        return folder
    }

    public func deleteFolder(_ id: UUID) throws {
        guard try item("folder", id) as PinFolder? != nil else { throw PinError.deleted }
        guard try !notes().contains(where: { $0.folderId == id }) else { throw PinError.invalid("请先移出文件夹里的便签。") }
        try remove("folder", id)
    }

    public func deleteTask(_ id: UUID) throws { try remove("task", id) }
    public func deleteNote(_ id: UUID) throws { try remove("note", id) }

    public func export(to url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { throw PinError.invalid("请选择新的备份文件名。") }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".withpin-\(UUID()).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let snapshot = try PinStore(url: temporary)
        try copy(from: db, to: snapshot.db)
        try FileManager.default.moveItem(at: temporary, to: url)
    }

    public static func backupSummary(at url: URL) throws -> (tasks: Int, notes: Int) {
        let snapshot = try PinStore(url: url, readOnly: true)
        return try snapshot.validatedSummary()
    }

    public func restore(from url: URL, safetyBackup: URL) throws {
        let snapshot = try PinStore(url: url, readOnly: true)
        _ = try snapshot.validatedSummary()
        try export(to: safetyBackup)
        try copy(from: snapshot.db, to: db)
        try run("PRAGMA user_version = 2")
    }

    private func validatedSummary() throws -> (tasks: Int, notes: Int) {
        guard try scalar("PRAGMA integrity_check(1)") == "ok" else { throw PinError.invalid("备份文件已损坏。") }
        _ = try scalar("SELECT count(*) FROM requests")
        return (try tasks().count, try notes().count)
    }

    private func copy(from source: OpaquePointer, to target: OpaquePointer) throws {
        guard let backup = sqlite3_backup_init(target, "main", source, "main") else { throw failure(target) }
        let result = sqlite3_backup_step(backup, -1)
        let finished = sqlite3_backup_finish(backup)
        guard result == SQLITE_DONE, finished == SQLITE_OK else { throw failure(target) }
    }

    private func validate(_ draft: TaskDraft, now: Date?) throws {
        guard !draft.title.isEmpty, draft.title.count <= 300, draft.title.utf8.count <= 3000 else {
            throw PinError.invalid("请输入 1–300 个字符的待办标题。")
        }
        guard draft.notes.utf8.count <= 30_000, (draft.source?.excerpt?.utf8.count ?? 0) <= 6000 else {
            throw PinError.invalid("备注或原文摘录太长。")
        }
        if let now, let remind = draft.remind, remind <= now { throw PinError.invalid("请选择未来的提醒时间。") }
    }

    private func encode<T: Encodable>(_ value: T) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }

    private func items<T: Decodable>(_ kind: String) throws -> [T] {
        try rows("SELECT data FROM items WHERE kind = ?", [kind]).map { try decoder.decode(T.self, from: Data($0[0].utf8)) }
    }

    private func item<T: Decodable>(_ kind: String, _ id: UUID) throws -> T? {
        try rows("SELECT data FROM items WHERE kind = ? AND id = ?", [kind, id.uuidString.uppercased()]).first.map {
            try decoder.decode(T.self, from: Data($0[0].utf8))
        }
    }

    private func put<T: Encodable>(_ kind: String, _ id: UUID, _ value: T) throws {
        try run("INSERT OR REPLACE INTO items (kind,id,data) VALUES (?,?,?)", [kind, id.uuidString.uppercased(), encode(value)])
    }

    private func remove(_ kind: String, _ id: UUID) throws {
        try run("DELETE FROM items WHERE kind = ? AND id = ?", [kind, id.uuidString.uppercased()])
    }

    private func transaction<T>(_ work: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do {
            let result = try work()
            try run("COMMIT")
            return result
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private func failure(_ handle: OpaquePointer? = nil) -> PinError {
        .database(String(cString: sqlite3_errmsg(handle ?? db)))
    }

    private func run(_ sql: String, _ args: [String] = []) throws { _ = try rows(sql, args) }
    private func scalar(_ sql: String) throws -> String? { try rows(sql).first?.first }

    private func rows(_ sql: String, _ args: [String] = []) throws -> [[String]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(statement) }
        for (index, value) in args.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, transient) == SQLITE_OK else { throw failure() }
        }
        var result: [[String]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return result
            case SQLITE_ROW:
                result.append((0..<sqlite3_column_count(statement)).map { index in
                    sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
                })
            default: throw failure()
            }
        }
    }
}
