import { fromBase64URL, toBase64URL } from "./bytes.js";

const host = (device) => (device.isSandbox ? "https://api.sandbox.push.apple.com" : "https://api.push.apple.com");
let pass = { made: 0 };

/** Proves to Apple who is sending. Apple wants each one used for 20 to 60 minutes. */
async function provider(env) {
  if (pass.made > Date.now() - 45 * 60_000 && pass.key === env.APNS_KEY && pass.id === env.APNS_KEY_ID) return pass.text;
  const made = Date.now(), part = (value) => toBase64URL(new TextEncoder().encode(JSON.stringify(value)));
  const text = `${part({ alg: "ES256", kid: env.APNS_KEY_ID })}.${part({ iss: env.APNS_TEAM_ID, iat: Math.floor(made / 1000) })}`;
  const bytes = fromBase64URL(env.APNS_KEY.replace(/-----[^-]+-----/g, "").replace(/\s/g, ""));
  const key = await crypto.subtle.importKey("pkcs8", bytes, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(text));
  pass = { made, key: env.APNS_KEY, id: env.APNS_KEY_ID, text: `${text}.${toBase64URL(signature)}` };
  return pass.text;
}

async function post(device, payload, env, isRetry = false) {
  const reply = await fetch(`${host(device)}/3/device/${device.token}`, {
    method: "POST",
    headers: {
      authorization: `bearer ${await provider(env)}`, "apns-topic": env.BUNDLE_ID, "apns-push-type": "alert", "apns-priority": "10",
      // A device that was off still hears about it for a day.
      "apns-expiration": String(Math.floor(Date.now() / 1000) + 86_400),
    },
    body: JSON.stringify(payload),
    signal: AbortSignal.timeout(10_000),
  });
  const reason = reply.ok ? "" : (await reply.json().catch(() => ({}))).reason ?? "";
  if (reason === "ExpiredProviderToken" && !isRetry) {
    pass = { made: 0 };
    return post(device, payload, env, true);
  }
  return { status: reply.status, reason };
}

/**
 * Wakes one device. Answers "sent", "gone" if it no longer wants to hear, or "failed".
 * A build from Xcode and one from TestFlight use different Apple servers. The wrong one says `BadDeviceToken`, so then the
 * other is tried, and `device.isSandbox` remembers which was right.
 */
export async function nudge(device, account, history, env) {
  // The device replaces these words, or makes it silent. They show only if it can't.
  const payload = { aps: { alert: { title: "Opal Mail", body: "You may have new email." }, "mutable-content": 1 }, account, history };
  let reply = await post(device, payload, env);
  if (reply.reason === "BadDeviceToken") {
    const other = { ...device, isSandbox: !device.isSandbox };
    reply = await post(other, payload, env);
    if (reply.status === 200) device.isSandbox = other.isSandbox;
  }
  if (reply.status === 200) return "sent";
  if (reply.status === 410 || reply.reason === "BadDeviceToken") return "gone";
  console.error("Apple refused a notification:", reply.status, reply.reason);
  return "failed";
}
