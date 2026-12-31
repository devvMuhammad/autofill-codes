// One hibernatable WebSocket for the desktop. Phone sockets are short-lived.
// A room has no message history, inbox, or address directory.
const OPEN = 1, DATA = 2, CLOSE = 3, FINAL = 4;
const MAX_GUESTS = 4, LIFETIME = 135000;
const empty = status => new Response(null, {status, headers: {"Cache-Control":"no-store"}});
const hex = bytes => Array.from(bytes, b => b.toString(16).padStart(2, "0")).join("");
const fromHex = str => Uint8Array.from(str.match(/../g), x => parseInt(x, 16));

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.protocol !== "https:" || url.search || request.method !== "GET") return empty(404);
    if (url.pathname === "/ping") return empty(200);
    if (url.pathname !== "/v1") return empty(404);
    if (request.headers.has("Origin")) return empty(403);
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return empty(426);
    const auth = request.headers.get("Authorization") ?? "";
    if (!/^Bearer (desktop1|codes1)\.[0-9a-f]{64}$/.test(auth)) return empty(401);
    const ip = request.headers.get("CF-Connecting-IP") ?? "unknown";
    if (!(await env.UPGRADES.limit({key:ip})).success) return empty(429);

    // Only the desktop has the random 256-bit owner credential. The phone
    // has its digest, an independent capability from the AES pairing key.
    const desktop = auth.startsWith("Bearer desktop1.");
    const room = desktop
      ? hex(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(auth.slice(7)))))
      : auth.slice("Bearer codes1.".length);
    if (!(await env.PER_ROOM.limit({key:room})).success) return empty(429);

    // Strip every client header before forwarding. In particular a guest
    // cannot set its role or send either credential to the Durable Object.
    const role = desktop ? "desktop" : request.headers.get("X-Codes-Reuse") === "1" ? "reuse" : "phone";
    return env.ROOMS.getByName(room).fetch("https://room/" + role,
      {headers: {Upgrade:"websocket"}});
  }
};

function packet(kind, id, body = new Uint8Array()) {
  const result = new Uint8Array(9 + body.byteLength);
  result[0] = kind;
  result.set(fromHex(id), 1);
  result.set(body, 9);
  return result;
}

function end(ws, code = 1000) {
  if (ws && (ws.readyState === 1 || ws.readyState === 2)) {
    try { ws.close(code, ""); } catch { /* already disconnected */ }
  }
}

export class Desktop {
  constructor(ctx) { this.ctx = ctx; }

  live(tag) {
    return this.ctx.getWebSockets(tag).filter(ws => ws.readyState === 1);
  }

  disconnectPhones() {
    for (const ws of this.live("phone")) end(ws, 1001);
  }

  async fetch(request) {
    const [client, socket] = Object.values(new WebSocketPair());
    const owner = this.live("desktop")[0];
    const role = new URL(request.url).pathname;
    if (role === "/desktop") {
      // A reconnect supersedes sockets from the old network, even if the
      // previous TCP connection has yet to notice the laptop changed Wi-Fi.
      end(owner, 1001);
      this.disconnectPhones();
      this.ctx.acceptWebSocket(socket, ["desktop"]);
      socket.serializeAttachment({desktop:true, generation:crypto.randomUUID()});
      socket.send(new Uint8Array([0])); // registration acknowledged
    } else {
      if (!owner) return empty(503);
      const guests = this.live("phone");
      if (guests.length >= MAX_GUESTS) return empty(429);
      const id = hex(crypto.getRandomValues(new Uint8Array(8)));
      const expires = Date.now() + LIFETIME;
      this.ctx.acceptWebSocket(socket, ["phone"]);
      socket.serializeAttachment({id, expires, up:0, down:0, generation:owner.deserializeAttachment().generation,
        remaining:role === "/reuse" ? 11 : 0, idle:false});
      owner.send(packet(OPEN, id));
      // Only a deadline is written. One alarm bounds even silent sockets
      // across hibernation. Never store frames or identity credentials.
      if (!guests.length) await this.ctx.storage.setAlarm(expires);
    }
    return new Response(null, {status:101, webSocket:client});
  }

  async alarm() {
    let next = Infinity;
    for (const ws of this.live("phone")) {
      const {expires} = ws.deserializeAttachment();
      if (expires <= Date.now()) end(ws, 1001);
      else next = Math.min(next, expires);
    }
    if (Number.isFinite(next)) await this.ctx.storage.setAlarm(next);
  }

  webSocketMessage(ws, message) {
    if (ws.readyState !== 1) return;
    if (typeof message === "string" || message.byteLength > 265) return end(ws, 1008);
    const bytes = new Uint8Array(message);
    const meta = ws.deserializeAttachment();
    if (meta.desktop) {
      if (bytes.length < 9) return end(ws, 1008);
      const id = hex(bytes.subarray(1,9));
      const guest = this.live("phone").find(ws => {
        const state = ws.deserializeAttachment();
        return state.id === id && !state.idle;
      });
      if (!guest) return; // phone cancelled while response was in flight
      const state = guest.deserializeAttachment();
      if (meta.generation !== state.generation) return;
      const kind = bytes[0], body = bytes.subarray(9);
      if (kind === CLOSE || Date.now() >= state.expires) return end(guest);
      // A desktop starts each exchange with exactly one fresh challenge.
      if ((kind !== DATA && kind !== FINAL) || !body.length || state.down >= 3 ||
          (state.down === 0 && (body.length !== 32 || kind !== DATA)) ||
          state.down > state.up) return end(guest, 1008);
      state.down++;
      state.idle = kind === FINAL && state.remaining > 0;
      guest.serializeAttachment(state);
      guest.send(body);
      if (kind === FINAL && !state.idle) end(guest);
    } else {
      const owner = this.live("desktop")[0];
      if (!owner || owner.deserializeAttachment().generation !== meta.generation || Date.now() >= meta.expires) return end(ws, 1001);
      // Reusing a socket never reuses a stream ID, challenge or message.
      // No new opening is possible until the desktop finished the prior one.
      if (meta.idle) {
        if (bytes.length !== 1 || bytes[0] !== 0 || !meta.remaining) return end(ws, 1008);
        const id = hex(crypto.getRandomValues(new Uint8Array(8)));
        ws.serializeAttachment({...meta, id, idle:false, up:0, down:0, remaining:meta.remaining-1});
        owner.send(packet(OPEN, id));
        return;
      }
      if (!bytes.length || bytes.length > 256 || bytes.at(-1) !== 10 ||
          meta.up >= 2 || meta.up >= meta.down) return end(ws, 1008);
      meta.up++;
      ws.serializeAttachment(meta);
      owner.send(packet(DATA, meta.id, bytes));
    }
  }

  webSocketClose(ws) {
    const meta = ws.deserializeAttachment();
    end(ws);
    const owner = this.live("desktop")[0];
    if (meta.desktop) {
      if (!owner) this.disconnectPhones();
    } else if (!meta.idle && owner && owner.deserializeAttachment().generation === meta.generation) {
      owner.send(packet(CLOSE, meta.id));
    }
  }

  webSocketError(ws) { this.webSocketClose(ws); }
}
