// Scooter HTTP client: a personal API key (Settings → API keys) read from
// SCOOTER_API_KEY_FILE, sent as a bearer token to the key endpoint at SCOOTER_API_URL.
import { readFile } from "node:fs/promises";

const REQUEST_TIMEOUT_MS = 30000;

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
    defaultBoard: env.SCOOTER_DEFAULT_BOARD || "",
    timeoutMs: Number(env.SCOOTER_REQUEST_TIMEOUT_MS) || REQUEST_TIMEOUT_MS,
  };
}

const CREATE_KEY = "create one in Scooter's Settings → API keys (read and write) and save it there";

async function readApiKey(file) {
  if (!file) {
    throw new Error("SCOOTER_API_KEY_FILE is not set; point it at a file holding a Scooter API key from Settings → API keys");
  }
  let key;
  try {
    key = (await readFile(file, "utf8")).trim();
  } catch (error) {
    if (error.code !== "ENOENT") {
      throw new Error(`cannot read the API key file ${file} (${error.code})`);
    }
  }
  if (!key) {
    throw new Error(`no Scooter API key in ${file}; ${CREATE_KEY}`);
  }
  return key;
}

async function resolveAuth(config) {
  const key = await readApiKey(config.apiKeyFile);
  return { base: config.apiUrl, headers: { authorization: `Bearer ${key}` } };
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
      const pending = resolveAuth(config);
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
    for (const retry of [false, true]) {
      const { response, text } = await send(method, path, body, await auth(retry));
      status = response.status;
      if (isAuthWall(response)) {
        continue;
      }
      if (!response.ok) {
        throw new ScooterHttpError(method, path, response.status, text);
      }
      return text ? JSON.parse(text) : undefined;
    }
    throw new Error(`${method} ${path}: ${status}, Scooter refused the API key in ${config.apiKeyFile}; ${CREATE_KEY}`);
  };

  return { request, sleep };
}
