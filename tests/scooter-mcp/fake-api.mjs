// A fake Scooter HTTP API: the conversation and kanban routes scooter-mcp calls.
import { createServer } from "node:http";

// With `apiKey`, it is the key endpoint: routes sit under `prefix` and want the key as a bearer token.
export async function startFakeApi({ cookie = "session=good", apiKey, prefix = "" } = {}) {
  const state = {
    convs: [],
    folders: [],
    placements: {},
    boards: [],
    cards: {},
    details: {},
    histories: {},
    messages: [],
    suspended: [],
    requests: [],
    cardMisses: 0,
    failures: {},
    nextId: 1,
  };

  const json = (res, status, body) => {
    res.writeHead(status, { "content-type": "application/json" });
    res.end(JSON.stringify(body));
  };

  const readBody = async (req) => {
    let raw = "";
    for await (const chunk of req) raw += chunk;
    return raw ? JSON.parse(raw) : undefined;
  };

  const route = async (req, res) => {
    const url = new URL(req.url, "http://fake");
    const body = await readBody(req);
    state.requests.push({ method: req.method, path: url.pathname, body, cookie: req.headers.cookie, authorization: req.headers.authorization });
    if (apiKey) {
      if (req.headers.authorization !== `Bearer ${apiKey}`) return json(res, 401, { detail: "invalid API key" });
      if (!url.pathname.startsWith(`${prefix}/`)) return json(res, 404, { error: "no route" });
      url.pathname = url.pathname.slice(prefix.length);
    } else if (req.headers.cookie !== cookie) {
      res.writeHead(302, { location: "/oauth2/sign_in", "content-type": "text/html" });
      res.end("<html>sign in</html>");
      return;
    }
    const p = url.pathname.split("/").filter(Boolean);
    const key = `${req.method} /${p.join("/")}`;
    const failure = Object.entries(state.failures).find(([k]) => key.startsWith(k.split(" ")[0]) && key.endsWith(k.split(" ")[1]));
    if (failure) {
      const [, { status, html }] = failure;
      res.writeHead(status, { "content-type": html ? "text/html" : "application/json" });
      res.end(html ? "<html>gateway timeout</html>" : JSON.stringify({ error: "boom" }));
      return;
    }

    if (key === "GET /conversations") return json(res, 200, state.convs);
    if (key === "POST /conversations") {
      const id = `conv-${state.nextId++}`;
      state.convs.push({ id, title: "", status: "running", lastActivityAt: Date.now(), model: body?.model });
      return json(res, 200, { id });
    }
    if (key === "GET /folders") return json(res, 200, { folders: state.folders, placements: state.placements });
    if (apiKey && url.pathname.includes("/contrib-api/")) return json(res, 404, { detail: "Not Found" });
    if (key === "GET /contrib-api/kanban/boards") return json(res, 200, { boards: state.boards });

    if (p[0] === "contrib-api" && p[2] === "boards" && p[4] === "cards" && req.method === "POST") {
      const cards = Object.fromEntries(body.conversations.map((id) => [id, { card: state.cards[id] ?? null }]));
      return json(res, 200, { cards });
    }

    if (p[0] === "conversations" && p[1]) {
      const conv = state.convs.find((c) => c.id === p[1]);
      if (!conv) return json(res, 404, { error: "not found" });
      const rest = p.slice(2).join("/");
      if (req.method === "GET" && rest === "") return json(res, 200, conv);
      if (req.method === "GET" && rest === "history") return json(res, 200, { events: state.histories[conv.id] ?? [] });
      if (req.method === "PUT" && rest === "folder") {
        state.placements[conv.id] = body.folderId;
        return json(res, 200, {});
      }
      if (req.method === "PATCH" && rest === "title") {
        conv.title = body.title;
        return json(res, 200, {});
      }
      if (req.method === "POST" && rest === "messages") {
        state.messages.push({ id: conv.id, text: body.text });
        return json(res, 202, {});
      }
      if (req.method === "POST" && rest === "suspend") {
        state.suspended.push(conv.id);
        return json(res, 200, {});
      }
      if (rest === "contrib-api/kanban/card" && req.method === "PUT") {
        if (state.cardMisses > 0) {
          state.cardMisses -= 1;
          return json(res, 404, { error: "not found" });
        }
        state.cards[conv.id] = { column: body.column, position: body.position, note: "" };
        return json(res, 200, { card: state.cards[conv.id] });
      }
      if (rest === "contrib-api/kanban/card" && req.method === "GET") {
        return json(res, 200, { card: state.cards[conv.id] ?? null, priority: state.details[conv.id]?.priority ?? "none" });
      }
      if (rest === "contrib-api/kanban/details" && req.method === "PATCH") {
        state.details[conv.id] = { ...state.details[conv.id], ...body };
        return json(res, 200, {});
      }
    }
    json(res, 404, { error: "no route" });
  };

  const server = createServer((req, res) => {
    route(req, res).catch((error) => json(res, 500, { error: error.message }));
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const url = `http://127.0.0.1:${server.address().port}`;
  return { url, state, close: () => new Promise((resolve) => server.close(resolve)) };
}

export function addBoard(state, { id, name, stages }) {
  state.folders.push({ id, name });
  for (const s of stages) state.folders.push({ id: s.id, name: s.name, parentId: id });
  state.boards.push({
    folder: id,
    stages: stages.map((s, i) => ({ id: s.id, label: s.name, position: i + 1 })).reverse(),
    tags: [],
    skills: [],
    gates: [],
  });
}
