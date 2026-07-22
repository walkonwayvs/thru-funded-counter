#!/bin/bash
# Thru alphanet — funded-account counter.
# Pages through QueryService/ListAccounts (balance > 0) via grpcurl,
# following page.nextPageToken until it runs out, and counts accounts.
# Handles the RPC timeouts we've seen with retry + backoff.
#
# Requires: grpcurl, jq
# Usage: bash count_funded.sh

set -u

RPC="rpc.alphanet.thru.org:443"
METHOD="thru.services.v1.QueryService/ListAccounts"
FILTER='account.meta.balance > uint(0)'
PAGE_SIZE=1000          # bigger pages = fewer round-trips
MAX_RETRIES=5           # per page, for transient RPC errors
BACKOFF=3               # seconds, grows each retry

# --- preflight ---------------------------------------------------------------
command -v grpcurl >/dev/null || { echo "ERROR: grpcurl not found"; exit 1; }
command -v jq      >/dev/null || { echo "ERROR: jq not found (sudo apt install -y jq)"; exit 1; }

total=0
page_num=0
token=""

echo "Counting funded accounts (balance > 0) on Thru alphanet..."
echo "Endpoint: $RPC"
echo

while true; do
  # Build request body: include pageToken only after the first page.
  if [ -z "$token" ]; then
    body=$(jq -nc --arg f "$FILTER" --argjson ps "$PAGE_SIZE" \
      '{filter:{expression:$f}, page:{pageSize:$ps}}')
  else
    body=$(jq -nc --arg f "$FILTER" --argjson ps "$PAGE_SIZE" --arg t "$token" \
      '{filter:{expression:$f}, page:{pageSize:$ps, pageToken:$t}}')
  fi

  # --- call with retry/backoff ---
  attempt=0
  resp=""
  while [ "$attempt" -lt "$MAX_RETRIES" ]; do
    resp=$(grpcurl -max-time 30 -d "$body" "$RPC" "$METHOD" 2>/tmp/grpcerr)
    if [ $? -eq 0 ] && [ -n "$resp" ]; then
      break
    fi
    attempt=$((attempt+1))
    wait=$((BACKOFF*attempt))
    echo "  page $((page_num+1)): RPC error/timeout (attempt $attempt/$MAX_RETRIES), retrying in ${wait}s..."
    sleep "$wait"
  done

  if [ -z "$resp" ]; then
    echo
    echo "STOPPED: page $((page_num+1)) failed after $MAX_RETRIES retries."
    echo "Last error:"; tail -3 /tmp/grpcerr
    echo "Partial count so far: $total funded accounts across $page_num full pages."
    exit 1
  fi

  # --- count this page ---
  n=$(echo "$resp" | jq '(.accounts // []) | length')
  total=$((total+n))
  page_num=$((page_num+1))
  token=$(echo "$resp" | jq -r '.page.nextPageToken // ""')

  echo "  page $page_num: +$n  (running total: $total)"

  # Stop when a page returns fewer than a full batch or no next token.
  if [ -z "$token" ] || [ "$token" = "null" ] || [ "$n" -lt "$PAGE_SIZE" ]; then
    break
  fi
done

echo
echo "=============================================="
echo " Funded accounts (balance > 0): $total"
echo " Pages fetched: $page_num"
echo "=============================================="
