// Gmail tells this that something changed in an account, and this wakes the devices that want to know. The device then asks
// Gmail what it was. Nothing here can see an email or who it is from.
import { DurableObject } from "cloudflare:workers";
import { Devices } from "./devices.js";
import { handle } from "./routes.js";

/** One for each account, named by the code that stands for it. */
export class Account extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.devices = new Devices(ctx.storage, env);
  }
  add(account, secret, token) { return this.devices.add(account, secret, token); }
  remove(secret) { return this.devices.remove(secret); }
  changed(history) { return this.devices.changed(history); }
  alarm() { return this.devices.alarm(); }
}

export default { fetch: (request, env) => handle(request, env, (id) => env.ACCOUNTS.get(env.ACCOUNTS.idFromName(id))) };
