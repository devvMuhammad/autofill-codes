// Exercise the actual WebSocket server with disposable random credentials.
// The only payloads here are synthetic, never production app data.
const {strict: assert} = require("node:assert");
const {createHash, randomBytes} = require("node:crypto");
const WebSocket = require("ws");
const live = process.argv.includes("--live");
const url = live ? "wss://codes-relay.mamjad.dev/v1" : "wss://127.0.0.1:47921/v1";
const sockets = [];
function keys() {
  const desktop = "desktop1." + randomBytes(32).toString("hex");
  return {desktop, phone:"codes1." + createHash("sha256").update(desktop).digest("hex")};
}
function open(auth, status = 101, headers = {}) {
  const socket = new WebSocket(url, {
    rejectUnauthorized:live, handshakeTimeout:6000,
    headers: {Authorization:"Bearer " + auth, ...headers}
  });
  sockets.push(socket);
  const buffer = [], wait = [];
  const receive = data => wait.length ? wait.shift()(data) : buffer.push(data);
  socket.on("message", data => receive(data));
  socket.on("close", () => receive(null));
  socket.next = () => new Promise(resolve => buffer.length ? resolve(buffer.shift()) : wait.push(resolve));
  return new Promise((resolve,reject) => {
    socket.on("error", reject);
    socket.once("open", () => status === 101 ? resolve(socket) : reject(Error("unexpected admission")));
    socket.once("unexpected-response", (_, res) => {
      res.resume();
      if (res.statusCode === status) resolve(null);
      else reject(Error("unexpected HTTP status " + res.statusCode + ", wanted " + status));
    });
  });
}
async function desktop(pair) {
  const ws = await open(pair.desktop);
  assert.deepEqual(await ws.next(), Buffer.of(0));
  return ws;
}
async function join(desk, pair) {
  const phone = await open(pair.phone, 101, {"X-Role":"desktop"});
  const offer = await desk.next();
  assert.equal(offer.length,9);
  assert.equal(offer[0],1);
  const frame = (kind, body) => Buffer.concat([Buffer.of(kind), offer.subarray(1), body]);
  const challenge = randomBytes(32);
  desk.send(frame(2,challenge));
  assert.deepEqual(await phone.next(),challenge);
  return {phone,frame};
}
// Both endpoints run on this machine. Durations include the public network,
// server routing and transport setup. No code decryption or app UI is timed.
async function benchmark() {
  const a = keys();
  const desk = await desktop(a);
  console.log("Elapsed ms per request: upgrade, challenge after upgrade, send to desktop, copy round trip");
  for (let i=0; i<7; i++) {
    const start = performance.now();
    const [guest, invitation] = await Promise.all([open(a.phone), desk.next()]);
    const upgrade = performance.now();
    assert.equal(invitation[0],1);
    const frame = data => Buffer.concat([Buffer.of(2),invitation.subarray(1), data]);
    desk.send(frame(randomBytes(32)));
    assert.equal((await guest.next()).length,32);
    const challenge = performance.now();
    const fake = Buffer.concat([randomBytes(100),Buffer.of(10)]);
    guest.send(fake);
    assert.deepEqual(await desk.next(),frame(fake));
    const offer = performance.now();
    desk.send(frame(randomBytes(57)));
    assert.equal((await guest.next()).length,57);
    guest.send(fake);
    assert.deepEqual(await desk.next(),frame(fake));
    const digits = performance.now();
    console.log(...[upgrade-start,challenge-upgrade,offer-challenge,digits-offer].map(Math.round));
    guest.close();
    assert.equal((await desk.next())[0],3);
  }
}

async function reuseTest() {
  const keysForRoom = keys();
  const desk = await desktop(keysForRoom);
  const connect = () => open(keysForRoom.phone,101,{"X-Codes-Reuse":"1"});
  const phone = await connect();
  const ids = new Set();
  for (let i=0; i<12; ++i) {
    if (i) phone.send(Buffer.of(0));
    const msg = await desk.next();
    assert.equal(msg[0],1);
    const id = msg.subarray(1);
    assert.ok(!ids.has(id.toString("hex")));
    ids.add(id.toString("hex"));
    const frame = (type,body) => Buffer.concat([Buffer.of(type),id,body]);
    const nonce = randomBytes(32);
    desk.send(frame(2,nonce));
    assert.deepEqual(await phone.next(),nonce);
    const request = Buffer.of(21,10);
    phone.send(request);
    assert.deepEqual(await desk.next(),frame(2,request));
    const final = randomBytes(30);
    desk.send(frame(4,final));
    assert.deepEqual(await phone.next(),final);
    if (i===0) desk.send(frame(2,Buffer.of(42))); // delayed packet for the retired ID
  }
  assert.equal(await phone.next(),null);
  assert.equal((await desk.next())[0],3);
  const tooEarly = await connect();
  assert.equal((await desk.next())[0],1);
  tooEarly.send(Buffer.of(0));
  assert.equal(await tooEarly.next(),null);
  console.log("OK socket reuse, stream isolation, premature open, lifetime cap");
}

async function test() {
  await reuseTest();
  const a = keys(), b = keys();
  await open("bad",401);
  await open(a.desktop,403,{Origin:"https://example.org"});
  await open(keys().phone,503);
  const da = await desktop(a), db = await desktop(b);
  const start = performance.now();
  const first = await join(da,a);
  const elapsed = performance.now() - start;
  const second = await join(db,b);
  for (const [desk, {phone,frame}] of [[db,second],[da,first]]) {
    for (const kind of [2,4]) {
      const body = Buffer.concat([randomBytes(81),Buffer.of(10)]);
      phone.send(body);
      assert.deepEqual(await desk.next(),frame(2,body));
      const response = randomBytes(30);
      desk.send(frame(kind,response));
      assert.deepEqual(await phone.next(),response);
    }
    assert.equal(await phone.next(),null);
    assert.deepEqual(await desk.next(),frame(3,Buffer.alloc(0)));
  }
  const bad = await join(da,a);
  bad.phone.send(Buffer.alloc(257));
  assert.equal(await bad.phone.next(),null);
  assert.deepEqual(await da.next(),bad.frame(3,Buffer.alloc(0)));
  const guests = [];
  for (let i=0; i<4; i++) guests.push(await join(da,a));
  await open(a.phone,429);
  const replacement = await desktop(a);
  assert.equal(await da.next(),null);
  for (const g of guests) assert.equal(await g.phone.next(),null);
  const current = await join(replacement,a);
  replacement.close();
  assert.equal(await current.phone.next(),null);
  await open(a.phone,503);
  console.log("OK", live ? "live" : "local",
    "admission, isolation, two exchanges, limits, handover, cleanup. First synthetic challenge in",
    Math.round(elapsed), "ms");
}
const timeout = setTimeout(() => { console.error("Timeout"); process.exit(1); },45000);
(process.argv.includes("--bench") ? benchmark() : test()).catch(error => { console.error(error.message); process.exitCode = 1; })
  .finally(() => { clearTimeout(timeout); for (const s of sockets) s.terminate(); });
