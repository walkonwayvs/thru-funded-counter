#!/bin/bash
# Interruption/resume test for census.sh.
# Stubs grpcurl with a fake node that serves a fixed set of pages, then:
#   A) runs a full census and records the total
#   B) runs a census that is interrupted partway, then resumed
# and asserts both produce the SAME total with no double-counting.
#
# Requires: jq. Does NOT touch the network.

set -u
cd "$(dirname "$0")"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# --- fake node: 5 pages, 1000/1000/1000/1000/500 = 4500 total -----------------
# A stub "grpcurl" reads the requested pageToken and returns the matching page.
# Tokens are simple page indices; final page returns no nextPageToken.
mkdir -p "$WORK/bin"
cat > "$WORK/bin/grpcurl" << 'STUB'
#!/bin/bash
# Parse the -d '{...}' JSON body to find pageToken (absent => page 1).
body=""; while [ $# -gt 0 ]; do [ "$1" = "-d" ] && { body="$2"; shift; }; shift; done
tok=$(echo "$body" | jq -r '.page.pageToken // ""')
case "$tok" in
  "")  cnt=1000; nxt="p2" ;;
  p2)  cnt=1000; nxt="p3" ;;
  p3)  cnt=1000; nxt="p4" ;;
  p4)  cnt=1000; nxt="p5" ;;
  p5)  cnt=500;  nxt=""   ;;   # last page: no next token
  *)   cnt=0;    nxt=""   ;;
esac
# Emit a response shaped like the real one: N accounts + optional nextPageToken.
accts=$(jq -nc --argjson c "$cnt" '[range(0;$c) | {address:{value:"x"}, meta:{balance:"1"}}]')
if [ -n "$nxt" ]; then
  jq -nc --argjson a "$accts" --arg t "$nxt" '{accounts:$a, page:{nextPageToken:$t}}'
else
  jq -nc --argjson a "$accts" '{accounts:$a, page:{}}'
fi
STUB
chmod +x "$WORK/bin/grpcurl"

export PATH="$WORK/bin:$HOME/bin:$PATH"

# Point census at a scratch dir so checkpoint/result files land in $WORK.
cp census.sh "$WORK/census.sh"
cd "$WORK"

EXPECTED=4500

echo "=== A) full run ==="
out=$(bash census.sh --fresh 2>&1)
echo "$out" | grep -E "page [0-9]+:|COMPLETE|Funded"
full=$(echo "$out" | sed -n 's/.*Funded accounts (balance > 0): //p')
echo "full-run total: $full"
echo

echo "=== B) interrupted run, then resume ==="
# Interrupt: run census but kill it after it has written a checkpoint for ~2 pages.
# We simulate interruption by capping the fake node to fail after page 3 once.
rm -f census_checkpoint.json census_result_*.json
# First leg: temporarily make page p4 "fail" so the run pauses mid-way.
cat > "$WORK/bin/grpcurl" << 'STUB2'
#!/bin/bash
body=""; while [ $# -gt 0 ]; do [ "$1" = "-d" ] && { body="$2"; shift; }; shift; done
tok=$(echo "$body" | jq -r '.page.pageToken // ""')
case "$tok" in
  "")  cnt=1000; nxt="p2" ;;
  p2)  cnt=1000; nxt="p3" ;;
  p3)  cnt=1000; nxt="p4" ;;
  p4)  exit 1 ;;                # simulate hard RPC failure at page 4
  *)   cnt=0;    nxt=""   ;;
esac
accts=$(jq -nc --argjson c "$cnt" '[range(0;$c) | {address:{value:"x"}, meta:{balance:"1"}}]')
jq -nc --argjson a "$accts" --arg t "$nxt" '{accounts:$a, page:{nextPageToken:$t}}'
STUB2
chmod +x "$WORK/bin/grpcurl"
leg1=$(MAX_RETRIES=1 bash census.sh --fresh 2>&1)
mid=$(jq -r '.total' census_checkpoint.json 2>/dev/null)
echo "leg 1 paused after checkpoint total: $mid (expected 3000)"

# Restore the full working node and resume.
cat > "$WORK/bin/grpcurl" << 'STUB3'
#!/bin/bash
body=""; while [ $# -gt 0 ]; do [ "$1" = "-d" ] && { body="$2"; shift; }; shift; done
tok=$(echo "$body" | jq -r '.page.pageToken // ""')
case "$tok" in
  "")  cnt=1000; nxt="p2" ;;
  p2)  cnt=1000; nxt="p3" ;;
  p3)  cnt=1000; nxt="p4" ;;
  p4)  cnt=1000; nxt="p5" ;;
  p5)  cnt=500;  nxt=""   ;;
  *)   cnt=0;    nxt=""   ;;
esac
accts=$(jq -nc --argjson c "$cnt" '[range(0;$c) | {address:{value:"x"}, meta:{balance:"1"}}]')
if [ -n "$nxt" ]; then
  jq -nc --argjson a "$accts" --arg t "$nxt" '{accounts:$a, page:{nextPageToken:$t}}'
else
  jq -nc --argjson a "$accts" '{accounts:$a, page:{}}'
fi
STUB3
chmod +x "$WORK/bin/grpcurl"
leg2=$(bash census.sh 2>&1)   # no --fresh: must resume from checkpoint
echo "$leg2" | grep -E "Resuming|page [0-9]+:|COMPLETE|Funded"
resumed=$(echo "$leg2" | sed -n 's/.*Funded accounts (balance > 0): //p')
echo "resumed-run total: $resumed"
echo

echo "=== assertions ==="
pass=1
[ "$full" = "$EXPECTED" ]    && echo "PASS full run = $EXPECTED"    || { echo "FAIL full run: $full != $EXPECTED"; pass=0; }
[ "$resumed" = "$EXPECTED" ] && echo "PASS resumed run = $EXPECTED" || { echo "FAIL resumed run: $resumed != $EXPECTED"; pass=0; }
[ "$full" = "$resumed" ]     && echo "PASS full == resumed (no double-count, no loss)" || { echo "FAIL mismatch"; pass=0; }
[ "$pass" = 1 ] && echo && echo "ALL TESTS PASSED" || { echo; echo "TESTS FAILED"; exit 1; }
