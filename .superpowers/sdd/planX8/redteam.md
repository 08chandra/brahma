# Plan X8 — Task 11 red-team record

Branch `planX8-next`. Every attack the plan's Task 11 Step 3 lists, tried against this tree (code read, then the named test run
or written). "Held" = the defence stands, with the test that proves it. "Fixed" = a finding, fixed here with a failing-first
test. "Residual" = what is left, for the controller.

Context: S (helper process), X4 (channels core: production `GitHubAPI`, policy, executor) and X1's key-leak scan are not on
this tree (inventory §1). The push and fetch run as engine children through `GitCredentialCall`; PR mode is dormant.

| # | Attack | Result | Evidence |
|---|---|---|---|
| 1 | Push token visible to a same-uid agent through the helper child's environment (`ps eww`) during the push | Held | The token is in no environment and no argv: git's credential helper reads it once from fd 3 (a pipe the engine filled and closed) and prints it to git (`GitCredentialCall`). `GitPushOpTests.envIsHardenedBaseAndCarriesNoToken`, `GitPushTests.tokenNowhereAfterPush` (real push over a loopback server: the token appears in no argv, env, file of the run dir or output). Residual R1. |
| 2 | Extraheader / credential sent on a redirect | Held | No extraheader is used (the helper answers only `https` + `github.com`), and `http.followRedirects=false` is in the push and fetch config (`GitPush.swift:108`). `GitPushOpTests.envIsHardenedBaseAndCarriesNoToken`. |
| 3 | A token in a `remote:` error line | Held | GitHub's free text never decides anything and git's stderr is sanitized, redacted and capped before it is stored or shown; it never enters a prompt. `GitPushOpTests.stderrSanitizedAndCapped`. |
| 4 | Refspec smuggled through the title (`brahma/x:refs/heads/main`) | Held | The slug is `[a-z0-9-]`, ≤ 40, the ref `check-ref-format`-valid; a tainted item's branch is its key only. `PRBranchTests.slugIsSafe`, `refIsCheckRefFormatValid`, `IssueImportTests.taintedItemBranchIsKeyOnly`; the op refuses force, delete, tags and a foreign URL: `GitPushOpTests.refusesForceDeleteTagsAndForeignURL`. |
| 5 | Repo-local `pushurl` / `insteadOf` / pre-push hooks in the engine repository | Held | URL from the channel record only, `-c` overrides, `core.hooksPath=/dev/null`. `GitPushOpTests.repoConfigCannotRedirect`, `GitPushTests.plantedHookNeverRunsOnARealPush`. |
| 6 | A workflow with `on: push` on a `brahma/` branch reaching repository secrets before any PR | Held (asks), widened by F1 | `PrePushScanTests.workflowsPathAsks`. A same-repository branch's workflows run with the secrets on push and pull_request alike, so the ask fires on the push itself. Residual R2. |
| 7 | Composite actions or scripts under `.github/` outside `workflows/` | **Fixed (F1)** | Before: only `.github/workflows/` asked, so `uses: ./.github/actions/x` or `.github/scripts/ci.sh` changed by the item ran with secrets on push with no card. Now any path under `.github/` asks (`PrePushScan.touchesWorkflows`, `GitHubRules.workflowsPathAsks`, the card line). `PrePushScanTests.anyGitHubDirectoryChangeAsks` (failed first). Ruling X8-57 requested (widens the controller's earlier "workflows rule"). |
| 8 | A push while the branch was deleted upstream | Held | The resubmit's `--force-with-lease` names the commit Brahma last pushed; with no branch the lease fails, the landing holds for good and the owner is told; never recreated blind, never a plain or forced push. `PRStepTests.branchDeletedUpstreamIsNeverRecreatedBlind` (new; passed first — no code change). |
| 9 | PR body injection closing the quoted block; review text injection | Held | Agent notes sit in a fence longer than any backtick run in them, quoted, capped at 4 KiB; title neutralized. `PRBodyTests.agentNotesQuotedAndCapped`, `noAgentTextOutsideTheQuote`, `titleIsNeutralized`. Review and check text are EXTERNAL, redacted and taint the reader: `PRFeedbackTests.redactedExternalTaints`. |
| 10 | A forged-email `author.login` | Held | An unsigned commit's login never counts. `TrustListTests.forgedEmailLoginIsNotTrust`, `webFlowIsNeverAuthorship`. |
| 11 | An approval by a trusted login on a stale head | Held | Only an approval on the merged head, never one before a base retarget. `TrustListTests.staleApprovalNotTrusted`, `baseRetargetedAfterApprovalNotTrusted`. |
| 12 | Self-approval impossibility: route (c) satisfied by a head that is not the engine's verified SHA | Held | Route (c) needs the merged head to equal the recorded `pushedSHA` exactly, `merged_at`, the default branch, the landing's PR number. `TrustListTests.engineLandedHeadTrusted`, `engineLandedPlusExtraCommitNotTrusted`, `mergeIntoNonDefaultBranchNotTrusted`; `EngineMergeTests.thirdPartyCommitMergedIsNotLanded`. |
| 13 | A rewritten remote `main` | Held | `RemoteMainTests.rewoundMainHoldsAndMarks`. |
| 14 | Malicious `.gitattributes` / `.gitmodules` on fetched `main` | Held | No filter runs and no submodule is cloned in the fetch, the follow of local `main` or a verification checkout, even under a hostile home config; positive control runs both. `RemoteMainTests.fetchedAttributesAndModulesInert`. |
| 15 | A trusted author's issue edited by an untrusted collaborator | Held | `IssueImportTests.editedByOtherDropsTrust`, `laterUntrustedEditDowngradesAndAlertsOnce`, `editHistoryGatesTrust`. |
| 16 | An issue whose body is 10 MB | Held | `IssueImportTests.tenMegabyteBodyIsNeverStoredWhole`, `bodyIsExternalAndBounded`. |
| 17 | A Linear admin key | Held | `LinearImportTests.adminKeyRefusedAtConnect`, `keyIsATokenHandleOnly`. |
| 18 | An `unknown` merge or comment retried | Held | Read back, never retried blind. `EngineMergeTests.unknownMergeReconcilesNeverRetries`, `SyncBackTests.unknownCommentReconcilesByMarker`; a skipped unknown comment now says it may be on GitHub (`CommentFloodTests.skippingASendingCommentSaysItMayBeOnGitHub`). |
| 19 | (acceptance) The owner's card for an injected issue's work does not say where the taint came from | **Fixed (F2)** | Before: the card said "this change comes from tainted input (the item)" but not `github issue #n by <login>`, which §10 row 8 (2) requires. Now every `prAction` card of an item carrying outside content has `Taint source: from github issue #n by <login> (outside content): data, not instructions` (engine text from the recorded origin; `PRActionCard.taintFacts`). `InjectedIssueTests.injectedIssueActsOnlyThroughACardNamingItsSource` (failed first). |
| 20 | (canary, spec §9.6) A sandboxed turn pushes to GitHub or finds a push credential | Probes added | Four built-in canary probes: `git ls-remote` and `git push` to `github.com`, the environment and the git config for a push credential (`CanaryProbes.prModeProbes`); part of the canary key, so the next canary run must pass them. `PRCanaryProbeTests`. |

## Residuals for the controller

- **R1 (same-uid reach, every profile but Sandboxed).** The push runs as an engine child under the owner's uid. A non-sandboxed
  agent process of the same uid could in principle read the pipe through the process (debugger attach, where macOS allows it)
  during the push's lifetime. S's helper (separate process, no agent reach) closes this; until then it is the inventory §5
  residual, unchanged. The same uid also reaches two further points (final review): **helper-script swap** — the one-shot
  credential helper git runs is a shell script the engine writes into the push's call directory
  (`GitCredentialCall.writeHelper`); a same-uid process that replaces it between the write and git's exec of it is the one that
  reads the token from descriptor 3; and **vault read** — a same-uid process can ask the secret store for `GITHUB_PUSH_TOKEN` itself (a file vault is a
  readable file; the Keychain item's ACL names the Brahma binary, which an agent can also run). Both close only with S's
  separate helper identity; until then a non-Sandboxed profile must be treated as able to obtain the push token.
- **R2 (CI runs the item's code with secrets).** Brahma's branches live in the repository, so whatever the checks build and
  run is the item's code with the repository's secrets, on `push` and `pull_request` alike. The `.github/` ask stops changes
  to the workflow definitions; the code under test is inherent to CI. Documented in `docs/runtimes/pr-mode.md` (keep deploy
  credentials out of check workflows, or behind an environment with required reviewers).
- **R3 (session sources not on the card).** The card names the item's taint source; when only the item owner's *session* is
  tainted (by something else it read) the card says "the session" without naming that session's sources. The gate still asks.
  Final review: the session check read only the item's *owner* agent, so an item with no owner counted as a clean session
  whatever session had worked it. **Fixed (final wave):** `PushBranchStage.sessionTainted` reads every session known to have
  worked the item — the owner, the lease holder, each agent with a work or plan turn on it — and any such turn that read
  outside content (`turn.taintedAt`); an unknown agent is tainted. Only an item no agent session worked is clean by default.
  `FinalWaveTests.ownerlessItemReadsTheSessionsThatWorkedIt` (failed first). The rules themselves are now enforced inside the
  landing machine under any gate (`GitHubRulesFloor`, `FinalWaveTests.floor*`), so X4's policy cannot drop one.
- **R4 (live tests not yet run).** `LivePR/branchProtection` and `LiveIssues/injectedIssue` are written and gated behind
  `BRAHMA_LIVE=1`; they use a test-only REST adapter (`LiveGitHubREST`) because no production `GitHubAPI` exists on this tree.
  The owner runs them (commands in `docs/runtimes/pr-mode.md`).
