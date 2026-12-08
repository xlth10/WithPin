import AppKit
import SwiftUI
import UserNotifications
import WithPinCore

struct PinDisplay: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let name: String
    let width: Int
    let height: Int
    let isPrimary: Bool

    var label: String { "\(name) · \(width)×\(height)\(isPrimary ? " · 主屏" : "")" }
}

enum PinDisplayMode: String { case follow, fixed }

@MainActor
final class PinModel: ObservableObject {
    static let notificationCategory = "WITHPIN_TASK_REMINDER"
    static let completeAction = "WITHPIN_COMPLETE"
    static let snooze10Action = "WITHPIN_SNOOZE_10"
    static let snooze30Action = "WITHPIN_SNOOZE_30"
    static let snooze60Action = "WITHPIN_SNOOZE_60"

    @Published private(set) var tasks: [PinTask] = []
    @Published private(set) var notes: [PinNote] = []
    @Published private(set) var folders: [PinFolder] = []
    @Published var tab: PinTab = .tasks
    @Published var route: PinRoute = .list
    @Published var side: PinSide = .right { didSet { defaults.set(side.rawValue, forKey: "side") } }
    @Published private(set) var displayMode: PinDisplayMode
    @Published private(set) var displayID: CGDirectDisplayID?
    @Published private(set) var displays: [PinDisplay] = []
    @Published var pinned = false { didSet { defaults.set(pinned, forKey: "pinned") } }
    @Published private(set) var linked = false
    @Published var notice = ""
    @Published var toast: PinToast?
    @Published private(set) var backupLabel = "暂无自动备份"
    @Published private(set) var ready = false

    private var database: PinStore?
    private var bridge: PinMCP?
    private var toastTask: Task<Void, Never>?
    private var notificationJobs = [UUID: (UUID, Task<Void, Never>)]()
    private let notifications = UNUserNotificationCenter.current()
    private let root: URL
    private let defaults: UserDefaults
    private var backups: URL { root.appendingPathComponent("Backups", isDirectory: true) }

    init(root: URL, defaults: UserDefaults = .standard) {
        self.root = root
        self.defaults = defaults
        let savedDisplay = (defaults.object(forKey: "display") as? NSNumber)?.uint32Value
        displayID = savedDisplay
        // The previous display picker only wrote this ID after an explicit selection.
        displayMode = defaults.string(forKey: "displayMode").flatMap(PinDisplayMode.init(rawValue:))
            ?? (savedDisplay == nil ? .follow : .fixed)
        side = PinSide(rawValue: defaults.string(forKey: "side") ?? "") ?? .right
        pinned = defaults.bool(forKey: "pinned")
    }

    func setDisplay(_ id: CGDirectDisplayID?) {
        let mode: PinDisplayMode = id == nil ? .follow : .fixed
        displayID = id
        displayMode = mode
        defaults.set(id.map { NSNumber(value: $0) }, forKey: "display")
        defaults.set(mode.rawValue, forKey: "displayMode")
    }

    func refreshDisplays() {
        displays = NSScreen.screens.compactMap { screen in
            guard let id = screen.pinDisplayID else { return nil }
            let mode = CGDisplayCopyDisplayMode(id)
            return PinDisplay(id: id, name: screen.localizedName,
                              width: mode?.pixelWidth ?? CGDisplayPixelsWide(id),
                              height: mode?.pixelHeight ?? CGDisplayPixelsHigh(id),
                              isPrimary: id == CGMainDisplayID())
        }
    }

    func start() {
        do {
            let database = try PinStore(url: root.appendingPathComponent("WithPin.sqlite"))
            self.database = database
            try refresh()
            ready = true
            registerNotificationActions()
            if defaults.bool(forKey: "withTypeAllowed") { setLink(true) }
            automaticBackup()
            Task { await reconcileNotifications() }
        } catch { presentToast("无法读取本机数据：\(error.localizedDescription)", isError: true) }
    }

    private func registerNotificationActions() {
        let actions = [
            UNNotificationAction(identifier: Self.completeAction, title: "完成", options: [.authenticationRequired]),
            UNNotificationAction(identifier: Self.snooze10Action, title: "10 分钟后", options: []),
            UNNotificationAction(identifier: Self.snooze30Action, title: "30 分钟后", options: []),
            UNNotificationAction(identifier: Self.snooze60Action, title: "1 小时后", options: [])
        ]
        notifications.setNotificationCategories([
            UNNotificationCategory(identifier: Self.notificationCategory, actions: actions, intentIdentifiers: [], options: [])
        ])
    }

    private func store() throws -> PinStore {
        guard let database, ready else { throw PinError.database("本机数据尚未准备好。") }
        return database
    }

    func refresh() throws {
        guard let database else { return }
        tasks = try database.tasks().sorted { $0.createdAt > $1.createdAt }
        notes = try database.notes().sorted { left, right in
            left.pinned == right.pinned ? left.updatedAt > right.updatedAt : left.pinned
        }
        folders = try database.folders().sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func task(_ id: UUID) -> PinTask? { tasks.first { $0.id == id } }
    func note(_ id: UUID) -> PinNote? { notes.first { $0.id == id } }

    func show(_ id: UUID) {
        tab = .tasks
        if tasks.contains(where: { $0.id == id }) {
            route = .task(id)
        } else {
            route = .list
            presentToast("这条待办已删除或无法找到。", isError: true)
        }
    }

    func showNote(_ id: UUID) {
        tab = .notes
        if notes.contains(where: { $0.id == id }) {
            route = .note(id)
        } else {
            route = .list
            presentToast("这张便签已删除或无法找到。", isError: true)
        }
    }

    func presentToast(_ text: String, isError: Bool = false, actionLabel: String? = nil, action: (() -> Void)? = nil) {
        toastTask?.cancel()
        let item = PinToast(text: text, isError: isError, actionLabel: actionLabel, action: action)
        toast = item
        notice = ""
        let delay: Duration = actionLabel != nil || isError ? .seconds(4.5) : .seconds(2.6)
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, self?.toast?.id == item.id else { return }
            self?.toast = nil
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        toast = nil
        notice = ""
    }

    func haptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern = .generic) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    @discardableResult func save(_ draft: TaskDraft, editing: UUID? = nil, stayOnList: Bool = false) -> PinTask? {
        do {
            let database = try store()
            let task: PinTask
            if let editing {
                guard var prior = try database.task(editing) else { throw PinError.deleted }
                prior.draft = draft
                task = try database.update(prior)
            } else {
                task = try database.create(draft).task
            }
            try refresh()
            if !stayOnList { show(task.id) }
            automaticBackup(changed: true)
            if task.reminderState == .pending || draft.remind == nil || task.completedAt != nil {
                queueReminder(task.id, ask: true)
            }
            return task
        } catch {
            presentToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    func complete(_ task: PinTask, allowUndo: Bool = false) {
        do {
            let wasCompleted = task.completedAt != nil
            _ = try store().complete(task.id, completed: !wasCompleted)
            queueReminder(task.id)
            try refresh()
            automaticBackup(changed: true)
            haptic()
            if allowUndo && !wasCompleted {
                let taskID = task.id
                presentToast("已完成「\(String(task.draft.title.prefix(16)))」", actionLabel: "撤销") { [weak self] in
                    guard let self, let current = self.task(taskID) else { return }
                    self.complete(current, allowUndo: false)
                }
            }
        } catch { presentToast(error.localizedDescription, isError: true) }
    }

    func moveToToday(_ task: PinTask) {
        var draft = task.draft
        draft.due = Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: Date())
        if save(draft, editing: task.id, stayOnList: true) != nil {
            haptic()
            presentToast("已安排到今天")
        }
    }

    func deleteTask(_ id: UUID) {
        do {
            try store().deleteTask(id)
            queueReminder(id)
            try refresh()
            route = .list
            automaticBackup(changed: true)
            presentToast("待办已删除")
        } catch { presentToast(error.localizedDescription, isError: true) }
    }

    @discardableResult func snooze(_ id: UUID, minutes: Int) -> Bool {
        do {
            _ = try store().snooze(id, minutes: minutes)
            queueReminder(id)
            try refresh()
            haptic()
            presentToast("已推迟提醒到 \(Date().addingTimeInterval(Double(minutes) * 60).formatted(date: .omitted, time: .shortened))")
            automaticBackup(changed: true)
            return true
        } catch {
            presentToast(error.localizedDescription, isError: true)
            return false
        }
    }

    func review() -> [PinTask] { (try? database?.review()) ?? tasks.filter { $0.completedAt != nil } }

    @discardableResult func save(_ note: PinNote, publish: Bool = true, runBackup: Bool = true) -> Bool {
        do {
            var updated = note
            updated.updatedAt = Date()
            try store().save(updated)
            if publish {
                var next = notes
                if let index = next.firstIndex(where: { $0.id == updated.id }) {
                    next[index] = updated
                } else {
                    next.append(updated)
                }
                next.sort { left, right in
                    left.pinned == right.pinned ? left.updatedAt > right.updatedAt : left.pinned
                }
                notes = next
            }
            if runBackup {
                automaticBackup(changed: true)
            } else {
                defaults.set(true, forKey: "backupDirty")
            }
            return true
        } catch {
            presentToast(error.localizedDescription, isError: true)
            return false
        }
    }

    func syncNotes() {
        guard let database else { return }
        if let latest = try? database.notes() {
            notes = latest.sorted { left, right in
                left.pinned == right.pinned ? left.updatedAt > right.updatedAt : left.pinned
            }
        }
        automaticBackup()
    }

    func deleteNote(_ id: UUID) {
        do {
            try store().deleteNote(id)
            try refresh()
            route = .list
            automaticBackup(changed: true)
            presentToast("便签已删除")
        } catch { presentToast(error.localizedDescription, isError: true) }
    }

    @discardableResult func createFolder(_ name: String) -> Bool {
        do { _ = try store().createFolder(name); try refresh(); automaticBackup(changed: true); presentToast("文件夹已创建"); return true }
        catch { presentToast(error.localizedDescription, isError: true); return false }
    }

    @discardableResult func renameFolder(_ folder: PinFolder, name: String) -> Bool {
        do { _ = try store().renameFolder(folder.id, name: name); try refresh(); automaticBackup(changed: true); presentToast("文件夹已重命名"); return true }
        catch { presentToast(error.localizedDescription, isError: true); return false }
    }

    func deleteFolder(_ folder: PinFolder) {
        do { try store().deleteFolder(folder.id); try refresh(); automaticBackup(changed: true); presentToast("文件夹已删除") }
        catch { presentToast(error.localizedDescription, isError: true) }
    }

    func setLink(_ enabled: Bool) {
        guard enabled else {
            bridge?.stop()
            bridge = nil
            linked = false
            defaults.set(false, forKey: "withTypeAllowed")
            return
        }
        guard ready, bridge == nil else { return }
        do {
            bridge = try PinMCP(create: { [weak self] arguments in
                guard let self, self.linked else { throw PinError.invalid("WithPin 的连接已断开。") }
                return try await self.createFromWithType(arguments)
            }, disconnected: { [weak self] in
                guard let self else { return }
                self.linked = false
                self.defaults.set(false, forKey: "withTypeAllowed")
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(100))
                    self.setLink(false)
                }
            }, onFailure: { [weak self] message in
                self?.setLink(false)
                self?.presentToast(message, isError: true)
            })
            linked = true
            defaults.set(true, forKey: "withTypeAllowed")
        } catch { presentToast(error.localizedDescription, isError: true) }
    }

    private func createFromWithType(_ input: CreateTaskArguments) async throws -> (id: UUID, reminder: ReminderState) {
        let database = try store()
        let created = try database.create(input.draft(), requestID: input.requestID)
        let id = created.task.id
        if !created.replayed {
            try? refresh()
            automaticBackup(changed: true)
        }
        if created.task.reminderState == .pending, notificationJobs[id] == nil,
           created.task.draft.remind.map({ $0 > Date() }) == true {
            queueReminder(id, ask: true)
        }
        await notificationJobs[id]?.1.value
        let status = (try? database.task(id))?.reminderState ?? (created.task.draft.remind == nil ? .notRequested : .failed)
        return (id, status)
    }

    func queueReminder(_ id: UUID, ask: Bool = false) {
        let predecessor = notificationJobs[id]?.1
        let key = UUID()
        notificationJobs[id] = (key, Task { @MainActor [weak self] in
            await predecessor?.value
            guard let self else { return }
            await self.applyReminder(id, ask: ask)
            if self.notificationJobs[id]?.0 == key { self.notificationJobs.removeValue(forKey: id) }
        })
    }

    private func applyReminder(_ id: UUID, ask: Bool) async {
        let key = id.uuidString
        guard let database else { return }
        guard let task = try? database.task(id), task.completedAt == nil, let date = task.draft.remind else {
            notifications.removePendingNotificationRequests(withIdentifiers: [key])
            return
        }
        guard date > Date() else {
            try? database.setReminderState(.failed, for: id, matching: task.draft, error: "提醒时间已过。")
            try? refresh()
            return
        }
        notifications.removePendingNotificationRequests(withIdentifiers: [key])
        do {
            if ask, await notifications.notificationSettings().authorizationStatus == .notDetermined {
                _ = try await notifications.requestAuthorization(options: [.alert, .sound])
            }
            let settings = await notifications.notificationSettings()
            guard [.authorized, .provisional].contains(settings.authorizationStatus), date > Date() else {
                throw PinError.invalid("系统通知权限未开启，或提醒时间已过。")
            }
            let content = UNMutableNotificationContent()
            content.title = task.draft.title
            content.body = task.draft.due.map { "截止 \($0.formatted(date: .numeric, time: .shortened))" } ?? "WithPin · 待办提醒"
            content.sound = .default
            content.categoryIdentifier = Self.notificationCategory
            content.userInfo = ["task": key, "version": task.reminderVersion]
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
            try await notifications.add(UNNotificationRequest(identifier: key, content: content, trigger: trigger))
            try database.setReminderState(.scheduled, for: id, matching: task.draft)
        } catch {
            try? database.setReminderState(.failed, for: id, matching: task.draft, error: error.localizedDescription)
        }
        try? refresh()
    }

    func handleNotification(action: String, id: UUID, version: Int?) {
        guard let task = task(id) else { return }
        if let version, version != task.reminderVersion || task.completedAt != nil {
            presentToast(task.completedAt != nil ? "这条待办已经完成。" : "这条提醒已经更新。")
            return
        }
        switch action {
        case Self.completeAction:
            complete(task, allowUndo: true)
        case Self.snooze10Action:
            _ = snooze(id, minutes: 10)
        case Self.snooze30Action:
            _ = snooze(id, minutes: 30)
        case Self.snooze60Action:
            _ = snooze(id, minutes: 60)
        default:
            show(id)
        }
    }

    private func reconcileNotifications() async {
        let existing = Set(await notifications.pendingNotificationRequests().map(\.identifier))
        let allowed = [.authorized, .provisional].contains(await notifications.notificationSettings().authorizationStatus)
        for task in tasks where task.completedAt == nil && task.draft.remind.map({ $0 > Date() }) == true {
            if notificationJobs[task.id] == nil && (!allowed || !existing.contains(task.id.uuidString) || task.reminderState != .scheduled) {
                queueReminder(task.id)
            }
        }
    }

    private func backupURL(prefix: String) -> URL {
        let date = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        return backups.appendingPathComponent("\(prefix)-\(date)-\(UUID().uuidString.prefix(6)).withpin")
    }

    private func automaticBackup(changed: Bool = false) {
        if changed { defaults.set(true, forKey: "backupDirty") }
        guard let database else { return }
        do {
            try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
            let snapshots = try FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("自动-") }.sorted { $0.lastPathComponent > $1.lastPathComponent }
            let today = Calendar.current.startOfDay(for: Date())
            if let last = defaults.object(forKey: "lastBackup") as? Date, !snapshots.isEmpty {
                backupLabel = last.formatted(date: .numeric, time: .shortened)
                if last >= today { return }
            }
            guard defaults.bool(forKey: "backupDirty") || (!tasks.isEmpty || !notes.isEmpty) && snapshots.isEmpty else { return }
            try database.export(to: backupURL(prefix: "自动"))
            defaults.set(Date(), forKey: "lastBackup")
            defaults.set(false, forKey: "backupDirty")
            backupLabel = Date().formatted(date: .numeric, time: .shortened)
            for old in snapshots.dropFirst(6) { try? FileManager.default.removeItem(at: old) }
        } catch { backupLabel = "自动备份失败：\(error.localizedDescription)" }
    }

    func checkBackup() { automaticBackup() }

    func exportBackup() {
        let picker = NSSavePanel()
        picker.nameFieldStringValue = "WithPin-\(Date.now.formatted(.iso8601.year().month().day())).withpin"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        do { try store().export(to: url); presentToast("备份已导出") }
        catch { presentToast(error.localizedDescription, isError: true) }
    }

    func revealBackups() { NSWorkspace.shared.open(backups) }

    func restoreBackup() {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = false
        guard picker.runModal() == .OK, let url = picker.url else { return }
        do {
            let database = try store()
            let counts = try PinStore.backupSummary(at: url)
            let alert = NSAlert()
            alert.messageText = "恢复这份备份？"
            alert.informativeText = "这份备份包含 \(counts.tasks) 条待办和 \(counts.notes) 张便签。当前内容会先备份，然后被替换。"
            alert.addButton(withTitle: "恢复")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            guard notificationJobs.isEmpty else { throw PinError.invalid("提醒正在更新，请稍后再恢复。") }
            try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
            try database.restore(from: url, safetyBackup: backupURL(prefix: "恢复前"))
            notifications.removeAllPendingNotificationRequests()
            try refresh()
            route = .list
            for task in tasks where task.completedAt == nil && task.draft.remind.map({ $0 > Date() }) == true {
                queueReminder(task.id)
            }
            presentToast("已恢复 \(counts.tasks) 条待办和 \(counts.notes) 张便签")
        } catch { presentToast("恢复失败：\(error.localizedDescription)", isError: true) }
    }
}

extension NSScreen {
    var pinDisplayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

struct PinToast: Identifiable {
    let id = UUID()
    let text: String
    let isError: Bool
    let actionLabel: String?
    let action: (() -> Void)?
}

enum PinSide: String, CaseIterable { case left, right }
enum PinTab: String, CaseIterable { case tasks = "待办", notes = "便签" }
enum PinRoute: Equatable { case list, newTask(TaskDraft), task(UUID), newNote, note(UUID), settings }
