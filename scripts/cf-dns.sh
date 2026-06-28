#!/usr/bin/env bash
# Manage the `local.eca.dev` NS delegation in the Cloudflare `eca.dev` zone.
#
# Because `local.eca.dev` is delegated to sslip.io (so `<ip>.local.eca.dev`
# resolves to the IP), Cloudflare cannot serve the ACME `_acme-challenge` TXT
# while the delegation is in place. So issuance temporarily removes the NS
# delegation, lets Let's Encrypt validate via Cloudflare, then restores it.
#
# Requires env: CF_API_TOKEN (Zone.DNS:Edit + Zone.Zone:Read on eca.dev),
#               CF_ZONE_ID (the eca.dev zone id). Needs curl + jq.
set -euo pipefail

API="https://api.cloudflare.com/client/v4"
NAME="local.eca.dev"
STATE="${NS_STATE_FILE:-/tmp/eca-ns-backup.json}"
# Fallback if no live backup is available (the known sslip.io delegation).
FALLBACK_NS='[{"content":"ns-do-sg.sslip.io","ttl":300},{"content":"ns-hetzner.sslip.io","ttl":300},{"content":"ns-ovh.sslip.io","ttl":300}]'

cf() {
  curl -fsS -H "Authorization: Bearer ${CF_API_TOKEN}" \
            -H "Content-Type: application/json" "$@"
}

list_ns() {
  cf "${API}/zones/${CF_ZONE_ID}/dns_records?type=NS&name=${NAME}&per_page=100"
}

case "${1:-}" in
  backup-ns)
    list_ns | jq '[.result[] | {content, ttl}]' > "$STATE"
    n=$(jq 'length' "$STATE")
    if [ "$n" -eq 0 ]; then
      echo "No NS records found to back up; storing fallback set."
      printf '%s' "$FALLBACK_NS" > "$STATE"
    fi
    echo "Backed up $(jq 'length' "$STATE") NS record(s):"
    cat "$STATE"
    ;;

  delete-ns)
    ids=$(list_ns | jq -r '.result[].id')
    if [ -z "$ids" ]; then echo "No NS records to delete."; exit 0; fi
    for id in $ids; do
      cf -X DELETE "${API}/zones/${CF_ZONE_ID}/dns_records/${id}" >/dev/null
      echo "Deleted NS record ${id}"
    done
    ;;

  restore-ns)
    [ -f "$STATE" ] || printf '%s' "$FALLBACK_NS" > "$STATE"
    existing=$(list_ns | jq -r '.result[].content')
    jq -c '.[]' "$STATE" | while read -r rec; do
      content=$(echo "$rec" | jq -r '.content')
      ttl=$(echo "$rec" | jq -r '.ttl')
      if echo "$existing" | grep -qx "$content"; then
        echo "NS ${content} already present; skipping"
      else
        cf -X POST "${API}/zones/${CF_ZONE_ID}/dns_records" \
          --data "$(jq -n --arg n "$NAME" --arg c "$content" --argjson t "$ttl" \
                    '{type:"NS",name:$n,content:$c,ttl:$t}')" >/dev/null
        echo "Restored NS ${content}"
      fi
    done
    ;;

  *)
    echo "usage: $0 {backup-ns|delete-ns|restore-ns}" >&2
    exit 1
    ;;
esac
