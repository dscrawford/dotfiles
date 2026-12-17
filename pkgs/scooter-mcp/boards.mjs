const KANBAN = "/contrib-api/kanban";
const CARD_READ_BATCH = 50;
const CARD_PUT_ATTEMPTS = 5;
const CARD_PUT_BACKOFF_MS = 400;

const same = (a, b) => typeof a === "string" && typeof b === "string" && a.trim().toLowerCase() === b.trim().toLowerCase();
const enc = encodeURIComponent;

function normalizeStages(stages) {
  return [...stages]
    .sort((a, b) => (a.position ?? 0) - (b.position ?? 0))
    .map((s) => ({ id: s.id, name: s.label ?? s.name ?? s.id }));
}

export function locateStage(boards, stageId) {
  for (const board of boards) {
    const stage = board.stages.find((s) => s.id === stageId);
    if (stage) {
      return { board, stage };
    }
  }
  return undefined;
}

export async function loadBoards(client) {
  const [{ boards = [] }, folders] = await Promise.all([
    client.request("GET", `${KANBAN}/boards`),
    client.request("GET", "/folders"),
  ]);
  const names = new Map((folders?.folders ?? []).map((f) => [f.id, f.name]));
  return {
    boards: boards
      .filter((b) => names.has(b.folder) && b.stages?.length)
      .map((b) => ({ id: b.folder, name: names.get(b.folder), stages: normalizeStages(b.stages) })),
    placements: folders?.placements ?? {},
  };
}

export function findBoard(boards, wanted) {
  const board = boards.find((b) => b.id === wanted || same(b.name, wanted));
  if (!board) {
    const known = boards.map((b) => `"${b.name}"`).join(", ") || "none";
    throw new Error(`No board named "${wanted}" (boards: ${known})`);
  }
  return board;
}

export function findStage(board, wanted) {
  if (!wanted) {
    return board.stages[0];
  }
  const stage = board.stages.find((s) => s.id === wanted || same(s.name, wanted));
  if (!stage) {
    throw new Error(`No stage "${wanted}" on ${board.name} (stages: ${board.stages.map((s) => s.name).join(", ")})`);
  }
  return stage;
}

export function stageOf(board, placement) {
  return board.stages.find((s) => s.id === placement)?.id ?? board.stages[0].id;
}

export function idsOnBoard(board, placements) {
  const homes = new Set([board.id, ...board.stages.map((s) => s.id)]);
  return Object.entries(placements).filter(([, folder]) => homes.has(folder)).map(([id]) => id);
}

export async function readCards(client, board, ids) {
  const views = {};
  for (let i = 0; i < ids.length; i += CARD_READ_BATCH) {
    const reply = await client.request("POST", `${KANBAN}/boards/${enc(board.id)}/cards`, {
      conversations: ids.slice(i, i + CARD_READ_BATCH),
    });
    Object.assign(views, reply?.cards ?? {});
  }
  return views;
}

export async function endOfLane(client, board, stage, placements) {
  const inLane = idsOnBoard(board, placements).filter((id) => stageOf(board, placements[id]) === stage.id);
  const views = await readCards(client, board, inLane);
  const positions = Object.values(views).map((v) => v?.card?.position).filter(Number.isFinite);
  return positions.length ? Math.max(...positions) + 1 : 0;
}

export async function placeCard(client, id, stage, position) {
  for (let attempt = 1; ; attempt += 1) {
    try {
      return await client.request("PUT", `/conversations/${enc(id)}${KANBAN}/card`, { column: stage.id, position });
    } catch (error) {
      if (error.status !== 404 || attempt >= CARD_PUT_ATTEMPTS) {
        throw error;
      }
      await client.sleep(CARD_PUT_BACKOFF_MS * attempt);
    }
  }
}

export function setDetails(client, id, details) {
  return client.request("PATCH", `/conversations/${enc(id)}${KANBAN}/details`, details);
}

export async function readCard(client, id) {
  try {
    return await client.request("GET", `/conversations/${enc(id)}${KANBAN}/card`);
  } catch (error) {
    if (error.status === 404) {
      return undefined;
    }
    throw error;
  }
}
