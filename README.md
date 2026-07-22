# thru-funded-counter

A small command-line tool that counts **funded accounts** (balance > 0) on the
[Thru](https://thru.org) alphanet by paging through the network's public gRPC
`QueryService/ListAccounts` method.

There is no published figure for how many accounts exist on the Thru alphanet,
and the CLI has no "list all accounts" command — every account call requires an
address you already know. This script fills that gap.

## What it does

- Calls `thru.services.v1.QueryService/ListAccounts` with a CEL filter
  (`account.meta.balance > uint(0)`).
- Pages through results using the response's `page.nextPageToken`.
- Retries with backoff on the transient RPC timeouts the alphanet returns under
  load.
- Prints a running total and a final count.

## Requirements

- [`grpcurl`](https://github.com/fullstorydev/grpcurl) (uses server reflection —
  no local proto files needed)
- [`jq`](https://stedolan.github.io/jq/)

Install grpcurl (Linux x86_64):

```bash
curl -fsSL https://github.com/fullstorydev/grpcurl/releases/download/v1.9.1/grpcurl_1.9.1_linux_x86_64.tar.gz \
  | sudo tar -xz -C /usr/local/bin grpcurl
```

## Usage

Quick count (no resume):

```bash
bash count_funded.sh
```

Full resumable census (recommended — survives the RPC timeouts):

```bash
bash census.sh            # start, or resume from a saved checkpoint
bash census.sh --fresh    # ignore any checkpoint and start over
```

`census.sh` writes a checkpoint (`census_checkpoint.json`) after every page, so
if the run is interrupted — killed, disconnected, or paused by repeated RPC
failures — re-running it resumes from the last completed page with no
double-counting. When pagination ends (the node returns no next-page token) it
writes a timestamped `census_result_<UTC>.json` with the final count and run
metadata, and removes the checkpoint.

Adjust `PAGE_SIZE`, `MAX_RETRIES`, and `BACKOFF` at the top of either script if
needed.

## Resume correctness test

`test_resume.sh` proves the checkpoint logic without touching the network: it
stubs the RPC with a fixed multi-page dataset, interrupts a scan partway,
resumes it, and asserts the resumed total equals a clean full-run total (no
double-counting, no lost pages).

```bash
bash test_resume.sh
```

## Findings (as of 2026-07-22)

Observations from running this against `rpc.alphanet.thru.org` during
development. These are point-in-time notes, not a formal audit.

- **Funded accounts: 652,712** (complete census, 653 pages, 127 retries;
  pagination ended with no next-page token). Run on 2026-07-22. This indicates
  the alphanet is very heavily populated with funded accounts — consistent with
  large-scale automated account creation ahead of a possible retro reward. See
  the `census_result_*.json` file for the full run metadata.
- **RPC instability under light load.** Basic paginated reads returned
  `Deadline expired` / `context deadline exceeded` and
  `The service is currently unavailable ... reset reason: overflow` errors
  repeatedly, requiring retries. The public endpoint struggles with simple
  sequential pagination.
- **`ListAccounts` rejects Connect-style JSON POST with HTTP 415.** The
  documented "Try it live" JSON bodies do not work over a plain
  `Content-Type: application/json` POST; the endpoint requires proper gRPC /
  gRPC-Web framing (grpcurl works via reflection).

Unrelated setup issues also seen while getting onto the alphanet, noted here for
completeness:

- **Missing Linux toolchain asset in CLI release `v0.2.39`.**
  `thru dev toolchain install` fails on `Linux-x86_64` because the release
  publishes CLI/`.deb`/`.rpm` assets but no toolchain bundle for Linux, blocking
  C program builds.
- **Docs mirrors disagree.** `thru.org/docs` and `docs.thru.org` gave different
  install methods (npm vs cargo) and different default RPC endpoints
  (`rpc.alphanet.thru.org` vs `grpc.alphanet.thruput.org`).

## Notes / limitations

- Counts funded accounts only. Zero-balance accounts are excluded by design.
- The count reflects accounts returned by the node's `ListAccounts` at run time.
- The number is only as complete as the run — a run halted early undercounts.

## License

MIT
