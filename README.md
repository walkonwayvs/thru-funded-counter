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

```bash
bash count_funded.sh
```

Adjust `PAGE_SIZE`, `MAX_RETRIES`, and `BACKOFF` at the top of the script if
needed.

## Findings (as of 2026-07-22)

Observations from running this against `rpc.alphanet.thru.org` during
development. These are point-in-time notes, not a formal audit.

- **Funded accounts: 34,000+ and still climbing when the run was stopped.** The
  count was not run to completion, so this is a floor, not a final total. It
  indicates the alphanet is heavily populated with funded accounts — consistent
  with large-scale automated account creation ahead of a possible retro reward.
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
