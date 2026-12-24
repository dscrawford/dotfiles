import { endOfLane, findBoard, findStage, idsOnBoard, loadBoards, locateStage, placeCard, readCard, readCards, setDetails, stageOf } from "./boards.mjs";
import { lastReply } from "./history.mjs";

const MAX_TASK_CHARS = 100000;
const MAX_TITLE_CHARS = 200;
const DEFAULT_LIST_LIMIT = 20;
const MAX_LIST_LIMIT = 100;
const DEFAULT_REPLY_CHARS = 4000;
const DEFAULT_PER_STAGE = 10;
const PRIORITIES = ["none", "low", "medium", "high", "urgent"];

const enc = encodeURIComponent;
const idProp = { type: "string", description: "Conversation id (UUID)." };

export const TOOL_DEFS = [
  {
    name: "scooter_delegate_task",
    description:
      "Hand a task to a Scooter agent: start a conversation that runs it in its own sandbox, file it as a card on a kanban board, and return its id and link. Use for long-running or independent work (multi-step fixes ending in a PR, CI or cluster waits, investigations) that needn't block this session. The task text is the agent's whole brief: include repo, context, constraints, and what done looks like.",
    inputSchema: {
      type: "object",
      properties: {
        title: { type: "string", description: "Card and conversation title, under 80 characters." },
        task: { type: "string", description: "The first message the Scooter agent receives." },
        description: { type: "string", description: "Card description in markdown: what it's for and what done looks like." },
        board: { type: "string", description: "Board name or folder id. Defaults to SCOOTER_DEFAULT_BOARD; empty starts the conversation unfiled." },
        stage: { type: "string", description: "Stage name or id on the board. Defaults to the first stage." },
        priority: { type: "string", enum: PRIORITIES },
        model: { type: "string", description: "Model for the conversation. Defaults to the server's." },
      },
      required: ["title", "task"],
      additionalProperties: false,
    },
  },
  {
    name: "scooter_get_conversation",
    description: "A Scooter conversation's status, kanban card (stage, note, priority) and its agent's last reply.",
    inputSchema: {
      type: "object",
      properties: {
        id: idProp,
        reply_chars: { type: "integer", minimum: 0, maximum: 50000, description: `Truncate the last reply to this many characters (default ${DEFAULT_REPLY_CHARS}).` },
      },
      required: ["id"],
      additionalProperties: false,
    },
  },
  {
    name: "scooter_list_conversations",
    description: "List Scooter conversations, most recent first, optionally filtered by title text or status.",
    inputSchema: {
      type: "object",
      properties: {
        query: { type: "string", description: "Case-insensitive title substring." },
        status: { type: "string", description: "Only this status, e.g. running or suspended." },
        limit: { type: "integer", minimum: 1, maximum: MAX_LIST_LIMIT },
      },
      additionalProperties: false,
    },
  },
  {
    name: "scooter_list_boards",
    description: "Show Scooter kanban boards with each stage's cards and their notes.",
    inputSchema: {
      type: "object",
      properties: {
        board: { type: "string", description: "Only this board (name or folder id)." },
        per_stage: { type: "integer", minimum: 1, maximum: MAX_LIST_LIMIT, description: `Cards shown per stage, first by board order (default ${DEFAULT_PER_STAGE}).` },
      },
      additionalProperties: false,
    },
  },
  {
    name: "scooter_send_message",
    description: "Send a message to a Scooter conversation's agent: an answer, a correction, or the next instruction.",
    inputSchema: {
      type: "object",
      properties: { id: idProp, text: { type: "string" } },
      required: ["id", "text"],
      additionalProperties: false,
    },
  },
  {
    name: "scooter_suspend",
    description: "Suspend a Scooter conversation's sandbox (drops the pod, keeps its volumes). It resumes on the next message.",
    inputSchema: {
      type: "object",
      properties: { id: idProp },
      required: ["id"],
      additionalProperties: false,
    },
  },
];

class InputError extends Error {}

const ID_PATTERN = /^[A-Za-z0-9_-]{1,100}$/;

function requireId(args) {
  const id = requireString(args, "id", 100);
  if (!ID_PATTERN.test(id)) {
    throw new InputError("id must be a conversation id (letters, digits, - and _)");
  }
  return id;
}

function formatToolResult(text, structuredContent = {}, isError = false) {
  return { content: [{ type: "text", text }], structuredContent: { ...structuredContent, output: text }, isError };
}

function requireString(args, key, max = MAX_TASK_CHARS) {
  const value = args[key];
  if (typeof value !== "string" || !value.trim()) {
    throw new InputError(`${key} is required`);
  }
  if (value.length > max) {
    throw new InputError(`${key} is longer than ${max} characters`);
  }
  return value;
}

function optionalString(args, key) {
  const value = args[key];
  if (value === undefined || value === null || value === "") {
    return undefined;
  }
  if (typeof value !== "string") {
    throw new InputError(`${key} must be a string`);
  }
  return value;
}

const threadUrl = (config, id) => `${config.url}/?thread=${enc(id)}`;

function ago(ms) {
  if (!Number.isFinite(ms)) {
    return "";
  }
  const minutes = Math.round((Date.now() - ms) / 60000);
  if (minutes < 60) return `${minutes}m ago`;
  if (minutes < 48 * 60) return `${Math.round(minutes / 60)}h ago`;
  return `${Math.round(minutes / 1440)}d ago`;
}

async function delegateTask({ config, client }, args) {
  const title = requireString(args, "title", MAX_TITLE_CHARS);
  const task = requireString(args, "task");
  const description = optionalString(args, "description");
  const priority = optionalString(args, "priority");
  if (priority && !PRIORITIES.includes(priority)) {
    throw new InputError(`priority must be one of ${PRIORITIES.join(", ")}`);
  }
  const boardName = typeof args.board === "string" ? args.board.trim() : config.defaultBoard;
  const model = optionalString(args, "model");

  let target;
  const warnings = [];
  const loaded = boardName ? await loadBoards(client).catch((error) => {
    if (error.status !== 404) throw error;
    warnings.push(`not filed on "${boardName}": this Scooter endpoint serves no kanban boards`);
  }) : undefined;
  if (loaded) {
    const { boards, placements } = loaded;
    const board = findBoard(boards, boardName);
    const stage = findStage(board, optionalString(args, "stage"));
    target = { board, stage, position: await endOfLane(client, board, stage, placements) };
  } else if (!boardName && (args.stage || description || priority)) {
    throw new InputError("stage, description and priority need a board");
  }

  const created = await client.request("POST", "/conversations", model ? { model } : {});
  const id = created?.id;
  if (typeof id !== "string" || !ID_PATTERN.test(id)) {
    throw new Error("Scooter created a conversation but returned no id");
  }
  const path = `/conversations/${enc(id)}`;
  const url = threadUrl(config, id);
  const attempt = async (what, step) => {
    try {
      await step();
    } catch (error) {
      warnings.push(`${what} failed: ${error.message}`);
    }
  };

  await attempt("title", () => client.request("PATCH", `${path}/title`, { title }));
  if (target) {
    await attempt("filing on the board", async () => {
      await client.request("PUT", `${path}/folder`, { folderId: target.stage.id });
      await placeCard(client, id, target.stage, target.position);
    });
    const details = { ...(description ? { description } : {}), ...(priority ? { priority } : {}) };
    if (Object.keys(details).length) {
      await attempt("card description/priority", () => setDetails(client, id, details));
    }
  }
  try {
    await client.request("POST", `${path}/messages`, { text: task });
  } catch (error) {
    throw new Error(
      `created conversation ${id} (${url}) but sending the task failed: ${error.message}. Retry with scooter_send_message instead of delegating again.`,
    );
  }

  const where = target ? ` on ${target.board.name} / ${target.stage.name}` : "";
  const notes = warnings.map((w) => `\nwarning: ${w}`).join("");
  return formatToolResult(`Started "${title}"${where}: ${id}\n${url}${notes}`, {
    id,
    url,
    board: target?.board.name ?? null,
    stage: target?.stage.name ?? null,
    warnings,
  });
}

async function getConversation({ config, client }, args) {
  const id = requireId(args);
  const replyChars = Number.isInteger(args.reply_chars) ? args.reply_chars : DEFAULT_REPLY_CHARS;
  const path = `/conversations/${enc(id)}`;
  const [conv, card, history] = await Promise.all([
    client.request("GET", path),
    readCard(client, id),
    client.request("GET", `${path}/history`),
  ]);
  const reply = lastReply(history?.events ?? []);
  const running = Boolean(conv.runStartedAt) || conv.status === "running";
  const located = card?.card ? locateStage((await loadBoards(client)).boards, card.card.column) : undefined;
  const where = located ? `${located.board.name} / ${located.stage.name}` : card?.card?.column;
  const lines = [
    `# ${conv.title || id}`,
    `id: ${id}`,
    `status: ${conv.status ?? "unknown"}${conv.runStartedAt ? " (run in progress)" : ""}`,
    `last activity: ${ago(conv.lastActivityAt)}`,
    `url: ${threadUrl(config, id)}`,
  ];
  if (card?.card) {
    lines.push(`card: ${where}, priority ${card.priority ?? "none"}${card.card.note ? ` — ${card.card.note}` : ""}`);
  }
  lines.push("", "## Last reply", reply ? reply.slice(0, replyChars) : "(none yet)");
  return formatToolResult(lines.join("\n"), {
    id,
    title: conv.title,
    status: conv.status,
    running,
    board: located?.board.name ?? null,
    stage: located?.stage.name ?? null,
    note: card?.card?.note ?? null,
    lastReply: reply.slice(0, replyChars),
  });
}

async function listConversations({ client }, args) {
  const query = optionalString(args, "query")?.toLowerCase();
  const status = optionalString(args, "status");
  const limit = Math.min(Number.isInteger(args.limit) && args.limit > 0 ? args.limit : DEFAULT_LIST_LIMIT, MAX_LIST_LIMIT);
  const all = (await client.request("GET", "/conversations")) ?? [];
  const conversations = all
    .filter((c) => !c.parentId)
    .filter((c) => !query || (c.title ?? "").toLowerCase().includes(query))
    .filter((c) => !status || c.status === status)
    .sort((a, b) => (b.lastActivityAt ?? 0) - (a.lastActivityAt ?? 0))
    .slice(0, limit)
    .map((c) => ({ id: c.id, title: c.title ?? "", status: c.status ?? "", lastActivityAt: c.lastActivityAt ?? null }));
  const text = conversations.length
    ? conversations.map((c) => `${c.id}  ${c.status.padEnd(9)}  ${ago(c.lastActivityAt).padEnd(8)}  ${c.title}`).join("\n")
    : "No conversations match.";
  return formatToolResult(text, { conversations });
}

async function listBoards({ client }, args) {
  const { boards, placements } = await loadBoards(client);
  const wanted = optionalString(args, "board");
  const perStage = Math.min(Number.isInteger(args.per_stage) && args.per_stage > 0 ? args.per_stage : DEFAULT_PER_STAGE, MAX_LIST_LIMIT);
  const shown = wanted ? [findBoard(boards, wanted)] : boards;
  const titles = new Map(((await client.request("GET", "/conversations")) ?? []).map((c) => [c.id, c.title || c.id]));
  const sections = [];
  const structured = [];
  for (const board of shown) {
    const ids = idsOnBoard(board, placements);
    const views = await readCards(client, board, ids);
    const stages = board.stages.map((stage) => ({
      name: stage.name,
      cards: ids
        .filter((id) => stageOf(board, placements[id]) === stage.id)
        .map((id) => ({ id, title: titles.get(id) ?? id, note: views[id]?.card?.note ?? "", position: views[id]?.card?.position ?? 0 }))
        .sort((a, b) => a.position - b.position),
    }));
    structured.push({ name: board.name, id: board.id, stages });
    const lane = (s) => {
      if (!s.cards.length) return ["(empty)"];
      const lines = s.cards.slice(0, perStage).map((c) => `- ${c.title}${c.note ? ` — ${c.note}` : ""} (${c.id})`);
      return s.cards.length > perStage ? [...lines, `(+${s.cards.length - perStage} more)`] : lines;
    };
    sections.push([`## ${board.name}`, ...stages.flatMap((s) => [`### ${s.name}`, ...lane(s)])].join("\n"));
  }
  return formatToolResult(sections.join("\n\n") || "No boards.", { boards: structured });
}

async function sendMessage({ client }, args) {
  const id = requireId(args);
  const text = requireString(args, "text");
  await client.request("POST", `/conversations/${enc(id)}/messages`, { text });
  return formatToolResult(`Sent to ${id}.`, { id });
}

async function suspend({ client }, args) {
  const id = requireId(args);
  await client.request("POST", `/conversations/${enc(id)}/suspend`);
  return formatToolResult(`Suspended ${id}.`, { id });
}

const HANDLERS = {
  scooter_delegate_task: delegateTask,
  scooter_get_conversation: getConversation,
  scooter_list_conversations: listConversations,
  scooter_list_boards: listBoards,
  scooter_send_message: sendMessage,
  scooter_suspend: suspend,
};

export async function handleToolCall(deps, name, args) {
  const handler = HANDLERS[name];
  if (!handler) {
    return formatToolResult(`Unknown tool: ${name}`, { error: `Unknown tool: ${name}` }, true);
  }
  try {
    if (args !== undefined && (args === null || typeof args !== "object" || Array.isArray(args))) {
      throw new InputError("arguments must be an object");
    }
    return await handler(deps, args ?? {});
  } catch (error) {
    const prefix = error instanceof InputError ? "Invalid input" : "Scooter request failed";
    return formatToolResult(`${prefix}: ${error.message}`, { error: error.message }, true);
  }
}
