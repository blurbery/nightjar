import assert from "node:assert/strict";
import { beforeEach, test } from "node:test";
import { fromBase64URL, sha256, toBase64URL } from "../src/bytes.js";
import { Devices, pause } from "../src/devices.js";
import { accountID } from "../src/google.js";
import { handle } from "../src/routes.js";

const pair = (name, use) => crypto.subtle.generateKey(name, true, use);
const rsa = { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]) };
const google = await pair(rsa, ["sign", "verify"]), stranger = await pair(rsa, ["sign", "verify"]), apple = await pair({ name: "ECDSA", namedCurve: "P-256" }, ["sign", "verify"]);
const p8 = Buffer.from(await crypto.subtle.exportKey("pkcs8", apple.privateKey)).toString("base64").match(/.{1,64}/g).join("\n");
const env = {
  RELAY_KEY: "relay-key", PUBSUB_AUDIENCE: "https://relay.example.com/gmail", PUBSUB_ACCOUNT: "pusher@project.example.com", BUNDLE_ID: "com.example.mail",
  APNS_TEAM_ID: "TEAM", APNS_KEY_ID: "KEY", APNS_KEY: `-----BEGIN PRIVATE KEY-----\n${p8}\n-----END PRIVATE KEY-----\n`,
};
const token = "a".repeat(64), secret = "s".repeat(43);

class Storage {
  data = new Map(); alarm = null;
  async get(key) { return structuredClone(this.data.get(key)); }
  async put(key, value) { this.data.set(key, structuredClone(value)); }
  async delete(key) { this.data.delete(key); }
  async deleteAll() { this.data.clear(); }
  async getAlarm() { return this.alarm; }
  async setAlarm(time) { this.alarm = time; }
  async deleteAlarm() { this.alarm = null; }
}

let sent, respond, accounts, now;
const realNow = Date.now;
beforeEach(() => {
  sent = [];
  accounts = new Map();
  respond = () => new Response(null, { status: 200 });
  now = realNow();
  Date.now = () => now;
  globalThis.fetch = async (url, options) => {
    if (url === "https://www.googleapis.com/oauth2/v3/certs") return Response.json({ keys: [{ ...(await crypto.subtle.exportKey("jwk", google.publicKey)), kid: "k1" }] });
    const push = { host: new URL(url).host, token: url.split("/").at(-1), headers: options.headers, body: JSON.parse(options.body) };
    sent.push(push);
    return respond(push);
  };
});

const account = (id) => {
  if (!accounts.has(id)) accounts.set(id, new Devices(new Storage(), env));
  const devices = accounts.get(id);
  return { add: (...all) => devices.add(...all), remove: (one) => devices.remove(one), changed: (history) => devices.changed(history) };
};
const call = (path, method, body, authorization) => handle(new Request(`https://relay.example.com${path}`, { method, body: JSON.stringify(body), headers: authorization ? { Authorization: authorization } : {} }), env, account);
const device = async (method, address, more = {}, key = "relay-key") => (await call("/device", method, { account: await accountID(address), secret, token, ...more }, `Bearer ${key}`)).status;

async function signed(claims = {}, key = google.privateKey, head = { alg: "RS256", kid: "k1" }) {
  const part = (value) => toBase64URL(new TextEncoder().encode(JSON.stringify(value)));
  const text = `${part(head)}.${part({ iss: "https://accounts.google.com", aud: env.PUBSUB_AUDIENCE, email: env.PUBSUB_ACCOUNT, email_verified: true, exp: now / 1000 + 600, ...claims })}`;
  return `Bearer ${text}.${toBase64URL(await crypto.subtle.sign(rsa.name, key, new TextEncoder().encode(text)))}`;
}
const news = (address, historyId = 7) => ({ message: { data: Buffer.from(JSON.stringify({ emailAddress: address, historyId })).toString("base64url") } });
const gmail = async (address, historyId, authorization) => (await call("/gmail", "POST", news(address, historyId), authorization ?? (await signed()))).status;

test("a change wakes the account's devices and nobody else's", async () => {
  assert.equal(await device("PUT", "me@example.com"), 204);
  assert.equal(await device("PUT", "other@example.com", { token: "b".repeat(64) }), 204);
  assert.equal(await gmail("Me@Example.com", 42), 204);
  assert.deepEqual(sent.map((push) => push.token), [token]);
  const [{ body, headers, host }] = sent;
  assert.equal(host, "api.push.apple.com");
  assert.deepEqual([body.account, body.history, body.aps["mutable-content"]], [await accountID("me@example.com"), "42", 1]);
  assert.deepEqual(body.aps.alert, { title: "Mail", body: "You may have new email." });
  assert.equal(headers["apns-topic"], env.BUNDLE_ID);
  // Apple can see what is sent, so no address may be in it.
  assert.ok(!JSON.stringify(body).toLowerCase().includes("example.com"));
  const [head, claims, signature] = headers.authorization.replace("bearer ", "").split(".");
  assert.ok(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, apple.publicKey, fromBase64URL(signature), new TextEncoder().encode(`${head}.${claims}`)));
});

test("the address and secret aren't kept", async () => {
  await device("PUT", "me@example.com");
  await gmail("me@example.com");
  await gmail("me@example.com");
  const kept = JSON.stringify([...accounts.get(await accountID("me@example.com")).storage.data]);
  assert.ok(!kept.includes("me@example.com") && !kept.includes(secret) && kept.includes(await sha256(secret)));
});

test("only our own subscription can say that something changed", async () => {
  await device("PUT", "me@example.com");
  const bad = [
    "Bearer x", "Bearer a.b.c", `${await signed()}A`, (await signed()).slice(0, -1), await signed({}, stranger.privateKey), await signed({ aud: "https://elsewhere.example.com" }), await signed({ email: "them@example.com" }),
    await signed({ email_verified: false }), await signed({ exp: now / 1000 - 1 }), await signed({ iss: "https://example.com" }), await signed({}, google.privateKey, { alg: "none", kid: "k1" }), await signed({}, google.privateKey, { alg: "RS256", kid: "k2" }),
  ];
  for (const authorization of bad) assert.equal(await gmail("me@example.com", 1, authorization), 403);
  assert.equal((await call("/gmail", "POST", news("me@example.com"))).status, 403);
  assert.equal(sent.length, 0);
});

test("only the app can add or remove a device", async () => {
  assert.equal(await device("PUT", "me@example.com", {}, "wrong"), 403);
  assert.equal((await call("/device", "PUT", {})).status, 403);
  for (const more of [{ token: "zz" }, { secret: "short" }, { account: "me@example.com" }]) assert.equal(await device("PUT", "me@example.com", more), 400);
  assert.equal((await call("/device", "GET".replace("GET", "POST"), {}, "Bearer relay-key")).status, 405);
  assert.equal((await call("/", "POST", {})).status, 404);
  assert.equal(accounts.size, 0);
});

test("nonsense from Google isn't asked for again", async () => {
  for (const body of [{}, { message: { data: "%%%" } }, { message: { data: Buffer.from("null").toString("base64") } }]) assert.equal((await call("/gmail", "POST", body, await signed())).status, 204);
});

test("a flood becomes one nudge now and one after, with the latest", async () => {
  await device("PUT", "me@example.com");
  for (let history = 1; history <= 20; history++) await gmail("me@example.com", history);
  assert.deepEqual(sent.map((push) => push.body.history), ["1"]);
  const devices = accounts.get(await accountID("me@example.com"));
  assert.equal(devices.storage.alarm, now + pause);
  now = devices.storage.alarm;
  devices.storage.alarm = null;
  await devices.alarm();
  assert.deepEqual(sent.map((push) => push.body.history), ["1", "20"]);
  now += pause;
  await gmail("me@example.com", 21);
  assert.equal(sent.length, 3);
});

test("a device that has gone is forgotten, and then nothing is left", async () => {
  await device("PUT", "me@example.com");
  respond = () => Response.json({ reason: "Unregistered" }, { status: 410 });
  await gmail("me@example.com");
  assert.equal(accounts.get(await accountID("me@example.com")).storage.data.size, 0);
  now += pause;
  await gmail("me@example.com");
  assert.equal(sent.length, 1);
});

test("Apple having trouble doesn't lose the device, and it is tried again", async () => {
  await device("PUT", "me@example.com");
  const devices = accounts.get(await accountID("me@example.com"));
  const ring = async () => { now = devices.storage.alarm; devices.storage.alarm = null; await devices.alarm(); };
  respond = () => { throw new Error("offline"); };
  await gmail("me@example.com", 5);
  respond = () => Response.json({ reason: "ServiceUnavailable" }, { status: 503 });
  await ring();
  respond = () => new Response(null, { status: 200 });
  await ring();
  assert.deepEqual(sent.map((push) => push.body.history), ["5", "5", "5"]);
  assert.equal(devices.storage.alarm, null);
});

test("Apple isn't asked for ever", async () => {
  await device("PUT", "me@example.com");
  const devices = accounts.get(await accountID("me@example.com"));
  respond = () => new Response(null, { status: 500 });
  await gmail("me@example.com");
  while (devices.storage.alarm) { now = devices.storage.alarm; devices.storage.alarm = null; await devices.alarm(); }
  assert.equal(sent.length, 5);
});

test("a success puts away an earlier retry, so the next change isn't kept waiting for it", async () => {
  await device("PUT", "me@example.com");
  const { storage } = accounts.get(await accountID("me@example.com"));
  respond = () => new Response(null, { status: 503 });
  await gmail("me@example.com", 1);
  assert.equal(storage.alarm, now + 30_000);
  respond = () => new Response(null, { status: 200 });
  now += pause;
  await gmail("me@example.com", 2);
  assert.equal(storage.alarm, null);
  await gmail("me@example.com", 3);
  assert.equal(storage.alarm, now + pause);
});

test("a change during a retry doesn't wait for it", async () => {
  await device("PUT", "me@example.com");
  const { storage } = accounts.get(await accountID("me@example.com"));
  respond = () => new Response(null, { status: 503 });
  await gmail("me@example.com", 1);
  await gmail("me@example.com", 2);
  assert.equal(storage.alarm, now + pause);
});

test("reports out of order keep the latest", async () => {
  await device("PUT", "me@example.com");
  for (const history of [1, 200, 150]) await gmail("me@example.com", history);
  const devices = accounts.get(await accountID("me@example.com"));
  now = devices.storage.alarm;
  await devices.alarm();
  assert.deepEqual(sent.map((push) => push.body.history), ["1", "200"]);
});

test("only the device that missed it is tried again", async () => {
  await device("PUT", "me@example.com");
  await device("PUT", "me@example.com", { token: "b".repeat(64), secret: "t".repeat(43) });
  respond = (push) => new Response(null, { status: push.token[0] === "b" ? 503 : 200 });
  await gmail("me@example.com");
  const devices = accounts.get(await accountID("me@example.com"));
  now = devices.storage.alarm;
  respond = () => new Response(null, { status: 200 });
  await devices.alarm();
  assert.deepEqual(sent.map((push) => push.token[0]).sort(), ["a", "b", "b"]);
});

test("leaving and joining at once keeps the account's code", async () => {
  await device("PUT", "me@example.com");
  await Promise.all([device("DELETE", "me@example.com"), device("PUT", "me@example.com", { secret: "t".repeat(43) })]);
  await gmail("me@example.com");
  assert.equal(sent.at(-1).body.account, await accountID("me@example.com"));
});

test("an old pass for Apple is renewed at once", async () => {
  await device("PUT", "me@example.com");
  let isFirst = true;
  respond = () => { if (!isFirst) return new Response(null, { status: 200 }); isFirst = false; return Response.json({ reason: "ExpiredProviderToken" }, { status: 403 }); };
  await gmail("me@example.com");
  assert.equal(sent.length, 2);
  assert.equal(accounts.get(await accountID("me@example.com")).storage.alarm, null);
});

test("without its settings it believes nobody", async () => {
  const { PUBSUB_AUDIENCE, PUBSUB_ACCOUNT } = env;
  Object.assign(env, { PUBSUB_AUDIENCE: undefined, PUBSUB_ACCOUNT: undefined });
  try { assert.equal(await gmail("me@example.com", 1, await signed({ aud: undefined, email: undefined })), 403); } finally { Object.assign(env, { PUBSUB_AUDIENCE, PUBSUB_ACCOUNT }); }
});

test("a build from Xcode is found on Apple's other server, and remembered", async () => {
  await device("PUT", "me@example.com");
  respond = (push) => (push.host.includes("sandbox") ? new Response(null, { status: 200 }) : Response.json({ reason: "BadDeviceToken" }, { status: 400 }));
  await gmail("me@example.com");
  now += pause;
  await gmail("me@example.com");
  assert.deepEqual(sent.map((push) => push.host.split(".")[1]), ["push", "sandbox", "sandbox"]);
});

test("changing a device's token replaces it, and removing one leaves the others", async () => {
  await device("PUT", "me@example.com");
  await device("PUT", "me@example.com", { token: "b".repeat(64) });
  await device("PUT", "me@example.com", { token: "c".repeat(64), secret: "t".repeat(43) });
  await gmail("me@example.com");
  assert.deepEqual(sent.map((push) => push.token[0]), ["b", "c"]);
  assert.equal(await device("DELETE", "me@example.com"), 204);
  now += pause;
  await gmail("me@example.com");
  assert.deepEqual(sent.map((push) => push.token[0]), ["b", "c", "c"]);
});
