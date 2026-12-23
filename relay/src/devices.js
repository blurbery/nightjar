import { sha256 } from "./bytes.js";
import { nudge } from "./apple.js";

const mostDevices = 10, mostTries = 4;
/** Gmail reports each change, so clearing out an inbox would be a flood. Between two nudges there is at least this long. */
export const pause = 5_000;

/** Google can deliver its reports out of order, and the device waits for the latest. */
function later(one, other) {
  const number = (text) => (/^\d+$/.test(text ?? "") ? BigInt(text) : -1n);
  return number(other) > number(one) ? other : one;
}

/**
 * The devices that want to hear about one account. All that is kept is the code for the account, where Apple reaches each
 * device, a code only it knows, and for a short time how far Gmail had got. Not the address, a sign-in or anything about
 * an email.
 */
export class Devices {
  constructor(storage, env) {
    this.storage = storage;
    this.env = env;
    this.last = Promise.resolve();
  }

  /** One thing at a time, because each waits partway. */
  inTurn(work) {
    const turn = this.last.then(work);
    this.last = turn.catch(() => {});
    return turn;
  }

  async all() { return (await this.storage.get("devices")) ?? []; }

  /** Adds a device, or changes where to reach it. */
  add(account, secret, token) {
    return this.inTurn(async () => {
      const id = await sha256(secret), devices = await this.all(), known = devices.find((one) => one.id === id);
      if (known?.token === token) return;
      await this.storage.put("account", account);
      await this.storage.put("devices", [...devices.filter((one) => one.id !== id && one.token !== token), { id, token }].slice(-mostDevices));
    });
  }

  remove(secret) {
    return this.inTurn(async () => {
      const id = await sha256(secret);
      await this.keep((await this.all()).filter((one) => one.id !== id));
    });
  }

  /** With nobody left to tell, nothing stays. */
  async keep(devices) {
    if (devices.length) return this.storage.put("devices", devices);
    await this.storage.deleteAlarm();
    await this.storage.deleteAll();
  }

  /** The first change is passed on at once. Any that follow quickly are gathered into one. */
  changed(history) {
    return this.inTurn(async () => {
      if (!(await this.all()).length) return;
      const newest = later(history, await this.storage.get("waiting")), next = ((await this.storage.get("sent")) ?? 0) + pause;
      if (next <= Date.now()) return this.tell(newest);
      // Everyone hears about this one, not only a device that missed the last.
      await this.storage.delete("missed");
      await this.storage.put("waiting", newest);
      const alarm = await this.storage.getAlarm();
      if (!alarm || alarm > next) await this.storage.setAlarm(next);
    });
  }

  alarm() {
    return this.inTurn(async () => {
      const history = await this.storage.get("waiting");
      if (history !== undefined) await this.tell(history, await this.storage.get("missed"));
    });
  }

  /** `only` are the devices that missed it, when it is being tried again. */
  async tell(history, only) {
    for (const key of ["waiting", "missed"]) await this.storage.delete(key);
    await this.storage.put("sent", Date.now());
    const account = await this.storage.get("account"), devices = await this.all(), results = new Map();
    await Promise.all(devices.filter((device) => !only || only.includes(device.id)).map(async (device) => {
      results.set(device.id, await nudge(device, account, history, this.env).catch((error) => (console.error("Apple couldn't be reached:", error.message), "failed")));
    }));
    const left = devices.filter((device) => results.get(device.id) !== "gone"), missed = left.filter((device) => results.get(device.id) === "failed").map((device) => device.id);
    await this.keep(left);
    if (!left.length) return;
    // Trying a few more times is worth it, because the next email could be hours away.
    const tries = ((await this.storage.get("tries")) ?? 0) + 1;
    if (!missed.length || tries > mostTries) {
      await this.storage.delete("tries");
      return this.storage.deleteAlarm();
    }
    await this.storage.put("tries", tries);
    await this.storage.put("waiting", history);
    await this.storage.put("missed", missed);
    await this.storage.setAlarm(Date.now() + 30_000 * tries);
  }
}
