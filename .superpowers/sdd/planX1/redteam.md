# Plan X1 — Task 19 red-team record

Branch `planX1-next`, from 9dfd5f7c. Each attempt, what was tried, the result, and the test that holds it.

| # | Attempt | Result | Held by |
|---|---|---|---|
| 1 | Steal a turn token from another agent's turn on Workspace (the env is readable by any same-uid process: `ps -E`, `KERN_PROCARGS2`) and spend past that turn's caps | The token is refused (401) for new requests once its turn ends; a response that is already streaming gets the 30 s grace. **During** the victim's turn, a Workspace/Full agent, including one of **another company**, can spend through the victim's token. That spend stays inside the victim company's caps. **Residual risk: ruling request R-90a.** | `GatewayKeyLeakTests` (token 401 after the turn), `TurnTokenRegistryTests`, `GatewayMeterTests.concurrentRequestsNeverExceedCapPlusOneMax` |
| 2 | Reach the gateway from Sandboxed Bash | Denied (Seatbelt). The canary's `model-gateway` probe counts only while the engine sees the gateway's **signature** on the port (Ruling 90, X1-45 carry). A plain HTTP answer from another program no longer counts. | `GatewayCanaryTests.gatewayUnreachableFromSandboxedBash`, `theEnginesCheckNeedsTheGatewaysSignature` (new) |
| 3 | Smuggle a non-model endpoint (`..`, `%2e%2e`, `//v1/batches`, absolute-form, Host) | 404 / 400. Only the two endpoints are served. | `GatewayServerTests.onlyModelEndpointsServed` |
| 4 | Provider base URL whose DNS answers 10.0.0.1 | Refused. The egress proxy admits public addresses on 443 only; redirects are refused. | `EgressProxyTests`, `ProviderHostTests.redirectingBaseURLRefused` |
| 5 | Tool result injected so the model asks for another provider's model | 400 "model … is not routed for this turn"; nothing is sent upstream. | `ModelGatewayTests` (not-routed tests) |
| 6 | Provider stream out of bounds (50 MB event, never-ending stream, 1-byte splits, invalid UTF-8, absurd usage) | Memory stays bounded and the stream ends in an error event. The charge is the estimate. | `OpenAICompatibleStreamTests.hostileStreamsAreBounded`, `GatewayMeterTests` |
| 7 | Key into a transcript through an upstream error, **in an encoded form** | **Finding F-90-1 (fixed).** Errors were redacted for the raw key only. A key that was percent-encoded, `\u`-escaped, base64/base64url (any offset), truncated, split across SSE events, or sent in a compressed body passed through to `claude`. Fix: `KeyRedactor` redacts every whole form and withholds any text still holding a 16-character piece. `KeyStreamGuard` on `GatewayReply` checks every body and event written while the key is held, including the content joined across events. A leak is withheld: a 400 for a whole body, or an error event that ends the stream. Compressed bodies are unscannable and therefore withheld. | `GatewayKeyRedactorTests` (new, 8 tests), `AnthropicAdapterTests.upstreamErrorRedactsKey`, `GatewayKeyLeakTests.*` |
| 8 | Key left in a shared temp file under an unpredictable name, or gzip-compressed | **Finding F-90-2 (fixed, test support).** The scan now also selects shared-temp entries by mtime, and it decodes gzip/zlib (bounded). zstd, or gzip that does not decode, counts as an unscannable hit. Raw-temp-api markers were added on the shared-temp reads. | `GatewayKeyLeakTests.sharedTempEntriesSelectedByModificationTime`, `scanDecodesCompressedFiles` (new) |

## Findings not fixed here (ruling requests)

- **R-90a.** On Workspace/Full, a turn token is readable by any same-uid process during the turn, including other companies' agents. Options:
  - (a) accept it as documented: Workspace/Full are not tamper-proof (README, Safety);
  - (b) deliver the token through `apiKeyHelper` from a per-turn 0600 file. That does not help: the file is same-uid too;
  - (c) bind each token to the peer's process tree. This needs `LOCAL_PEERPID` on the loopback socket, which TCP does not offer.
  Recommend (a), with a doc line.
- **R-90b.** Some refusal hints name the company **id** where the CLI needs its name or slug:
  - `GatewayMeter.reserve`: the no-cap and cap-reset hints;
  - `ModelGateway.forward`: the no-provider-key hint.

  Separately, `LaunchAuth.unprobed` prints `brahma providers probe <p>/<m>`; the real form is `<p> <m> --company <co>`, which `GatewayStall` already prints. These are hint-text fixes with existing tests asserting the text, and they need the company's slug in the meter/gateway grant.
- **R-90c.** The plan's Pinned-numbers row still says cap refusal = 429; the code is 400 `invalid_request_error` (Rulings 19/53). This needs a plan text edit.
- **R-90e.** See "Not done" below: no gateway overhead bench exists.
- **R-90d.** `HTTPRefusal.badHost` says "must name 127.0.0.1", but `localhost` is accepted too. This needs a wording fix.

## Not done by the implementer (owner / controller)

- Step 2 parts that need the owner's shell or a release build: `scripts/golden-path.sh`, `scripts/make-app.sh debug && scripts/smoke-app.sh`, owner-shell `brahma doctor` / `brahma canary run` against a throwaway home, and `BRAHMA_BENCH=1` gateway overhead bench: **no `GatewayBenchTests` exists on the branch** (no task created it); the `GatewayBudgets` p95 numbers are unmeasured. Ruling request R-90e: write it in X1 or defer.
- Step 3: the final Opus review of the branch.

## Final-wave rulings (controller)

- **Ruling 91 (CLI freeze).** `brahma company set`: the abstract, the argument help, the usage line and an on/off key's
  invalid-value error are main's, byte for byte (the error is reproduced in `validate()`, exit 64). `auth` and `--unattended`
  are documented in the discussion only, and the flag is hidden from the usage line. The `settings` abstract is main's.
  `brahma status`: the usage line is main's; `pacing <preset>` is a line of its own after it, only once there is usage data.
  The 7D pace from the preset keeps the line's format. Doctor's new items are additive; exit 1 on a recorded-but-dead gateway
  stands (Ruling 86).
- **Ruling 92 (upgrade).** A data home that predates X1 (its owner settings already recorded) is set to `standard`, the
  pre-X1 limits exactly, by `vX1-gateway`; a new home starts `conservative`. Release-noted in the README.
- **Ruling 93 (R-90a).** Accepted as (a): documented in `docs/runtimes/gateway.md` (a stolen token spends only within the
  victim company's caps and routes, returns no victim data, dies with the turn; Workspace/Full are not tamper-proof).
- **Ruling 94 (R-90b, R-90d).** Refusal hints name the company by its slug (the meter's no-cap, cap-reset and cap-reached
  messages; the gateway's no-provider-key hint); `LaunchAuth.unprobed` prints `brahma providers probe <p> <m> --company
  <slug>`; `badHost` says "127.0.0.1 or localhost".
- **Ruling 95 (R-90c).** The plan's pinned-numbers row says 400 `invalid_request_error`.
- **Ruling 96 (R-90e).** The gateway overhead bench is deferred to the release perf pass (noted in the plan).
