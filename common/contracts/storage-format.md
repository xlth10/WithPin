# WithPin 跨平台数据约定

Windows 和 macOS 各自使用本地 SQLite 实现，但用户应该看到同一份数据。

## 待办

- `id`、`request_id` 和来源关联 ID 都表示 UUID。
- `title` 是 1–300 个字符的标题。
- `notes` 是可选备注。
- `due_at` 是截止时间，`remind_at` 是提醒时间；两者互不替代。
- 稍后提醒只改变 `remind_at`，保留原截止时间，并记录 `snoozedFrom`。
- `reminderState` 使用 `not_requested`、`pending`、`scheduled`、`failed`。
- 完成待办会记录 `completedAt`，并清除未来提醒。
- `reminderVersion` 用来拒绝已经过期的系统通知操作。
- WithType 使用 `request_id` 幂等提交；同一请求重复提交必须返回同一条待办。

## 便签和文件夹

- 便签正文保存 Markdown 原文，`format` 固定为 `markdown`。
- 便签可以通过 `folderId` 归入一个文件夹。
- 文件夹只支持一层；非空文件夹不能删除。
- 便签的置顶状态和更新时间在两端都保留。

## 备份

- `.withpin` 文件是 SQLite 快照。
- 恢复前先生成安全备份。
- 读取旧版本数据时，新增字段使用默认值，不改变已有标题、正文、时间和来源。
