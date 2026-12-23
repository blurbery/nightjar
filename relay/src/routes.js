import { accountID, isFromPubSub } from "./google.js";
import { sha256 } from "./bytes.js";

const answer = (status) => new Response(null, { status });
const isCode = (value) => typeof value === "string" && /^[A-Za-z0-9_-]{43}$/.test(value);
const isToken = (value) => typeof value === "string" && /^[0-9a-f]{64,200}$/.test(value);

async function read(request) {
  const text = await request.text();
  if (text.length > 16_384) return null;
  try { return JSON.parse(text); } catch { return null; }
}

/** Compared as hashes, so how long it takes says nothing about the key. */
async function hasKey(request, env) {
  const given = request.headers.get("Authorization")?.match(/^Bearer (.+)$/)?.[1];
  return Boolean(given && env.RELAY_KEY) && (await sha256(given)) === (await sha256(env.RELAY_KEY));
}

export async function handle(request, env, account) {
  const { pathname } = new URL(request.url);

  if (pathname === "/gmail" && request.method === "POST") {
    if (!(await isFromPubSub(request.headers.get("Authorization"), env))) return answer(403);
    const body = await read(request);
    let news;
    // Google sends anything that isn't answered with a success again, and this would never get any better.
    try { news = JSON.parse(atob(body.message.data.replaceAll("-", "+").replaceAll("_", "/"))); } catch { return answer(204); }
    if (typeof news?.emailAddress !== "string") return answer(204);
    const id = await accountID(news.emailAddress);
    await account(id).changed(String(news.historyId ?? ""));
    return answer(204);
  }

  if (pathname !== "/device") return answer(404);
  if (request.method !== "PUT" && request.method !== "DELETE") return answer(405);
  if (!(await hasKey(request, env))) return answer(403);
  const body = await read(request);
  if (!isCode(body?.account) || !isCode(body.secret)) return answer(400);
  if (request.method === "DELETE") {
    await account(body.account).remove(body.secret);
    return answer(204);
  }
  if (!isToken(body.token)) return answer(400);
  await account(body.account).add(body.account, body.secret, body.token);
  return answer(204);
}
