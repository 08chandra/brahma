# Database hardening (DB-1, with DB-2 and DB-3 outlined): design

**Input:** `docs/superpowers/specs/2026-11-27-db-audit.md` (cited below as *audit §n*).

**Status:** design. DB-1 has a plan: `docs/superpowers/plans/2026-11-27-plan-db-redesign.md`. DB-2 and DB-3 are outlines that get their own plans once R (DB-2) and X2/X7 (DB-3) have landed.

**The redesign this justifies is narrow.** The table layout stays. What changes:
- what may open and migrate the database;
- which indexes exist;
- how migrations are written, checked and rebuilt.

Later, how long rows live and who writes. The audit's verdict (*audit §8*) explains why a re-model is not worth its risk.

---

## 1. Goals

1. **G1 No silent writes from an older binary.** A process whose migrator doesn't know every applied migration refuses to open the database. Processes that can't take a pre-migration snapshot (`brahma mcp`, the tool hooks) never migrate.
2. **G2 Hot paths use indexes.** These all get a supporting index:
   - the app's 0.5 s poll queries;
   - the tick's 1 Hz queries;
   - the per-keystroke search queries measured in *audit §3.2*.
   The planner gets statistics (`PRAGMA optimize`).
3. **G3 Migrations are checkable.** Three checks:
   - a golden dump of the fresh schema, committed and compared in a test, catches merge-order mistakes, dropped triggers and changed defaults;
   - a lint keeps migration code frozen (no calls into live types);
   - a shared rebuild helper makes table rebuilds keep their triggers, indexes, rowids and `sqlite_sequence`.
4. **G4 Bounded WAL.** After a write spike, the WAL file shrinks back to a fixed limit (*audit §4.3*: 491 MB in 20 s at saturation).

## 2. Non-goals

- Re-modelling any table, or splitting or merging tables (DB-2 touches only `company`'s write path).
- CHECK constraints on enum columns, or FKs on principal columns (*audit §2.4, §2.5*: these need rebuilds, hurt forward compatibility, and the cascades would endanger evidence).
- A squashed fresh-install baseline. It is optional (*audit §5.3*) and waits for G3's golden test to exist and a measured test-time cost.
- Any change to Plan R's scope. R's "schema untouched" parity stays true: DB-1 lands before R, and R starts from a schema that includes it.
- Moving MCP into the engine. That is X2's engine-side endpoint, X8a's VMs and X7's runner (DB-3, below).

## 3. Target schema (DB-1)

**No table, column or trigger changes.** One additive migration, `vDB1-hot-indexes`:

| Index | Serves (audit query) |
|---|---|
| `activityEvent_turn` ON activityEvent(turnId, id) WHERE turnId IS NOT NULL | Q2 `turnEvents` |
| `turn_company_started` ON turn(companyId, startedAt) | Q1 `sprintTeamTurns`, Q6 `costByMode` |
| `workItem_company_number` ON workItem(companyId, number) | Q4 `workItems` |
| `workItem_reviewer` ON workItem(reviewerId, status) WHERE reviewerId IS NOT NULL | Q7, Q10, Q26 |
| `workItem_company_created` ON workItem(companyId, createdAt, id) | Q11 ingest |
| `verificationRun_company_item` ON verificationRun(companyId, itemId) | Q5 `latestVerifications` |
| `verificationRun_company_created` ON verificationRun(companyId, createdAt) | Q25 search runs |
| `workItemEvent_company_id` ON workItemEvent(companyId, id) | Q18 search, Q19 `madeProgress` |
| `mergeRequest_item` ON mergeRequest(itemId, status) | Q9 `hasMergeWork` |
| `ask_company_updated` ON ask(companyId, updatedAt, id) | Q13 ingest |
| `ask_pending_owner` ON ask(createdAt) WHERE status = 'pendingOwner' AND pushedAt IS NULL | Q14 `dueAskNotices` |
| `ownerNotice_unpushed` ON ownerNotice(id) WHERE pushedAt IS NULL | Q15 `duePushNotices` |
| `secretUse_open` ON secretUse(itemId) WHERE endedAt IS NULL | `sweepSecretUses` (1 Hz, no index today) |
| `channelMember_member` ON channelMember(member) | Q24 `ReaderContext` |
| `handoff_company_created` ON handoff(companyId, createdAt, id) | ingest handoffs, map handoff flows |
| `showRequest_open` ON showRequest(target, status, createdAt) | Q27, `ownerRequestAgentIds` |

- Measured on the audit's 268 MB seeded database: creation took 0.14 s and added 8.4 MB.
- Every column used exists since `vC-show` or earlier, so the migration commutes with every in-flight lane migration (X1, X6a, X8, S).
- It is registered in a new `Sources/BrahmaCore/Store/Migrations+DB.swift`, function `registerPlanDB1`. Migrations are append-only in registration order (ruling DB1-R16): lanes register after it like any later migration. A database upgraded from a pre-DB-1 snapshot through every registered migration must render exactly the golden (`QueryPlanTests.preDB1UpgradeMatchesGoldenSchema`), so a later drop and recreate that loses one of these indexes fails.

**Connection settings** (in `Store.init`'s `prepareDatabase`, so every process gets them):
- `PRAGMA journal_size_limit = 67108864` (64 MiB). SQLite truncates the WAL back to this size after a checkpoint resets it. It does not cap the WAL during a spike.

**Planner statistics** (engine only):
- `PRAGMA analysis_limit = 400; PRAGMA optimize = 0x10002` once when the engine starts and then every 6 hours of wall time, through a Store method the tick calls inside `attempt {}` (`Store.optimizeIfDue`).
- `0x10000` makes every run check every table: a plain `optimize` looks only at tables this connection has queried, and other processes write the shared database (DB1-R15). `0x02` analyzes only tables whose statistics are missing or stale, so on a large database it costs milliseconds.
- `analysis_limit = 400` makes ANALYZE approximate (about 400 rows per index, SQLite 3.32+). Per sqlite.org/lang_analyze.html §5.1, `sqlite_stat4` is then not computed; the planner here relies on `sqlite_stat1`.

## 4. Open-time guards (G1)

`Store.init(path:…)` gains a `migrations: MigrationPolicy` parameter with no default: every call site names its policy. The CLI uses `MigrationPolicy.forCLI(environment:ancestors:runningTurnPids:)` (`.apply` for the owner's shell, `.refuseIfPending` for any shell inside an agent turn, DB1-R6/R13).

```swift
public enum MigrationPolicy: Sendable { case apply, refuseIfPending }
```

- **Newer schema:** before migrating, if `migrator.hasBeenSuperseded(db)`, throw `StoreError.newerSchema(unknown: [String])`. The list holds the applied identifiers this binary doesn't know, sorted.
  - Message: "the database was written by a newer Brahma (it has migrations this build does not know: …); run the newer build or restore a backup."
  - It applies to every process, the app and CLI included. That is exactly R §6.4.7's requirement.
- **`.refuseIfPending`:** if any registered migration is unapplied on a non-empty database, throw `StoreError.migrationPending(count: Int)` without migrating. The count is the registered migrations missing from the applied set (not GRDB's applied prefix).
  - `brahma mcp` (`Sources/brahma/MCPCommand.swift:54`) and the hook processes (`Safety/Taint.swift:543,570`; `Turns/PreToolHook.swift:41`) pass it. They have no `backupsDir`, so today they would migrate without a snapshot (*audit §5.1*).
  - A turn whose MCP refuses fails its tool calls with the message, and the engine (which migrates with a snapshot at its own open) never starts such a turn in practice. The refusal is a backstop.
- **The post-tool hook on a refusal (DB1-R5, R11):** it returns `stoppedTurn` (Claude Code's stop object; one owner notice a day; no sticky flag) and hands the call's taint source to the engine in the one-shot `PendingTaint` file (`<home>/run/taint-pending/<agent>`), which the engine records with `markTainted` at turn end and engine start, and which the live MCP gate counts as tainted meanwhile. If that file cannot be written, the sticky `hook-error` flag is the last resort.
- **`brahma stop` on a refused schema:** nothing can be recorded; it signals the engine that holds the lock (SIGTERM, its pid and start time recorded in `orchestrator.lock`), the recorded turn leaders and check/merge groups, and exits non-zero with a note. The app's startup error offers **Stop agents** for the same.
- **Order inside `Store.init`:** open the pool, then the newer-schema check, then the pending check (for `.refuseIfPending`), then the existing pre-migration snapshot and migrate. A brand-new empty database is never refused.

`Store.inMemory` keeps `.apply`, with no snapshot, as today.

## 5. Migration discipline (G3)

### 5.1 Golden schema

`Tests/BrahmaCoreTests/Fixtures/schema/golden.txt` is a committed, normalized dump of a fresh migrated database:

1. `# migrations`, then every applied identifier in registration order, one per line.
2. `# objects`, then every `sqlite_master` row except `sqlite_*` internals, sorted by (type, name). Each row is `type name tbl_name`, then its SQL with runs of whitespace collapsed to one space.
3. `# rows`, then the rows that migrations themselves insert: today, `ownerPrefs`. Each is `table: col=value, …` with columns sorted. The set of tables is read from a list in the test (`seededTables`), which lanes extend.

- `SchemaGoldenTests.freshSchemaMatchesGolden` fails with a unified-style first-difference message and the regeneration command, `BRAHMA_REGEN_GOLDEN=1 swift test --filter SchemaGoldenTests/freshSchemaMatchesGolden`.
- `BRAHMA_REGEN_GOLDEN=1` rewrites the file instead of comparing. The test then still fails, with "golden rewritten; review and commit it", so a regeneration is never silent.
- When two lanes merge, their golden files conflict textually in the `# migrations` section. That makes the order an explicit, reviewed decision instead of a silent one.

### 5.2 Frozen migrations

`MigrationFreezeTests` scans `Sources/BrahmaCore/Store/Migrations*.swift`:
- with comments and string literals stripped, every capitalized identifier must be in an allowlist;
- the allowlist is GRDB's (`Database`, `DatabaseMigrator`, `Row`, `ColumnType`, `DatabaseValueConvertible`, `Configuration`), the standard library's (`String`, `Int`, `Int64`, `Double`, `Bool`, `Set`, `Array`, `Dictionary`, `Date`, `Error`, `CustomStringConvertible`, `Self`) and the module's own (`Migrations`, `MigrationRefused`);
- one grandfathered symbol, `TaintHistory` (`vC-refs`'s backfill);
- migration identifiers are unique across all the files.

Consequence for lanes in flight (ruling needed at their merge, *audit §5.1*):
- X6a's `Store.now()` must become `Date()`;
- X8's `LandingMode.local.rawValue` must become the literal `"local"`;
- or the controller adds them to the grandfather list.

### 5.3 The rebuild helper

```swift
extension Migrations {
    /// Rebuilds `table` from `createSQL`, which must create a table named `<table>_rebuild` (the helper renames it). Copies
    /// `columns` (plus the rowid, so external-content FTS and rowid orderings stay valid), then recreates every index and
    /// trigger the old table had, restores its `sqlite_sequence` row, and runs with `secure_delete = ON`. Refuses the
    /// tables in `rebuildDenylist`. Must run inside a migration (foreign keys deferred).
    static func rebuildTable(_ db: Database, _ table: String, createSQL: String, columns: [String]) throws
    static let rebuildDenylist: Set<String>   // taintOrder, message, memoryDoc, memoryShadow
}
```

Steps, all in the migration's transaction:
1. Refuse if `table` is denylisted.
2. Read the table's trigger and explicit-index SQL from `sqlite_master` (`tbl_name = table`, `sql IS NOT NULL`), and its `sqlite_sequence` row.
3. `PRAGMA secure_delete = ON`. Remember the old value and restore it in a `defer`, using the same FAST/OFF/ON mapping as `Store+ResourcePurge.swift:130-138`.
4. Execute `createSQL`.
5. `INSERT INTO <table>_rebuild (rowid, cols…) SELECT rowid, cols… FROM <table>`. The new table has no triggers yet, so `taintOrder` triggers can't fire twice.
6. `DROP TABLE <table>`, then `ALTER TABLE <table>_rebuild RENAME TO <table>`.
7. Re-execute every saved index and trigger SQL. A saved index that names a column the new table lacks fails the migration: the caller must drop it deliberately with a follow-up statement, never silently.
8. Restore the `sqlite_sequence` row (`INSERT OR REPLACE`; the row there is not an FTS table).
9. Assert the set of trigger names on `table` equals the saved set, and run `PRAGMA foreign_key_check(<table>)`; any row is an error.
10. Post-swap validation (DB1-R7, R8, R14): the table name must match a `type = 'table'` row exactly and the helper refuses outside a transaction; after the swap every view is prepared, every trigger is compiled by preparing (never running) a statement that would fire it, and a no-op modern-mode rename re-resolves the whole schema.

- X6a's `vX6a-measure-owner-counters` and S's `vS-canary-auto` should be written with this helper when they merge (their tables have no triggers today, so the observable result is unchanged).
- The golden test proves it: their trigger and index lines must be identical before and after.

## 6. How each security property is kept (*audit §6*)

| Property | DB-1's effect |
|---|---|
| Sticky item taint, taint order, first-record-wins PKs, singleton CHECKs | Untouched: no table changes. The golden test now **detects** a dropped trigger, PK or CHECK in any later migration; the rebuild helper **preserves** them. |
| Secrets never stored; redactor fail-closed | Untouched. Indexes add no columns. `secret` is not renamed. |
| Credential liveness | Untouched. The `turn_company_started` index may change Q20's plan (*audit §3.2*). `PRAGMA optimize` restores the better plan, and Task 5's plan test pins that `turnCredentialContext` uses an index on both tables. |
| Purge removes bytes | Untouched by the indexes. Purge already runs `secure_delete` and FTS `optimize`. New indexes hold purged text only if they index a purged column; none of the 16 indexes `text`, `body`, `title` or names. The rebuild helper adds `secure_delete=ON` to rebuilds, closing *audit §6*'s freelist gap for future rebuilds. |
| Restore only narrows trust | Untouched. `RestoreCarry` reads no index. A restored older snapshot runs the full migrator, which adds `vDB1-hot-indexes` like any migration. `Restore.validate`'s `hasBeenSuperseded` check is unchanged. |
| Old binaries can't write a newer schema | **New** (G1). |
| Evidence survives deletes | Untouched. The rebuild helper runs only inside the migrator (FKs deferred) and asserts `foreign_key_check`. |

## 7. Migration path, data loss and rollback

- **Existing installs.** The app or CLI opens the database. `Store.init(backupsDir:)` sees one pending migration, takes its verified pre-migration snapshot (existing behaviour), and runs `vDB1-hot-indexes` (CREATE INDEX only). No row is written, moved or deleted. A failure rolls the migration back and reports the snapshot (`StoreError.migrationFailed`).
- **Fresh installs.** The migration runs with the rest.
- **Rollback, three levels:**
  1. **Revert the build.** Binaries from before DB-1 have no newer-schema guard, so they open a DB-1 database and ignore the extra indexes and the extra `grdb_migrations` row. Nothing else is needed.
  2. **Remove the indexes** while staying on a DB-1 build: not supported. The migration is recorded, and dropping indexes by hand only costs speed.
  3. **Full restore:** `brahma restore <pre-migration snapshot>`. The snapshot predates `vDB1-hot-indexes`; restore carries trust forward as always.
- **The guard's own risk.** A DB-1 build refuses a database touched by a *later* build. That is the intended behaviour, and the message names the fix. Downgrading Brahma after a later migration now needs a restore instead of silently writing.

## 8. Roadmap fit

- **DB-1** is the plan delivered with this spec.
  - Additive, about 5 tasks, no behaviour change except the two refusals.
  - It can run as a side lane as soon as C merges. At the latest it must be in "measure", before "release", so released fresh installs carry it.
  - It must land **before R**, because R §6.4.7's schema guard is DB-1's G1, and R's parity tests should start from DB-1's schema.
- **DB-2** (after R, with P):
  - short write transactions: the CLI redactor load moved out of the write; `MemoryShadow.sync` batched per transaction; `createCompany`'s git moved out; busy waits over 1 s logged;
  - retention for `toolUse` activity rows, delivered inbox and notice rows, and ended quota rows, into the v2 warm tier (owner sets the windows);
  - column-targeted `company` writes in place of whole-row `updateCompany`.
  - It needs R's module split (the rules become per-module lints) and P's polling changes. Planned after R lands.
- **DB-3** (with X2/X8a and X7):
  - all runtimes reach company tools through the engine-side endpoint, so turns no longer open the database;
  - a read model plus an owner-command channel on R's socket for runner-hosted companies.
  - It needs the owner's D-R10 decision (*audit §9*).

## 9. Risks

- **Index write cost:** 16 more indexes on insert-heavy tables. `activityEvent` gains one partial index; `workItemEvent`, `turn` and `ask` gain one each. The benchmark's per-transaction cost is dominated by the fsync and the FTS trigger. Task 5's test records the benchmark shape in the commit message, not in CI.
- **Planner regressions without statistics** (Q20): covered by `PRAGMA optimize` and a plan test.
- **Golden churn:** every lane regenerates the golden when it adds a migration. That is the point. The regeneration command is in the test's failure message.
- **Freeze lint vs lanes in flight:** two one-line changes at merge (§5.2).
