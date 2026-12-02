const { DatabaseSync } = require('node:sqlite');
const { randomUUID } = require('node:crypto');
const { existsSync } = require('node:fs');

const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const historyURL = /^withtype:\/\/history\/[A-Za-z0-9_-]{1,100}$/;
const epoch = 978307200000;
const timestamp = (ms = Date.now()) => (ms - epoch) / 1000;
const toISO = value => value == null ? undefined : new Date(Math.round(value * 1000) + epoch).toISOString();
const bytes = value => Buffer.byteLength(value);
const timestampPattern = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,3})?(?:Z|[+-]\d\d:\d\d)$/i;
const reminderStates = ['not_requested', 'pending', 'scheduled', 'failed'];

function date(value) {
  if (value == null || value === '') return undefined;
  if (typeof value !== 'string' || !timestampPattern.test(value) || !Number.isFinite(Date.parse(value))) {
    throw new Error('请填写有效的日期和时间。');
  }
  return timestamp(Date.parse(value));
}

function draft(input = {}) {
  const title = typeof input.title === 'string' ? input.title.trim() : '';
  if (!title || [...title].length > 300 || bytes(title) > 3000) {
    throw new Error('请输入 1–300 个字符的待办标题。');
  }
  const notes = input.notes ?? '';
  if (typeof notes !== 'string' || bytes(notes) > 30000) throw new Error('备注太长。');
  const { source } = input;
  if (source != null && (typeof source.app !== 'string' || !source.app.trim() || bytes(source.app) > 200 ||
      (source.ref != null && (typeof source.ref !== 'string' || bytes(source.ref) > 1000)) ||
      (source.excerpt != null && (typeof source.excerpt !== 'string' || bytes(source.excerpt) > 6000)))) {
    throw new Error('请核对原文出处或缩短摘录。');
  }
  return {
    title,
    notes,
    due: date(input.due_at),
    remind: date(input.remind_at),
    source: source == null ? undefined : {
      app: source.app,
      ref: source.ref ?? undefined,
      excerpt: source.excerpt ?? undefined,
    },
  };
}

function taskView(task, { includeCompletedAt = false } = {}) {
  const { title, notes, due, remind, source } = task.draft;
  const value = {
    id: task.id.toLowerCase(),
    title,
    notes,
    source,
    due_at: toISO(due),
    remind_at: toISO(remind),
    created_at: toISO(task.createdAt),
    completed: task.completedAt != null,
    reminder_status: task.reminderState,
  };
  if (task.snoozedFrom != null) value.reminder_snoozed_from = toISO(task.snoozedFrom);
  if (task.reminderError) value.reminder_error = task.reminderError;
  if (includeCompletedAt && task.completedAt != null) value.completed_at = toISO(task.completedAt);
  return value;
}

function canonical(value) {
  return JSON.stringify(value, (_, item) => item && typeof item === 'object' && !Array.isArray(item)
    ? Object.fromEntries(Object.keys(item).sort().map(key => [key, item[key]])) : item);
}

function normalizeTask(item) {
  const task = { ...item };
  task.draft = task.draft || {};
  if (!reminderStates.includes(task.reminderState)) task.reminderState = task.draft.remind == null ? 'not_requested' : 'pending';
  if (task.reminderVersion == null) task.reminderVersion = 0;
  return task;
}

function normalizeNote(item) {
  return { ...item };
}

class Store {
  constructor(file) {
    this.db = new DatabaseSync(file);
    try {
      this.db.exec('PRAGMA busy_timeout = 2000; PRAGMA trusted_schema = OFF');
      const { user_version } = this.db.prepare('PRAGMA user_version').get();
      if (user_version === 0) {
        this.atomic(() => this.db.exec(`
          CREATE TABLE items (kind TEXT NOT NULL, id TEXT NOT NULL, data TEXT NOT NULL, PRIMARY KEY (kind, id));
          CREATE TABLE requests (id TEXT PRIMARY KEY, task_id TEXT NOT NULL, payload TEXT NOT NULL);
          PRAGMA user_version = 2;
        `));
      } else if (user_version === 1) {
        this.atomic(() => this.db.exec('PRAGMA user_version = 2'));
      } else if (user_version !== 2) {
        throw new Error('无法识别这份 WithPin 数据的版本。');
      }
    } catch (error) {
      this.db.close();
      throw error;
    }
  }

  atomic(operation) {
    this.db.exec('BEGIN IMMEDIATE');
    try {
      const result = operation();
      this.db.exec('COMMIT');
      return result;
    } catch (error) {
      this.db.exec('ROLLBACK');
      throw error;
    }
  }

  read(kind, id) {
    if (typeof id !== 'string' || !uuid.test(id)) throw new Error('条目地址无效。');
    const row = this.db.prepare('SELECT data FROM items WHERE kind = ? AND id = ?').get(kind, id.toUpperCase());
    if (!row) throw new Error(kind === 'task' ? '这条待办已删除。' : kind === 'note' ? '这张便签已删除。' : '这个文件夹已删除。');
    return kind === 'task' ? normalizeTask(JSON.parse(row.data)) : normalizeNote(JSON.parse(row.data));
  }

  write(kind, item) {
    this.db.prepare('INSERT OR REPLACE INTO items (kind, id, data) VALUES (?, ?, ?)')
      .run(kind, item.id, JSON.stringify(item));
  }

  list(kind) {
    return this.db.prepare('SELECT data FROM items WHERE kind = ?').all(kind).map(row => {
      const item = JSON.parse(row.data);
      return kind === 'task' ? normalizeTask(item) : normalizeNote(item);
    });
  }

  state() {
    return {
      tasks: this.list('task').map(taskView),
      notes: this.list('note').sort((a, b) => Number(b.pinned) - Number(a.pinned) || b.updatedAt - a.updatedAt),
      folders: this.list('folder').sort((a, b) => a.name.localeCompare(b.name, 'zh-CN')),
    };
  }

  create(input, requestId) {
    if (requestId != null && (typeof requestId !== 'string' || !uuid.test(requestId))) {
      throw new Error('提交 ID 无效。');
    }
    const id = requestId?.toUpperCase();
    const fields = draft(input);
    const payload = canonical(fields);
    return this.atomic(() => {
      const previous = id && this.db.prepare('SELECT task_id, payload FROM requests WHERE id = ?').get(id);
      if (previous) {
        if (canonical(JSON.parse(previous.payload)) !== payload) throw new Error('这次提交已使用不同内容保存。');
        return { task: taskView(this.read('task', previous.task_id)), replayed: true };
      }
      if (fields.remind != null && fields.remind <= timestamp()) throw new Error('请选择未来的提醒时间。');
      const task = {
        id: randomUUID().toUpperCase(),
        createdAt: timestamp(),
        draft: fields,
        reminderState: fields.remind == null ? 'not_requested' : 'pending',
        reminderVersion: fields.remind == null ? 0 : 1,
      };
      this.write('task', task);
      if (id) this.db.prepare('INSERT INTO requests (id, task_id, payload) VALUES (?, ?, ?)').run(id, task.id, payload);
      return { task: taskView(task), replayed: false };
    });
  }

  update(id, input) {
    const task = this.read('task', id);
    const previous = task.draft;
    const next = draft({ ...input, source: previous.source });
    if (next.remind != null && next.remind !== previous.remind && next.remind <= timestamp()) {
      throw new Error('请选择未来的提醒时间。');
    }
    task.draft = next;
    if (next.remind !== previous.remind) {
      task.reminderVersion = (task.reminderVersion || 0) + 1;
      delete task.reminderError;
      delete task.snoozedFrom;
    }
    if (task.completedAt != null || next.remind == null) task.reminderState = 'not_requested';
    else if (next.remind !== previous.remind) task.reminderState = 'pending';
    this.write('task', task);
    return taskView(task);
  }

  complete(id, completed) {
    const task = this.read('task', id);
    task.completedAt = completed ? timestamp() : undefined;
    if (completed) {
      task.draft.remind = undefined;
      task.reminderState = 'not_requested';
      task.reminderVersion = (task.reminderVersion || 0) + 1;
      delete task.reminderError;
    } else {
      task.reminderState = 'not_requested';
    }
    this.write('task', task);
    return taskView(task);
  }

  snooze(id, minutes) {
    if (![10, 30, 60].includes(minutes)) throw new Error('稍后提醒时间无效。');
    const task = this.read('task', id);
    if (task.completedAt != null) throw new Error('已完成的待办不能再提醒。');
    const previous = task.draft.remind;
    if (task.snoozedFrom == null && previous != null) task.snoozedFrom = previous;
    task.draft.remind = timestamp(Date.now() + minutes * 60000);
    task.reminderState = 'pending';
    task.reminderVersion = (task.reminderVersion || 0) + 1;
    delete task.reminderError;
    this.write('task', task);
    return taskView(task);
  }

  reminder(id, state, error) {
    const task = this.read('task', id);
    task.reminderState = state;
    if (error) task.reminderError = String(error).slice(0, 300);
    else if (state !== 'failed') delete task.reminderError;
    this.write('task', task);
  }

  searchTasks(term) {
    const query = String(term || '').trim().toLocaleLowerCase();
    return this.list('task').filter(task => !query || [task.draft.title, task.draft.notes, task.draft.source?.app, task.draft.source?.excerpt]
      .filter(Boolean).join('\n').toLocaleLowerCase().includes(query)).map(taskView);
  }

  review() {
    return this.list('task').filter(task => task.completedAt != null)
      .sort((a, b) => b.completedAt - a.completedAt).map(task => taskView(task, { includeCompletedAt: true }));
  }

  saveNote(input = {}) {
    const { id, title = '', text = '', pinned = false, folder_id, folderId, format } = input;
    if (typeof title !== 'string' || typeof text !== 'string' || [...title].length > 300 || bytes(text) > 200000) {
      throw new Error('便签太长，请缩短后重试。');
    }
    const hasFolderField = Object.hasOwn(input, 'folder_id') || Object.hasOwn(input, 'folderId');
    const requestedFolder = Object.hasOwn(input, 'folder_id') ? folder_id : folderId;
    if (requestedFolder != null && (typeof requestedFolder !== 'string' || !uuid.test(requestedFolder))) throw new Error('便签文件夹无效。');
    if (format != null && format !== 'markdown') throw new Error('便签格式无效。');
    if (requestedFolder != null) this.read('folder', requestedFolder);
    const previous = id == null ? null : this.read('note', id);
    const note = {
      id: previous?.id ?? randomUUID().toUpperCase(),
      title,
      text,
      pinned: pinned === true,
      updatedAt: timestamp(),
    };
    const nextFolder = hasFolderField ? requestedFolder : previous?.folderId;
    const nextFormat = format === undefined ? previous?.format : format;
    if (nextFolder != null) note.folderId = nextFolder.toUpperCase();
    if (nextFormat != null) note.format = nextFormat;
    this.write('note', note);
    return note;
  }

  searchNotes(term, folderId) {
    const query = String(term || '').trim().toLocaleLowerCase();
    return this.list('note').filter(note => {
      const inFolder = folderId === 'unfiled' ? note.folderId == null : !folderId || folderId === 'all' || note.folderId === folderId.toUpperCase();
      const matches = !query || `${note.title}\n${note.text}`.toLocaleLowerCase().includes(query);
      return inFolder && matches;
    });
  }

  createFolder(name) {
    const title = typeof name === 'string' ? name.trim() : '';
    if (!title || [...title].length > 80 || bytes(title) > 240) throw new Error('请输入 1–80 个字符的文件夹名称。');
    const duplicate = this.list('folder').some(folder => folder.name.localeCompare(title, 'zh-CN', { sensitivity: 'base' }) === 0);
    if (duplicate) throw new Error('已经有同名文件夹。');
    const folder = { id: randomUUID().toUpperCase(), name: title, createdAt: timestamp(), updatedAt: timestamp() };
    this.write('folder', folder);
    return folder;
  }

  renameFolder(id, name) {
    const folder = this.read('folder', id);
    const title = typeof name === 'string' ? name.trim() : '';
    if (!title || [...title].length > 80 || bytes(title) > 240) throw new Error('请输入 1–80 个字符的文件夹名称。');
    if (this.list('folder').some(item => item.id !== folder.id && item.name.localeCompare(title, 'zh-CN', { sensitivity: 'base' }) === 0)) {
      throw new Error('已经有同名文件夹。');
    }
    folder.name = title;
    folder.updatedAt = timestamp();
    this.write('folder', folder);
    return folder;
  }

  removeFolder(id) {
    const folder = this.read('folder', id);
    const used = this.list('note').some(note => note.folderId === folder.id);
    if (used) throw new Error('请先移出文件夹里的便签。');
    this.db.prepare('DELETE FROM items WHERE kind = ? AND id = ?').run('folder', folder.id);
  }

  remove(kind, id) {
    const item = this.read(kind, id);
    this.db.prepare('DELETE FROM items WHERE kind = ? AND id = ?').run(kind, item.id);
  }

  export(file) {
    if (existsSync(file)) throw new Error('请选择新的备份文件名。');
    this.db.prepare('VACUUM INTO ?').run(file);
  }

  restore(file, safetyFile) {
    const backup = new DatabaseSync(file, { readOnly: true });
    let items, requests;
    try {
      backup.exec('PRAGMA trusted_schema = OFF');
      const version = backup.prepare('PRAGMA user_version').get().user_version;
      if (![1, 2].includes(version) || backup.prepare('PRAGMA integrity_check(1)').get().integrity_check !== 'ok') throw new Error();
      items = backup.prepare('SELECT kind, id, data FROM items').all();
      requests = backup.prepare('SELECT id, task_id, payload FROM requests').all();
      for (const row of items) {
        const item = JSON.parse(row.data);
        if (!uuid.test(row.id) || row.id !== item.id || row.id !== row.id.toUpperCase()) throw new Error();
        if (row.kind === 'task') {
          const view = taskView(normalizeTask(item));
          draft(view);
          if (!view.created_at || !reminderStates.includes(normalizeTask(item).reminderState)) throw new Error();
        } else if (row.kind === 'note') {
          if (typeof item.text !== 'string' || bytes(item.text) > 200000 || typeof item.title !== 'string' ||
              typeof item.pinned !== 'boolean' || !Number.isFinite(item.updatedAt)) throw new Error();
          if (item.folderId != null && !uuid.test(item.folderId)) throw new Error();
          if (item.format != null && item.format !== 'markdown') throw new Error();
        } else if (row.kind === 'folder') {
          if (typeof item.name !== 'string' || !item.name || !Number.isFinite(item.createdAt)) throw new Error();
        } else throw new Error();
      }
      for (const row of requests) {
        if (!uuid.test(row.id) || !uuid.test(row.task_id) || typeof JSON.parse(row.payload)?.title !== 'string') throw new Error();
      }
    } catch {
      throw new Error('无法读取这份 WithPin 备份。当前数据未更改。');
    } finally {
      backup.close();
    }
    this.export(safetyFile);
    this.atomic(() => {
      this.db.exec('DELETE FROM items; DELETE FROM requests');
      const put = this.db.prepare('INSERT INTO items VALUES (?, ?, ?)');
      for (const row of items) put.run(row.kind, row.id, row.data);
      const request = this.db.prepare('INSERT INTO requests VALUES (?, ?, ?)');
      for (const row of requests) request.run(row.id, row.task_id, row.payload);
      this.db.exec('PRAGMA user_version = 2');
    });
  }

  close() { this.db.close(); }
}

module.exports = { Store, uuid, historyURL, timestamp, toISO };
