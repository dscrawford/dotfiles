// Tests for pkgs/scooter-mcp: units, tool handlers against a fake Scooter, and the stdio protocol.
import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { once } from "node:events";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { parseHeaders, readConfig, createClient } from "../../pkgs/scooter-mcp/client.mjs";
import { lastReply } from "../../pkgs/scooter-mcp/history.mjs";
import { handleToolCall, TOOL_DEFS } from "../../pkgs/scooter-mcp/tools.mjs";
import { startFakeApi, addBoard } from "./fake-api.mjs";

const SERVER_PATH = path.join(path.dirname(fileURLToPath(import.meta.url)), "../../pkgs/scooter-mcp/server.mjs");
const COOKIE = "session=good";
const headersCommand = (cookie = COOKIE) => `printf '%s' '${JSON.stringify({ Cookie: cookie })}'`;
const noSleep = async () => {};

async function setup(t, { cookie } = {}) {
  const api = await startFakeApi({ cookie: COOKIE });
  t.after(() => api.close());
  const config = readConfig({ SCOOTER_URL: api.url, SCOOTER_HEADERS_COMMAND: headersCommand(cookie) });
  const client = createClient(config, { sleep: noSleep });
  return { api, config, client };
}

const text = (result) => result.content[0].text;

test("parseHeaders", async (t) => {
  const cases = [
    ["plain JSON", '{"Cookie":"a=b"}', { Cookie: "a=b" }],
    ["elisp-printed string", '"{\\"Cookie\\":\\"a=b\\"}"\n', { Cookie: "a=b" }],
    ["drops non-string values", '{"Cookie":"a=b","X":1}', { Cookie: "a=b" }],
  ];
  for (const [name, raw, want] of cases) {
    await t.test(name, () => assert.deepEqual(parseHeaders(raw), want));
  }
  await t.test("rejects non-objects", () => assert.throws(() => parseHeaders("[1]"), /JSON object/));
  await t.test("rejects garbage", () => assert.throws(() => parseHeaders("nil"), /headers/));
  await t.test("never echoes what the command printed", () => {
    assert.throws(
      () => parseHeaders('"{\\"Cookie\\":\\"__Host-x=SECRET'),
      (error) => !error.message.includes("SECRET"),
    );
  });
});

test("readConfig", async (t) => {
  await t.test("requires a URL", () => assert.throws(() => readConfig({}), /SCOOTER_URL/));
  await t.test("trims the URL and reads the default board", () => {
    const c = readConfig({ SCOOTER_URL: "https://s.example/", SCOOTER_DEFAULT_BOARD: "Scooter" });
    assert.equal(c.url, "https://s.example");
    assert.equal(c.defaultBoard, "Scooter");
  });
});

test("readConfig: the key endpoint defaults to the UI URL", () => {
  assert.equal(readConfig({ SCOOTER_URL: "https://s.example" }).apiUrl, "https://s.example");
  const c = readConfig({ SCOOTER_URL: "https://s.example", SCOOTER_API_URL: "https://hooks.example/v1/", SCOOTER_API_KEY_FILE: "/k" });
  assert.equal(c.apiUrl, "https://hooks.example/v1");
  assert.equal(c.apiKeyFile, "/k");
});

test("lastReply", async (t) => {
  const msg = (messageId, role, ...deltas) => [
    { type: "TEXT_MESSAGE_START", messageId, role },
    ...deltas.map((delta) => ({ type: "TEXT_MESSAGE_CONTENT", messageId, delta })),
    { type: "TEXT_MESSAGE_END", messageId },
  ];
  await t.test("joins the last assistant message's deltas", () => {
    const events = [...msg("u1", "user", "hi"), ...msg("a1", "assistant", "first"), ...msg("a2", "assistant", "Done, ", "PR #1.")];
    assert.equal(lastReply(events), "Done, PR #1.");
  });
  await t.test("skips a trailing user message", () => {
    assert.equal(lastReply([...msg("a1", "assistant", "reply"), ...msg("u1", "user", "next")]), "reply");
  });
  await t.test("empty when there is no reply", () => assert.equal(lastReply([]), ""));
});

test("auth wall retries once with fresh headers, then fails", async (t) => {
  const { api } = await setup(t);
  const config = readConfig({
    SCOOTER_URL: api.url,
    SCOOTER_HEADERS_COMMAND: `if [ {retry} = t ]; then printf '%s' '{"Cookie":"${COOKIE}"}'; else printf '%s' '{"Cookie":"stale"}'; fi`,
  });
  assert.deepEqual(await createClient(config).request("GET", "/conversations"), []);
  const cookies = api.state.requests.map((r) => r.cookie);
  assert.deepEqual(cookies, ["stale", COOKIE]);
  const bad = readConfig({ SCOOTER_URL: api.url, SCOOTER_HEADERS_COMMAND: headersCommand("nope") });
  await assert.rejects(createClient(bad).request("GET", "/conversations"), /sign in/i);
});

test("a gateway error is not an auth wall and is not replayed", async (t) => {
  const { api, client } = await setup(t);
  api.state.convs.push({ id: "c1", title: "Fix", status: "running" });
  api.state.failures = { "POST /messages": { status: 504, html: true } };
  await assert.rejects(client.request("POST", "/conversations/c1/messages", { text: "hi" }), /504/);
  assert.equal(api.state.requests.filter((r) => r.path.endsWith("/messages")).length, 1);
});

test("concurrent requests share one headers command run", async (t) => {
  const api = await startFakeApi({ cookie: COOKIE });
  t.after(() => api.close());
  const counter = path.join(path.dirname(fileURLToPath(import.meta.url)), `.headers-runs-${process.pid}`);
  t.after(async () => (await import("node:fs/promises")).rm(counter, { force: true }));
  const config = readConfig({
    SCOOTER_URL: api.url,
    SCOOTER_HEADERS_COMMAND: `echo x >> ${counter}; printf '%s' '{"Cookie":"${COOKIE}"}'`,
  });
  const client = createClient(config);
  await Promise.all([client.request("GET", "/conversations"), client.request("GET", "/folders"), client.request("GET", "/conversations")]);
  const runs = (await (await import("node:fs/promises")).readFile(counter, "utf8")).trim().split("\n");
  assert.equal(runs.length, 1);
});

const API_KEY = "sct_test";
const KEY_PREFIX = "/webhooks/agent-api/v1";

async function keySetup(t, written = API_KEY) {
  const api = await startFakeApi({ apiKey: API_KEY, prefix: KEY_PREFIX });
  t.after(() => api.close());
  const dir = await mkdtemp(path.join(os.tmpdir(), "scooter-mcp-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const keyFile = path.join(dir, "api-key");
  if (written !== undefined) await writeFile(keyFile, `${written}\n`);
  const config = readConfig({
    SCOOTER_URL: "https://ui.example",
    SCOOTER_API_URL: `${api.url}${KEY_PREFIX}`,
    SCOOTER_API_KEY_FILE: keyFile,
    SCOOTER_HEADERS_COMMAND: "exit 7",
  });
  return { api, config, keyFile, client: createClient(config, { sleep: noSleep }) };
}

test("an API key file sends a bearer token to the key endpoint, without the headers command", async (t) => {
  const { api, config, client } = await keySetup(t);
  api.state.convs.push({ id: "c1", title: "Fix", status: "running", lastActivityAt: 1 });
  const listed = await handleToolCall({ config, client }, "scooter_list_conversations", {});
  assert.match(text(listed), /Fix/);
  assert.deepEqual(api.state.requests.map((r) => [r.path, r.authorization, r.cookie]), [[`${KEY_PREFIX}/conversations`, `Bearer ${API_KEY}`, undefined]]);
  const shown = await handleToolCall({ config, client }, "scooter_get_conversation", { id: "c1" });
  assert.match(text(shown), /url: https:\/\/ui\.example\/\?thread=c1/);
});

test("with an API key and no kanban routes, a task starts unfiled with a warning", async (t) => {
  const { api, config, client } = await keySetup(t);
  const result = await handleToolCall({ config: { ...config, defaultBoard: "Scooter" }, client }, "scooter_delegate_task", { title: "T", task: "do it", priority: "high" });
  assert.equal(result.isError, false);
  assert.match(text(result), /warning: not filed on "Scooter"/);
  assert.deepEqual(api.state.messages, [{ id: "conv-1", text: "do it" }]);
  assert.equal(api.state.convs[0].title, "T");
});

test("a refused API key is re-read once, then names the key file and never the key", async (t) => {
  const { api, keyFile, client } = await keySetup(t, "sct_revoked");
  await assert.rejects(client.request("GET", "/conversations"), (error) => {
    assert.match(error.message, /refused the API key/);
    assert.ok(error.message.includes(keyFile));
    assert.ok(!error.message.includes("sct_revoked"));
    return true;
  });
  assert.equal(api.state.requests.length, 2);
  await writeFile(keyFile, API_KEY);
  assert.deepEqual(await client.request("GET", "/conversations"), []);
});

test("without an API key file the headers command still signs requests", async (t) => {
  const api = await startFakeApi({ cookie: COOKIE });
  t.after(() => api.close());
  const config = readConfig({
    SCOOTER_URL: api.url,
    SCOOTER_API_URL: "http://127.0.0.1:9/unused",
    SCOOTER_API_KEY_FILE: path.join(os.tmpdir(), `scooter-mcp-missing-${process.pid}`),
    SCOOTER_HEADERS_COMMAND: headersCommand(),
  });
  assert.deepEqual(await createClient(config).request("GET", "/conversations"), []);
  assert.equal(api.state.requests[0].cookie, COOKIE);
});

test("tool definitions declare required inputs", () => {
  const names = TOOL_DEFS.map((d) => d.name);
  assert.deepEqual(names.sort(), [
    "scooter_delegate_task",
    "scooter_get_conversation",
    "scooter_list_boards",
    "scooter_list_conversations",
    "scooter_send_message",
    "scooter_suspend",
  ]);
  const delegate = TOOL_DEFS.find((d) => d.name === "scooter_delegate_task");
  assert.deepEqual(delegate.inputSchema.required, ["title", "task"]);
});

test("scooter_delegate_task", async (t) => {
  await t.test("files a card at the end of the board's first stage", async (t) => {
    const { api, config, client } = await setup(t);
    addBoard(api.state, { id: "b1", name: "Scooter", stages: [{ id: "s-design", name: "Design" }, { id: "s-done", name: "Done" }] });
    api.state.convs.push({ id: "old", title: "Old", status: "suspended" });
    api.state.placements.old = "s-design";
    api.state.cards.old = { column: "s-design", position: 4 };
    api.state.cardMisses = 2;

    const result = await handleToolCall({ config, client }, "scooter_delegate_task", {
      title: "Fix the leak",
      task: "Investigate and fix.",
      description: "Done when a PR is up.",
      board: "scooter",
    });

    assert.equal(result.isError, false, text(result));
    const id = result.structuredContent.id;
    assert.equal(api.state.placements[id], "s-design");
    assert.deepEqual(api.state.cards[id], { column: "s-design", position: 5, note: "" });
    assert.equal(api.state.details[id].description, "Done when a PR is up.");
    assert.equal(api.state.convs.find((c) => c.id === id).title, "Fix the leak");
    assert.deepEqual(api.state.messages, [{ id, text: "Investigate and fix." }]);
    assert.match(text(result), new RegExp(`${api.url}/\\?thread=${id}`));
    assert.match(text(result), /Scooter \/ Design/);
  });

  await t.test("uses the default board and a named stage", async (t) => {
    const api = await startFakeApi({ cookie: COOKIE });
    t.after(() => api.close());
    addBoard(api.state, { id: "b1", name: "Scooter", stages: [{ id: "s1", name: "Design" }, { id: "s2", name: "In progress" }] });
    const config = readConfig({ SCOOTER_URL: api.url, SCOOTER_HEADERS_COMMAND: headersCommand(), SCOOTER_DEFAULT_BOARD: "Scooter" });
    const result = await handleToolCall({ config, client: createClient(config, { sleep: noSleep }) }, "scooter_delegate_task", {
      title: "T",
      task: "Do it",
      stage: "in progress",
    });
    assert.equal(api.state.cards[result.structuredContent.id].column, "s2");
    assert.equal(api.state.cards[result.structuredContent.id].position, 0);
  });

  await t.test("without a board it only starts the conversation", async (t) => {
    const { api, config, client } = await setup(t);
    const result = await handleToolCall({ config, client }, "scooter_delegate_task", { title: "T", task: "Do it" });
    assert.equal(result.isError, false);
    assert.deepEqual(api.state.placements, {});
    assert.equal(api.state.messages.length, 1);
  });

  await t.test("an empty board overrides the default and starts it unfiled", async (t) => {
    const api = await startFakeApi({ cookie: COOKIE });
    t.after(() => api.close());
    addBoard(api.state, { id: "b1", name: "Scooter", stages: [{ id: "s1", name: "Design" }] });
    const config = readConfig({ SCOOTER_URL: api.url, SCOOTER_HEADERS_COMMAND: headersCommand(), SCOOTER_DEFAULT_BOARD: "Scooter" });
    const result = await handleToolCall({ config, client: createClient(config, { sleep: noSleep }) }, "scooter_delegate_task", {
      title: "T",
      task: "Do it",
      board: "",
    });
    assert.equal(result.isError, false, text(result));
    assert.deepEqual(api.state.placements, {});
  });

  await t.test("a failed card step still sends the task and reports the id", async (t) => {
    const { api, config, client } = await setup(t);
    addBoard(api.state, { id: "b1", name: "Scooter", stages: [{ id: "s1", name: "Design" }] });
    api.state.failures = { "PATCH /details": { status: 500 } };
    const result = await handleToolCall({ config, client }, "scooter_delegate_task", { title: "T", task: "Do it", board: "Scooter", description: "d" });
    assert.equal(result.isError, false, text(result));
    const id = result.structuredContent.id;
    assert.deepEqual(api.state.messages, [{ id, text: "Do it" }]);
    assert.match(text(result), /warning: .*description/i);
  });

  await t.test("a failed task message is an error that names the created conversation", async (t) => {
    const { api, config, client } = await setup(t);
    api.state.failures = { "POST /messages": { status: 500 } };
    const result = await handleToolCall({ config, client }, "scooter_delegate_task", { title: "T", task: "Do it" });
    assert.equal(result.isError, true);
    assert.match(text(result), /conv-1/);
    assert.match(text(result), /scooter_send_message/);
  });

  await t.test("an unknown board fails before creating anything", async (t) => {
    const { api, config, client } = await setup(t);
    const result = await handleToolCall({ config, client }, "scooter_delegate_task", { title: "T", task: "x", board: "Nope" });
    assert.equal(result.isError, true);
    assert.match(text(result), /No board named "Nope"/);
    assert.equal(api.state.convs.length, 0);
  });

  await t.test("rejects a missing task", async (t) => {
    const { config, client } = await setup(t);
    const result = await handleToolCall({ config, client }, "scooter_delegate_task", { title: "T" });
    assert.equal(result.isError, true);
    assert.match(text(result), /task/);
  });
});

test("scooter_get_conversation reports status, card and last reply", async (t) => {
  const { api, config, client } = await setup(t);
  addBoard(api.state, { id: "b1", name: "Scooter", stages: [{ id: "s-design", name: "Design" }, { id: "s-review", name: "Review" }] });
  api.state.convs.push({ id: "c1", title: "Fix", status: "suspended", runStartedAt: null });
  api.state.cards.c1 = { column: "s-review", position: 0, note: "PR #7 open" };
  api.state.histories.c1 = [
    { type: "TEXT_MESSAGE_START", messageId: "m", role: "assistant" },
    { type: "TEXT_MESSAGE_CONTENT", messageId: "m", delta: "Opened PR #7." },
  ];
  const result = await handleToolCall({ config, client }, "scooter_get_conversation", { id: "c1" });
  assert.equal(result.isError, false);
  assert.match(text(result), /Fix/);
  assert.match(text(result), /suspended/);
  assert.match(text(result), /card: Scooter \/ Review, priority none — PR #7 open/);
  assert.match(text(result), /Opened PR #7\./);
  assert.equal(result.structuredContent.stage, "Review");
});

test("scooter_list_conversations filters and limits", async (t) => {
  const { api, config, client } = await setup(t);
  api.state.convs.push(
    { id: "a", title: "Kanban fix", status: "running", lastActivityAt: 3 },
    { id: "b", title: "Other", status: "suspended", lastActivityAt: 2 },
    { id: "c", title: "Kanban sub", status: "running", lastActivityAt: 1, parentId: "a" },
  );
  const result = await handleToolCall({ config, client }, "scooter_list_conversations", { query: "kanban" });
  assert.deepEqual(result.structuredContent.conversations.map((c) => c.id), ["a"]);
  const limited = await handleToolCall({ config, client }, "scooter_list_conversations", { limit: 1 });
  assert.deepEqual(limited.structuredContent.conversations.map((c) => c.id), ["a"]);
});

test("scooter_list_boards groups cards by stage", async (t) => {
  const { api, config, client } = await setup(t);
  addBoard(api.state, { id: "b1", name: "Scooter", stages: [{ id: "s1", name: "Design" }, { id: "s2", name: "Review" }] });
  api.state.convs.push({ id: "c1", title: "Fix", status: "running" }, { id: "c2", title: "Plan", status: "running" });
  api.state.placements = { c1: "s2", c2: "b1" };
  api.state.cards.c1 = { column: "s2", position: 0, note: "PR up" };
  const result = await handleToolCall({ config, client }, "scooter_list_boards", {});
  assert.match(text(result), /## Scooter/);
  assert.match(text(result), /### Design\n- Plan[\s\S]*### Review\n- Fix — PR up/);
});

test("scooter_list_boards caps each stage", async (t) => {
  const { api, config, client } = await setup(t);
  addBoard(api.state, { id: "b1", name: "Scooter", stages: [{ id: "s1", name: "Done" }] });
  for (const n of [1, 2, 3]) {
    api.state.convs.push({ id: `c${n}`, title: `Card ${n}`, status: "suspended" });
    api.state.placements[`c${n}`] = "s1";
    api.state.cards[`c${n}`] = { column: "s1", position: n, note: "" };
  }
  const result = await handleToolCall({ config, client }, "scooter_list_boards", { per_stage: 2 });
  assert.match(text(result), /- Card 1[\s\S]*- Card 2[\s\S]*\(\+1 more\)/);
  assert.doesNotMatch(text(result), /Card 3/);
});

test("scooter_send_message and scooter_suspend", async (t) => {
  const { api, config, client } = await setup(t);
  api.state.convs.push({ id: "c1", title: "Fix", status: "running" });
  assert.equal((await handleToolCall({ config, client }, "scooter_send_message", { id: "c1", text: "go on" })).isError, false);
  assert.deepEqual(api.state.messages, [{ id: "c1", text: "go on" }]);
  assert.equal((await handleToolCall({ config, client }, "scooter_suspend", { id: "c1" })).isError, false);
  assert.deepEqual(api.state.suspended, ["c1"]);
  const missing = await handleToolCall({ config, client }, "scooter_send_message", { id: "c1" });
  assert.equal(missing.isError, true);
  for (const id of ["..", "a/b", "c1?x=1"]) {
    const bad = await handleToolCall({ config, client }, "scooter_suspend", { id });
    assert.equal(bad.isError, true, id);
    assert.match(text(bad), /Invalid input: id/);
  }
  assert.deepEqual(api.state.suspended, ["c1"]);
});

test("an HTTP failure becomes a tool error, not a crash", async (t) => {
  const { config, client } = await setup(t);
  const result = await handleToolCall({ config, client }, "scooter_get_conversation", { id: "missing" });
  assert.equal(result.isError, true);
  assert.match(text(result), /404/);
});

test("stdio: initialize, tools/list, tools/call", async (t) => {
  const api = await startFakeApi({ cookie: COOKIE });
  t.after(() => api.close());
  api.state.convs.push({ id: "c1", title: "Fix", status: "running", lastActivityAt: 1 });
  const child = spawn(process.execPath, [SERVER_PATH], {
    env: { ...process.env, SCOOTER_URL: api.url, SCOOTER_HEADERS_COMMAND: headersCommand() },
    stdio: ["pipe", "pipe", "inherit"],
  });
  t.after(() => child.kill());
  const lines = createInterface({ input: child.stdout });
  const replies = [];
  lines.on("line", (l) => replies.push(JSON.parse(l)));
  const call = async (id, method, params) => {
    child.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", id, method, params })}\n`);
    while (!replies.some((r) => r.id === id)) await once(lines, "line");
    return replies.find((r) => r.id === id);
  };
  const init = await call(1, "initialize", { protocolVersion: "2025-06-18" });
  assert.equal(init.result.serverInfo.name, "scooter");
  assert.equal((await call(2, "tools/list")).result.tools.length, TOOL_DEFS.length);
  const listed = await call(3, "tools/call", { name: "scooter_list_conversations", arguments: {} });
  assert.match(listed.result.content[0].text, /Fix/);
  assert.equal((await call(4, "bogus")).error.code, -32601);
  child.stdin.write("{not json\n");
  while (!replies.some((r) => r.id === null)) await once(lines, "line");
  assert.equal(replies.find((r) => r.id === null).error.code, -32700);
  const stringArgs = await call(5, "tools/call", { name: "scooter_suspend", arguments: "c1" });
  assert.equal(stringArgs.result.isError, true);
});
