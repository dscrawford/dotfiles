#!/usr/bin/env node
// MCP stdio server for Scooter: newline-delimited JSON-RPC, the framing Claude Code and agent-shell expect.
import { createInterface } from "node:readline";
import { pathToFileURL } from "node:url";

import { createClient, readConfig } from "./client.mjs";
import { handleToolCall, TOOL_DEFS } from "./tools.mjs";

const SERVER_NAME = "scooter";
const SERVER_VERSION = "0.1.0";
const SUPPORTED_PROTOCOL_VERSIONS = ["2025-06-18", "2025-03-26", "2024-11-05"];
const LATEST_PROTOCOL_VERSION = "2025-06-18";

function writeMessage(payload) {
  process.stdout.write(`${JSON.stringify(payload)}\n`);
}

export async function handleRequest(deps, request) {
  if (!request || typeof request !== "object" || request.jsonrpc !== "2.0") {
    return;
  }
  const { id, method, params } = request;
  if (id === undefined || typeof method !== "string" || method.startsWith("notifications/")) {
    return;
  }
  const respond = (result) => writeMessage({ jsonrpc: "2.0", id, result });

  if (method === "initialize") {
    const requested = params?.protocolVersion;
    respond({
      protocolVersion: SUPPORTED_PROTOCOL_VERSIONS.includes(requested) ? requested : LATEST_PROTOCOL_VERSION,
      capabilities: { tools: {} },
      serverInfo: { name: SERVER_NAME, version: SERVER_VERSION },
    });
  } else if (method === "ping") {
    respond({});
  } else if (method === "tools/list") {
    respond({ tools: TOOL_DEFS });
  } else if (method === "tools/call") {
    respond(await handleToolCall(deps, params?.name, params?.arguments));
  } else {
    writeMessage({ jsonrpc: "2.0", id, error: { code: -32601, message: `Method not found: ${method}` } });
  }
}

export function startStdioServer(deps) {
  const rl = createInterface({ input: process.stdin, crlfDelay: Infinity });
  let inFlight = 0;
  let stdinClosed = false;
  const maybeExit = () => {
    if (stdinClosed && inFlight === 0) {
      process.exit(0);
    }
  };
  rl.on("line", (line) => {
    let message;
    if (!line.trim()) {
      return;
    }
    try {
      message = JSON.parse(line);
    } catch {
      writeMessage({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "Parse error" } });
      return;
    }
    inFlight += 1;
    handleRequest(deps, message)
      .catch((error) => {
        if (message?.id !== undefined) {
          writeMessage({ jsonrpc: "2.0", id: message.id, error: { code: -32603, message: `Internal error: ${error.message}` } });
        }
      })
      .finally(() => {
        inFlight -= 1;
        maybeExit();
      });
  });
  rl.on("close", () => {
    stdinClosed = true;
    maybeExit();
  });
  process.stdout.on("error", () => process.exit(0));
}

const isMain = typeof process.argv[1] === "string" && import.meta.url === pathToFileURL(process.argv[1]).href;
if (isMain) {
  const config = readConfig(process.env);
  startStdioServer({ config, client: createClient(config) });
}
