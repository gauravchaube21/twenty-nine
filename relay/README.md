# Twenty-Nine relay

A Worker on `workers.dev` forwards encrypted WebSocket frames through one SQLite Durable Object per Internet table. The phones run the game. The Worker has no custom routes and its observability is disabled. See [the network protocol](../docs/NET.md) for what the relay can see, room limits and free-plan usage.

## Local development

With Node.js 24 and npm, run the following in `relay/`. Wrangler binds only to loopback and uses local Durable Objects.

```sh
npm ci
npm run check
echo "TABLE_KEY=$(openssl rand -hex 16)" > .dev.vars
npx wrangler dev --local --ip 127.0.0.1 --port 8789
```

From the project root, run the headless simulation.

```sh
godot --headless --path . --script tools/net_sim.gd -- --relay ws://127.0.0.1:8789 --relay-key "$(cut -d= -f2 relay/.dev.vars)"
```

## Owner deployment

Use the owner's Cloudflare Workers Free account with a `workers.dev` subdomain. In `relay/`, run `npx wrangler login` once, then `./deploy.sh`. The script checks the login, deploys with the pinned Wrangler release and prints the TLS address. It saves the address in `relay/address.txt` and copies it into an Android export resource at `net/relay_address.gd`. Rebuild the Android app to include the address.

The script also creates the table key `~/.config/twentynine/table.key`, stores it at Cloudflare as the secret `TABLE_KEY` and prints it. Enter it once in the app: Play with friends, Table key. Only phones with this key can open tables over the internet; joining needs only the code of a table. If the key gets out, delete that file, run `./deploy.sh` again and enter the new key. Run `npx wrangler logout` when you are done.

## Removal

From `relay/` on the same account, run `npx wrangler delete --name twentynine-relay`. Confirm the Worker and its table data can be deleted. Remove the generated `relay/address.txt` and `net/relay_address.gd` and rebuild the Android app to disable Internet play.
