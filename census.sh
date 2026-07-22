#!/bin/bash
# Thru alphanet — funded-account census (resumable).
#
# Counts funded accounts (balance > 0) by paging through
# QueryService/ListAccounts via grpcurl. Saves progress to a checkpoint
# after every page, so an interrupted run resumes exactly where it stopped
# WITHOUT double-counting. On completion (no next-page token) it writes a
# timestamped result file with the final count and run metadata.
#
# Requires: grpcurl, jq
# Usage:
#   bash census.sh            # start or resume
#   bash census.sh --fresh    # ignore any checkpoint and start over
#
# Files written:
#   census_checkpoint.json    # progress; deleted on clean completion
#   census_result_<UTC>.json  # final snapshot, one per completed run

set -u

RPC="rpc.alphanet.thru.org:443"
METHOD="thru.services.v1.QueryService/ListAccounts"
FILTER='account.meta.balance > uint(0)'
PAGE_SIZE=1000
MAX_RETRIES=5
BACKOFF=3
CKPT="census_checkpoint.json"

command -v grpcurl >/dev/null || { echo "ERROR: grpcurl not found"; exit 1; }
command -v jq      >/dev/null || { echo "ERROR: jq not found (sudo apt install -y jq)"; exit 1; }

# --- resume or start ---------------------------------------------------------
total=0; page_num=0; token=""; retries_total=0; errors_total=0
started_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

if [ "${1:-}" = "--fresh" ]; then
  rm -f "$CKPT"
  echo "Starting fresh (checkpoint ignored)."
elif [ -f "$CKPT" ]; then
  # Resume: the checkpoint holds the token for the NEXT page not yet counted,
  # plus totals for all pages already counted. We never re-count a saved page.
  total=$(jq -r '.total'          "$CKPT")
  page_num=$(jq -r '.page_num'    "$CKPT")
  token=$(jq -r '.next_token'     "$CKPT")
  retries_total=$(jq -r '.retries_total // 0' "$CKPT")
  errors_total=$(jq -r '.errors_total // 0'   "$CKPT")
  started_at=$(jq -r '.started_at // empty'   "$CKPT")
  [ -z "$started_at" ] && started_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Resuming from checkpoint: $total counted across $page_num pages; next token present."
  if [ -z "$token" ] || [ "$token" = "null" ]; then
    echo "Checkpoint has no next token — previous run already reached the end."
    echo "Run with --fresh to recount."
    exit 0
  fi
else
  echo "No checkpoint found — starting a new census."
fi

echo "Endpoint: $RPC"; echo

# --- main loop ---------------------------------------------------------------
while true; do
  if [ -z "$token" ] || [ "$token" = "null" ]; then
    body=$(jq -nc --arg f "$FILTER" --argjson ps "$PAGE_SIZE" \
      '{filter:{expression:$f}, page:{pageSize:$ps}}')
  else
    body=$(jq -nc --arg f "$FILTER" --argjson ps "$PAGE_SIZE" --arg t "$token" \
      '{filter:{expression:$f}, page:{pageSize:$ps, pageToken:$t}}')
  fi

  attempt=0; resp=""
  while [ "$attempt" -lt "$MAX_RETRIES" ]; do
    resp=$(grpcurl -max-time 30 -d "$body" "$RPC" "$METHOD" 2>/tmp/grpcerr)
    if [ $? -eq 0 ] && [ -n "$resp" ]; then break; fi
    attempt=$((attempt+1)); retries_total=$((retries_total+1)); errors_total=$((errors_total+1))
    wait=$((BACKOFF*attempt))
    echo "  page $((page_num+1)): error/timeout (attempt $attempt/$MAX_RETRIES), retry in ${wait}s..."
    sleep "$wait"
  done

  # Failed the whole page: checkpoint is already at the last good page, so exit
  # cleanly and the next run resumes here. No progress lost, nothing double-counted.
  if [ -z "$resp" ]; then
    echo
    echo "PAUSED: page $((page_num+1)) failed after $MAX_RETRIES retries."
    echo "Progress saved. Re-run 'bash census.sh' to resume from here."
    tail -3 /tmp/grpcerr
    exit 1
  fi

  n=$(echo "$resp" | jq '(.accounts // []) | length')
  next=$(echo "$resp" | jq -r '.page.nextPageToken // ""')
  total=$((total+n)); page_num=$((page_num+1)); token="$next"

  # Atomic checkpoint write (temp file + mv) so a kill mid-write can't corrupt it.
  jq -nc \
    --argjson total "$total" --argjson page_num "$page_num" \
    --arg next_token "$token" --argjson retries_total "$retries_total" \
    --argjson errors_total "$errors_total" --arg started_at "$started_at" \
    '{total:$total, page_num:$page_num, next_token:$next_token,
      retries_total:$retries_total, errors_total:$errors_total, started_at:$started_at}' \
    > "${CKPT}.tmp" && mv "${CKPT}.tmp" "$CKPT"

  echo "  page $page_num: +$n  (total: $total)"

  # Completion: the node returned no next-page token → census is exhaustive.
  if [ -z "$token" ] || [ "$token" = "null" ]; then
    finished_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    result="census_result_$(date -u +%Y%m%dT%H%M%SZ).json"
    jq -nc \
      --argjson funded "$total" --argjson pages "$page_num" \
      --argjson retries "$retries_total" --argjson errors "$errors_total" \
      --arg endpoint "$RPC" --arg filter "$FILTER" \
      --arg started "$started_at" --arg finished "$finished_at" \
      '{network:"thru-alphanet", endpoint:$endpoint, filter:$filter,
        funded_accounts:$funded, pages_fetched:$pages,
        retries:$retries, errors:$errors,
        pagination_complete:true, no_next_page_token:true,
        started_at:$started, finished_at:$finished}' \
      > "$result"
    rm -f "$CKPT"
    echo
    echo "=============================================="
    echo " CENSUS COMPLETE — pagination ended (no next token)"
    echo " Funded accounts (balance > 0): $total"
    echo " Pages: $page_num   Retries: $retries_total"
    echo " Result written: $result"
    echo "=============================================="
    exit 0
  fi
done
