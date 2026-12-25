# Twenty-Nine relay

A Worker on `workers.dev` forwards encrypted WebSocket frames through one SQLite Durable Object per Internet table. The phones run the game. The Worker has no custom routes and its observability is disabled. See [the network protocol](../docs/NET.md) for what the relay can see, room limits and free-plan usage.

## Local development

With Node.js 24 and npm, run the following in `relay/`. Wrangler binds only to loopback and uses local Durable Objects.

```sh
npm ci
npm run check
echo "APP_KEY=$(openssl rand -hex 32)" > .dev.vars
npx wrangler dev --local --ip 127.0.0.1 --port 8789
```

From the project root, run the headless simulation.

```sh
godot --headless --path . --script tools/net_sim.gd -- --relay ws://127.0.0.1:8789 --relay-key "$(cut -d= -f2 relay/.dev.vars)"
```

## Owner deployment

Use the owner's Cloudflare Workers Free account with a `workers.dev` subdomain. In `relay/`, run `npx wrangler login` once, then `./deploy.sh`. The script checks the login, deploys with the pinned Wrangler release and prints the TLS address. It saves the address in `relay/address.txt` and copies it into an Android export resource at `net/relay_address.gd`. Rebuild the Android app to include the address.

The script also creates the access key `~/.config/twentynine/relay.key` and stores it at Cloudflare as the secret `APP_KEY`. Only apps built with this key can use the relay. If the key gets out, delete that file, run `./deploy.sh` again and rebuild the app: older apps can then no longer play over the internet. Run `npx wrangler logout` when you are done.

## Removal

From `relay/` on the same account, run `npx wrangler delete --name twentynine-relay`. Confirm the Worker and its table data can be deleted. Remove the generated `relay/address.txt` and `net/relay_address.gd` and rebuild the Android app to disable Internet play.
