#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

wrangler=(npx --yes wrangler@4.177.0)
export WRANGLER_SEND_METRICS=false
if ! "${wrangler[@]}" whoami --json >/dev/null 2>&1; then
  echo 'Run npx wrangler login in relay/ and then rerun this script.' >&2
  exit 1
fi

if ! output=$("${wrangler[@]}" deploy 2>&1); then
  printf '%s\n' "$output"
  echo 'Not deployed. If it asks for a workers.dev subdomain: open "Workers & Pages" once in the Cloudflare dashboard, choose one, then run this again.' >&2
  exit 1
fi
printf '%s\n' "$output"
if [[ ! $output =~ https://twentynine-relay\.[a-z0-9-]+\.workers\.dev ]]; then
  echo 'Wrangler did not print a workers.dev address for twentynine-relay.' >&2
  exit 1
fi
# The access key: made once, kept outside Git, stored at Cloudflare as a secret. Delete the file and deploy again to lock out all older apps.
key_file="$HOME/.config/twentynine/relay.key"
if [[ ! -s $key_file ]]; then
  mkdir -p "$(dirname "$key_file")"
  (umask 077; openssl rand -hex 32 | tr -d '\n' > "$key_file")
fi
"${wrangler[@]}" secret put APP_KEY < "$key_file" >/dev/null
address="wss://${BASH_REMATCH[0]#https://}"
printf '%s\n' "$address" > address.txt
# Godot's Android preset exports resources. Bundle the address and the key as a script resource (ignored by Git).
(umask 077; printf 'extends RefCounted\nconst ADDRESS := "%s"\nconst KEY := "%s"\n' "$address" "$(<"$key_file")" > ../net/relay_address.gd)
printf 'Relay address %s\n' "$address"
