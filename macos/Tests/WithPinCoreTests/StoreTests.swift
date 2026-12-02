import Foundation
import XCTest
import WithPinCore

final class StoreTests: XCTestCase {
    func testRetryAfterReopeningReturnsOneTaskAndRejectsChangedPayload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("items.sqlite")
        let request = UUID()
        let initial = try PinStore(url: database).create(
            TaskDraft(title: "发客户反馈", source: PinSource(app: "WithType", excerpt: "整理好后发给小王")), requestID: request
        )
        let reopened = try PinStore(url: database)
        let replay = try reopened.create(
            TaskDraft(title: "发客户反馈", source: PinSource(app: "WithType", excerpt: "整理好后发给小王")), requestID: request
        )
        XCTAssertEqual(initial.task.id, replay.task.id)
        XCTAssertTrue(replay.replayed)
        XCTAssertEqual(try reopened.tasks().count, 1)
        XCTAssertThrowsError(try reopened.create(TaskDraft(title: "另一个任务"), requestID: request))
    }

    func testRestoringSnapshotKeepsNotesAndRequestIDs() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try PinStore(url: directory.appendingPathComponent("items.sqlite"))
        let snapshot = directory.appendingPathComponent("snapshot.withpin")
        let safetyBackup = directory.appendingPathComponent("before-restore.withpin")
        let request = UUID()
        let draft = TaskDraft(title: "整理反馈")
        let saved = try store.create(draft, requestID: request)
        var note = PinNote()
        note.text = "会议纪要"
        try store.save(note)
        try store.export(to: snapshot)

        try store.deleteNote(note.id)
        _ = try store.create(TaskDraft(title: "备份后新增"))
        try store.restore(from: snapshot, safetyBackup: safetyBackup)

        XCTAssertEqual(try PinStore.backupSummary(at: safetyBackup).tasks, 2)
        XCTAssertEqual(try store.notes(), [note])
        XCTAssertEqual(try store.tasks().count, 1)
        let replay = try store.create(draft, requestID: request)
        XCTAssertTrue(replay.replayed)
        XCTAssertEqual(replay.task.id, saved.task.id)
    }
}

extension StoreTests {
    func testSnoozeCompletionReviewAndFolders() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = try PinStore(url: directory.appendingPathComponent("items.sqlite"))
        let created = try store.create(TaskDraft(title: "准备演示", due: now.addingTimeInterval(86_400), remind: now.addingTimeInterval(3_600)), now: now)

        let snoozed = try store.snooze(created.task.id, minutes: 30, now: now)
        XCTAssertEqual(snoozed.draft.due, now.addingTimeInterval(86_400))
        XCTAssertEqual(snoozed.draft.remind, now.addingTimeInterval(1_800))
        XCTAssertEqual(snoozed.snoozedFrom, now.addingTimeInterval(3_600))

        let completed = try store.complete(created.task.id, completed: true, now: now.addingTimeInterval(2_000))
        XCTAssertNotNil(completed.completedAt)
        XCTAssertNil(completed.draft.remind)
        XCTAssertEqual(completed.reminderState, .notRequested)
        XCTAssertEqual(try store.review().first?.id, created.task.id)

        let folder = try store.createFolder("项目资料", now: now)
        var note = PinNote(title: "会议纪要", text: "# 结论\n\n- [ ] 跟进", pinned: false, updatedAt: now, folderId: folder.id)
        try store.save(note)
        XCTAssertEqual(try store.notes().first?.folderId, folder.id)
        XCTAssertThrowsError(try store.deleteFolder(folder.id))
        note.folderId = nil
        try store.save(note)
        XCTAssertNoThrow(try store.deleteFolder(folder.id))
    }

    func testV1DataReadsWithV2Defaults() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("items.sqlite")
        let store = try PinStore(url: database)
        let created = try store.create(TaskDraft(title: "旧数据"))
        try store.setReminderState(.scheduled, for: created.task.id, matching: created.task.draft)
        try store.export(to: directory.appendingPathComponent("snapshot.withpin"))

        let reopened = try PinStore(url: database)
        let task = try reopened.task(created.task.id)
        XCTAssertEqual(task?.reminderVersion, 0)
        XCTAssertNil(task?.snoozedFrom)
        XCTAssertNil(task?.reminderError)
        XCTAssertEqual(try reopened.notes(), [])
        XCTAssertEqual(try reopened.folders(), [])
    }

    func testTaskSortingOrdersByDueThenRemindThenUntimedBottom() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let untimedOld = PinTask(createdAt: base, draft: TaskDraft(title: "无时间-早"))
        let untimedNew = PinTask(createdAt: base.addingTimeInterval(100), draft: TaskDraft(title: "无时间-晚"))
        let dueLate = PinTask(createdAt: base, draft: TaskDraft(title: "晚截止", due: base.addingTimeInterval(7200)))
        let dueSameNoRemind = PinTask(createdAt: base, draft: TaskDraft(title: "同截止-无提醒", due: base.addingTimeInterval(3600)))
        let dueSameLateRemind = PinTask(createdAt: base, draft: TaskDraft(title: "同截止-晚提醒", due: base.addingTimeInterval(3600), remind: base.addingTimeInterval(3000)))
        let dueSameEarlyRemind = PinTask(createdAt: base, draft: TaskDraft(title: "同截止-早提醒", due: base.addingTimeInterval(3600), remind: base.addingTimeInterval(1800)))
        let remindOnlyAtSamePrimary = PinTask(createdAt: base, draft: TaskDraft(title: "仅提醒", remind: base.addingTimeInterval(3600)))

        let sorted = [untimedOld, dueLate, remindOnlyAtSamePrimary, dueSameNoRemind, untimedNew, dueSameLateRemind, dueSameEarlyRemind]
            .sorted(by: PinTask.isBefore)
        XCTAssertEqual(
            sorted.map(\.draft.title),
            ["同截止-早提醒", "同截止-晚提醒", "同截止-无提醒", "仅提醒", "晚截止", "无时间-晚", "无时间-早"]
        )
    }
}
