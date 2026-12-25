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
# The table key: made once, kept outside Git, stored at Cloudflare as a secret. It is needed to open a table, never to join one, and is not in the app.
key_file="$HOME/.config/twentynine/table.key"
if [[ ! -s $key_file ]]; then
  mkdir -p "$(dirname "$key_file")"
  (umask 077; set +o pipefail; LC_ALL=C tr -dc 'A-HJ-NP-Z2-9' < /dev/urandom | head -c 24 > "$key_file")
fi
"${wrangler[@]}" secret put TABLE_KEY < "$key_file" >/dev/null
address="wss://${BASH_REMATCH[0]#https://}"
printf '%s\n' "$address" > address.txt
# Godot's Android preset exports resources. Bundle the address as a script resource. The key never goes into the app.
printf 'extends RefCounted\nconst ADDRESS := "%s"\n' "$address" > ../net/relay_address.gd
printf 'Relay address %s\n' "$address"
printf '\nYour table key (enter it once in the app, keep it private):\n\n    %s\n\n' "$(sed 's/..../& /g' "$key_file")"
