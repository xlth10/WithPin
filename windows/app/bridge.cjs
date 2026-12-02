const { createServer } = require('node:net');
const { createHmac, randomBytes, timingSafeEqual } = require('node:crypto');
const { writeFileSync, renameSync, unlinkSync } = require('node:fs');
const { join } = require('node:path');

// 字段和方法的跨平台契约见 ../../common/contracts/withtype-bridge.json。
const protocolVersion = '2025-11-25';
const invalid = '请核对 WithPin 连接和待办字段。';
const tool = { name: 'create_task', description: '保存一条用户已经确认的待办。', inputSchema: {
  type: 'object', required: ['title', 'request_id'], properties: {
    title: { type: 'string', maxLength: 300 }, request_id: { type: 'string', format: 'uuid' },
    due_at: { type: 'string', format: 'date-time' }, remind_at: { type: 'string', format: 'date-time' },
    source: { type: 'object', required: ['app'], properties: {
      app: { type: 'string' }, ref: { type: 'string' }, excerpt: { type: 'string' },
    } },
  },
} };

function startBridge(directory, operations) {
  const token = randomBytes(32).toString('hex');
  const endpoint = join(directory, 'bridge.json');
  const sockets = new Set();
  let announced = false;
  let stopping = false;
  const server = createServer(socket => {
    sockets.add(socket);
    socket.on('error', () => socket.destroy());
    socket.on('close', () => sockets.delete(socket));
    socket.setTimeout(10000, () => socket.destroy());
    if (sockets.size > 16) return socket.destroy();
    let buffer = Buffer.alloc(0);
    let initialized = false;
    let authenticated = false;
    let messages = 0;

    function receive(message) {
      if (!message || message.jsonrpc !== '2.0' || ++messages > 8) return socket.destroy();
      const { id, method, params } = message;
      const send = fields => socket.write(JSON.stringify({ jsonrpc: '2.0', id, ...fields }) + '\n');
      const result = value => send({ result: value });
      const error = (code, text) => send({ error: { code, message: text } });
      if (method === 'initialize' && !initialized) {
        if (typeof params?.nonce !== 'string' || !/^[a-f0-9]{64}$/.test(params.nonce)) return socket.destroy();
        initialized = true;
        const proof = createHmac('sha256', token).update(`WithPin:${params.nonce}`).digest('hex');
        return result({ protocolVersion, capabilities: { tools: {} }, serverInfo: { name: 'WithPin', version: '0.1.0' }, proof });
      }
      if (method === 'notifications/initialized' && initialized && !authenticated) {
        const received = params?.token;
        if (typeof received !== 'string' || !/^[a-f0-9]{64}$/.test(received) ||
          !timingSafeEqual(Buffer.from(received), Buffer.from(token))) return socket.destroy();
        authenticated = true;
        return;
      }
      if (!authenticated) return socket.destroy();
      if (method === 'withpin/disconnect') {
        if (operations.allowed()) operations.disconnect();
        return result({});
      }
      if (!operations.allowed()) return error(-32001, '请在 WithPin 设置中允许 WithType 创建待办。');
      if (method === 'tools/list') return result({ tools: [tool] });
      if (method !== 'tools/call') return error(-32601, 'Method not found');
      if (params?.name !== 'create_task' || typeof params.arguments?.request_id !== 'string') return error(-32602, invalid);
      try {
        const receipt = operations.create(params.arguments);
        return result({ content: [{ type: 'text', text: '待办已保存' }], structuredContent: receipt });
      } catch (failure) {
        return result({ isError: true, content: [{ type: 'text', text: failure.message }] });
      }
    }

    socket.on('data', chunk => {
      if (buffer.length + chunk.length > 32768) return socket.destroy();
      buffer = Buffer.concat([buffer, chunk]);
      let newline;
      while (!socket.destroyed && (newline = buffer.indexOf(10)) !== -1) {
        const frame = buffer.subarray(0, newline);
        buffer = buffer.subarray(newline + 1);
        try { receive(JSON.parse(frame)); } catch { socket.destroy(); }
      }
    });
  });
  server.on('error', operations.onError);
  server.listen(0, '127.0.0.1', () => {
    if (stopping) return;
    const temporary = `${endpoint}.${process.pid}.tmp`;
    try {
      writeFileSync(temporary, JSON.stringify({ port: server.address().port, token }), { mode: 0o600 });
      renameSync(temporary, endpoint);
      announced = true;
    } catch (error) {
      try { unlinkSync(temporary); } catch {}
      operations.onError(error);
    }
  });
  return () => {
    stopping = true;
    for (const socket of sockets) socket.destroy();
    server.close();
    if (announced) {
      try { unlinkSync(endpoint); } catch {}
    }
  };
}

module.exports = { startBridge };
