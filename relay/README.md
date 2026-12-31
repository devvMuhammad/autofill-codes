# Codes Share edge relay

The app uses `wss://codes-relay.mamjad.dev/v1`. Both peers make outbound TLS connections on TCP 443. A campus access point can block direct peer traffic while still allowing both connections. This path requires internet access. LAN, Bluetooth and USB can work independently without a server.

## How a request travels

1. The Mac opens a WebSocket when internet sharing starts. It keeps it open while receiving and sends WebSocket pings to detect a broken connection. The Worker hashes a random desktop credential and routes the socket to the corresponding Durable Object. A reconnect replaces the old connection and closes its guests.
2. The Android app connects when it has an offer, manual share or test. It sends the digest as a routing capability. The Worker accepts it only while that desktop is online. The apps authenticate each other independently of these credentials.
3. The object assigns an eight-byte stream ID. On the Mac socket each binary frame starts with a one-byte operation and the stream ID. The phone socket carries one exchange at a time. The object adds or removes the header while forwarding. It sends one registration byte (`0`) before accepting streams on the Mac.
4. The Mac issues a fresh 32-byte challenge. A newly enrolled phone verifies the Mac's authentication tag before selecting the route. An automatic offer contains a source and random token, plus optional SMS site metadata. When the user requests it on the Mac, the phone checks the encrypted request, token, permissions and deadline before returning the code.
5. A final reply retires the stream. An authenticated Android client can cache one successful socket in memory for up to 45 seconds of inactivity. It sends a one-byte zero to open a new stream on that socket. The Mac always issues a new challenge. No offer or code is sent until the response is verified. The phone drops the idle connection when the pairing is replaced or sharing is turned off. There is no background service or phone keepalive.
6. If a cached socket fails, a new connection starts immediately. If it stalls, a fresh connection starts after 400 ms. Without a cached socket the internet connection starts at the same time as local attempts. Only one route carries the request. Nothing is queued for offline delivery.

| Operation | Direction on desktop socket | Payload |
| --- | --- | --- |
| 1 Open | To desktop | Empty |
| 2 Data | Either | Up to 256 bytes |
| 3 Close | Either | Empty |
| 4 Final | From desktop | Last reply |

The Worker normally runs at the [ingress edge](https://developers.cloudflare.com/workers/configuration/placement/). Cloudflare places a [Durable Object](https://developers.cloudflare.com/durable-objects/reference/data-location/) near its first request when possible. The desktop normally makes that request. The two connections can land at different edge sites. Their room has one location and may stay there after a move. The Worker does not proxy through a VPS.

## Security and operations

- A short-lived setup room accepts only a pairing proof derived from the QR invitation. The QR contains a temporary public key, random proof, expiry, hostname and routing capability. The user must compare both fingerprints and explicitly approve on the Mac. After approval a separate encrypted ticket replaces the setup address. Ordinary internet rooms reject new pairings.
- The routing header contains a random credential or digest. Treat both as sensitive. The apps keep the AES key on the paired devices. The relay can observe addressing, connection timing and frame sizes. It can disrupt delivery. It cannot decrypt application data or approve a new pairing. Hosts and TLS endpoints are compiled into the apps.
- There is no message database, analytics or application logging. Cloudflare handles network traffic and may collect platform metadata. [Hibernatable WebSockets](https://developers.cloudflare.com/durable-objects/best-practices/websockets/) hold routing state. Per-socket attachments contain random IDs, generation, expiry and counters. The only storage alarm bounds idle guest lifetime.
- A room allows one owner and at most four guests. Each exchange allows at most two uplink and three downlink frames. A phone socket supports at most 12 exchanges when the client requests reuse and is limited to 135 seconds overall. The client will not start a new exchange on a socket older than 85 seconds. The apps have tighter deadlines. Edge rate limits are per Cloudflare location, with separate allowances per IP and per room. Shared NATs can hit the IP limit. No accounts or access fees are enforced by this service.
- Keep request logging and tracing off for this endpoint. Never log Authorization headers, room IDs, QR payloads or frames. Use random test rooms for diagnostics. Review [usage and limits](https://developers.cloudflare.com/durable-objects/platform/pricing/) before wider distribution. A Worker deployment can disconnect live sockets, so allow the Mac to reconnect.

## Run and verify

Use a current Node.js release with npm. From this directory, install the locked development dependencies with `npm ci`. Start `npm run dev` and use a separate shell for `npm test`. Local tests accept the self-signed certificate only on loopback. Production clients and live tests use normal certificate verification.

To deploy the Worker, use the Cloudflare account with the domain in `wrangler.toml`, an authenticated Wrangler session, and Workers, Durable Objects and custom-domain permissions. Check for unrelated DNS records before binding a new hostname. The initial SQLite class migration is in the configuration. Preserve it when updating this service.

```sh
npx wrangler deploy --dry-run
npm run deploy
curl --fail --silent --show-error https://codes-relay.mamjad.dev/ping
node test.cjs --live
node test.cjs --live --bench
```

The smoke test checks credentials, offline refusal, two independent rooms, message limits, guest limits, replacement and teardown. The benchmark uses disposable sockets on one machine. It measures a transport path and excludes phone wake-up, SMS processing, UI and key storage. For the actual clients see [build and test](../docs/build.md).

For rollback, inspect `npx wrangler deployments list` and restore the previous compatible version using `npx wrangler rollback <version-id>`. Keep the same Durable Object class and bindings. The original iroh-backed pairings remain independent of this service.
