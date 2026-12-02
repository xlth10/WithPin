const assert = require('node:assert/strict');
const { test } = require('node:test');
const { mkdtempSync, rmSync, readFileSync, existsSync, writeFileSync } = require('node:fs');
const { tmpdir } = require('node:os');
const { join } = require('node:path');
const { randomUUID, randomBytes, createHmac } = require('node:crypto');
const { createConnection } = require('node:net');
const { once } = require('node:events');
const { createInterface } = require('node:readline');
const { setTimeout: delay } = require('node:timers/promises');
const { Store } = require('../app/store.cjs');
const { startBridge } = require('../app/bridge.cjs');
const { compareTasks } = require('../app/task-sort.js');
const { computePanelBounds, computeEdgeBounds, EDGE_WIDTH, EDGE_HEIGHT } = require('../app/window-layout.cjs');

function database(t) {
  const directory = mkdtempSync(join(tmpdir(), 'withpin-test-'));
  const store = new Store(join(directory, 'WithPin.sqlite'));
  t.after(() => {
    store.close();
    rmSync(directory, { recursive: true, force: true });
  });
  return { directory, store };
}

test('导出和恢复带原文的待办、便签以及去重记录', t => {
  const { directory, store } = database(t);
  const request = randomUUID();
  const input = { title: '  核对反馈  ', due_at: '2027-01-03T13:00:00.000Z',
    source: { app: 'WithType', ref: 'withtype://history/123-abc', excerpt: '整理反馈' } };
  const { task } = store.create(input, request);
  const note = store.saveNote({ title: '进度', text: '第一轮通过', pinned: true });
  store.complete(task.id, true);
  const exported = join(directory, 'exported.withpin');
  store.export(exported);
  store.remove('task', task.id);
  store.remove('note', note.id);
  assert.throws(() => store.create(input, request), /已删除/);
  const safety = join(directory, 'safety.withpin');
  store.restore(exported, safety);
  assert.ok(existsSync(safety));
  assert.deepEqual(store.state().notes, [note]);
  assert.deepEqual(store.state().tasks, [{ ...task, completed: true }]);
  const replay = store.create(input, request.toUpperCase());
  assert.equal(replay.task.id, task.id);
  assert.equal(replay.replayed, true);
  assert.throws(() => store.create({ ...input, title: '不同任务' }, request), /不同内容/);
  assert.equal(store.state().tasks.length, 1);
});

test('拒绝损坏的备份而保留现有数据', t => {
  const { directory, store } = database(t);
  const { task } = store.create({ title: '保留我' });
  const corrupt = join(directory, 'corrupt.withpin');
  writeFileSync(corrupt, 'invalid');
  assert.throws(() => store.restore(corrupt, join(directory, 'safety.withpin')), /备份/);
  assert.equal(store.state().tasks[0].id, task.id);
  assert.throws(() => store.create({ title: '旧提醒', remind_at: '2000-01-01T00:00:00.000Z' }), /未来/);
});

test('本机连接校验授权，断线重试返回相同回执，撤权立即生效', { timeout: 6000 }, async t => {
  const { directory, store } = database(t);
  let allowed = false;
  let startupError;
  const stop = startBridge(directory, {
    allowed: () => allowed,
    disconnect: () => { allowed = false; },
    create: input => {
      const { task } = store.create(input, input.request_id);
      return { task_id: task.id, reminder_status: task.reminder_status };
    },
    onError: error => { startupError = error; },
  });
  t.after(stop);
  const endpoint = join(directory, 'bridge.json');
  for (let attempt = 0; !existsSync(endpoint) && attempt < 100; attempt += 1) {
    if (startupError) throw startupError;
    await delay(10);
  }
  const { port, token } = JSON.parse(readFileSync(endpoint, 'utf8'));
  async function connect(secret = token) {
    const socket = createConnection({ port, host: '127.0.0.1' });
    await once(socket, 'connect');
    t.after(() => socket.destroy());
    const reader = createInterface({ input: socket })[Symbol.asyncIterator]();
    const send = (method, params, id) => socket.write(JSON.stringify({ jsonrpc: '2.0', method, params, id }) + '\n');
    const next = async () => {
      const { value, done } = await reader.next();
      return done ? undefined : JSON.parse(value);
    };
    const nonce = randomBytes(32).toString('hex');
    send('initialize', { nonce }, 1);
    const { result } = await next();
    assert.equal(result.protocolVersion, '2025-11-25');
    assert.equal(result.proof, createHmac('sha256', token).update(`WithPin:${nonce}`).digest('hex'));
    send('notifications/initialized', { token: secret });
    return { call(method, params) { send(method, params, 2); return next(); }, close: () => socket.end() };
  }
  const wrong = await connect('0'.repeat(64));
  const rejected = await wrong.call('tools/list').catch(error => {
    if (error.code !== 'ECONNRESET') throw error;
    return undefined;
  });
  assert.equal(rejected, undefined);
  const first = await connect();
  assert.equal((await first.call('tools/list')).error.code, -32001);
  allowed = true;
  assert.equal((await first.call('tools/list')).result.tools[0].name, 'create_task');
  const input = { name: 'create_task', arguments: { request_id: randomUUID(), title: 'WithType 行动项' } };
  const initial = await first.call('tools/call', input);
  first.close();
  const second = await connect();
  const replay = await second.call('tools/call', input);
  assert.deepEqual(initial.result.structuredContent, replay.result.structuredContent);
  assert.equal(store.state().tasks.length, 1);
  await second.call('withpin/disconnect');
  assert.deepEqual((await second.call('withpin/disconnect')).result, {});
  assert.equal((await second.call('tools/call', input)).error.code, -32001);
});

test('v1.0 待办搜索、稍后提醒和完成回顾互不混淆截止时间', t => {
  const { store } = database(t);
  const due = '2027-01-04T13:00:00.000Z';
  const { task } = store.create({ title: '整理会议反馈', notes: '给设计同学', due_at: due, remind_at: '2027-01-04T12:00:00.000Z' });
  assert.equal(store.searchTasks('设计')[0].id, task.id);
  const snoozed = store.snooze(task.id, 30);
  assert.equal(snoozed.due_at, due);
  assert.ok(Date.parse(snoozed.remind_at) > Date.now());
  store.complete(task.id, true);
  const completed = store.state().tasks.find(item => item.id === task.id);
  assert.equal(completed.completed, true);
  assert.equal(completed.remind_at, undefined);
  assert.equal(store.review()[0].id, task.id);
  assert.ok(store.review()[0].completed_at);
});

test('v1.0 便签文件夹可以移动并保护非空文件夹', t => {
  const { store } = database(t);
  const folder = store.createFolder('项目资料');
  const note = store.saveNote({ title: '会议记录', text: '# 结论', folder_id: folder.id, format: 'markdown' });
  assert.equal(store.state().folders[0].id, folder.id);
  assert.equal(store.searchNotes('结论', folder.id.toLowerCase())[0].id, note.id);
  assert.throws(() => store.removeFolder(folder.id), /先移出/);
  store.saveNote({ ...note, folder_id: undefined });
  store.removeFolder(folder.id);
  assert.equal(store.state().folders.length, 0);
});

test('待办排序按截止时间、同截止按提醒时间、无时间置于最底端', () => {
  const items = [
    { id: 'u1', title: '无时间-早', created_at: '2026-12-02T01:00:00.000Z' },
    { id: 'd2', title: '晚截止', due_at: '2026-12-02T16:00:00.000Z', created_at: '2026-12-02T01:00:00.000Z' },
    { id: 'r1', title: '仅提醒', remind_at: '2026-12-02T14:00:00.000Z', created_at: '2026-12-02T01:00:00.000Z' },
    { id: 'd1n', title: '同截止-无提醒', due_at: '2026-12-02T14:00:00.000Z', created_at: '2026-12-02T01:00:00.000Z' },
    { id: 'u2', title: '无时间-晚', created_at: '2026-12-02T02:00:00.000Z' },
    { id: 'd1b', title: '同截止-晚提醒', due_at: '2026-12-02T14:00:00.000Z', remind_at: '2026-12-02T13:30:00.000Z', created_at: '2026-12-02T01:00:00.000Z' },
    { id: 'd1a', title: '同截止-早提醒', due_at: '2026-12-02T14:00:00.000Z', remind_at: '2026-12-02T13:00:00.000Z', created_at: '2026-12-02T01:00:00.000Z' },
  ];
  const ordered = [...items].sort(compareTasks).map(item => item.title);
  assert.deepEqual(ordered, ['同截止-早提醒', '同截止-晚提醒', '同截止-无提醒', '仅提醒', '晚截止', '无时间-晚', '无时间-早']);
});

test('主面板固定尺寸且不随页面切换变形，侧边手柄贴边并限制在工作区内', () => {
  const workArea = { x: 100, y: 40, width: 1920, height: 1040 };
  const rightPanel = computePanelBounds(workArea, 'right');
  const leftPanel = computePanelBounds(workArea, 'left');
  assert.deepEqual({ width: rightPanel.width, height: rightPanel.height }, { width: 420, height: 724 });
  assert.deepEqual(rightPanel, { x: 100 + 1920 - 420, y: 40 + (1040 - 724) / 2, width: 420, height: 724 });
  assert.deepEqual(leftPanel, { x: 100, y: 40 + (1040 - 724) / 2, width: 420, height: 724 });

  const smallArea = { x: 0, y: 0, width: 360, height: 600 };
  assert.deepEqual(computePanelBounds(smallArea, 'right'), { x: 0, y: 0, width: 360, height: 600 });

  const topEdge = computeEdgeBounds(workArea, 'right', -1);
  const bottomEdge = computeEdgeBounds(workArea, 'left', 2);
  const midEdge = computeEdgeBounds(workArea, 'right', 0.5);
  assert.equal(topEdge.x, 100 + 1920 - EDGE_WIDTH);
  assert.equal(bottomEdge.x, 100);
  assert.equal(topEdge.width, EDGE_WIDTH);
  assert.equal(topEdge.height, EDGE_HEIGHT);
  assert.ok(topEdge.y >= workArea.y + 20);
  assert.ok(bottomEdge.y + EDGE_HEIGHT <= workArea.y + workArea.height - 20);
  assert.ok(midEdge.y > topEdge.y && midEdge.y < bottomEdge.y);
});
