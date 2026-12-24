// Scooter HTTP client. With a personal API key (Settings → API keys) in
// SCOOTER_API_KEY_FILE it calls the key endpoint at SCOOTER_API_URL. Without one, auth
// headers come from a shell command (scooter-mode's `scooter-auth-headers-json` via
// emacsclient), re-run with {retry}=t after an auth wall.
import { execFile } from "node:child_process";
import { readFile } from "node:fs/promises";

const REQUEST_TIMEOUT_MS = 30000;
const HEADERS_TIMEOUT_MS = 30000;

export class ScooterHttpError extends Error {
  constructor(method, path, status, body) {
    super(`${method} ${path}: ${status} ${body.slice(0, 300)}`);
    this.status = status;
  }
}

export function readConfig(env) {
  const url = (env.SCOOTER_URL || "").replace(/\/+$/, "");
  if (!url) {
    throw new Error("SCOOTER_URL is not set");
  }
  return {
    url,
    apiUrl: (env.SCOOTER_API_URL || "").replace(/\/+$/, "") || url,
    apiKeyFile: env.SCOOTER_API_KEY_FILE || "",
    headersCommand: env.SCOOTER_HEADERS_COMMAND || "",
    defaultBoard: env.SCOOTER_DEFAULT_BOARD || "",
    timeoutMs: Number(env.SCOOTER_REQUEST_TIMEOUT_MS) || REQUEST_TIMEOUT_MS,
  };
}

export function parseHeaders(raw) {
  let value;
  try {
    value = JSON.parse(raw.trim());
    if (typeof value === "string") {
      value = JSON.parse(value);
    }
  } catch {
    throw new Error(`auth headers command printed no JSON (${raw.length} bytes); sign in from Emacs (scooter-auth-browser-login)`);
  }
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw new Error("auth headers must be a JSON object");
  }
  return Object.fromEntries(Object.entries(value).filter(([, v]) => typeof v === "string"));
}

function runHeadersCommand(command, retry) {
  if (!command) {
    return Promise.resolve({});
  }
  return new Promise((resolve, reject) => {
    execFile("sh", ["-c", command.replaceAll("{retry}", retry ? "t" : "nil")], { timeout: HEADERS_TIMEOUT_MS }, (error, stdout, stderr) => {
      if (error) {
        reject(new Error(`auth headers command failed (exit ${error.code ?? error.signal}); is Emacs running with scooter-mode loaded?`));
        return;
      }
      try {
        resolve(parseHeaders(stdout));
      } catch (parseError) {
        reject(parseError);
      }
    });
  });
}

// "" when the file is absent or empty, so a machine without a key falls back to the headers command.
async function readApiKey(file) {
  if (!file) {
    return "";
  }
  try {
    return (await readFile(file, "utf8")).trim();
  } catch (error) {
    if (error.code === "ENOENT") {
      return "";
    }
    throw new Error(`cannot read the API key file ${file} (${error.code})`);
  }
}

async function resolveAuth(config, retry) {
  const key = await readApiKey(config.apiKeyFile);
  if (key) {
    return { base: config.apiUrl, headers: { authorization: `Bearer ${key}` }, key: true };
  }
  return { base: config.url, headers: await runHeadersCommand(config.headersCommand, retry), key: false };
}

const LOGIN_PATH = /oauth2|sign_in|signin|login|auth/i;

function isAuthWall(response) {
  const { status } = response;
  const html = (response.headers.get("content-type") || "").includes("text/html");
  if (status === 401) return true;
  if (status >= 300 && status < 400) return LOGIN_PATH.test(response.headers.get("location") || "");
  return html && (status === 403 || (status >= 200 && status < 300));
}

export function createClient(config, { sleep = (ms) => new Promise((r) => setTimeout(r, ms)) } = {}) {
  let cached;
  let refreshing;
  const auth = (retry) => {
    if (retry && refreshing) {
      return refreshing;
    }
    if (retry || !cached) {
      const pending = resolveAuth(config, retry);
      cached = pending;
      if (retry) {
        refreshing = pending;
      }
      pending
        .catch(() => {
          if (cached === pending) cached = undefined;
        })
        .finally(() => {
          if (refreshing === pending) refreshing = undefined;
        });
    }
    return cached;
  };

  const send = async (method, path, body, { base, headers }) => {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), config.timeoutMs);
    try {
      const response = await fetch(`${base}${path}`, {
        method,
        redirect: "manual",
        signal: controller.signal,
        headers: { ...headers, accept: "application/json", ...(body === undefined ? {} : { "content-type": "application/json" }) },
        body: body === undefined ? undefined : JSON.stringify(body),
      });
      const text = await response.text();
      return { response, text };
    } finally {
      clearTimeout(timer);
    }
  };

  const request = async (method, path, body) => {
    let status;
    let used;
    for (const retry of [false, true]) {
      used = await auth(retry);
      const { response, text } = await send(method, path, body, used);
      status = response.status;
      if (isAuthWall(response)) {
        continue;
      }
      if (!response.ok) {
        throw new ScooterHttpError(method, path, response.status, text);
      }
      return text ? JSON.parse(text) : undefined;
    }
    if (used.key) {
      throw new Error(`${method} ${path}: ${status}, Scooter refused the API key in ${config.apiKeyFile}; create one in Settings → API keys and save it there`);
    }
    throw new Error(`${method} ${path}: ${status}, Scooter wants a sign in; sign in from Emacs (scooter-auth-browser-login) and retry`);
  };

  return { request, sleep };
}
