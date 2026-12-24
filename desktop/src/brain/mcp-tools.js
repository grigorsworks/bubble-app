'use strict';
// Bubble's tools as an MCP server that lives inside the app: the Claude Code CLI talks to it
// over its own stream-json pipe ("sdk" server), so no second process or port is needed.

/** Answers one JSON-RPC message. `call(id, name, arguments)` runs a tool and returns {text, isError, image}. */
async function handle(message, { tools, call }) {
  const reply = (result) => ({ jsonrpc: '2.0', id: message.id === undefined ? null : message.id, result });
  const params = message.params || {};
  switch (message.method) {
    case 'initialize':
      return reply({ protocolVersion: params.protocolVersion || '2025-06-18', capabilities: { tools: {} }, serverInfo: { name: 'bubble', version: '1' } });
    case 'tools/list':
      return reply({ tools: tools.map((t) => ({ name: t.name, description: t.description, inputSchema: t.parameters })) });
    case 'tools/call': {
      const id = (params._meta && params._meta['claudecode/toolUseId']) || `cli_${message.id}`;
      const r = await call(id, params.name, params.arguments || {});
      const content = [{ type: 'text', text: r.text || 'Done.' }];
      if (r.image) content.push({ type: 'image', data: r.image.toString('base64'), mimeType: 'image/png' });
      return reply({ content, isError: !!r.isError });
    }
    default: return reply({});
  }
}

module.exports = { handle };
