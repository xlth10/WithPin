(function (root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  root.WithPinTaskSort = api;
}(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  function parseMillis(value) {
    if (!value) return null;
    const ms = Date.parse(value);
    return Number.isFinite(ms) ? ms : null;
  }

  /**
   * 统一待办排序规则（与 macOS PinTask.isBefore 完全一致）：
   * 1. 有时间的待办永远排在无时间之前（无时间置于最底端）
   * 2. 主时间戳 (due_at ?? remind_at) 升序（越早越前）
   * 3. 同一时间戳下，显式设置截止时间的优先于仅设提醒的
   * 4. 截止时间相同时，按提醒时间升序（有提醒优先，早提醒优先）
   * 5. 其余按创建时间倒序、ID 字典序稳定排列
   */
  function compareTasks(a, b) {
    const aDue = parseMillis(a?.due_at);
    const bDue = parseMillis(b?.due_at);
    const aRemind = parseMillis(a?.remind_at);
    const bRemind = parseMillis(b?.remind_at);
    const aPrimary = aDue ?? aRemind;
    const bPrimary = bDue ?? bRemind;

    const aTimed = aPrimary !== null;
    const bTimed = bPrimary !== null;
    if (aTimed !== bTimed) return aTimed ? -1 : 1;

    if (aTimed && bTimed) {
      if (aPrimary !== bPrimary) return aPrimary - bPrimary;
      const aHasDue = aDue !== null;
      const bHasDue = bDue !== null;
      if (aHasDue !== bHasDue) return aHasDue ? -1 : 1;
      const aRem = aRemind ?? Infinity;
      const bRem = bRemind ?? Infinity;
      if (aRem !== bRem) return aRem - bRem;
    }

    const aCreated = parseMillis(a?.created_at) ?? 0;
    const bCreated = parseMillis(b?.created_at) ?? 0;
    if (aCreated !== bCreated) return bCreated - aCreated;
    return String(a?.id || '').localeCompare(String(b?.id || ''));
  }

  return { compareTasks };
}));
