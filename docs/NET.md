# Multiplayer session protocol

The Android app supports two transports. Nearby connects directly over private IPv4. Internet connects over TLS to the owner's relay on `workers.dev`. `Net.available()` also enables nearby play in debug runs with `--net-test`.

## Nearby controller interface

- Host with `TransportTCP.listen(private_ipv4, port)` or create an in-process transport, then pass it to `SessionHost.new(transport)`. The host's own `SessionGuest` joins through `host.owner_link()`. Other guests use `connect_code(code, name, seat)`, or `join(link, name, seat)` with a connected transport. Seat `-1` picks the first unassigned seat. Save the guest's `token` after joining and use `resume(link, token)` or pass it to `connect_code` to return.
- Poll the host and guest once per frame. When the app reports a return from the background, call `host.application_resumed()` before the next host poll. Read `guest.view` for current seat, hand and public play, and `guest.legal` for actions. `guest.turn_ms` is the authoritative remaining time at the last update. Signals are `lobby_changed(lobby)`, `events(list)`, `your_turn(legal)`, `peer_changed(players)`, `host_changed(name)` and `error(reason)`. Rejoin starts from the current view without replaying missed animations. An empty `your_turn` clears the controls.
- Guests can `choose_seat(seat)` before starting. The owner can `swap(a, b)`, `configure(name, bot, seconds, rules)` and `start()` with two to four connected humans. Seats 0/2 and 1/3 are partners. Empty seats use bots. An unassigned bot seat can be claimed during play.
- The turn timer defaults to 45 seconds and accepts 5 to 180 seconds. A timeout gives the bot one action. A departed player reserves their seat for 20 seconds before a bot takes over, and the turn clock pauses if play reaches that seat during grace. Tokens reclaim assigned match seats even after takeover. Vacated lobby seats become available again after grace. An open socket with no heartbeat times out after ten seconds. For a silent connection, the 20 seconds count from its last contact.
- `Net.local_networks()` returns dictionaries with `name`, `address` and `kind` (`hotspot`, `wifi` or `ethernet`) in preference order. It selects known LAN interfaces and excludes cellular and VPN or tunnel interfaces even when their addresses are private. TCP listeners bind to the selected address. Outgoing sockets use a source address from the same list.
- With TCP, call `host.advertise(broadcast)` and poll a `TransportDiscovery` scanner started with `scan(broadcast)`. `subnet_broadcast(address)` gives the /24 default. For another prefix, supply the directed broadcast, local address and prefix to `scan(broadcast, address, prefix)`. The host sends lobby name and TCP port each second to both the directed and limited broadcasts on UDP port 29290. The scanner binds all IPv4 addresses for UDP and filters by the sender's subnet.
- When TCP port 29290 is available on the host's address, the scanner can also find the lobby using a `who` query. The scanner probes its own /24 every five seconds, with up to 32 connections in flight. Both methods share one entry per address and game port. The existing `found(name, address, port)` signal fires when the entry appears. `lobby_found(lobby)` includes changing `people` and `open_seats` counts, which are `-1` until learned via TCP. Read current entries from `scanner.lobbies`. `lost(address, port)` fires when an entry expires. Discovery ends when the match starts. `Net.join_code(address, port)` produces the 10-character manual code for direct private TCP.

## Wire messages

TCP frames are a four-byte little-endian payload length and one UTF-8 JSON object, capped at 32 KiB. The server limits inbound messages to 32 per second per connection, with a five-second handshake timeout. The local transport uses the same JSON messages.

| Direction | Messages |
| --- | --- |
| Guest to host | `hello(version, name, seat)` or `hello(version, token)` (optionally with `session, min_epoch` for returns), `seat(seat)`, `swap(a, b)`, `configure(name, bot, seconds, rules)`, `start`, `act(revision, action)`, `pong`, `leave`, `handoff`, `handoff_ready(offer, port)`, `standby_ready(port)` |
| Host to guest | `welcome(token, session, epoch)`, `state(revision, lobby, view, legal, events, turn_ms, standby, authority)`, `ping`, `refused(reason)`, `error(reason)`, `handoff_offer(offer)`, `handoff_cancel(offer)`, `redirect(address, port, epoch)`, `session_moved(authority)` |
| Old host to incoming authority | `standby(seat, save)`, `promote(offer, epoch)` |
| Match recovery before the game handshake | `session_query(session, authority?)` → `session_status(authority)` from a host or `session_hint(authority)` from a guest |
| TCP discovery before the game handshake | `who` → `lobby(name, people, open_seats, port)` |

Protocol version is 4 (1.4: the rules may carry `single_points`, 3 or 6). Authority metadata contains the session, epoch, accepted action count, host seat and listener endpoint. Actions use the engine's dictionaries and the latest revision. Opponents' deal packets carry seat, round and count. The receiving seat's own packet also contains its cards. State carries that seat's view and legal actions.

## Saving and host change

`SessionHost.to_dict()` is a private authority save with the full engine state, bot RNG, settings, token hashes, remaining timers, session epoch, accepted action count and known peer endpoints. Restore a trusted authority save with `SessionHost.from_dict(save, new_transport)`. Players reconnect with their existing tokens.

For a planned departure, the owner calls `guest.handoff()`. The standby receives `handoff_offered`, or the next connected seat in play order receives it if there is no standby. The successor opens a new private TCP listener and calls `accept_handoff(listener)`. The host sends the final standby save and stops advancing before releasing the next epoch. The successor emits `promoted(host)` and rejoins locally. Other guests receive `redirected(address, port)` and reconnect with their tokens. Keep polling the retired host until `transport.drained()`. In-process handoff supplies an empty address and zero port, and the caller attaches guests to the new local transport.

During a match each guest prepares a listener on its LAN address and reports it with `standby_ready`. The next connected seat in play order with a listener is the standby. The host gives everyone that endpoint and sends the standby a fresh save after each accepted action. After ten seconds of host silence the standby emits `promoted(host)` and starts the next epoch from the latest save it received. Keep polling the promoted host and the same guest. Other guests automatically resume with their tokens. The old host's seat gets 20 seconds of grace before a bot takes over, and the old owner can still reclaim it as a guest. On a cold restart, a controller that retained the old token and public `recovery_endpoint()` can call `recover(token, endpoint)`.

A host that keeps polling with gaps of at most five seconds keeps playing when the standby disappears. It picks the next connected seat with a listener immediately, or continues without a standby. The departed seat gets the usual grace period and then a bot. When the host loses or replaces its standby, it raises the epoch by two so a promotion from the superseded snapshot cannot outrank it.

If the host resumes after a poll gap longer than five seconds or an app resume report, it checks the last standby and other known guest endpoints before taking another turn. It follows a confirmed successor or continues after waiting at most three seconds. Guests report the host they currently know, and the returning host checks that endpoint directly.

Hosts keep checking peer endpoints during play. If a network split creates two sessions of the same match, the higher epoch wins. At equal epochs, more accepted actions wins, followed by the lower host seat. The losing host stops advancing and its owner and connected players automatically rejoin the winner with their tokens. Moves made on the losing side are lost.

The standby keeps the full save in memory. The app keeps it out of the interface and logs. A modified standby app can inspect everyone's hands, the hidden trump or seventh card, the stock, the RNG state and the return-token hashes throughout play. The ordinary player messages remain filtered. Private TCP traffic is plaintext. Anyone who can observe the LAN traffic can read snapshots, hands and return tokens in transit.

## Headless simulation

Run `godot --headless --path . --script tools/net_sim.gd -- --net-test`. Add `--address IP --broadcast IP` to select the interface and `--require-broadcast` to require directed broadcast delivery in the test. The simulation also checks limited broadcast, TCP discovery with UDP disabled on the host, deduplication using a private unicast UDP beacon, planned handoff, sudden host and silent standby loss with two to four people, resume with and without a successor, and split recovery including both equal-epoch tie breakers. The silent standby checks bound a running host’s wait by the grace period plus one turn.

## Internet controller interface

- Check `Net.relay_address()` before offering Internet play. An empty address disables it. The Android app reads `res://relay/address.txt` in the project or the packaged `net/relay_address.gd` generated by the owner deployment script. Debug runs can use `--relay ws://127.0.0.1:PORT` to select a loopback Worker.
- Open a table with `TransportRelay.new().listen()`, pass that transport to `SessionHost.new()` and join the owner's guest through `host.owner_link()`. Share `transport.invitation`, which is formatted as four groups of four characters. Poll the host and guest as for Nearby. A guest can call `connect_code(code, name, seat, token)` or `connect_relay(code, name, seat, token)`.
- Relay endpoints use `{kind: "relay", room}`. LAN endpoints use `{kind: "lan", address, port}`. `recovery_endpoint()` adds the session ID and epoch. Save the invitation separately with the return token if the player needs to recover after restarting the app. Call `recover(token, endpoint, -1, code)` for that case. Existing Nearby callers can continue using `recover(token, endpoint)`, legacy address and port dictionaries and `redirected(address, port)`. For Internet play, `redirected_endpoint(endpoint)` reports a move the guest is already following.
- A disconnected phone retries with waits that grow from 0.5 to 4 seconds. It rejoins with the same token while the seat is in grace or after the bot takes over. The host chooses the standby in play order and sends its save over that player's private channel. On planned handoff or host loss the standby opens its own relay socket, takes the next epoch and emits `promoted(host)`. Keep polling the replacement host and its owner guest. Keep polling the outgoing host until its transport drains so it can deliver redirects. A returning old host follows the newer authority and can reclaim its former seat.

## Relay and invitation security

The 16-character invitation represents 80 bits. The phone generates an RSA-2048 signing key and a random salt when it opens a table. The invitation is the first 80 bits of a SHA-256 digest binding the public key and salt. Separately labelled HMAC-SHA256 derivations produce the room ID and the encryption keys for the bootstrap channel. A guest verifies the root key against the invitation. The authority signs the room, socket IDs, authority state, guest's fresh challenge and the encrypted seed in its reply. Godot Crypto encrypts that freshly generated seed with the guest's RSA public key. An invited player who knows the code can read bootstrap exchanges but needs the corresponding private key to open a seed.

Session messages use AES-256-CBC with a fresh random IV, PKCS#7 padding and encrypt-then-HMAC-SHA256. Independent keys are derived for encryption and authentication for each pair and ordered direction. The tag covers the room, sender, recipient, counter, IV and ciphertext. Phones compare tags in constant time before decrypting and enforce consecutive counters on the ordered game channel. A new authenticated connection receives a new seed and starts its own counters.

The standby's private channel carries the save and a signed succession grant for its own public key. A grant binds the room, session, issuer socket, target key, seat and starting epoch. Phones check the grant chain back to the invitation key and use relay presence to check whether the issuer has left. The previous host sends a planned redirect before retiring its socket. A grant chain can carry up to 24 host changes in one room.

The relay operator can see the room ID, source IP addresses, socket IDs, create and join requests, recipients, connection and message times, and frame sizes. The relay forwards ciphertext and does not store messages or log addresses or content. The Durable Object stores room timestamps and a peer ID counter. Its WebSocket attachments retain each socket's ID, rate window and most recent accepted message time across hibernation. The relay controls delivery and presence, so its operator can delay or discard traffic and falsely report departures. The signing key and authenticated game payloads are held on the phones.

A dishonest invitee can share the code, fill seats or sockets, send invalid requests from their own connection, or disrupt play. The ordinary guest cannot sign as the host or read another player's game channel. The designated standby can inspect the complete save, including all hands, hidden trump or seventh card, the stock, RNG state and return-token hashes. Once the issuer leaves the relay, a dishonest standby with a valid grant can claim authority and alter the game or stop serving. The host already has the same access to the game. Keep invitations within the group you intend to play with.

Opening a table needs the owner's table key (`Authorization: Bearer`, compared with a Cloudflare secret); without a configured key nobody can open one. The key is entered in the app's settings and is not part of the app. Joining needs no key: the room ID can only be derived from the invitation. The Worker accepts only the versioned WebSocket route and header, a 32-character lowercase hex room ID and explicit create or join. Unknown rooms get a generic refusal. Each room allows six sockets and 32 KiB per forwarded frame, with up to 160 incoming binary frames per socket per second (a host with three guests exceeds 32). Rooms expire after ten minutes without application messages or six hours from creation. Keepalives use a single auto-replied ping per phone every 5 seconds. The relay closes a silent socket after 14 seconds and reports departures to the other phones.

## Free-plan capacity

A headless match run against a loopback protocol fixture produced these counts. The rows include the reconnection and handoff scenarios exercised during each match. The four-player row also includes capacity and frame rejection checks. The Worker was checked separately in workerd.

| Players | Incoming binary frames | Upgrade attempts | Auto-replied pings | Estimated Durable Object requests before alarms |
| --- | ---: | ---: | ---: | ---: |
| 2 | 509 | 6 | 3 | 32 |
| 3 | 1,088 | 6 | 6 | 61 |
| 4 | 665 | 9 | 7 | 43 |

Workers Free allows 100,000 HTTP requests per day. Durable Objects Free separately allows 100,000 billed requests per day. Each upgrade counts once, incoming WebSocket messages count 20 to 1, and outgoing messages and auto-replied pings are free. Alarms also count. The table gives a request ceiling of about 1,600–3,100 matches a day before alarms. [Workers limits](https://developers.cloudflare.com/workers/platform/limits/), [Durable Objects pricing](https://developers.cloudflare.com/durable-objects/platform/pricing/)

For a 30-minute game, budgeting about 850 alarms and associated storage operations per room covers six staggered keepalive schedules, reconnects and cleanup. At the highest request count in the table, budget about 110 matches a day for an otherwise idle Free account. Shorter games or fewer alarm wakeups raise that estimate. CPU time, storage and other account traffic also share the Free-plan budget.
