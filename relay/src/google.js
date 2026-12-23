import { fromBase64URL, sha256 } from "./bytes.js";

/** Stands for an account, so its address needn't be kept. The app works it out in the same way. */
export const accountID = (address) => sha256(address.toLowerCase());

let keys = { asked: 0, all: [] };
async function googleKey(id) {
  // One it doesn't know may be new, but isn't worth asking about more than once a minute, because anyone can make one up.
  const age = Date.now() - keys.asked;
  if (age > 3_600_000 || (age > 60_000 && !keys.all.some((key) => key.kid === id))) {
    const reply = await fetch("https://www.googleapis.com/oauth2/v3/certs", { signal: AbortSignal.timeout(10_000) });
    if (!reply.ok) throw new Error(`Google's keys: ${reply.status}`);
    keys = { asked: Date.now(), all: (await reply.json()).keys };
  }
  return keys.all.find((key) => key.kid === id);
}

/** Checks Google's signature, that it was meant for this relay, and that our own Pub/Sub subscription sent it. */
export async function isFromPubSub(header, env) {
  const [, head, claims, signature] = header?.match(/^Bearer ([\w-]+)\.([\w-]+)\.([\w-]+)$/) ?? [];
  if (!signature || !env.PUBSUB_AUDIENCE || !env.PUBSUB_ACCOUNT) return false;
  let kid, said, signed;
  try {
    const text = (part) => JSON.parse(new TextDecoder().decode(fromBase64URL(part)));
    const header = text(head);
    if (header.alg !== "RS256") return false;
    kid = header.kid;
    said = text(claims);
    signed = fromBase64URL(signature);
  } catch { return false; }
  if (!["https://accounts.google.com", "accounts.google.com"].includes(said.iss) || said.aud !== env.PUBSUB_AUDIENCE) return false;
  if (said.email !== env.PUBSUB_ACCOUNT || said.email_verified !== true || !(said.exp * 1000 > Date.now())) return false;
  const jwk = await googleKey(kid);
  if (!jwk) return false;
  const rsa = { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" };
  const key = await crypto.subtle.importKey("jwk", { kty: jwk.kty, n: jwk.n, e: jwk.e }, rsa, false, ["verify"]);
  return crypto.subtle.verify(rsa.name, key, signed, new TextEncoder().encode(`${head}.${claims}`));
}
