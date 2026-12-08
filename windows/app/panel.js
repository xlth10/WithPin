'use strict';

const api = window.withpin;
const { compareTasks } = window.WithPinTaskSort;
const windowParams = new URLSearchParams(window.location.search);
const isEdgeWindow = windowParams.get('window') === 'edge';
const isLargeNoteWindow = windowParams.get('window') === 'note';
const initialLargeNoteId = windowParams.get('id') || undefined;
document.documentElement.dataset.window = isEdgeWindow ? 'edge' : isLargeNoteWindow ? 'note' : 'panel';
const app = document.querySelector('#app');
const content = document.querySelector('#content');
const notice = document.querySelector('#notice');
const handle = document.querySelector('.handle');
const filters = { today: '今天', week: '本周', unscheduled: '待安排', all: '全部', completed: '已完成' };
const historyLink = /^withtype:\/\/history\/[A-Za-z0-9_-]{1,100}$/;
const escapeHtml = (value = '') => String(value).replace(/[&<>"']/g, char => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[char]);
const iconButton = (icon, label, action, attrs = '', active = false) => `<button class="ib${active ? ' on' : ''}" type="button" data-action="${action}" title="${label}" aria-label="${label}" ${attrs}>${icons[icon]}</button>`;
const emptyState = (iconName, title, subtitle) => `<div class="empty-state"><div class="empty-badge" aria-hidden="true">${icons[iconName] || ''}</div><h3>${escapeHtml(title)}</h3><p>${escapeHtml(subtitle)}</p></div>`;

let state = { tasks: [], notes: [], folders: [], settings: {}, expanded: true };
let page = isLargeNoteWindow ? 'note-editor' : 'tasks';
let filter = 'today';
let detail;
let noteId = initialLargeNoteId;
let taskQuery = '';
let noteQuery = '';
let showSearch = false;
let folderFilter = 'all';
let folderEditor = null;
let timelineMode = true;
let noteMode = 'edit';
let quick = '';
let ignoreAutoParse = false;
let quickRequest;
let noticeTimer;
let noticeTask;
let noticeGeneration = 0;
let selectionPopTimer;
let busy = false;
let lastViewKey;

let pendingRoute;
let listPosition;
let doneOpen = false;
let editedNote;
let noteTimer;
let noteComposing = false;
let notePending = Promise.resolve(true);
let selectedText = '';
let drag;
let dragged = false;
const taskDrafts = new Map();
const newTaskDrafts = new Map();
const pickerVisibleFields = new Set();
const pendingCompleteIds = new Set();

function localInput(iso) {
  if (!iso) return '';
  const date = new Date(iso);
  return new Date(date.getTime() - date.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
}

function inputISO(value) {
  if (!value) return undefined;
  const date = new Date(value);
  if (!Number.isFinite(date.getTime()) || localInput(date) !== value) throw new Error('这个时间在本机时区不可用。');
  return date.toISOString();
}

function bounds(period, now = new Date()) {
  const start = new Date(now);
  start.setHours(0, 0, 0, 0);
  if (period === 'week') start.setDate(start.getDate() - (start.getDay() + 6) % 7);
  const end = new Date(start);
  end.setDate(end.getDate() + (period === 'week' ? 7 : 1));
  return [start, end];
}

function defaultDue() {
  const now = new Date();
  if (filter === 'today') {
    now.setHours(23, 59, 0, 0);
    return now.toISOString();
  }
  if (filter === 'week') {
    const [, end] = bounds('week', now);
    end.setMilliseconds(-60000);
    return end.toISOString();
  }
  return undefined;
}

function inPeriod(task, period, now) {
  if (period === 'completed') return task.completed;
  if (period === 'all') return true;
  if (period === 'unscheduled') return !task.due_at;
  const [start, end] = bounds(period, now);
  return [task.due_at, task.remind_at].some(value => value && new Date(value) >= start && new Date(value) < end);
}

function taskGroups(period, now) {
  const overdue = task => !task.completed && task.due_at && Date.parse(task.due_at) < now.getTime();
  const term = taskQuery.trim().toLocaleLowerCase();
  const matches = task => !term || [task.title, task.notes, task.source?.app, task.source?.excerpt]
    .filter(Boolean).join('\n').toLocaleLowerCase().includes(term);
  const tasks = state.tasks.filter(task => matches(task) && (inPeriod(task, period, now) || (period === 'today' && overdue(task))))
    .sort(compareTasks);
  return {
    late: tasks.filter(overdue),
    upcoming: tasks.filter(task => !task.completed && !overdue(task)),
    done: tasks.filter(task => task.completed),
  };
}

const shortDate = date => `${date.getMonth() + 1}月${date.getDate()}日`;
const weekday = date => `周${'日一二三四五六'[date.getDay()]}`;
const timeLabel = date => `${String(date.getHours()).padStart(2, '0')}:${String(date.getMinutes()).padStart(2, '0')}`;

function chineseNumber(text) {
  if (!text) return null;
  if (/^\d+$/.test(text)) return Number(text);
  const digits = { '零': 0, '〇': 0, '一': 1, '二': 2, '两': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9 };
  if (text === '十') return 10;
  if (text.length === 2 && text.startsWith('十') && text[1] in digits) return 10 + digits[text[1]];
  if (text.length === 2 && text.endsWith('十') && text[0] in digits) return digits[text[0]] * 10;
  if (text.length === 3 && text[1] === '十' && text[0] in digits && text[2] in digits) return digits[text[0]] * 10 + digits[text[2]];
  return text in digits ? digits[text] : null;
}

function cleanParsedTitle(text) {
  let result = text.trim();
  const prefixes = ['提醒我', '提醒', '记得', '别忘了', '要', '去', '在', '于', '到', '的', '，', ',', '：', ':', '、', '-', '—'];
  const suffixes = ['提醒我', '提醒', '截止', '之前', '前', '，', ',', '：', ':', '、'];
  let changed = true;
  while (changed) {
    changed = false;
    for (const prefix of prefixes) {
      if (result.startsWith(prefix) && result.length > prefix.length) {
        result = result.slice(prefix.length).trim();
        changed = true;
      }
    }
    for (const suffix of suffixes) {
      if (result.endsWith(suffix) && result.length > suffix.length) {
        result = result.slice(0, -suffix.length).trim();
        changed = true;
      }
    }
  }
  return result.replace(/\s{2,}/g, ' ').trim();
}

function parseNaturalTask(raw, now = new Date()) {
  const input = String(raw || '').trim();
  if (!input) return { title: '', due_at: undefined, remind_at: undefined, hasTime: false };

  // 1. Relative: 30分钟后 / 半小时后 / 2小时后
  const relMatch = input.match(/(半|[0-9一二两三四五六七八九十]+)\s*(?:个)?\s*(分钟|分|小时|钟头)\s*(?:后|之后|以后)/);
  if (relMatch) {
    const unit = relMatch[2];
    const minutes = relMatch[1] === '半' ? 30 : (() => {
      const value = chineseNumber(relMatch[1]);
      if (!value || value <= 0) return null;
      return unit.startsWith('分') ? value : value * 60;
    })();
    if (minutes && minutes <= 72 * 60) {
      const target = new Date(now.getTime() + minutes * 60000);
      target.setSeconds(0, 0);
      const cleaned = cleanParsedTitle(input.slice(0, relMatch.index) + ' ' + input.slice(relMatch.index + relMatch[0].length));
      return { title: cleaned || input, due_at: undefined, remind_at: target.toISOString(), hasTime: true };
    }
  }

  // 2. Absolute date / weekday / period / clock
  let working = input;
  let dayOffset = null;
  let explicitMonthDay = null;
  let hasDateToken = false;
  let hasPeriodToken = false;
  let hasClockToken = false;
  let period = null;
  let hour = null;
  let minute = 0;

  const consume = regex => {
    const match = working.match(regex);
    if (!match) return null;
    working = working.slice(0, match.index) + ' ' + working.slice(match.index + match[0].length);
    return match;
  };

  let m;
  if ((m = consume(/(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]/))) {
    const mo = Number(m[1]); const da = Number(m[2]);
    if (mo >= 1 && mo <= 12 && da >= 1 && da <= 31) { explicitMonthDay = [mo, da]; hasDateToken = true; }
  } else if ((m = consume(/(今天|今日|今晚|明晚|明天|明日|后天|大后天)/))) {
    const tok = m[1];
    if (tok === '今晚') { dayOffset = 0; period = '晚上'; hasPeriodToken = true; }
    else if (tok === '明晚') { dayOffset = 1; period = '晚上'; hasPeriodToken = true; }
    else if (tok === '今天' || tok === '今日') dayOffset = 0;
    else if (tok === '明天' || tok === '明日') dayOffset = 1;
    else if (tok === '后天') dayOffset = 2;
    else if (tok === '大后天') dayOffset = 3;
    hasDateToken = true;
  } else if ((m = consume(/(下下周|下周|这周|本周)?\s*(?:周|星期)([一二三四五六日天])/))) {
    const prefix = m[1] || '';
    const map = { '一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '日': 0, '天': 0 };
    const targetDay = map[m[2]];
    const currentDay = now.getDay();
    let delta = targetDay - currentDay;
    if (prefix === '下周') {
      const mondayDelta = (currentDay + 6) % 7;
      const targetMondayOffset = (targetDay + 6) % 7;
      delta = (7 - mondayDelta) + targetMondayOffset;
    } else if (prefix === '下下周') {
      const mondayDelta = (currentDay + 6) % 7;
      const targetMondayOffset = (targetDay + 6) % 7;
      delta = (14 - mondayDelta) + targetMondayOffset;
    } else if (delta < 0) {
      delta += 7;
    }
    dayOffset = delta;
    hasDateToken = true;
  }

  if (!period && (m = consume(/(凌晨|早上|早晨|上午|中午|下午|傍晚|晚上|夜里|今晚)/))) {
    period = m[1];
    hasPeriodToken = true;
  }

  if ((m = consume(/(?<!\d)(\d{1,2})\s*[:：]\s*(\d{2})(?!\d)/))) {
    const h = Number(m[1]); const min = Number(m[2]);
    if (h >= 0 && h <= 23 && min >= 0 && min <= 59) { hour = h; minute = min; hasClockToken = true; }
  } else if ((m = consume(/(?<![0-9一二两三四五六七八九十])([0-9]{1,2}|[一二两三四五六七八九十]{1,2})\s*(?:点|时)\s*(半|一刻|三刻|\d{1,2}\s*分?)?/))) {
    const rawNum = m[1];
    const h = chineseNumber(rawNum);
    const hasModifier = Boolean(m[2]) || hasDateToken || hasPeriodToken || /^\d+$/.test(rawNum);
    const nonClockIdioms = ['一点', '两点'];
    if (h !== null && h >= 0 && h <= 23 && (hasModifier || !nonClockIdioms.includes(m[0].trim()))) {
      hour = h;
      if (m[2] === '半') minute = 30;
      else if (m[2] === '一刻') minute = 15;
      else if (m[2] === '三刻') minute = 45;
      else if (m[2]) minute = Math.min(59, Number(m[2].replace('分', '').trim()) || 0);
      hasClockToken = true;
    }
  }

  if (!hasDateToken && !hasPeriodToken && !hasClockToken) {
    return { title: input, due_at: undefined, remind_at: undefined, hasTime: false };
  }

  const target = new Date(now);
  target.setSeconds(0, 0);
  if (explicitMonthDay) {
    target.setMonth(explicitMonthDay[0] - 1, explicitMonthDay[1]);
    const todayStart = new Date(now); todayStart.setHours(0, 0, 0, 0);
    if (target < todayStart) target.setFullYear(target.getFullYear() + 1);
  } else if (dayOffset !== null) {
    target.setDate(target.getDate() + dayOffset);
  }

  if (hour !== null) {
    let adjusted = hour;
    if (['下午', '傍晚', '晚上', '夜里', '今晚'].includes(period) && adjusted >= 1 && adjusted <= 11) adjusted += 12;
    else if (period === '中午' && adjusted >= 1 && adjusted <= 5) adjusted += 12;
    else if (!period && !hasDateToken && adjusted >= 1 && adjusted <= 11) {
      const candidate = new Date(target); candidate.setHours(adjusted, minute, 0, 0);
      if (candidate <= now && adjusted + 12 <= 23) adjusted += 12;
    }
    target.setHours(adjusted, minute, 0, 0);
    if (!hasDateToken && target <= now) target.setDate(target.getDate() + 1);
  } else if (period) {
    const defaults = { '凌晨': 6, '早上': 8, '早晨': 8, '上午': 9, '中午': 12, '下午': 14, '傍晚': 18, '晚上': 20, '夜里': 21, '今晚': 20 };
    target.setHours(defaults[period] ?? 18, 0, 0, 0);
    if (!hasDateToken && target <= now) target.setDate(target.getDate() + 1);
  } else {
    target.setHours(18, 0, 0, 0);
  }

  const isDeadline = /(?:之前|前|截止|交)/.test(input);
  const isExplicitRemind = /提醒/.test(input);
  const cleaned = cleanParsedTitle(working);
  const iso = target.toISOString();

  if (isExplicitRemind) return { title: cleaned || input, due_at: undefined, remind_at: iso, hasTime: true };
  if (isDeadline) return { title: cleaned || input, due_at: iso, remind_at: undefined, hasTime: true };
  if (hasClockToken || hasPeriodToken) return { title: cleaned || input, due_at: undefined, remind_at: iso, hasTime: true };
  return { title: cleaned || input, due_at: iso, remind_at: undefined, hasTime: true };
}

function smartShortDateTime(iso, now = new Date()) {
  const date = new Date(iso);
  const [today, tomorrow] = bounds('today', now);
  const dayAfter = new Date(tomorrow); dayAfter.setDate(dayAfter.getDate() + 1);
  const clock = timeLabel(date);
  if (date >= today && date < tomorrow) return `今天 ${clock}`;
  if (date >= tomorrow && date < dayAfter) return `明天 ${clock}`;
  return `${shortDate(date)} ${clock}`;
}

function dateLabel(value, now) {
  const date = new Date(value);
  const [today, tomorrow] = bounds('today', now);
  if (date >= today && date < tomorrow) return timeLabel(date);
  const yesterday = new Date(today);
  yesterday.setDate(yesterday.getDate() - 1);
  return `${date >= yesterday && date < today ? '昨天' : shortDate(date)} ${timeLabel(date)}`;
}

function retriggerMotion(element, className) {
  if (!element) return;
  element.classList.remove(className);
  void element.offsetWidth;
  element.classList.add(className);
  requestAnimationFrame(() => element.classList.remove(className));
}

function animateContent() {
  const body = content.querySelector('.page-body');
  if (body) {
    retriggerMotion(body, 'motion-body-enter');
    return;
  }
  retriggerMotion(content, 'motion-enter');
}

function animateList(list, previousPositions) {
  if (!list) return;
  const reduced = window.matchMedia?.('(prefers-reduced-motion: reduce)').matches;
  const currentPositions = new Map([...list.querySelectorAll('[data-task-id]')].map(element => [element.dataset.taskId, element.getBoundingClientRect()]));
  if (!reduced && previousPositions?.size) {
    for (const [id, previous] of previousPositions) {
      const element = list.querySelector(`[data-task-id="${CSS.escape(id)}"]`);
      const current = currentPositions.get(id);
      if (!element || !current) continue;
      const x = previous.left - current.left;
      const y = previous.top - current.top;
      if (Math.abs(x) < 1 && Math.abs(y) < 1) continue;
      element.animate([
        { transform: `translate(${x}px, ${y}px)` },
        { transform: 'translate(0, 0)' },
      ], { duration: 180, easing: 'cubic-bezier(.16, 1, .3, 1)' });
    }
    return;
  }
  retriggerMotion(list, 'motion-list-enter');
}

function setMotionText(element, text) {
  if (!element || element.textContent === text) return;
  element.textContent = text;
  retriggerMotion(element, 'value-change');
}

function hideNotice() {
  clearTimeout(noticeTimer);
  if (notice.hidden) return;
  const generation = ++noticeGeneration;
  notice.classList.remove('toast-show');
  notice.classList.add('toast-leave');
  let finished = false;
  const onTransition = event => {
    if (event.propertyName === 'opacity') finish();
  };
  const finish = () => {
    if (finished || generation !== noticeGeneration) return;
    finished = true;
    notice.removeEventListener('transitionend', onTransition);
    notice.hidden = true;
    notice.classList.remove('toast-leave');
  };
  notice.addEventListener('transitionend', onTransition);
  setTimeout(finish, 220);
}

function message(text, error = false, taskId, mode = 'default') {
  if (!text) return;
  clearTimeout(noticeTimer);
  noticeGeneration += 1;
  noticeTask = taskId;
  notice.querySelector('#notice-text').textContent = text;
  notice.querySelectorAll('.notice-action').forEach(button => {
    const action = button.dataset.action;
    if (!taskId) {
      button.hidden = true;
    } else if (mode === 'undo') {
      button.hidden = action !== 'undo-complete';
    } else if (mode === 'created') {
      button.hidden = action !== 'change-time';
    } else {
      button.hidden = action === 'undo-complete';
    }
  });
  notice.dataset.error = error;
  notice.hidden = false;
  notice.classList.remove('toast-leave', 'toast-show');
  void notice.offsetWidth;
  requestAnimationFrame(() => notice.classList.add('toast-show'));
  noticeTimer = setTimeout(() => hideNotice(), taskId ? 5500 : error ? 6500 : 2600);
}

function hideSelectionPop(button = content.querySelector('.pop')) {
  if (!button || button.hidden) return;
  clearTimeout(selectionPopTimer);
  button.classList.remove('pop-show');
  selectionPopTimer = setTimeout(() => {
    if (!button.classList.contains('pop-show')) button.hidden = true;
  }, 190);
}

function closeNoteMenu({ restoreFocus = false } = {}) {
  const menu = content.querySelector('.note-menu');
  if (!menu) return;
  const id = menu.querySelector('button')?.dataset.id;
  menu.classList.remove('is-open');
  const remove = () => {
    if (menu.isConnected && !menu.classList.contains('is-open')) menu.remove();
    if (restoreFocus && id) [...content.querySelectorAll('.note')].find(card => card.dataset.id === id)?.focus();
  };
  menu.addEventListener('transitionend', event => {
    if (event.propertyName === 'opacity') remove();
  }, { once: true });
  setTimeout(remove, 190);
}

function report(error) {
  message(String(error?.message ?? error).replace(/^Error invoking remote method '[^']+': Error: /, ''), true);
}

function tabs(active) {
  return `<nav class="seg" data-active="${active}" aria-label="主视图"><span class="seg-thumb" aria-hidden="true"></span>${[['tasks', '待办'], ['notes', '便签']].map(([target, label]) =>
    `<button type="button" data-page="${target}" class="${active === target ? 'on' : ''}" ${active === target ? 'aria-current="page"' : ''}>${label}</button>`).join('')}</nav>`;
}

function ensureListShell(activeTab, searchActive) {
  let header = content.querySelector('header.top[data-shell="list-header"]');
  let body = content.querySelector('.page-body');
  if (!header || !body) {
    content.innerHTML = `<header class="top" data-shell="list-header">${tabs(activeTab)}
      ${iconButton('search', activeTab === 'notes' ? '搜索便签 (Ctrl+F)' : '搜索 (Ctrl+F)', 'toggle-search', `aria-pressed="${searchActive}"`, searchActive)}
      ${iconButton('plus', '新建便签 (Ctrl+N)', 'new-note', activeTab === 'notes' ? '' : 'hidden')}
      ${iconButton('pin', state.settings.pinned ? '取消钉住' : '钉住侧栏', 'pin', `aria-pressed="${!!state.settings.pinned}"`, !!state.settings.pinned)}
      ${iconButton('settings', '设置 (Ctrl+,)', 'settings')}
      ${iconButton('collapse', '收起 (Esc)', 'collapse')}</header><div class="page-body"></div>`;
    return content.querySelector('.page-body');
  }
  const seg = header.querySelector('.seg');
  if (seg) {
    seg.dataset.active = activeTab;
    seg.querySelectorAll('button[data-page]').forEach(btn => {
      const on = btn.dataset.page === activeTab;
      btn.classList.toggle('on', on);
      if (on) btn.setAttribute('aria-current', 'page');
      else btn.removeAttribute('aria-current');
    });
  }
  const searchBtn = header.querySelector('[data-action="toggle-search"]');
  if (searchBtn) {
    searchBtn.classList.toggle('on', searchActive);
    searchBtn.setAttribute('aria-pressed', String(searchActive));
    const searchLabel = activeTab === 'notes' ? '搜索便签 (Ctrl+F)' : '搜索 (Ctrl+F)';
    searchBtn.title = searchLabel;
    searchBtn.setAttribute('aria-label', searchLabel);
  }
  const plusBtn = header.querySelector('[data-action="new-note"]');
  if (plusBtn) plusBtn.hidden = activeTab !== 'notes';
  return body;
}

function renderTasks({ animateRows = true } = {}) {
  const searchActive = showSearch || Boolean(taskQuery);
  const onTodayTimeline = filter === 'today' && timelineMode;
  const body = ensureListShell('tasks', searchActive);
  body.innerHTML = `<div class="date"><h2>${escapeHtml(filters[filter])}</h2><span class="date-meta"><svg id="today-ring" class="progress-ring" viewBox="0 0 18 18" aria-hidden="true" hidden><circle class="ring-track" cx="9" cy="9" r="7"/><circle class="ring-fill" cx="9" cy="9" r="7" stroke-dasharray="43.98" stroke-dashoffset="43.98"/></svg><span id="today-summary"></span></span></div>
    ${searchActive ? `<label class="search task-search"><span class="search-icon" aria-hidden="true">${icons.search}</span><input id="task-search" aria-label="搜索待办" placeholder="搜索标题、备注或来源" value="${escapeHtml(taskQuery)}"><button type="button" class="clear-search" data-action="clear-task-search" ${taskQuery ? '' : 'hidden'} aria-label="清除搜索">${icons.close}</button></label>` : ''}
    <nav class="chips" aria-label="待办时间">${Object.entries(filters).map(([id, label]) => `<button type="button" class="chip${filter === id ? ' on' : ''}" data-filter="${id}" aria-pressed="${filter === id}">${label}</button>`).join('')}<button type="button" class="chip${onTodayTimeline ? ' on' : ''}" data-action="timeline" aria-pressed="${onTodayTimeline}">时间轴</button></nav>
    <div class="add-wrap"><form id="quick" class="add"><button type="submit" class="plus" aria-label="添加待办" title="添加待办">+</button>
      <input name="title" aria-label="待办标题" maxlength="300" autocomplete="off" placeholder="记一件事，或输入「明天下午3点 交方案」" value="${escapeHtml(quick)}">
      <button class="tag" type="button" data-action="new-task" title="设置截止或提醒时间">设时间</button></form><div class="nlp-bar" id="nlp-bar" hidden></div></div>
    <div class="list" id="task-list"></div><footer class="foot"><button type="button" data-action="collapse">Esc 收起</button><span id="week-summary"></span></footer>`;
  updateQuickPreview();
  renderTaskRows({ animate: animateRows });
}

function updateQuickPreview() {
  const bar = content.querySelector('#nlp-bar');
  if (!bar) return;
  if (ignoreAutoParse || !quick.trim()) {
    bar.hidden = true;
    bar.innerHTML = '';
    return;
  }
  const parsed = parseNaturalTask(quick);
  if (!parsed.hasTime) {
    bar.hidden = true;
    bar.innerHTML = '';
    return;
  }
  const pill = parsed.remind_at
    ? `<span class="nlp-pill">${icons.bell}提醒 · ${escapeHtml(smartShortDateTime(parsed.remind_at))}</span>`
    : `<span class="nlp-pill">截止 · ${escapeHtml(smartShortDateTime(parsed.due_at))}</span>`;
  bar.innerHTML = `${pill}<span class="nlp-title">${escapeHtml(parsed.title)}</span><button type="button" class="nlp-ignore" data-action="ignore-nlp" title="按原文创建，不解析时间" aria-label="忽略自动解析的时间">${icons.close}</button>`;
  bar.hidden = false;
}

function taskRow(task, now, overdue = false) {
  const title = escapeHtml(task.title);
  const due = task.due_at ? `<span class="pill${overdue ? ' over' : ''}">${overdue ? '逾期 · ' : ''}${dateLabel(task.due_at, now)}${overdue ? '' : ' 截止'}</span>` : '';
  let reminder = '';
  if (!task.completed && task.remind_at) {
    const time = dateLabel(task.remind_at, now);
    if (task.reminder_status === 'failed') {
      const reason = Date.parse(task.remind_at) < now.getTime() ? '提醒已错过' : '提醒未设好';
      reminder = `<span class="pill miss">${icons.bell}${time} ${reason}</span>`;
    } else if (['scheduled', 'pending'].includes(task.reminder_status)) {
      reminder = `<span class="pill rem">${icons.bell}${time} 提醒</span>`;
    }
  }
  const source = task.source ? `<span class="src">来自 ${escapeHtml(task.source.app === 'WithPin' ? '便签' : task.source.app)}</span>` : '';
  let rowAction = '';
  if (!task.completed && task.remind_at) {
    rowAction = `<button type="button" class="row-action" data-action="snooze" data-id="${escapeHtml(task.id)}" data-minutes="30" title="推迟提醒 30 分钟" aria-label="推迟提醒 30 分钟">+30分</button>`;
  } else if (!task.completed && filter === 'unscheduled' && !task.due_at) {
    rowAction = `<button type="button" class="row-action" data-action="move-today" data-id="${escapeHtml(task.id)}" title="安排到今天" aria-label="安排到今天">今天</button>`;
  }
  return `<div class="item${overdue ? ' hl' : ''}${task.completed ? ' d' : ''}" data-task-id="${escapeHtml(task.id)}">
    <button type="button" class="ck${task.completed ? ' done' : ''}" data-action="complete" data-id="${escapeHtml(task.id)}" aria-pressed="${!!task.completed}" aria-label="${task.completed ? '重新打开' : '完成'}：${title}">${task.completed ? icons.check : ''}</button>
    <button type="button" class="item-main" data-action="detail" data-id="${escapeHtml(task.id)}"><span class="t">${title}</span>${due || reminder || source ? `<span class="meta">${due}${reminder}${source}</span>` : ''}</button>${rowAction}</div>`;
}

function saveListPosition() {
  const list = content.querySelector('#task-list');
  if (!list) return;
  if (list.querySelector('details')) doneOpen = list.querySelector('details').open;
  const focus = list.contains(document.activeElement) ? document.activeElement : null;
  listPosition = { scroll: list.scrollTop, id: focus?.dataset.id, action: focus?.dataset.action };
}

function doneGroupHtml(done, now) {
  return done.length
    ? `<details class="done-group" ${doneOpen ? 'open' : ''}><summary class="sec">已完成 <i>${done.length}<span class="folded"> · 已折叠</span></i></summary>${done.map(task => taskRow(task, now)).join('')}</details>`
    : '';
}

function timelineRows(now) {
  const [startOfToday, endOfToday] = bounds('today', now);
  const startMs = startOfToday.getTime();
  const endMs = endOfToday.getTime();
  const nowMs = now.getTime();
  const term = taskQuery.trim().toLocaleLowerCase();
  const matches = task => !term || [task.title, task.notes, task.source?.app, task.source?.excerpt]
    .filter(Boolean).join('\n').toLocaleLowerCase().includes(term);

  const priorOverdue = state.tasks.filter(task => !task.completed && matches(task) && task.due_at && Date.parse(task.due_at) < startMs)
    .sort(compareTasks);
  const priorIds = new Set(priorOverdue.map(task => task.id));

  const todayTimed = state.tasks.filter(task => {
    if (task.completed || priorIds.has(task.id) || !matches(task)) return false;
    const primary = Date.parse(task.due_at || task.remind_at);
    return Number.isFinite(primary) && primary >= startMs && primary < endMs;
  }).sort(compareTasks);

  const slots = [];
  const slotMap = new Map();
  for (const task of todayTimed) {
    const key = timeLabel(new Date(task.due_at || task.remind_at));
    let bucket = slotMap.get(key);
    if (!bucket) {
      bucket = [];
      slotMap.set(key, bucket);
      slots.push([key, bucket]);
    }
    bucket.push(task);
  }

  const untimed = state.tasks.filter(task => !task.completed && matches(task) && !task.due_at && !task.remind_at)
    .sort(compareTasks);
  const doneToday = taskGroups('today', now).done;

  const overdueHtml = priorOverdue.length
    ? `<div class="sec bad">逾期 <i>${priorOverdue.length}</i></div>${priorOverdue.map(task => taskRow(task, now, true)).join('')}`
    : '';
  const slotsHtml = slots.map(([time, tasks]) => `<div class="timeline-row"><time>${time}</time><div>${tasks.map(task => taskRow(task, now, Boolean(task.due_at && Date.parse(task.due_at) < nowMs))).join('')}</div></div>`).join('');
  const untimedHtml = untimed.length
    ? `<div class="sec">未设时间 <i>${untimed.length}</i></div>${untimed.map(task => taskRow(task, now)).join('')}`
    : '';
  const doneHtml = doneGroupHtml(doneToday, now);

  if (overdueHtml || slotsHtml || untimedHtml || doneHtml) {
    return `${overdueHtml}${slotsHtml}${untimedHtml}${doneHtml}`;
  }
  return term
    ? emptyState('search', '没有找到匹配的待办', '换个关键词试试，或按 Esc 清除搜索')
    : emptyState('checkCircle', '今日清清爽爽', '按回车随手记一件事，或输入「下午3点 给小王回电话」');
}

function renderTaskRows({ restoreFocus = false, animate = true } = {}) {
  const list = content.querySelector('#task-list');
  if (!list) return;
  const now = new Date();
  const { late, upcoming, done } = taskGroups(filter, now);
  const previousPositions = new Map([...list.querySelectorAll('[data-task-id]')].map(element => [element.dataset.taskId, element.getBoundingClientRect()]));
  const group = (label, rows, overdue) => rows.length ? `<div class="sec${overdue ? ' bad' : ''}">${label} <i>${rows.length}</i></div>${rows.map(task => taskRow(task, now, overdue)).join('')}` : '';
  if (filter === 'today' && timelineMode) list.innerHTML = timelineRows(now);
  else if (filter === 'completed') list.innerHTML = group('最近完成', done, false) || emptyState('tray', '还没有完成记录', '勾选完成任意待办后会出现在这里');
  else list.innerHTML = (group('逾期', late, true) + group(filter === 'all' ? '未完成' : filters[filter], upcoming, false) + doneGroupHtml(done, now))
    || (taskQuery.trim()
      ? emptyState('search', '没有找到匹配的待办', '换个关键词试试，或按 Esc 清除搜索')
      : filter === 'today'
        ? emptyState('checkCircle', '今日清清爽爽', '按回车随手记一件事，或输入「下午3点 给小王回电话」')
        : emptyState('tray', '这里还没有待办', '在上方输入标题并按回车即可添加'));
  if (listPosition) {
    list.scrollTop = listPosition.scroll;
    if (restoreFocus) {
      const target = [...list.querySelectorAll('[data-id]')].find(button => button.dataset.id === listPosition.id && button.dataset.action === listPosition.action);
      (target || list.querySelector('summary') || content.querySelector('#quick input'))?.focus({ preventScroll: true });
    }
  }
  const totalToday = late.length + upcoming.length + done.length;
  const ring = content.querySelector('#today-ring');
  const summaryEl = content.querySelector('#today-summary');
  if (ring && summaryEl) {
    if (filter === 'today' && totalToday > 0) {
      ring.hidden = false;
      const ratio = done.length / totalToday;
      const fill = ring.querySelector('.ring-fill');
      if (fill) fill.style.strokeDashoffset = String((43.98 * (1 - ratio)).toFixed(2));
      summaryEl.classList.toggle('all-done', done.length === totalToday);
      setMotionText(summaryEl, `${shortDate(now)} ${weekday(now)} · ${done.length}/${totalToday}`);
    } else {
      ring.hidden = true;
      summaryEl.classList.remove('all-done');
      setMotionText(summaryEl, `${shortDate(now)} ${weekday(now)} · ${late.length + upcoming.length} 项待做`);
    }
  }
  setMotionText(content.querySelector('#week-summary'), `本周还有 ${state.tasks.filter(task => !task.completed && inPeriod(task, 'week', now)).length} 项`);
  if (animate) animateList(list, previousPositions);
}


function detailFields() {
  const existing = detail.id ? state.tasks.find(task => task.id === detail.id) : null;
  if (detail.id && !existing) return null;
  const task = existing || detail;
  const draft = taskDrafts.get(detail.key);
  return { task, form: draft ?? { title: task.title, notes: task.notes, due: localInput(task.due_at), remind: localInput(task.remind_at) } };
}

function renderDateCard(label, fieldName, value, shortcuts, disabled = false) {
  const showInput = Boolean(value) || pickerVisibleFields.has(fieldName);
  const pills = shortcuts.map(([key, text]) => `<button type="button" class="chip" data-action="time-shortcut" data-field="${fieldName}" data-time="${key}" ${disabled ? 'disabled' : ''}>${text}</button>`).join('');
  return `<section class="date-card${disabled ? ' is-disabled' : ''}">
    <div class="date-card-head"><strong>${label}</strong>${value ? `<button type="button" class="text-button" data-action="time-shortcut" data-field="${fieldName}" data-time="clear" ${disabled ? 'disabled' : ''}>清除</button>` : '<span class="muted">未设置</span>'}</div>
    <input type="datetime-local" name="${fieldName}" aria-label="${label}" value="${escapeHtml(value)}" ${showInput ? '' : 'hidden'} ${disabled ? 'disabled' : ''}>
    <div class="time-shortcuts" aria-label="${label}快捷操作">${pills}${!showInput ? `<button type="button" class="chip accent" data-action="show-date-picker" data-field="${fieldName}" ${disabled ? 'disabled' : ''}>自选时间</button>` : ''}</div>
  </section>`;
}

function renderReminderSection(task) {
  if (!detail.id) return '';
  let statusHtml = '';
  if (task.reminder_status === 'scheduled' && task.remind_at && Date.parse(task.remind_at) > Date.now()) {
    statusHtml = `<div class="reminder-pill ok">${icons.bell}<span>提醒已设好 · ${timeLabel(new Date(task.remind_at))}</span></div>`;
  } else if (task.reminder_status === 'pending') {
    statusHtml = `<div class="reminder-pill pending">${icons.bell}<span>正在安排提醒…</span></div>`;
  } else if (task.reminder_status === 'failed') {
    statusHtml = `<p class="hint danger">提醒未设好。${escapeHtml(task.reminder_error || '请检查 Windows 通知设置后，重新选一个未来时间。')}</p>`;
  } else if (task.remind_at && Date.parse(task.remind_at) <= Date.now()) {
    statusHtml = `<div class="reminder-pill warn">${icons.clock}<span>提醒时间已过</span></div>`;
  }
  const snoozeHtml = task.remind_at && !task.completed
    ? `<div class="snooze-row"><span>稍后提醒</span><button type="button" class="chip" data-action="snooze" data-id="${escapeHtml(task.id)}" data-minutes="10">10 分钟</button><button type="button" class="chip" data-action="snooze" data-id="${escapeHtml(task.id)}" data-minutes="30">30 分钟</button><button type="button" class="chip" data-action="snooze" data-id="${escapeHtml(task.id)}" data-minutes="60">1 小时</button></div>`
    : '';
  return `${statusHtml}${snoozeHtml}`;
}

function renderDetail() {
  const fields = detailFields();
  const back = '<button class="text-button back-link" type="button" data-action="back-task">返回列表</button>';
  if (!fields) {
    content.innerHTML = `<div class="form"><header class="form-head"><h1>待办详情</h1>${back}</header>${emptyState('checkCircle', '这条待办已不存在', '可能已被删除或不在当前备份中')}</div>`;
    return;
  }
  const { task, form } = fields;
  const source = task.source;
  const sourceAction = source?.app === 'WithPin' && source.ref ? `<button type="button" class="text-button" data-action="source-note" data-note-id="${escapeHtml(source.ref.toLowerCase())}">回到来源便签 ↗</button>` : '';
  const typeSource = source?.app === 'WithType' && historyLink.test(source.ref) ? '<button type="button" class="text-button" data-action="source">打开 WithType 原文 ↗</button>' : '';
  const statusBanner = detail.id
    ? `<button type="button" class="status-banner${task.completed ? ' done' : ''}" data-action="detail-toggle-complete">${task.completed ? icons.checkCircle : icons.circle}<span>${task.completed ? '已完成（点击重新打开）' : '标为已完成'}</span></button>`
    : '';
  content.innerHTML = `<form id="detail" class="form"><header class="form-head"><h1>${detail.id ? '待办详情' : '新待办'}</h1>${back}</header>
    ${statusBanner}
    <label class="field">标题<input name="title" required maxlength="300" placeholder="要做什么？" value="${escapeHtml(form.title)}"></label>
    <label class="field">备注<textarea name="notes" rows="3" maxlength="10000" placeholder="补充细节或上下文（可选）">${escapeHtml(form.notes)}</textarea></label>
    ${renderDateCard('截止时间', 'due', form.due, [['today', '今天'], ['tomorrow', '明天'], ['weekend', '本周末']])}
    ${renderDateCard('提醒时间', 'remind', form.remind, [['10', '10 分钟后'], ['30', '30 分钟后'], ['60', '1 小时后']], Boolean(task.completed))}
    ${renderReminderSection(task)}
    ${source ? `<div class="source"><strong>${escapeHtml(source.app)} 摘录</strong>${source.excerpt ? `<p>${escapeHtml(source.excerpt)}</p>` : ''}${typeSource}${sourceAction}</div>` : ''}
    <div class="form-actions">${detail.id ? '<button class="text-button danger" type="button" data-action="remove-task">删除待办</button>' : '<span></span>'}<button class="primary" type="submit">保存待办</button></div></form>`;
}

function shortcutISO(kind) {
  const now = new Date();
  if (kind === 'clear') return '';
  if (kind === 'today') {
    now.setHours(18, 0, 0, 0);
  } else if (kind === 'tomorrow') {
    now.setDate(now.getDate() + 1);
    now.setHours(9, 0, 0, 0);
  } else if (kind === 'weekend') {
    const days = (6 - now.getDay() + 7) % 7 || 7;
    now.setDate(now.getDate() + days);
    now.setHours(18, 0, 0, 0);
  } else {
    now.setMinutes(now.getMinutes() + Number(kind));
  }
  return localInput(now.toISOString());
}

function setDetailTime(field, kind) {
  if (kind === 'clear') pickerVisibleFields.delete(field);
  else pickerVisibleFields.add(field);
  const input = content.querySelector(`#detail [name="${field}"]`);
  if (!input) return;
  input.value = shortcutISO(kind);
  taskDrafts.set(detail.key, Object.fromEntries(new FormData(content.querySelector('#detail'))));
  renderDetail();
  if (kind !== 'clear') content.querySelector(`#detail [name="${field}"]`)?.focus({ preventScroll: true });
  message(kind === 'clear' ? `${field === 'due' ? '截止时间' : '提醒时间'}已清除，保存后生效` : '时间已更新，保存后生效');
}

function noteLabel(note) {
  return note.title.trim() || note.text.trim().split('\n')[0].slice(0, 34) || '无标题便签';
}

function noteMeta(note) {
  if (!Number.isFinite(note?.updatedAt)) return '';
  const date = new Date(note.updatedAt * 1000 + 978307200000);
  const elapsed = Date.now() - date.getTime();
  if (elapsed < 60000) return '刚刚';
  const [today] = bounds('today', new Date());
  return date >= today ? timeLabel(date) : shortDate(date);
}

function renderNoteRows() {
  const list = content.querySelector('#note-list');
  if (!list) return;
  const term = noteQuery.trim().toLocaleLowerCase();
  const folderMap = new Map(state.folders.map(folder => [folder.id.toLowerCase(), folder.name]));
  const notes = state.notes.filter(note => {
    const inFolder = folderFilter === 'unfiled' ? !note.folderId : !folderFilter || folderFilter === 'all' || note.folderId?.toLowerCase() === folderFilter;
    return inFolder && (!term || `${note.title}\n${note.text}`.toLocaleLowerCase().includes(term));
  });
  list.innerHTML = notes.map(note => {
    const meta = noteMeta(note);
    const folderName = note.folderId ? folderMap.get(note.folderId.toLowerCase()) : '';
    const snippet = escapeHtml(note.text.trim());
    return `<div class="note-card-wrap"><button type="button" class="note${note.pinned ? ' pinned' : ''}" data-action="edit-note" data-id="${escapeHtml(note.id)}"><h3><span class="note-heading">${note.pinned ? `<span class="star">${icons.pin}置顶</span>` : ''}<span class="note-title-text">${escapeHtml(noteLabel(note))}</span></span>${meta ? `<small>${meta}</small>` : ''}</h3>${snippet ? `<p>${snippet}</p>` : ''}${folderName ? `<span class="note-folder-tag">${escapeHtml(folderName)}</span>` : ''}</button><button type="button" class="note-pin-btn" data-action="toggle-note-pin" data-id="${escapeHtml(note.id)}" title="${note.pinned ? '取消置顶' : '置顶'}" aria-label="${note.pinned ? '取消置顶' : '置顶'}">${note.pinned ? icons.pinOff : icons.pin}</button></div>`;
  }).join('') || (term
    ? emptyState('search', '没有找到匹配的便签', '换个关键词试试')
    : emptyState('note', '随时记下手边想法', '点右上角 ＋ 或按 Ctrl+N 新建第一张便签，选中文字还能直接转成待办'));
}

function renderNotes() {
  const searchActive = showSearch || Boolean(noteQuery);
  const folderButtons = [['all', '全部便签'], ['unfiled', '未归类'], ...state.folders.map(folder => [folder.id.toLowerCase(), folder.name])]
    .map(([id, label]) => `<button type="button" class="folder-chip${folderFilter === id ? ' on' : ''}" data-folder-filter="${escapeHtml(id)}">${escapeHtml(label)}</button>`).join('');
  const activeFolder = state.folders.find(folder => folder.id.toLowerCase() === folderFilter);
  const manageFolder = activeFolder ? `<button type="button" class="text-button" data-action="rename-folder" data-id="${escapeHtml(activeFolder.id)}">重命名</button><button type="button" class="text-button danger" data-action="remove-folder" data-id="${escapeHtml(activeFolder.id)}">删除</button>` : '';
  const folderForm = folderEditor ? `<form id="folder-form" class="folder-editor"><input name="name" maxlength="40" autocomplete="off" aria-label="${folderEditor.mode === 'rename' ? '重命名文件夹' : '新文件夹名称'}" placeholder="${folderEditor.mode === 'rename' ? '输入新名称' : '新文件夹名称'}" value="${escapeHtml(folderEditor.value || '')}"><button type="submit" class="primary">保存</button><button type="button" class="secondary" data-action="cancel-folder-editor">取消</button></form>` : '';
  const body = ensureListShell('notes', searchActive);
  body.innerHTML = `<div class="folder-toolbar"><div class="folder-scroller">${folderButtons}</div><button type="button" class="text-button" data-action="new-folder">＋ 文件夹</button>${manageFolder}</div>
    ${folderForm}
    ${searchActive ? `<label class="search"><span class="search-icon" aria-hidden="true">${icons.search}</span><input id="note-search" aria-label="搜索标题或正文" placeholder="搜索标题或正文" value="${escapeHtml(noteQuery)}"><button type="button" class="clear-search" data-action="clear-note-search" ${noteQuery ? '' : 'hidden'} aria-label="清除搜索">${icons.close}</button></label>` : ''}
    <div class="note-list" id="note-list"></div>`;
  renderNoteRows();
}

function markdownInline(value) {
  let html = escapeHtml(value);
  html = html.replace(/`([^`]+)`/g, '<code>$1</code>');
  html = html.replace(/\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/g, '<a href="$2" rel="noreferrer">$1</a>');
  html = html.replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');
  html = html.replace(/\*([^*]+)\*/g, '<em>$1</em>');
  return html;
}

function markdownHTML(source = '') {
  const lines = String(source).split(/\r?\n/);
  const output = [];
  let list = null;
  let code = false;
  for (const line of lines) {
    if (line.trim().startsWith('```')) {
      if (code) { output.push('</code></pre>'); code = false; }
      else { output.push('<pre><code>'); code = true; }
      continue;
    }
    if (code) { output.push(escapeHtml(line) + '\n'); continue; }
    const closeList = () => { if (list) { output.push(`</${list}>`); list = null; } };
    if (!line.trim()) { closeList(); continue; }
    const heading = line.match(/^(#{1,3})\s+(.+)$/);
    if (heading) { closeList(); output.push(`<h${heading[1].length}>${markdownInline(heading[2])}</h${heading[1].length}>`); continue; }
    if (/^[-*_]{3,}\s*$/.test(line)) { closeList(); output.push('<hr>'); continue; }
    const quote = line.match(/^>\s?(.*)$/);
    if (quote) { closeList(); output.push(`<blockquote>${markdownInline(quote[1])}</blockquote>`); continue; }
    const task = line.match(/^[-*]\s+\[([ xX])\]\s+(.+)$/);
    if (task) { if (list !== 'ul') { closeList(); output.push('<ul>'); list = 'ul'; } output.push(`<li class="md-task"><input type="checkbox" disabled ${task[1].toLowerCase() === 'x' ? 'checked' : ''}>${markdownInline(task[2])}</li>`); continue; }
    const bullet = line.match(/^[-*]\s+(.+)$/);
    if (bullet) { if (list !== 'ul') { closeList(); output.push('<ul>'); list = 'ul'; } output.push(`<li>${markdownInline(bullet[1])}</li>`); continue; }
    const ordered = line.match(/^\d+\.\s+(.+)$/);
    if (ordered) { if (list !== 'ol') { closeList(); output.push('<ol>'); list = 'ol'; } output.push(`<li>${markdownInline(ordered[1])}</li>`); continue; }
    closeList(); output.push(`<p>${markdownInline(line)}</p>`);
  }
  if (list) output.push(`</${list}>`);
  if (code) output.push('</code></pre>');
  return output.join('');
}

function renderNoteEditor() {
  const current = state.notes.find(note => note.id === noteId);
  const note = editedNote?.id === noteId ? editedNote : current;
  if (!note) {
    if (isLargeNoteWindow) {
      content.innerHTML = `<div class="form"><header class="form-head"><h1>便签</h1><button class="text-button" type="button" data-action="back-note">关闭窗口</button></header>${emptyState('note', '这张便签已不存在', '可能已在其他窗口被删除')}</div>`;
      return;
    }
    page = 'notes';
    renderNotes();
    return;
  }
  const lines = note.text ? note.text.split(/\r\n?|\n/).map(line => `<div>${escapeHtml(line) || '<br>'}</div>`).join('') : '';
  const folderOptions = `<option value="">未归类</option>${state.folders.map(folder => `<option value="${escapeHtml(folder.id.toLowerCase())}" ${note.folderId === folder.id ? 'selected' : ''}>${escapeHtml(folder.name)}</option>`).join('')}`;
  const expandButton = !isLargeNoteWindow ? iconButton('expand', '在大窗口编辑', 'open-large-note') : '';
  content.innerHTML = `<header class="top note-top"><button class="note-back" type="button" data-action="back-note"><span class="ib">${icons.back}</span>${isLargeNoteWindow ? '关闭编辑' : '全部便签'}</button>
      <div class="note-mode"><button type="button" class="chip${noteMode === 'edit' ? ' on' : ''}" data-action="note-edit-mode">编辑</button><button type="button" class="chip${noteMode === 'preview' ? ' on' : ''}" data-action="note-preview-mode">预览</button></div>
      <button type="button" class="text-button danger note-delete" data-action="remove-note" data-id="${escapeHtml(note.id)}">删除</button>
      ${iconButton('pin', note.pinned ? '取消置顶' : '置顶便签', 'pin-note', `aria-pressed="${!!note.pinned}"`, !!note.pinned)}${expandButton}</header>
    ${noteMode === 'preview' ? `<div class="note-surface preview"><div class="markdown-preview">${markdownHTML(note.text) || '<p class="muted">这张便签还没有内容。</p>'}</div></div>` : `<div class="editor"><input id="note-title" aria-label="便签标题" placeholder="无标题便签" maxlength="300" value="${escapeHtml(note.title)}">
    <div class="note-tools"><label>文件夹<select id="note-folder" aria-label="便签文件夹">${folderOptions}</select></label></div>
    <div class="note-surface edit"><div class="note-body" id="note-body" role="textbox" aria-label="便签正文" aria-multiline="true" aria-keyshortcuts="Control+Enter" contenteditable="plaintext-only" data-placeholder="支持 Markdown，写下想记住的事…">${lines}</div></div>
    <div class="selection-layer" aria-hidden="true"></div><button class="pop" type="button" data-action="note-to-task" hidden>存为待办 · Ctrl+↵</button></div>`}
    <footer class="foot"><span id="note-status">${editedNote ? '正在保存…' : '已保存'}</span><span id="note-size">${[...note.text].length} 字</span></footer>`;
}

function renderSettings() {
  const { pinned, side, allowWithType, startup, displayMode, displayId } = state.settings;
  const displays = state.displays ?? [];
  const displayOptions = displays.map(({ id, label, width, height, primary }) => {
    const selected = displayMode === 'fixed' && id === displayId ? ' selected' : '';
    return `<option value="${id}"${selected}>${escapeHtml(label)} · ${width}×${height}${primary ? ' · 主屏' : ''}</option>`;
  }).join('');
  const disconnected = displayMode === 'fixed' && !displays.some(display => display.id === displayId);
  content.innerHTML = `<div class="form settings-page"><header class="form-head"><h1>设置</h1><button class="text-button" data-page="tasks">返回待办</button></header>
    <section class="settings-card"><h2>侧栏</h2>
      <div class="setting"><span>屏幕位置</span><div class="seg-inline" role="group" aria-label="屏幕位置"><button type="button" class="${side !== 'left' ? 'on' : ''}" data-action="setting-choice" data-setting="side" data-value="right">右侧</button><button type="button" class="${side === 'left' ? 'on' : ''}" data-action="setting-choice" data-setting="side" data-value="left">左侧</button></div></div>
      <div class="setting-divider"></div>
      <label class="setting"><span>所在显示器</span><select id="display-choice">
        <option value="follow">跟随鼠标所在屏幕</option>${displayOptions}
        ${disconnected ? '<option value="disconnected" selected disabled>指定显示器未连接 · 暂用主屏</option>' : ''}
      </select></label>
      <div class="setting-divider"></div>
      <label class="setting"><span><strong>保持侧栏展开</strong><small>切到其他应用时不自动收起</small></span><input class="switch" data-setting="pinned" type="checkbox" ${pinned ? 'checked' : ''}></label>
      <div class="setting-divider"></div>
      <label class="setting"><span>登录 Windows 后启动</span><input class="switch" data-setting="startup" type="checkbox" ${startup ? 'checked' : ''}></label>
      <div class="setting-divider"></div>
      <button class="text-button" type="button" data-action="hide">隐藏到托盘</button>
    </section>
    <section class="settings-card"><h2>WithType 联动</h2>
      <label class="setting"><span><strong>允许本机 WithType 创建待办</strong><small>开启后，在 WithType 服务设置里连接 WithPin。待办只在确认后写入。</small></span><input class="switch" data-setting="allowWithType" type="checkbox" ${allowWithType ? 'checked' : ''}></label>
      ${state.bridgeError ? '<p class="hint danger">本机连接未启动，请重开 WithPin。</p>' : ''}
    </section>
    <section class="settings-card"><h2>存储与备份</h2>
      ${state.lastBackup ? `<p class="hint">最近一份自动备份 ${escapeHtml(state.lastBackup)}</p>` : '<p class="hint">自动保存在本机 SQLite 数据库中</p>'}
      <div class="action-group"><button class="secondary" type="button" data-action="export">导出备份</button><button class="secondary" type="button" data-action="restore">恢复备份</button></div>
      <button class="secondary full-width" type="button" data-action="folder">打开本机备份目录</button>
    </section>
    <section class="settings-card"><h2>通知</h2>
      <p class="hint">请让 WithPin 保持在托盘运行。系统的通知设置和勿扰模式会影响提醒。</p>
      ${state.notificationSetup ? '' : '<p class="hint danger">通知注册未完成。请用 Windows 试用包启动 WithPin。</p>'}
    </section>
    <section class="settings-card"><h2>键盘快捷键</h2>
      <div class="shortcut-list">
        <div class="shortcut-row"><span>快速添加待办</span><kbd>Ctrl+K</kbd></div>
        <div class="shortcut-row"><span>搜索待办 / 便签</span><kbd>Ctrl+F</kbd></div>
        <div class="shortcut-row"><span>切换待办 / 便签</span><kbd>Ctrl+1 / 2</kbd></div>
        <div class="shortcut-row"><span>收起侧栏 / 返回</span><kbd>Esc</kbd></div>
      </div>
    </section>
    <button class="quit-button" type="button" data-action="quit">退出 WithPin</button></div>`;
}

function syncChrome() {
  app.hidden = false;
  app.dataset.side = state.settings.side || 'right';
  app.dataset.expanded = state.expanded;
  const pin = content.querySelector('[data-action="pin"]');
  pin?.classList.toggle('on', !!state.settings.pinned);
  pin?.setAttribute('aria-pressed', String(!!state.settings.pinned));
  const today = taskGroups('today', new Date());
  const text = `今天 ${today.late.length + today.upcoming.length} 项`;
  handle.title = text;
  handle.setAttribute('aria-label', `展开 WithPin，${text}`);
  const counter = handle.querySelector('.n');
  const count = String(today.late.length);
  counter.hidden = !today.late.length;
  setMotionText(counter, count);
}

function render() {
  selectedText = '';
  if (isEdgeWindow) {
    syncChrome();
    return;
  }
  const viewKey = `${page}:${detail?.id || detail?.key || ''}:${noteId || ''}`;
  const viewChanged = lastViewKey !== viewKey;
  if (page === 'notes') renderNotes();
  else if (page === 'note-editor') renderNoteEditor();
  else if (page === 'settings') renderSettings();
  else if (detail) renderDetail();
  else renderTasks({ animateRows: !viewChanged });
  syncChrome();
  lastViewKey = viewKey;
  if (viewChanged) animateContent();
  api.surface?.(page).catch(report);
}


// Chromium wraps Enter in blocks and inserts a trailing <br> as a caret placeholder.
function noteLines(block) {
  const lines = [];
  let line = '';
  let hasInline = false;
  for (const node of block.childNodes) {
    if (node.nodeName === 'DIV' || node.nodeName === 'P') {
      if (hasInline) lines.push(line);
      for (const text of noteLines(node)) lines.push(text);
      line = '';
      hasInline = false;
    } else if (node.nodeName === 'BR') {
      if (node !== block.lastChild) {
        lines.push(line);
        line = '';
        hasInline = true;
      }
    } else {
      line += node.textContent;
      hasInline = true;
    }
  }
  if (hasInline || !lines.length) lines.push(line);
  return lines;
}

function captureNote() {
  if (noteComposing) return;
  const previous = state.notes.find(note => note.id === noteId);
  if (!previous) return;
  const text = noteLines(document.querySelector('#note-body')).join('\n').replace(/\r\n?/g, '\n');
  editedNote = { ...previous, title: document.querySelector('#note-title').value, text };
  setMotionText(document.querySelector('#note-size'), `${[...text].length} 字`);
  setMotionText(document.querySelector('#note-status'), '正在保存…');
  clearTimeout(noteTimer);
  noteTimer = setTimeout(flushNote, 650);
}

function flushNote() {
  clearTimeout(noteTimer);
  if (!editedNote) return notePending;
  const note = editedNote;
  editedNote = undefined;
  notePending = notePending.then(async () => {
    try {
      const saved = await api.note('save', note);
      state = { ...state, notes: state.notes.map(item => item.id === note.id ? saved : item) };
      if (!editedNote && noteId === note.id) setMotionText(document.querySelector('#note-status'), '已保存');
      return true;
    } catch (error) {
      editedNote ??= note;
      setMotionText(document.querySelector('#note-status'), '未保存');
      report(error);
      return false;
    }
  });
  return notePending;
}

function updateSelection() {
  const body = content.querySelector('#note-body');
  if (!body) return;
  const selection = document.getSelection();
  const button = content.querySelector('.pop');
  const layer = content.querySelector('.selection-layer');
  const range = selection?.rangeCount && selection.getRangeAt(0);
  if (!range || range.collapsed || !body.contains(range.commonAncestorContainer) || !selection.toString().trim()) {
    if (document.activeElement === button) return;
    selectedText = '';
    layer.replaceChildren();
    body.classList.remove('selection-active');
    hideSelectionPop(button);
    body.querySelector('.pop-anchor')?.classList.remove('pop-anchor');
    return;
  }
  selectedText = selection.toString().trim();
  let line = range.endContainer.nodeType === Node.ELEMENT_NODE ? range.endContainer : range.endContainer.parentElement;
  while (line !== body && line.parentElement !== body) line = line.parentElement;
  const editor = body.parentElement;
  const container = editor.getBoundingClientRect();
  const previous = body.querySelector('.pop-anchor');
  if (previous && previous !== line) previous.classList.remove('pop-anchor');
  button.hidden = false;
  requestAnimationFrame(() => button.classList.add('pop-show'));
  const rects = [...range.getClientRects()].filter(rect => rect.width);
  const last = rects.at(-1);
  if (!last) return;
  body.classList.add('selection-active');
  const marks = rects.map(rect => {
    const mark = document.createElement('span');
    const h = Math.max(16, Math.round(rect.height * 0.85));
    mark.style.left = `${rect.left - container.left + editor.scrollLeft}px`;
    mark.style.top = `${rect.top - container.top + editor.scrollTop + (rect.height - h) / 2}px`;
    mark.style.width = `${rect.width}px`;
    mark.style.height = `${h}px`;
    return mark;
  });
  layer.replaceChildren(...marks);
  const y = line === body ? last.bottom : line.getBoundingClientRect().bottom - (line.classList.contains('pop-anchor') ? 44 : 0);
  button.style.top = `${y - container.top + editor.scrollTop + 8}px`;
  button.style.left = `${body.offsetLeft}px`;
  if (line !== body) line.classList.add('pop-anchor');
}

async function navigate(target, options = {}) {
  if (target === page && !detail && !options.task && !options.noteId) return true;
  if (page === 'note-editor' && !await flushNote()) return false;
  if (!detail && page === 'tasks') saveListPosition();
  pickerVisibleFields.clear();
  page = target;
  detail = options.task;
  noteId = options.noteId;
  hideNotice();
  render();
  return true;
}

async function route(target) {
  if (!target) return;
  if (target.newTaskFromNote) {
    await newTask(target.newTaskFromNote.excerpt, target.newTaskFromNote.noteId);
    await api.command('clearRoute');
    return;
  }
  const task = target.taskId ? { id: target.taskId, key: target.taskId } : undefined;
  if (await navigate(target.page, { task })) await api.command('clearRoute');
}

async function saveNoteFolder(value) {
  const note = editedNote?.id === noteId ? editedNote : state.notes.find(item => item.id === noteId);
  if (!note) return;
  await flushNote();
  const latest = editedNote?.id === noteId ? editedNote : note;
  await api.note('save', { ...latest, folder_id: value || undefined, format: 'markdown' });
  message(value ? '已移动到文件夹' : '已移到未归类');
}

async function newTask(excerpt = '', explicitNoteId = noteId) {
  const note = excerpt ? explicitNoteId : undefined;
  const key = note ? `note-${note}` : 'new';
  const rawSeed = excerpt ? excerpt.split('\n')[0].slice(0, 300) : quick;
  const parsed = rawSeed && !ignoreAutoParse ? parseNaturalTask(rawSeed) : { title: rawSeed, due_at: undefined, remind_at: undefined, hasTime: false };
  const task = newTaskDrafts.get(key) || {
    key,
    title: parsed.title || rawSeed,
    due_at: parsed.due_at,
    remind_at: parsed.remind_at,
    request_id: crypto.randomUUID(),
    ...(note && { source: { app: 'WithPin', ref: note, excerpt } }),
  };
  if (await navigate('tasks', { task })) content.querySelector('#detail [name=title]')?.focus();
}

function requestDelete(button) {
  if (button.dataset.confirmed) return true;
  button.dataset.confirmed = 'true';
  button.textContent = '确认删除';
  return false;
}

function showContextMenu(x, y, html, restoreTargetId) {
  content.querySelector('.note-menu')?.remove();
  const menu = document.createElement('div');
  menu.className = 'note-menu context-menu';
  menu.innerHTML = html;
  if (restoreTargetId) menu.dataset.restoreId = restoreTargetId;
  content.append(menu);
  const w = menu.offsetWidth || 136;
  const h = menu.offsetHeight || 56;
  menu.style.left = `${Math.max(8, Math.min(x, content.clientWidth - w - 8))}px`;
  menu.style.top = `${Math.max(8, Math.min(y, content.clientHeight - h - 8))}px`;
  requestAnimationFrame(() => menu.classList.add('is-open'));
  menu.querySelector('button')?.focus();
}

function showNoteMenu(x, y, id) {
  showContextMenu(x, y, `<button class="text-button danger" type="button" data-action="remove-note" data-id="${escapeHtml(id)}">删除便签</button>`, id);
}

function showTaskMenu(x, y, task) {
  const items = [];
  if (!task.completed) {
    items.push(`<button type="button" data-action="menu-complete" data-id="${escapeHtml(task.id)}">完成</button>`);
    if (!task.due_at) items.push(`<button type="button" data-action="move-today" data-id="${escapeHtml(task.id)}">安排到今天</button>`);
    if (task.remind_at) {
      items.push(`<button type="button" data-action="snooze" data-id="${escapeHtml(task.id)}" data-minutes="10">10 分钟后提醒</button>`);
      items.push(`<button type="button" data-action="snooze" data-id="${escapeHtml(task.id)}" data-minutes="30">30 分钟后提醒</button>`);
      items.push(`<button type="button" data-action="snooze" data-id="${escapeHtml(task.id)}" data-minutes="60">1 小时后提醒</button>`);
    }
  } else {
    items.push(`<button type="button" data-action="menu-complete" data-id="${escapeHtml(task.id)}">重新打开</button>`);
  }
  items.push(`<button type="button" data-action="detail" data-id="${escapeHtml(task.id)}">打开详情</button>`);
  showContextMenu(x, y, items.join(''));
}

async function completeTask(id, { withOptimisticDelay = false } = {}) {
  const task = state.tasks.find(item => item.id === id);
  if (!task || pendingCompleteIds.has(id)) return;
  const nextCompleted = !task.completed;
  if (withOptimisticDelay && nextCompleted) {
    pendingCompleteIds.add(id);
    const row = content.querySelector(`[data-task-id="${CSS.escape(id)}"]`);
    const ck = row?.querySelector('.ck');
    if (row && ck) {
      row.classList.add('optimistic-done');
      ck.classList.add('done');
      ck.innerHTML = icons.check;
    }
    await new Promise(resolve => setTimeout(resolve, 320));
    pendingCompleteIds.delete(id);
    if (!state.tasks.some(item => item.id === id)) return;
  }
  await api.task('complete', { id, completed: nextCompleted });
  if (nextCompleted) {
    message(`已完成「${task.title.slice(0, 16)}」`, false, id, 'undo');
  }
}

async function handleClick(button) {
  if (button.dataset.page) return navigate(button.dataset.page);
  if (button.dataset.folderFilter) {
    folderFilter = button.dataset.folderFilter;
    render();
    return;
  }
  if (button.dataset.filter) {
    filter = button.dataset.filter;
    timelineMode = filter === 'today';
    listPosition = null;
    doneOpen = false;
    render();
    content.querySelector(`[data-filter="${filter}"]`)?.focus();
    return;
  }
  const { id, action } = button.dataset;
  if (action === 'open' && dragged) { dragged = false; return; }
  if (action === 'setting-choice') {
    await api.setting(button.dataset.setting, button.dataset.value);
    return;
  }
  if (action === 'undo-complete') {
    if (noticeTask) await api.task('complete', { id: noticeTask, completed: false });
    hideNotice();
    return;
  }
  if (action === 'complete-notice') { if (noticeTask) await api.task('complete', { id: noticeTask, completed: true }); hideNotice(); message('已完成'); return; }
  if (action === 'snooze-notice') { if (noticeTask) await api.task('snooze', { id: noticeTask, minutes: Number(button.dataset.minutes || 30) }); hideNotice(); message(`已推迟 ${button.dataset.minutes || 30} 分钟`); return; }
  if (action === 'toggle-search') {
    showSearch = !showSearch;
    if (!showSearch) {
      if (page === 'tasks') taskQuery = '';
      if (page === 'notes') noteQuery = '';
    }
    render();
    if (showSearch) content.querySelector(page === 'notes' ? '#note-search' : '#task-search')?.focus();
    return;
  }
  if (action === 'ignore-nlp') {
    ignoreAutoParse = true;
    quickRequest = undefined;
    updateQuickPreview();
    content.querySelector('#quick input')?.focus();
    return;
  }
  if (action === 'pin') return api.setting('pinned', !state.settings.pinned);
  if (action === 'timeline') {
    if (filter === 'today') timelineMode = !timelineMode;
    else { filter = 'today'; timelineMode = true; }
    render();
    return;
  }
  if (action === 'clear-task-search') { taskQuery = ''; render(); content.querySelector('#task-search')?.focus(); return; }
  if (action === 'clear-note-search') { noteQuery = ''; render(); content.querySelector('#note-search')?.focus(); return; }
  if (action === 'show-date-picker') {
    pickerVisibleFields.add(button.dataset.field);
    renderDetail();
    content.querySelector(`#detail [name="${button.dataset.field}"]`)?.focus({ preventScroll: true });
    return;
  }
  if (action === 'time-shortcut') { setDetailTime(button.dataset.field, button.dataset.time); return; }
  if (action === 'detail-toggle-complete' && detail?.id) {
    await completeTask(detail.id);
    if (detail) renderDetail();
    return;
  }
  if (action === 'note-edit-mode') { noteMode = 'edit'; render(); content.querySelector('#note-body')?.focus(); return; }
  if (action === 'note-preview-mode') { if (!await flushNote()) return; noteMode = 'preview'; render(); return; }
  if (action === 'new-folder') {
    folderEditor = { mode: 'create', value: '' };
    renderNotes();
    content.querySelector('#folder-form input')?.focus();
    return;
  }
  if (action === 'rename-folder') {
    const folder = state.folders.find(item => item.id.toLowerCase() === id.toLowerCase());
    folderEditor = { mode: 'rename', id, value: folder?.name || '' };
    renderNotes();
    const input = content.querySelector('#folder-form input');
    input?.focus();
    input?.select();
    return;
  }
  if (action === 'cancel-folder-editor') {
    folderEditor = null;
    renderNotes();
    return;
  }
  if (action === 'remove-folder') { folderEditor = null; await api.folder('delete', { id }); folderFilter = 'all'; render(); message('文件夹已删除'); return; }
  if (action === 'settings') return navigate('settings');
  if (action === 'open-large-note' && noteId) {
    if (!await flushNote()) return;
    await api.openNoteWindow(noteId);
    return;
  }
  if (action === 'quit') {
    if (!await flushNote()) return;
    await api.command('quit');
    return;
  }
  if (['open', 'collapse', 'hide', 'export', 'restore', 'folder'].includes(action)) {
    if (!await flushNote()) return;
    const result = await api.command(action);
    if (action === 'restore' && result) { taskDrafts.clear(); newTaskDrafts.clear(); render(); }
    message(result);
    return;
  }
  if (action === 'back-task') {
    if (await navigate('tasks')) renderTaskRows({ restoreFocus: true });
  } else if (action === 'new-task') await newTask();
  else if (action === 'note-to-task' && selectedText) {
    const excerpt = selectedText.slice(0, 1200);
    if (isLargeNoteWindow) {
      if (!await flushNote()) return;
      await api.command('reveal-tasks', { newTaskFromNote: { excerpt, noteId } });
    } else {
      await newTask(excerpt);
    }
  } else if (action === 'detail' || action === 'change-time') {
    closeNoteMenu();
    const taskId = id || noticeTask;
    if (await navigate('tasks', { task: { id: taskId, key: taskId } })) content.querySelector(action === 'change-time' ? '[name=due]' : '[name=title]')?.focus({ preventScroll: true });
  } else if (action === 'complete') {
    await completeTask(id, { withOptimisticDelay: true });
  } else if (action === 'menu-complete') {
    closeNoteMenu();
    await completeTask(id);
  } else if (action === 'move-today') {
    closeNoteMenu();
    const task = state.tasks.find(item => item.id === id);
    if (task) {
      const due = new Date();
      due.setHours(23, 59, 0, 0);
      await api.task('update', { id: task.id, title: task.title, notes: task.notes, due_at: due.toISOString(), remind_at: task.remind_at });
      message('已安排到今天');
    }
  } else if (action === 'snooze') {
    closeNoteMenu();
    await api.task('snooze', { id, minutes: Number(button.dataset.minutes || 30) });
    message(`已推迟 ${button.dataset.minutes || 30} 分钟`);
    if (detail) renderDetail();
  } else if (action === 'remove-task' && requestDelete(button)) {
    await api.task('delete', { id: detail.id });
    taskDrafts.delete(detail.key);
    await navigate('tasks');
    message('待办已删除');
  } else if (action === 'source') return api.source(detailFields().task.source.ref);
  else if (action === 'source-note') return navigate('note-editor', { noteId: button.dataset.noteId });
  else if (action === 'back-note') {
    if (isLargeNoteWindow) {
      if (!await flushNote()) return;
      await api.command('close-note-window');
    } else {
      return navigate('notes');
    }
  } else if (action === 'edit-note') return navigate('note-editor', { noteId: id });
  else if (action === 'new-note') {
    const note = await api.note('save', {});
    if (await navigate('note-editor', { noteId: note.id })) content.querySelector('#note-title')?.focus();
  } else if (action === 'toggle-note-pin') {
    const note = state.notes.find(item => item.id === id);
    if (note) await api.note('save', { ...note, pinned: !note.pinned });
  } else if (action === 'pin-note' && await flushNote()) {
    const note = state.notes.find(item => item.id === noteId);
    const saved = await api.note('save', { ...note, pinned: !note.pinned });
    button.classList.toggle('on', saved.pinned);
    button.setAttribute('aria-pressed', String(saved.pinned));
  } else if (action === 'remove-note' && requestDelete(button) && await flushNote()) {
    await api.note('delete', { id });
    if (isLargeNoteWindow) await api.command('close-note-window');
    else if (page === 'note-editor') await navigate('notes');
    else renderNoteRows();
    closeNoteMenu();
  }
}

async function run(operation) {
  if (busy) return;
  busy = true;
  try { await operation(); } catch (error) { report(error); }
  finally {
    busy = false;
    if (pendingRoute) {
      const target = pendingRoute;
      pendingRoute = undefined;
      run(() => route(target));
    }
  }
}

app.addEventListener('click', event => {
  if (!event.target.closest('.note-menu')) closeNoteMenu();
  const button = event.target.closest('button');
  if (button && (button.dataset.action || button.dataset.page || button.dataset.filter || button.dataset.folderFilter)) run(() => handleClick(button));
});
content.addEventListener('contextmenu', event => {
  const taskId = event.target.closest('.item')?.dataset.taskId;
  if (taskId) {
    const task = state.tasks.find(item => item.id === taskId);
    if (task) {
      event.preventDefault();
      showTaskMenu(event.clientX, event.clientY, task);
      return;
    }
  }
  const id = event.target.closest('.note')?.dataset.id || (page === 'note-editor' ? noteId : undefined);
  if (!id) return;
  event.preventDefault();
  showNoteMenu(event.clientX, event.clientY, id);
});
app.addEventListener('input', event => {
  const { target } = event;
  if (target.form?.id === 'quick') {
    quick = target.value;
    if (!quick.trim()) ignoreAutoParse = false;
    quickRequest = undefined;
    updateQuickPreview();
  }
  if (target.id === 'task-search') { taskQuery = target.value; renderTaskRows(); content.querySelector('.clear-search')?.toggleAttribute('hidden', !taskQuery); }
  if (target.form?.id === 'detail') {
    taskDrafts.set(detail.key, Object.fromEntries(new FormData(target.form)));
    if (!detail.id) newTaskDrafts.set(detail.key, detail);
  }
  if (target.id === 'note-search') { noteQuery = target.value; renderNoteRows(); target.nextElementSibling?.toggleAttribute('hidden', !noteQuery); }
  if (target.dataset.folderFilter) { folderFilter = target.dataset.folderFilter; render(); }
  if (['note-title', 'note-body'].includes(target.id) && !event.isComposing && !noteComposing) captureNote();
});
app.addEventListener('compositionstart', event => {
  if (['note-title', 'note-body'].includes(event.target.id)) {
    noteComposing = true;
    clearTimeout(noteTimer);
  }
});
app.addEventListener('compositionend', event => {
  if (['note-title', 'note-body'].includes(event.target.id)) {
    noteComposing = false;
    captureNote();
  }
});
app.addEventListener('focusout', event => {
  if (['note-title', 'note-body'].includes(event.target.id)) flushNote();
});
app.addEventListener('change', event => {
  if (event.target.id === 'note-folder') run(() => saveNoteFolder(event.target.value));
});
app.addEventListener('change', event => {
  const { target } = event;
  if (target.id === 'display-choice') {
    run(async () => {
      try { await api.setDisplay(target.value === 'follow' ? null : Number(target.value)); }
      catch (error) { render(); throw error; }
    });
    return;
  }
  if (target.dataset.setting) run(async () => {
    try { await api.setting(target.dataset.setting, target.type === 'checkbox' ? target.checked : target.value); }
    catch (error) { render(); throw error; }
  });
});
app.addEventListener('submit', event => {
  event.preventDefault();
  const form = event.target;
  run(async () => {
    const fields = new FormData(form);
    if (form.id === 'folder-form') {
      const name = String(fields.get('name') || '').trim();
      if (!name) return message('请先填写文件夹名称。', true);
      const editor = folderEditor;
      folderEditor = null;
      if (editor?.mode === 'rename' && editor.id) {
        await api.folder('rename', { id: editor.id, name });
        render();
        message('文件夹已重命名');
      } else {
        await api.folder('create', { name });
        render();
        message('文件夹已创建');
      }
      return;
    }
    const title = fields.get('title').trim();
    if (!title) return message('请先填写待办标题。', true);
    const submit = form.querySelector('[type="submit"]');
    const submitLabel = submit.textContent;
    submit.disabled = true;
    submit.dataset.busy = 'true';
    submit.textContent = '保存中…';
    try {
      if (form.id === 'quick') {
        const parsed = ignoreAutoParse ? { title, due_at: undefined, remind_at: undefined, hasTime: false } : parseNaturalTask(title);
        const finalTitle = parsed.title || title;
        const finalDue = parsed.due_at ?? (parsed.remind_at ? undefined : defaultDue());
        const finalRemind = parsed.remind_at;
        quickRequest ??= { title: finalTitle, due_at: finalDue, remind_at: finalRemind, request_id: crypto.randomUUID() };
        const input = quickRequest;
        const receipt = await api.task('create', input);
        if (quickRequest === input) {
          quick = '';
          ignoreAutoParse = false;
          quickRequest = undefined;
          form.elements.title.value = '';
          updateQuickPreview();
        }
        let toastText = '已添加待办';
        if (input.remind_at) toastText = `已添加，${smartShortDateTime(input.remind_at)} 提醒`;
        else if (parsed.due_at) toastText = `已添加，${smartShortDateTime(parsed.due_at)} 截止`;
        else if (input.due_at) toastText = filter === 'today' ? '已添加到今天' : '已添加到本周';
        message(toastText, false, receipt.task_id, 'created');
        form.elements.title.focus();
      } else if (form.id === 'detail') {
        const values = { title, notes: fields.get('notes'), due_at: inputISO(fields.get('due')), remind_at: inputISO(fields.get('remind')) };
        if (detail.id) await api.task('update', { ...values, id: detail.id });
        else {
          const receipt = await api.task('create', { ...values, request_id: detail.request_id, source: detail.source });
          if (receipt.reminder_status === 'failed') {
            taskDrafts.delete(detail.key);
            newTaskDrafts.delete(detail.key);
            await navigate('tasks', { task: { id: receipt.task_id, key: receipt.task_id } });
            message('已保存，提醒未设好。', true, receipt.task_id);
            return;
          }
          if (quick.trim() === title) { quick = ''; quickRequest = undefined; }
        }
        taskDrafts.delete(detail.key);
        newTaskDrafts.delete(detail.key);
        await navigate('tasks');
        renderTaskRows({ restoreFocus: true });
      }
    } finally {
      submit.disabled = false;
      submit.dataset.busy = 'false';
      submit.textContent = submitLabel;
    }
  });
});

document.addEventListener('selectionchange', updateSelection);
content.addEventListener('pointerdown', event => {
  if (event.target.closest('.pop')) event.preventDefault();
});
document.addEventListener('keydown', event => {
  if (event.isComposing) return;
  if (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10') || event.key === 'Delete') {
    const card = event.target.closest('.note');
    if (card) {
      event.preventDefault();
      const rect = card.getBoundingClientRect();
      showNoteMenu(rect.left + 14, rect.bottom, card.dataset.id);
      return;
    }
  }
  if ((event.ctrlKey || event.metaKey) && !event.altKey) {
    const key = event.key.toLowerCase();
    if (key === 'n' && page === 'notes') {
      event.preventDefault();
      run(() => handleClick({ dataset: { action: 'new-note' } }));
      return;
    }
    if (key === 'f' && (page === 'tasks' && !detail || page === 'notes')) {
      event.preventDefault();
      showSearch = true;
      render();
      content.querySelector(page === 'notes' ? '#note-search' : '#task-search')?.focus();
      return;
    }
    if (key === 'k' && !isLargeNoteWindow) {
      event.preventDefault();
      run(async () => {
        await navigate('tasks');
        content.querySelector('#quick input')?.focus();
      });
      return;
    }
    if (key === '1' && !isLargeNoteWindow) { event.preventDefault(); run(() => navigate('tasks')); return; }
    if (key === '2' && !isLargeNoteWindow) { event.preventDefault(); run(() => navigate('notes')); return; }
    if (event.key === ',' && !isLargeNoteWindow) { event.preventDefault(); run(() => navigate('settings')); return; }
    if (event.key === 'Enter' && detail && content.querySelector('#detail')) {
      event.preventDefault();
      content.querySelector('#detail').requestSubmit();
      return;
    }
  }
  if (event.key === 'Escape') {
    const menu = content.querySelector('.note-menu');
    if (menu) {
      closeNoteMenu({ restoreFocus: true });
    } else if (isLargeNoteWindow) {
      run(() => handleClick({ dataset: { action: 'back-note' } }));
    } else if (folderEditor) {
      folderEditor = null;
      renderNotes();
    } else if (showSearch || taskQuery || noteQuery) {
      showSearch = false;
      taskQuery = '';
      noteQuery = '';
      render();
    } else if (state.expanded) run(() => handleClick({ dataset: { action: 'collapse' } }));
  }
  if (event.key === 'Enter' && (event.ctrlKey || event.metaKey) && selectedText) {
    event.preventDefault();
    run(() => handleClick({ dataset: { action: 'note-to-task' } }));
  }
});

handle.addEventListener('pointerdown', event => {
  if (event.button !== 0 || !api.handleDrag) return;
  dragged = false;
  drag = { start: event.screenY, pointerId: event.pointerId };
  handle.setPointerCapture(event.pointerId);
  api.handleDrag('start').catch(report);
});
handle.addEventListener('pointermove', event => {
  if (drag?.pointerId !== event.pointerId) return;
  if (!dragged && Math.abs(event.screenY - drag.start) < 4) return;
  dragged = true;
  api.handleDrag('move').catch(report);
});
for (const name of ['pointerup', 'pointercancel', 'lostpointercapture']) {
  handle.addEventListener(name, () => {
    if (!drag) return;
    drag = undefined;
    api.handleDrag('end').catch(report);
    setTimeout(() => { dragged = false; }, 0);
  });
}

api.onPanelMotion?.(phase => {
  if (isEdgeWindow || isLargeNoteWindow) return;
  if (window.matchMedia?.('(prefers-reduced-motion: reduce)').matches) return;
  if (phase === 'enter') {
    content.classList.remove('panel-leave');
    content.classList.add('panel-pre-enter');
    void content.offsetWidth;
    requestAnimationFrame(() => content.classList.remove('panel-pre-enter'));
  } else if (phase === 'leave') {
    content.classList.remove('panel-pre-enter');
    content.classList.add('panel-leave');
  }
});

api.onState(updated => {
  if (isEdgeWindow) {
    state = updated;
    syncChrome();
    return;
  }
  const settingsChanged = JSON.stringify(state.settings) !== JSON.stringify(updated.settings) ||
    JSON.stringify(state.displays) !== JSON.stringify(updated.displays) ||
    state.bridgeError !== updated.bridgeError || state.lastBackup !== updated.lastBackup || state.notificationSetup !== updated.notificationSetup;
  if (!updated.expanded && state.expanded && page === 'note-editor') flushNote();
  state = updated;
  syncChrome();
  if (page === 'tasks' && !detail) { saveListPosition(); renderTaskRows({ restoreFocus: !!listPosition?.id, animate: true }); }
  if (page === 'notes') renderNoteRows();
  if (page === 'settings' && settingsChanged) renderSettings();
});
api.onRoute(target => { if (busy) pendingRoute = target; else run(() => route(target)); });
api.read().then(async current => {
  state = current;
  render();
  if (current.route) await route(current.route);
}).catch(report);
