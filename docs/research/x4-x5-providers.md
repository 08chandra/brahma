# X4/X5 provider notes: mail app passwords, GitHub token read-back, protection APIs (PRE-12)

**Retrieved:** 2026-12-17, by reading public documentation pages (no account, no credential, no API call, no repository created). Every claim cites its page; page dates are given where the page shows one. Parts that need a real account or an owner test repository are marked **TODO-owner** (the "live leg"); the owner enters any credential, no agent sees it. Feeds CHAN-0 (X4 outline tasks 2, 10, 11) and PR-0/PR-1 (X5 tasks 2–5).

## Summary

- **Mail: only two of the four big providers still take a password for IMAP/SMTP.** iCloud and Fastmail work with an app-specific password over IMAP 993 and SMTP 465/587. Gmail works with an app password only for **personal accounts with 2-Step Verification**; Google Workspace, Advanced Protection and security-key-only accounts cannot make one, and Google has ended password access for Workspace (OAuth required). **Outlook.com and Microsoft 365 need OAuth 2.0 for IMAP**; Microsoft 365 SMTP AUTH Basic is **switched off by default for existing tenants at the end of December 2026** (admins can re-enable it until a final removal date to be announced in H2 2027), and Outlook.com requires OAuth2 for both.
- **So v1 "connect email by app password" covers iCloud, Fastmail and personal Gmail.** Microsoft accounts and Workspace need an OAuth client flow (SASL XOAUTH2), which brings Google's restricted-scope verification problem (below). That is a scope decision for CHAN-0, not a detail.
- **GitHub fine-grained tokens cannot report their own permissions.** No endpoint returns the calling token's grants; the org endpoints that do (`/orgs/{org}/personal-access-tokens`) are callable only by GitHub Apps. Read-back is therefore *probing*: call each endpoint the grant needs, read `X-Accepted-GitHub-Permissions` on refusals, and read the expiry from the `GitHub-Authentication-Token-Expiration` response header.
- **Fine-grained tokens cannot use the Checks API** (a documented limitation). Required checks that are GitHub Actions *check runs* cannot be read through `/commits/{ref}/check-runs` with the token X4 plans; the PR's merge state, commit statuses, Actions runs or GraphQL are the candidates (TODO-owner).
- **Protection is two layers**: classic branch protection (needs **Administration: read** to read) and rulesets (`GET /repos/{o}/{r}/rules/branches/{b}`, **Metadata: read**, returns the active rules from every level). Brahma can read the effective rules on a branch with Metadata alone and should never ask for Administration write.

## 1. Mail providers

| Provider | Password path | Where / requirements | IMAP | SMTP | Username | OAuth-only? |
|---|---|---|---|---|---|---|
| **Gmail (personal)** | App password, 16 characters | `myaccount.google.com/apppasswords`; 2-Step Verification on; **not** for security-key-only 2SV, Advanced Protection, or accounts "signed in through a work, school, or other organization"; revoked when the account password changes [G1] | `imap.gmail.com:993` implicit TLS; IMAP "always turned on" for personal accounts since January 2025 [G2][G3] | `smtp.gmail.com:465` implicit TLS or `:587` STARTTLS [G3] | full address | No (app password still works); Google recommends "Sign in with Google" [G1][G2] |
| **Google Workspace** | None in practice | From 2025-03-14 "you and your users must use OAuth with third-party apps"; IMAP/SMTP "will no longer work with legacy passwords"; the page excepts app passwords (and suggests one for SMTP devices such as scanners), but [G1] says organization accounts cannot create one, and an admin can block them [G4] | same as Gmail | same as Gmail | full address | **Yes** (OAuth 2.0, SASL XOAUTH2 [G3]) |
| **iCloud Mail** | App-specific password | `account.apple.com` → Sign-In and Security → App-Specific Passwords; two-factor authentication required; up to 25 active; all revoked when the Apple Account password changes or is reset [A1, published 2025-10-08] | `imap.mail.me.com:993` SSL [A2, published 2026-02-03] | `smtp.mail.me.com:587`, "SSL is required", TLS/STARTTLS if SSL fails; authentication required [A2] | IMAP: the name part only (`name`, not `name@icloud.com`); SMTP: the full address [A2] | No |
| **Fastmail** | App password, 16 characters, scoped | Settings → Privacy & Security → Connected apps & API tokens → New app password; access can be "Mail, Contacts & Calendars" or restricted to mail only; regular password does not work for IMAP/SMTP; **Basic plan has no IMAP/SMTP and cannot create app passwords**; per-password last-access shown, can be disabled or removed [F1] | `imap.fastmail.com:993` SSL/TLS [F2] | `smtp.fastmail.com:465` SSL/TLS (PLAIN), or `:587` STARTTLS [F2] | full address | No |
| **Outlook.com (personal Microsoft account)** | None reliable | "Basic Authentication no longer available to access any Outlook account" from 2024-09-16 [M1, updated 2024-06-10]; settings page says "Outlook.com requires the use of Modern Auth / OAuth2"; POP and IMAP are **off by default** (Settings → Mail → Forwarding and IMAP) [M2] | `outlook.office365.com:993` SSL/TLS, OAuth2 [M2] | `smtp-mail.outlook.com:587` STARTTLS, OAuth2 [M2] | full address | **Yes** |
| **Microsoft 365 / Exchange Online** | None for IMAP/POP; SMTP AUTH Basic until switched off | "Basic authentication is now disabled in all tenants" for EAS, POP, IMAP, EWS and others; "also prevents the use of app passwords with apps that don't support two-step verification" [M3, updated 2026-07-16]. SMTP AUTH Basic: unchanged until December 2026; **end of December 2026 disabled by default for existing tenants** (admins can re-enable); unavailable by default for tenants created after; final removal date announced H2 2027 [M4, 2026-01-27, updated 2026-01-29] | `outlook.office365.com:993`, OAuth 2.0 [M3] | `smtp.office365.com:587` *(host not re-checked on a Microsoft page today; TODO-owner)*; OAuth 2.0; refusals read `550 5.7.30 Basic authentication is not supported for Client Submission` *(seen only in secondary sources)* | full address | **Yes** for IMAP; SMTP from end of 2026 |

**The OAuth cost, if CHAN-0 takes it on:**

- **Google:** the scope that covers IMAP/SMTP, `https://mail.google.com/`, is a **restricted** scope: it needs Google's OAuth app verification, and a security assessment "if you store restricted scope data on servers (or transmit)" [G5]. `gmail.send` is only *sensitive* (verification, no assessment) [G5] but does not cover IMAP. An app left in **Testing** avoids verification, but "Authorizations by a test user will expire seven days from the time of consent", refresh tokens included [G6]; an **Internal** app (Workspace organization only) is outside the publishing process [G6]. Practical shapes: Brahma publishes a verified client (cost and a recurring assessment), or each Workspace owner registers an Internal client of their own (owner effort, no expiry).
- **Microsoft:** an Entra app registration with the IMAP/SMTP OAuth scopes [M3 links the how-to]; personal accounts reportedly hit `SmtpClientAuthentication is disabled for the Mailbox` on new mailboxes (Microsoft Q&A, secondary; TODO-owner).
- **Fail closed either way:** a connect flow should try the provider's documented mechanism only (no fallback from OAuth to password), and the probe on connect is a real `LOGIN`/`AUTH` plus `NOOP`, never a send.

**TODO-owner (mail live leg):** with an owner-made app password on one of iCloud/Fastmail/personal Gmail: `brahma accounts connect` → IMAP `CAPABILITY`/`LOGIN`/`SELECT INBOX`/`LOGOUT`; SMTP `EHLO`/`AUTH`/`QUIT` with no `MAIL FROM`; record the exact `AUTH` mechanisms each server advertises and the error text on a wrong password (for the "scope read-back" line of X4 task 2, which for mail can only be "login works, IMAP and SMTP both reachable").

## 2. GitHub fine-grained personal access tokens

| Question | Answer | Source |
|---|---|---|
| Owner and reach | One resource owner (user or organization) per token; "Only select repositories" or all; always read-only on all public repositories; up to 50 tokens | [H1] |
| Lifetime | 1–366 days, or none ("Infinite lifetimes are allowed but may be blocked by a maximum lifetime policy"); URL default 30 days | [H1] |
| Org approval | An org can require approval; until approved the token is `pending` and "will only be able to read public resources"; org owners are auto-approved | [H1] |
| Pre-filled creation link | `https://github.com/settings/personal-access-tokens/new?name=…&description=…&target_name=<owner>&expires_in=<1–366\|none>&<permission>=read\|write\|admin` (e.g. `contents=write`); **repositories cannot be pre-selected** (owner picks them in the form) | [H1] |
| Read back what the token *has* | **No self-introspection endpoint found.** `GET /orgs/{org}/personal-access-tokens` returns `permissions`, `repository_selection`, `token_expires_at`, `token_expired`, `token_last_used_at`, but "Only GitHub Apps can use this endpoint" | [H2] |
| Read back what an endpoint *needs* | `X-Accepted-GitHub-Permissions` on the response, e.g. `repository_projects=write; organization_projects=admin` (alternative sets separated by `;`) | [H3][H4, changelog 2023-08-10] |
| Expiry | `GitHub-Authentication-Token-Expiration` response header on PAT-authenticated calls (changelog 2021-07-26; not found on a current docs page; TODO-owner confirm for fine-grained) | [H5] |
| Documented limitations | cannot contribute to repos where the user is not a member or is an outside collaborator; one organization per token; no Packages; **"call the Checks API"**; no user-owned Projects | [H1] |
| Workflow files | changes under `.github/workflows/` need the separate **Workflows: write** permission on top of Contents (documented for the releases API; for `git push`, TODO-owner) | [H6] |

**Permissions Brahma's `github` channel would request** (from [H3], repository permissions):

| Action (X4/X5 task) | Endpoint | Permission |
|---|---|---|
| repo metadata, effective branch rules | `GET /repos/{o}/{r}`, `GET /repos/{o}/{r}/rules/branches/{b}` | Metadata: read (always granted) |
| push branch `brahma/<KEY>-<slug>` (X5-2) | git over HTTPS | Contents: write |
| open PR (X5-3) | `POST /repos/{o}/{r}/pulls` | Pull requests: write |
| comment (X5-9) | `POST /repos/{o}/{r}/issues/{n}/comments` | Issues: write **or** Pull requests: write |
| merge, `--engine-merge` only (X5-5) | `PUT /repos/{o}/{r}/pulls/{n}/merge` | Contents: write |
| commit statuses (X5-4) | `GET /repos/{o}/{r}/commits/{ref}/status` | Commit statuses: read |
| issue import (X5-7) | issues list/read | Issues: read |
| classic protection read (optional) | `GET …/branches/{b}/protection[/required_status_checks]` | **Administration: read** |
| *never* | `PUT/DELETE …/protection`, `POST/PUT/DELETE …/rulesets` | Administration: write — refuse a token that has it? (open question 3) |

**Proposed read-back on connect (X4 task 2):** (1) `GET /repos/{o}/{r}` → 200 and `permissions` block for the user; (2) record `GitHub-Authentication-Token-Expiration`; (3) for each permission in the grant, one harmless GET that needs it (e.g. `GET …/pulls?per_page=1`, `GET …/commits/{sha}/status`), and on a 403/404 store `X-Accepted-GitHub-Permissions` and show the owner "missing: pull_requests=read"; (4) write permissions cannot be proved without writing, so they stay "granted as requested, unproved" until first use, which asks anyway. **TODO-owner:** run (1)–(3) against a throwaway repository with a token scoped to it and record the headers.

## 3. Branch protection, rulesets and required checks

| API | Endpoint | Token permission | What it returns | Source |
|---|---|---|---|---|
| Effective rules on a branch | `GET /repos/{o}/{r}/rules/branches/{branch}` | Metadata: read | "All active rules that apply will be returned, regardless of the level"; rules in `evaluate` or `disabled` rulesets are **not** returned. `required_status_checks` rule: `required_status_checks[{context, integration_id?}]`, `strict_required_status_checks_policy`, `do_not_enforce_on_create?`. `pull_request` rule: `required_approving_review_count`, `require_code_owner_review`, `require_last_push_approval`, `dismiss_stale_reviews_on_push`, `required_review_thread_resolution`, `allowed_merge_methods`, … | [H7] |
| Rulesets list / one | `GET /repos/{o}/{r}/rulesets?includes_parents=true&targets=branch`, `GET …/rulesets/{id}` | not listed on [H3] (TODO-owner: works with Metadata only?) | "Anyone with read access to a repository can view its active rulesets" [H8]; `bypass_actors` "only returned if the user making the API request has write access to the ruleset" | [H7][H8] |
| Classic protection | `GET /repos/{o}/{r}/branches/{b}/protection` | Administration: read | `required_status_checks{strict, contexts, checks[{context, app_id}]}`, reviews, enforce_admins, … | [H3][H9] |
| Classic required checks | `GET …/protection/required_status_checks` | Administration: read | `strict`, `contexts` (request side carries a closing-down notice: "Use `checks` instead of `contexts`"), `checks[{context, app_id}]` | [H9] |
| Branch summary | `GET /repos/{o}/{r}/branches/{b}` | not stated on the page (TODO-owner) | `protected`, `protection.required_status_checks{enforcement_level, contexts, checks}` | [H10] |
| Combined commit status | `GET /repos/{o}/{r}/commits/{ref}/status` | Commit statuses: read | legacy statuses only (not check runs) | [H3] |
| Check runs | `GET /repos/{o}/{r}/commits/{ref}/check-runs` | **not usable** with fine-grained tokens ("call the Checks API" limitation) | — | [H1][H3] |

Layering: rulesets and classic protection both apply; rulesets have no priority, their rules aggregate, and "the most restrictive version of the rule applies" [H8]. Plans: classic protection is available on public repositories with GitHub Free and on private ones with Pro, Team or Enterprise [H9]; the rulesets page read today names Team and Enterprise only — plan coverage for a personal private repository is **unverified** (TODO-owner). API version in current examples: `X-GitHub-Api-Version: 2026-03-10` [H7].

**What X5's "wait for required checks" (task 4) can use with a fine-grained token**, all **TODO-owner** to confirm on the test repository: (a) `GET /repos/{o}/{r}/pulls/{n}` → `mergeable` / `mergeable_state` (`clean`, `blocked`, `unstable`, …) with Pull requests: read; (b) the effective `required_status_checks` contexts from the rules endpoint, matched against (c) Actions runs for the head SHA (`GET /repos/{o}/{r}/actions/runs?head_sha=…`, Actions: read) for Actions-based checks and (d) the combined status for status-based ones; (e) GraphQL `statusCheckRollup` on the PR's head commit, if fine-grained tokens may read it. A required check whose source is neither an Actions run nor a commit status (a third-party Checks app) would be invisible to (b)–(d); (a) still says "blocked".

**TODO-owner (GitHub live leg):** one throwaway repository owned by the owner, one fine-grained token scoped to it only (Contents, Pull requests, Issues, Commit statuses, Actions: read/write as in the table; no Administration), a ruleset on `main` requiring one Actions check and one approval. Record: headers from §2; responses of every row in §3 (and which 403 with what `X-Accepted-GitHub-Permissions`); whether `git push` of a `.github/workflows/` change is refused without Workflows: write and with what text; `mergeable_state` before and after the check passes; that the merge endpoint refuses while `blocked`.

## Sources

- [G1] Google Account Help, "Sign in with app passwords": <https://support.google.com/accounts/answer/185833> (no page date)
- [G2] Gmail Help, IMAP / third-party clients: <https://support.google.com/mail/answer/7126229> (no page date)
- [G3] Google for Developers, "IMAP, POP, and SMTP" for Gmail: <https://developers.google.com/workspace/gmail/imap/imap-smtp> (no page date)
- [G4] Google Workspace Admin, "Transition from less secure apps to OAuth": <https://knowledge.workspace.google.com/admin/sync/transition-from-less-secure-apps-to-oauth?hl=en> (shows "Last updated 2026-12-17 UTC"; the 2025-03-14 timeline reads as historical). Google's admin article <https://support.google.com/a/answer/6260879> gives 2025-05-01 for the same change (seen via search only).
- [G5] Gmail API scopes: <https://developers.google.com/workspace/gmail/api/auth/scopes>
- [G6] Google Cloud Console Help, "Manage App Audience": <https://support.google.com/cloud/answer/15549945?hl=en>
- [A1] Apple Support, app-specific passwords: <https://support.apple.com/en-us/102654> (published 2025-10-08)
- [A2] Apple Support, iCloud Mail server settings: <https://support.apple.com/en-us/102525> (published 2026-02-03)
- [F1] Fastmail Help, app passwords: <https://www.fastmail.com/help/articles/360058752854> (no page date)
- [F2] Fastmail Help, server names and ports: <https://www.fastmail.com/help/articles/1500000278342> (no page date)
- [M1] Microsoft Support, "Modern Authentication Methods now needed…": <https://support.microsoft.com/en-us/topic/c5d65390-9676-4763-b41f-d7986499a90d> (updated 2024-06-10)
- [M2] Microsoft Support, "POP, IMAP, and SMTP settings for Outlook.com": <https://support.microsoft.com/office/d088b986-291d-42b8-9564-9c414e2aa040> (no page date)
- [M3] Microsoft Learn, "Deprecation of Basic authentication in Exchange Online": <https://learn.microsoft.com/en-us/exchange/clients-and-mobile-in-exchange-online/deprecation-of-basic-authentication-exchange-online> (updated 2026-07-16)
- [M4] Exchange Team Blog, "Updated Exchange Online SMTP AUTH Basic Authentication deprecation timeline": <https://techcommunity.microsoft.com/blog/exchange/updated-exchange-online-smtp-auth-basic-authentication-deprecation-timeline/4489835> (2026-01-27, updated 2026-01-29)
- [H1] GitHub Docs, "Managing your personal access tokens": <https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens>
- [H2] GitHub REST, organization personal access tokens: <https://docs.github.com/en/rest/orgs/personal-access-tokens>
- [H3] GitHub REST, "Permissions required for fine-grained personal access tokens": <https://docs.github.com/en/rest/authentication/permissions-required-for-fine-grained-personal-access-tokens>
- [H4] GitHub changelog, "X-Accepted-GitHub-Permissions header…" (2023-08-10): <https://github.blog/changelog/2023-08-10-x-accepted-github-permissions-header-for-fine-grained-permission-actors>; also <https://docs.github.com/en/rest/using-the-rest-api/troubleshooting-the-rest-api>
- [H5] GitHub changelog, "Expiration options for personal access tokens" (2021-07-26): <https://github.blog/changelog/2021-07-26-expiration-options-for-personal-access-tokens/> (seen via search; not re-read today)
- [H6] GitHub REST, releases (Workflows permission note), via search: <https://docs.github.com/en/rest/releases/releases>
- [H7] GitHub REST, repository rules: <https://docs.github.com/en/rest/repos/rules>
- [H8] GitHub Docs, "About rulesets": <https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets>
- [H9] GitHub REST, branch protection: <https://docs.github.com/en/rest/branches/branch-protection>
- [H10] GitHub REST, branches: <https://docs.github.com/en/rest/branches/branches>

## Open questions

1. **Email scope for v1:** app-password providers only (iCloud, Fastmail, personal Gmail), with Microsoft and Workspace "unavailable: needs OAuth"? Or an OAuth flow, and if so whose client (a Brahma-verified Google client vs. an owner-registered Internal one)?
2. **Required checks without the Checks API:** is `mergeable_state` + rules + Actions runs + statuses enough for X5 task 4, or does PR mode need a GitHub App (which can read check runs and introspect its own installation permissions) instead of a fine-grained token? The App route also fixes read-back.
3. Should connect **refuse** a token that turns out to have Administration: write (detectable only by a write probe, which we will not do), or just never call those endpoints? Proposal: request no Administration in the pre-filled link and document it; we cannot prove absence.
4. Is `GitHub-Authentication-Token-Expiration` sent for fine-grained tokens, and for non-expiring ones? (TODO-owner)
5. Microsoft 365 SMTP AUTH: plan for it being off by default from the end of December 2026, i.e. treat Microsoft 365 as OAuth-only from day one?
