'use strict';

const { spawn } = require('node:child_process');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { createInterface } = require('node:readline');

// Keep one helper alive so PowerShell and the Win32 bindings only load once.
function createFullscreenProbe() {
  let child;
  let pending;
  let retryAt = 0;

  function stop() {
    const process = child;
    child = undefined;
    process?.kill();
    finish(false);
  }

  function finish(fullscreen) {
    if (!pending) return;
    const { resolve, timeout } = pending;
    pending = undefined;
    clearTimeout(timeout);
    resolve(fullscreen);
  }

  function failed(error) {
    console.warn('WithPin fullscreen probe:', error.message);
    retryAt = Date.now() + 30000;
    stop();
  }

  function start() {
    const script = readFileSync(join(__dirname, 'fullscreen-probe.ps1'), 'utf8');
    const exe = join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
    const helper = spawn(exe, ['-NoLogo', '-NoProfile', '-NonInteractive', '-EncodedCommand', Buffer.from(script, 'utf16le').toString('base64')], {
      windowsHide: true,
      stdio: ['pipe', 'pipe', 'pipe'],
    });
    child = helper;
    const onError = error => { if (child === helper) failed(error); };
    helper.once('error', onError);
    helper.stdin.on('error', onError);
    helper.once('exit', code => onError(new Error(`PowerShell exited (${code})`)));
    helper.stderr.setEncoding('utf8').on('data', message => console.warn('WithPin fullscreen probe:', message.trim()));
    createInterface({ input: helper.stdout }).on('line', line => {
      if (child === helper && (line === '0' || line === '1')) finish(line === '1');
    });
  }

  return {
    check(handle) {
      if (Date.now() < retryAt) return Promise.resolve(false);
      const startup = !child;
      try { if (startup) start(); }
      catch (error) { failed(error); return Promise.resolve(false); }
      const hwnd = handle.length === 8 ? handle.readBigInt64LE() : BigInt(handle.readInt32LE());
      return new Promise(resolve => {
        const timeout = setTimeout(() => failed(new Error('Timed out')), startup ? 5000 : 1500);
        pending = { resolve, timeout };
        child.stdin.write(`${hwnd} ${process.pid}\n`);
      });
    },
    stop,
  };
}

module.exports = { createFullscreenProbe };
