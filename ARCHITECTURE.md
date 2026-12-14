# Sail Architecture

> The design and its contracts as they stand on main. Each contract row names the tests that
> prove it; a change to a contract changes the row and its tests in the same pull request.
> Working conventions are in `AGENTS.md`, the build, gates and release steps in `CONTRIBUTING.md`.

## What Sail is

Sail is to coding agents what Kubernetes is to containers: the orchestration layer for
agentic software development. It does not compete with Claude Code, Codex, or any other
coding agent. Those are the agents. Sail is everything around them: isolated environments,
spec-driven task management, cross-agent review, and multi-engineer coordination.

Sail's job is to coordinate agents. Writing code is the agent's job, and Sail does not try
to do it. Every feature is judged by whether it helps coordinate agents.

### Core value proposition

- **Isolated dev environments.** One Incus system container per project on bare metal,
  each a full Ubuntu 24.04 userspace with its own filesystem, network, and rootless Podman
  runtime. Isolation is hard: a runaway agent in one project cannot touch another.
- **Spec-driven task management.** Agent-native specs held in a SQLite control plane, with
  a status lifecycle, assignees, and dependencies. The model is flat and global, closer to
  Linear than to a project-nested tracker.
- **One shared source of truth across a team.** One main box holds the org's specs and
  project definitions. Every other engineer's box syncs them down and pushes its own work
  back, over pure SSH keys with conflict resolution. There is no GitHub in this loop and no
  central scheduler.
- **Cross-agent review pipelines.** When one agent writes the code, another can review it.
- **Remote operation.** Through the CLI (on the box or from a Mac thin client) and through
  Mast, the desktop client.

### Glossary

- **FDE.** Forward Deployed Engineer: the human operating coding agents at a customer. Each
  FDE has their own bare-metal box.
- **Box or host.** A bare-metal server running Incus, Podman, and the Sail control plane.
  Every FDE's box is a full working environment.
- **Main.** The one box designated the org's source of truth for specs and project
  definitions. A **node** is a box pointed at a main that syncs to it. A **standalone** box
  has no sync peer. Standalone is the default, and sync is opt-in.
- **`sail-api`.** The per-box control-plane service: a loopback HTTP API and event stream
  that the CLI, in-container agents, and GUI clients talk to. It runs as a systemd unit.
- **Client.** A thin machine, typically a Mac, that drives a box remotely over SSH and runs
  no control plane of its own.
- **Mast.** The desktop client (a separate repository): a thin client of a box's API and
  event stream for specs, rooms and reviews, and of its pty host for terminals and files.

## Topology: one main, many nodes

```
   Node box (FDE: mady)                        Main box (FDE: uday, org source of truth)
   ┌────────────────────────────┐             ┌──────────────────────────────────────────┐
   │ sail-api (127.0.0.1:7070)   │  sail sync  │ sail-api (127.0.0.1:7070)                  │
   │  SQLite control plane       │  over SSH   │  SQLite control plane (authoritative for   │
   │   specs / projects / files ◀┼─────────────┼▶  specs, projects, files, roster source)   │
   │   (local replica)           │ sail@main   │                                            │
   │  Incus containers (per      │  sync lane  │  Incus containers (per project)            │
   │   project) + Podman + agents│             │  + Podman + agents                         │
   └────────────────────────────┘             └──────────────────────────────────────────┘
         ▲                                                ▲
         │ SSH (gateway: sail@box, _gateway --fde-id)     │
   ┌─────┴───────────┐                              GUI client / browser, HTTP via a TLS reverse
   │ Mac thin client │                              proxy with passkeys, to sail-api
   │ sail (darwin)   │
   └─────────────────┘

  Specs, project definitions, and shared workspace files are reconciled between main and
  node. Compute is never scheduled across boxes. Each FDE runs agents only in their own
  containers. The star coordinates state, not execution.
```

A box's role is plain declared state in `host.yaml` (`SyncConfig`): `role: main`, or `role:
node` with `main: <ssh-target>`, or unset for standalone. `sail host sync --as-main` and
`sail host sync --main <target>` set it. Main never initiates. Nodes pull from and push to
main. Main failover is manual and out of scope for v1.

Main's database is the org. Back up `/var/lib/sail/sail.db` (`sqlite3 /var/lib/sail/sail.db ".backup
<copy>"`, or the file with sail-api stopped). Every database carries a catalog id
(`DatabaseCatalog`), random, minted with the database and kept by every upgrade and every copy of
the file, and main's welcome names it. A node records the catalog of the first main database that
welcomes it and refuses any other before anything moves (`NodeRound.admit`): "Main at <target> is
not the database this box synced with (catalog <old>, now <new>). Restore main's database
(/var/lib/sail/sail.db) from a copy, then sync again; or, to follow a different main on purpose,
run 'sudo sail init --main <target> --another-main', then sync again." A main older than catalogs names none and
could be any database, so it is refused too, before anything moves: "Main at <target> names no
database catalog, so this box cannot tell whether it is the database it synced with: upgrade main
('sudo sail upgrade' on main), then sync again." So a main set up again from a copy (`sudo sail init
--as-main`, the copy put in place of its new database, then `sudo sail migrate`, which also restores
the sail user's keys from it) is the same main to every node, which then pushes whatever it has not
pushed yet (work main took after the copy is lost with it); a main set up empty is a new org, and
its nodes refuse it. A main restored in place from an older copy keeps its box id, so its log sits
below the node's checkpoint: the node then walks every head again from the copy instead of reading
nothing and saying it is in sync. An address is not an identity: `sudo sail init --main
<address>` on a box that follows a main means its main is now at that address, and asks and
forgets nothing, so a main restored from a copy on a new box is followed there, and an empty main
there is refused as another database. Following a different main is its own act, `sudo sail init
--main <address> --another-main`: before anything changes it says what that does (everyone the
old main described but the box's own person removed at the first sync with their logins,
counted; the edits not yet pushed, counted, offered to the new main; the old main's rows kept)
and asks, or takes `--yes`; where nobody can answer it is refused with that text. Only it, and a
box that stops being a node, forget main's catalog. A copy taken before the release that mints catalog ids is minted a new one when restored,
so take a fresh copy after upgrading. Main is never rebuilt from its nodes.

## Module layout

Three Maven modules, Java 25, one native binary.

| Module | Package roots | Responsibility |
|---|---|---|
| `sail-core` | `auth`, `authority`, `common`, `config`, `engine`, `gen`, `harness`, `identity`, `pty`, `ssh`, `store`, `sync`, `webauthn` | Domain model and config records, the write rules (`authority`) and the actor (`identity`), the Panama-SQLite store, the sync engine and replicas, the pty session core, passkey and WebAuthn primitives, the SSH gateway tokenizer, the harness adapters, pure file generators, and the shared id, time and string seams. No CLI, no HTTP, no native binary. Its only external dependency is SnakeYAML Engine. |
| `sail-harness` | `engine`, `pty` | What runs beside an agent in its container and on the host for it: agent sessions and their halt, the run watcher, the in-container `spec` and event helpers, the hook renderer and the pty host. |
| `sail-infra` | `api`, `commands`, `engine` (plus `Main`, `Sail`, `SailVersion`) | The picocli CLI, the loopback HTTP control-plane API, the review loop and its reactors, and the host-side provisioning engines (Incus, Podman, ZFS and systemd drivers). It builds the GraalVM native binary `sail`. |

Coverage discipline: `ai.singlr.sail.api.*` is held to 100% line and method coverage under
JaCoCo, minus a documented exclude list of streaming and socket I/O classes that need fault
injection. The rest of the bundle has ratcheted floors set just under the actuals.

## Control plane: SQLite over Panama FFM

`sail server start` runs the control plane on the same bare metal that hosts the Incus
containers. Server and node are one process, and there is no separate node binary. It
normally runs as the `sail-api` systemd service rather than by hand.

- SQLite is the single source of truth, not git. Agents interact with specs through the CLI
  and API, never the filesystem.
- Access is Panama FFM directly over `libsqlite3.so.0`. JDK 25's finalized Foreign Function
  and Memory API calls the system SQLite directly: WAL mode, `foreign_keys=ON`, a 5 second
  busy timeout, and full-mutex serialized mode. There is no JDBC anywhere. `sqlite4j` was
  rejected for being single-threaded with no WAL. The wrapper (`store/Sqlite`) exposes only
  execute, query, and transaction, and is deliberately not a general JDBC driver.
- Specs are global entities, filterable by project, assignee, or status. The model is flat,
  closer to Linear than to a project-nested tracker.

### The store layer (`ai.singlr.sail.store`)

The `*Store` classes plus the sync, journal and messaging machinery, all over `Sqlite`:

| Store | Owns | Synced across boxes? |
|---|---|---|
| `SpecStore` | `specs` and their dependencies, repos and content | Yes, entity `spec` |
| `RoomStore` | `rooms`, the conversations: a spec's identity room and free-standing rooms | Yes, entity `room` |
| `MessageStore` | `room_messages`, immutable once posted | Yes, entity `message` |
| `ProjectStore` | `projects`, the definition plus attribution | Yes, entity `project` |
| `FileStore` | `project_files`, shared workspace files keyed by project and path; `materialized_files`, what this box wrote of each | Yes, entity `file`; the materialized record is local |
| `RunStore` | `runs`, every agent run with its lane, unit, principal and reservation | Yes, entity `run`, pushed only by the box that executes it |
| `ReviewStore` | `reviews`, `review_stages`, and `review_findings` as the projection of each review's content | Yes, entity `review`, its findings as content |
| `BlobStore` | `blobs` and their chunks, the content every synced content field names by hash | Content crosses by hash, fetched on demand |
| `FdeStore` | `fdes`, the human principals and roles | One-way, main to node roster pull, each row holding main's id |
| `FdeSshKeyStore` | `fde_ssh_keys`, SSH fingerprint to FDE | Local |
| `FdePairingStore` | `fde_pairings`, the public key and token name of each FDE's Mast pairing | Local |
| `EventStore` | `events`, the audit stream persisted from the bus | Local |
| `AuthSessionStore` | `sessions`, login and gateway sessions | Local |
| `TokenStore` | `api_tokens`, SHA-256 hashed with optional expiry | Local |
| `BoxCredentialStore` | the box credential interactive container sessions on a node present on the socket; none on main | Local |
| `WebauthnCredentialStore` | `webauthn_credentials`, passkeys | Local |
| `PendingChallengeStore` | `webauthn_challenges`, single-use ceremony challenges | Local |
| `EnrollmentTicketStore` | `enrollment_tickets`, one-time passkey enrollment | Local |
| `SlackThreadStore` | the Slack thread each spec's narration continues in | Local, main only |
| `ChannelStore` | `channels` and `channel_members`, channel membership and `read_through` watermarks | Local |
| `ThreadStore` | `threads`, `thread_participants` and `thread_reads`: threads, their participants and per-thread read state | Local |
| `ThreadMessages` | `messages`: a thread's history, a person's post and Sail's notes | Local |
| `ThreadAgents` | `threads.agent`, `agent_handed` and `direct`: the agent taking part in a thread and who directs it | Local |
| `TaskStore` | `thread_tasks` and `task_waits`: a thread's task, its claim and the claim's lapse (`TaskLapse`); the rules of a change are `TaskChange`, what a task waits for `TaskWaits` | Local |
| `TaskBoard` | the read of a channel's board over `thread_tasks` | Local |
| `InboxStore` | `inbox_items`: a person's inbox as they read it, its snooze and done, and the pass that ends snoozes; what the server puts in it as threads change is `InboxItems` | Local |
| `StreamLog` | `stream_events`, the strictly monotonic per-box messaging change log and `sqlite_sequence` position | Local |

The sync and journal support classes live in the same package: `ChangeLog` (the append-only
revision journal that is the durability spine of sync), `Revisions` (content-addressed
revision ids), `ConflictDetector` (a pure three-way merge), `ConflictResolver` (implemented
by the three synced stores), `SyncConflicts` (parked conflicts), `SyncState` (per-peer
checkpoints), `ExpiredRowSweeper` (hourly housekeeping), and `PushOutcome` (the CAS result).

The schema is one baseline and the migrations after it. `SchemaManager` creates both on a fresh
database in one transaction and stamps it `CURRENT_VERSION`; a database stamped with that version
opens as it is; one stamped with the baseline's version (`BASELINE_VERSION`, 1008, what 0.82.2 and
0.82.3 made) or a later one is walked forward in one transaction, each entry of
`SchemaManager.MIGRATIONS` after its stamp run and stamped, keeping every row; and any other is
refused with a remedy: one made by a release before the baseline is replaced (move it aside,
`sail init`), a newer one needs a newer binary. The live database survives every upgrade: the
baseline is frozen, and a change to the schema is one entry appended to `MIGRATIONS`, one version
on, never an edit, an insert or a reorder of what a release shipped, and a test seeds the release
before's database and walks it (`SchemaManagerTest` pins the baseline and each shipped entry by
digest, and holds a walked database to a fresh one's schema). `BoxDatabase.prepare` opens the schema on every daemon start and every
`sail migrate`, then lets a box that is not a node forget the scope main last named it.
`sail migrate` is how a release converges its box: it prepares the database
and on the box itself re-issues the host token, re-syncs the `sail` user's
`authorized_keys`, writes the host's drop-ins, holds Incus and reinstalls the pty session host, and `sail upgrade` runs the new
binary's `migrate` once it is installed, so new-release code does that as root. Host state
(the `sail` user's forced commands and the systemd units) names the installed binary,
`/usr/local/bin/sail`, so only that binary's migrate converges the host. Under a
`SAIL_DATA_DIR` override, migrate prepares the copy alone. Any other binary is refused before
it opens the database.

## The sync layer: one main, many nodes

This is the heart of multi-FDE coordination. Sync is opt-in, and a standalone box does
nothing here.

### The sync contract

Every invariant the sync layer holds, each stated so a test can prove it. A change to sync names
the invariants it touches and the tests that prove them; a scenario that breaks one is a bug in
the change that allowed it, fixed there. An invariant marked **open** has a failing reproduction
and the spec that closes it.

| | Invariant | Proven by |
|---|---|---|
| I1 | Every write on every box is made by exactly one bound `Actor`, whichever door it came through. | `ActorTest`, `OperationsTakeNoActorTest` |
| I2 | On a node only the box's FDE, its runs and FDE-less credentials write; any other credential reads. | `RoleRuleTest`, `NodeWritesTest`, `DeniedSyncTest` |
| I3 | Main and the node agree who the node is, and one box syncs as each FDE. | `NodeIdentitySyncTest`, `SyncServerCommandTest` (main's own FDE), `FdeCommandTest` (`release-box`) |
| I4 | Every run a box executes carries that box's handle as `node` and `owner`. | `BoxRunsSyncTest`, `RunAuthorityTest`, `RunStoreTest` (stamps; never another box's run), `SyncConfigTest` (one handle), `HandleChangeTest`, `JoinCommandTest`, `HostConfigSetCommandTest`, `HostSyncCommandTest`, `RoomWakeLaunchTest` |
| I5 | A node syncs only with the main database it first synced with, at whatever address it is given for it, until it is told it follows another (`--another-main`): a welcome naming another catalog, or none at all, ends the round before any row moves, "Already in sync" is said only after a round with the recorded one, and a log that is no longer the one the node read is walked again from its first head, however far it has grown since: beside each checkpoint the node keeps the last entry it read, its seq, id and rev, written before the page adopts anything, or that it read none, `Heads` names it, and main's `Tips` names each type whose log no longer holds that entry at that seq (`ChangeLog.holds`: an erasure of it still to page holds it, and so does `compacted_entries` naming that entry, which `ChangeLog.compact` keeps of each entry it drops and an erasure removes, never newer revisions alone; an admitted head between the read and the checkpoint does not; an id outside the session's scope is never held, so a mark tells a node nothing of it), as well as a log below the checkpoint. After a walk of every head of a database it synced with before, the node withdraws each row it heard from main that main no longer offered, its history kept and nothing pushed to rebuild main; one carrying a change main never took is refused with it, never offered. | `DatabaseCatalogTest` (minted per database, kept by upgrades and copies, the first main recorded), `SchemaManagerTest` (a database from before catalogs; a node from before marks walks once), `SyncStateTest`, `ChangeLogTest` (what a log holds at a mark; a seq compaction emptied is held only for the entry it kept), `SyncWireTest` (a node or a main from before marks names none), `SyncRpcServerTest`, `ScopedSyncTest` (a mark naming an id outside the scope is answered as one naming an id main never held), `ProjectStoreSyncTest` (a node adopting main's project takes main's creator; a push never moves it), `NodeRoundAdmitTest`, `MainRebuiltRoundTest` (an empty main under a new or the same box id refused with nothing moved either way; a main that names no catalog refused with nothing moved before the node recorded one; a main restored from a copy takes the node's newer work; one restored in place from an older copy is paged from the copy, also once it has written as many entries as it lost, or 50 after losing 50, and a project `migrate` imports into it reaches the node, its creator included; an erasure of the entry at the node's checkpoint is an ordinary round, and one that revised the read spec past history and compacted it still walks; a scoped node that read nothing of a type, and a round cut short between a page's adoptions and its checkpoint, still walk; either way the specs, rooms, projects and messages main lost leave the node, named once per type, in their history, a node's change to one refused and never pushed, a scoped node weighing only its scope, an ordinary round dropping nothing, a round that only withdraws reported as one that moved, a box meeting a database for the first time withdrawing nothing, a lost run under way here left and weighed again once it ends, a round cut short naming what it withdrew; a node from before catalogs records main's), `BoxRunsSyncTest` (a former main joining a new main withdraws nothing), `HandleChangeTest` and `SyncCliTest` (a box that stops being a node forgets main's catalog; a new address for its main forgets nothing, `--another-main` does), `MainRebuiltRoundTest` (an empty main at the main's new address refused, nothing forgotten; the main restored at a new address admitted with every login; another main followed only through the flag), `JoinCommandTest` (only `--another-main` says, asks or takes `--yes`), `NativeFleetIT` (an empty main set up again at the node's address; one restored from a copy; one restored in place from an older copy, the node holding main's rows after one round; one restored in place that writes more than it lost before the node syncs, the node equal to main after one round) |
| A1 | Who may write a synced row is one rule per type in sail-core; the same write gets the same refusal kind and code at every door and on main. | the rules: `SpecAuthorityTest`, `RoomAuthorityTest`, `ReviewAuthorityTest`, `RunAuthorityTest` (a run is created only for the owner of the spec or room it names, on every lane), `MessageAuthorityTest`, `WriteAuthorityTest` (files and project definitions, the table's rows alone; a rename also purges the old name, an admin's); the doors: `NodeWritesTest` (one refusal — kind, code, message and fix — through an API token, a passkey session, a gateway session, the box credential, a run and a room run; the terminal keeps its own text), `AuthorityAuditTest` (a viewer's edit over HTTP as on the host CLI; a room's delete and its membership; a spec born over its owner's room at the door as on main; a merged resolve), `SailOperationsSeamTest` (a resolve: adopting main's side decides nothing, keeping or merging is an edit, on the socket and both web lanes), `CatalogAuthorityAuditTest` (the host CLI's catalog edit, project files and rename), `AdhocDispatchTest` (ad-hoc runs), `OneDecisionTest` (spec edits, posts); main: `PushAuthoritySyncTest` (a pushed run on another FDE's spec is denied, and so is one naming its own spec and another member's room; one ahead of a spec its box made lands), `DeniedSyncTest` |
| A2 | No code path writes a synced row without its rule deciding it: a pushed revision at main's commit, every other write at the journal, each exactly once. | `JournalDecidesEveryWriteTest` (every public store method that reaches the journal, read from the stores' bytecode, is refused on the CLI, API, agent and room lanes and leaves nothing; a revision never admits itself; a refusal swallowed inside a transaction still rolls it back; a pushed revision is not decided twice), `OneDecisionPointTest` (in every module's classes only the journal and the message store append a revision, only they ask a write rule, and only main's commit takes a store's rule), `RevisionJournalTest`, `SqliteTest` (a doomed transaction); an operation's rows commit together or not at all: `GlobalSpecOperationsTest` (an update with its wake; the move to done; a delete), `ReviewOperationsTest` (a follow-up with its links), `BuildDispatchCoverageTest` (a dispatch and a restart: reservation, reset, claim, supersede), `SpecPruneTest` (a restore with its room) |
| A3 | An event, hook or reactor never makes the machinery do what its sender could not. | the rule: `EventAuthorityTest` (every listed type and rule; every unlisted type refused; a run decides what its event is about and its spec whose it is; only this box's FDE reports what this box observed); both doors with the real subscribers behind them: `EventDoorTest` (a member's stop, completion, failure and review evidence for another member's spec, run or room never reach the bus, so the spec stays, the run stays and the reconciler still rescues; a run a member pushed is no key to another member's spec; an owner is not taken at their word for what this box observed; an owner's retelling and an admin's report land; a run publishes only its hooks; the server's clock, publisher and stored message replace the sender's); every real publisher through its own code path: `EventPublishersTest` (the host CLI's dispatch, restart, ad-hoc run and stop, the watcher's stop, a node's sync announcement, main's sync bridge relaying as the FDE who pushed, and refusing a pushed run on another member's spec); the socket's scoping to the credential's run: `LocalApiRouterTest`, `AgentPrincipalLifecycleTest` |
| A4 | Local prune and main's erase-on-request ask one erase rule, and only main writes erasures. | `EraseAuthorityTest` (a project purged whole never waits for a run; anything narrower does), `EraseRequestTest`, `SpecPruneTest` (a purge takes a project's runs, going or not) |
| T1 | Every box records the same author for the same revision, and a revision names only whom its writer may write as. | `PushAuthoritySyncTest`, `CreatorSyncTest` (a revision main recorded with no author), `WireAuthorSyncTest`, `ConvergenceSyncTest` (a resolve holds main's revision under main's author, a deletion's included), `ConflictOperationsTest`, `MessageSyncTest` and `ReplyChainSyncTest` (a message under its poster), `ProjectSyncTest` (a rename's deletion under its deleter), `NativeFleetIT` (change-log heads) |
| T2 | A spec's and a room's creator is written once, restores included, and every box holds the same one. | `PushAuthoritySyncTest` (spec and room restores), `ConvergenceSyncTest` (restored and re-created on another box), every sync test through `SyncBox.assertEqualToMain` |
| T3 | A record's times are its author's: a revision carries when its entity was created and when it was made, and an archived or cancelled spec's when it entered that status, outside the comparison, and every box applying it, on every lane, writes them verbatim — except that main keeps the creation time of a row it already holds, whatever an offer carries, and its answer carries it back, so a row from before the times converges on main's; a merge takes the status time from the side whose status it keeps, so every box holds the same `created_at`, `updated_at`, `archived_at`/`cancelled_at` and board order for every spec, project and room; a merge offered to main, a rebase, a resolve, a restore and a project rename are stamped when they are made; a conflict shows and merges no metadata. | `RecordTimesSyncTest` (made on main or a node, edited, archived, one priority from three boxes, a project and a room made on a node, an archive edited before it syncs, concurrent archives, an archive merged with an edit elsewhere, a body edit, a room made on two boxes and merged, a row from before the times, a merge offered to main, a restored room, a room revision from a box before the times; times alone never conflict, for specs and rooms), `ConflictDetectorTest` (the status time rides with the status), `ConflictMergeTest` (no metadata shown or merged), `SpecStoreTest` (a rename's revisions stamped), `ProjectStoreSyncTest`, `SchemaManagerTest` (the status times are the transition's revision's), every sync test through `SyncBox.assertConverged` (a version carries its times), `NativeFleetIT` (spec times on main and two nodes over ssh) |
| L1 | Every offer settles within a bounded number of rounds; no type's round fails forever. | `LivenessAuditTest` (posts, born-in specs, reviews, oversized files, a commit that throws beside an accepted offer, an erased project, a room deleted after or before its sync; every settlement within a stated number of rounds, ending equal to main), `SyncRpcServerTest` (a throwing commit is that offer's refusal), `SyncContentFailureTest` |
| L2 | Main refuses, rather than decides, only while what it needs will arrive by sync order. | `LivenessAuditTest` (a reply whose parent main has not taken is refused with it, never denied), `DeniedSyncTest`, `MessageSyncTest`, `SpecAuthorityTest`/`MessageAuthorityTest` (main's `Decidability` reads pending, never denies) |
| L3 | A node holds back what main cannot decide yet instead of failing the round. | `LivenessAuditTest` (a born-in spec behind its room is withheld, not refused; an agent's spec, room, file and review land in the round its run does), `DeniedSyncTest`, `PushAuthoritySyncTest` |
| L4 | Main's version, by denial, pull or merge, never removes or rewrites a run or review still running here. | `BoxRunsSyncTest` (pulls, converged versions, merges, lost answers, another box's run and review), `DeniedSyncTest`, `PushAuthoritySyncTest` |
| L5 | A run whose process is gone is finished on the box that ran it: by its watcher's stop, or within one reconciler pass of no watcher being left. | `MissedStopReconcilerTest`, `MissedStopsTest`; re-stamped runs: `RunTrackerTest`, `StopOperationsTest`, `AgentLogStreamerTest`, `WatcherRearmerTest`, `RunPresenceEmitterTest`; reviewer and fix runs, reconciled as a build is once no watcher is left to report them: `ReviewLanesTest` (a reviewer that exited while the daemon was down; a fix agent that exits unwatched), `ReviewLoopRecoveryTest` (a run its watcher still covers is left to it; a run whose container stopped) |
| L6 | Offers main committed in a round that then failed converge next round, with no conflict and no second revision. | lost answers, merged offers and deletions included: `LostAnswerSyncTest`, `ProjectSyncTest`, `BoxRunsSyncTest`; a refused batch: `LivenessAuditTest` |
| C1 | After one round per box with no new writes, every replica equals main: fields, author, creator, revision, tombstone, erasure. | `ConvergenceSyncTest` (every deletable type restored after an adopted deletion, resolves, rooms re-created), every sync test through `SyncBox.quiesce` and `SyncBox.assertEqualToMain`, `NativeFleetIT` (change-log heads); reviews with their findings: `ReviewFindingsSyncTest` (two iterations, a dispute and a resolution reach main and every box alike; a denied review adopted as main's exactly), `ReviewSyncTest`, `PushAuthoritySyncTest` |
| C2 | State that never replicates is removed only with its entity's erasure or by the box's own action, never by adopting main's version. | reviews hold no such state: a review's findings and its follow-up links are its synced content, so adopting main's version loses nothing (`ReviewFindingsSyncTest`: a follow-up's links survive its spec's delete and restore on every box; `ReviewStoreTest`: the projection is written only from the adopted content) |
| C3 | Whether a disk copy is this box's output or a person's edit is decided without retained history. | each box records what it wrote or published, box-locally (`MaterializedFiles`, through `FileStore.copyOf`): `FilesAuditTest` (a copy main wrote is refreshed, and a deletion removes copy and record, after more pushes than history keeps and a compaction; a hand edit and a hand revert are kept; a mode-only change survives the same; every scenario ends converged), `FileStoreTest` (every version in flight until one lands, then that one alone; an undecided copy; a publish recorded; the record goes with an erasure and moves with a rename), `FileMaterializerTest` (a write that died before moving the file; an undecided copy kept until a version this box writes lands in its place), `MaterializedFilesSyncTest` (the record never reaches a node or the change log); compaction through the sweep and `sail sync gc`: `RetentionSweeperTest`, `SyncCommandTest`; `sail project files add` and `pull`: `ProjectFilesCommandTest` |
| C4 | Work only this box held leaves only by main's denial or erasure, kept in the change log and announced, by its owner's act, or with a project an admin revoked from the box (S4), announced and not kept. | a gone dependency's offer, re-homed or withdrawn and announced (`Settlement.Settled`): `LivenessAuditTest`, `ConvergenceSyncTest` (a denied run's agent's spec edit), `ErasureAuditTest` (a denied offer's content; a member's and an admin's child of a pruned room re-homed and landed); a review main never took, withdrawn with its findings kept in the change log and announced: `ReviewFindingsSyncTest`; files: no box republishes a stale copy or resurrects a deleted file by mistaking its own output for a person's edit, nor overwrites a person's edit by the reverse, and a person's copy is published once: `FilesAuditTest`; an erased file's copy stays with its project and its record goes with main's erase, a node's adoption and a node's prune: `FilesAuditTest` |
| C5 | A box takes a spec or room only into a project its catalog holds within the scope main grants it: a birth, a move or a restore into any other is refused before anything is written, for every write a box decides as its own (main's word and the box's own machinery are not asked); main denies such a pushed row as gone and the node keeps it, offering it again — unless the project lies outside the pusher's scope, which the scope rule answers naming nothing of main's catalog; a row staying in its project is never refused, and one in a project the node made waits for main to take the project. Only a node is scoped: on main or a standalone box that scope is every project, whatever it last heard as a node, decided from a whole `host.yaml`, never from one absent or half written. | `UnheldProjectTest` (the refusal, its list and a scoped node's grant line; a project held beyond the scope; a move; a restore; a legacy row; a room; main's and the machinery's lanes), `UnheldProjectSyncTest` (a forged row denied every round and kept; a scoped pusher hears only the scope rule; a restore over main's tombstone; a project the node made; an edit of a row main holds), `ScopedSyncTest` (a project row main holds but the pusher is not granted), `SailOperationsSyncTest` (the door's code and message), `HandleChangeTest` (a box leaving the node role forgets its scope; a renamed node keeps it), `SyncCliTest` (main's and a standalone box's migrate, and the migration every start runs, forget a scope a role change left behind, a node's keeps it, one that starts while a node rewrites its identity, or finds `host.yaml` gone or empty, leaves the scope), `HostProvisionerTest` (a re-run `host init` keeps the sync identity, and an identity change that finished while it ran), `HostYamlTest` (any other rewrite of `host.yaml` waits out an identity write and keeps it) |
| C6 | Sync's notices are true and each prints once per round: no box enters a project nobody asked for, so a fresh node drops nothing; parked conflicts are a warning, and the round exits 0. | `MigrateCommandTest` (a migrated database holds no project), `SyncCommandTest` (a round's summary repeats no notice; the conflict line), `ScopedSyncTest` |
| E1 | An erased id is never written again on any box; what belongs to it goes with it; a node removes only what main never acknowledged. | `ErasureTest`, `ErasureSyncTest`; a prune racing a born-in spec, on an admin and a member node: `ErasureAuditTest` |
| S1 | A scoped node holds exactly the rows of its granted projects: no row, erasure, blob or roster email of another project reaches it over any wire. | `ScopedSyncTest` (every type from an empty node; a blob fetched by hash and a chunk no served manifest lists are refused; an erasure reaches the nodes that held the row and no other; a version main took in a project since revoked is neither handed back nor its content served; an offer names only content its session sent or was served, and a scoped session is asked for every blob and chunk it announces, held on main or not), `ScopedSyncServerTest` (the roster of those who share a project, each with the email they commit under, and the bare ids of everyone else; no assignee disabled; a scoped node withdraws whom main no longer shows it and removes, with their credentials, only whom main no longer holds, never its own FDE), `NativeFleetIT` (real processes: rows, heads, blobs and roster) |
| S2 | A scoped actor reads and writes inside its scope on every box; a write outside it is refused in the journal, on every lane, before the type's own rule. | `ScopeRuleTest` (a create into a hidden project is a project not found; a write over a hidden row says only that the id is taken; specs, posts, files and catalog rows on this box's lanes; a write over a review is decided by where the review is filed, wherever its spec is now; a prune), `MessageStoreTest` (a conversation is read message by message by the project each was filed under, the page as long as its limit of what its reader sees; a reply answers only a message its writer may read), `ScopedSyncTest` (a forged push, a project row, an erase request, and one for a spec moved into the scope whose earlier review is not; a row is born naming only what its pusher may see: a spec into or over a conversation outside the scope, a room over one, a run of a spec or room outside it, none told whose it is), `EraseAuthorityTest` (a scoped owner erases a spec only when all that belongs to it is inside the scope), `ScopedReadsTest` (every read route under `/v1` answers a scoped caller byte for byte the same whether or not another project exists, held complete against `Operations`; a write into a hidden project is a project not found and one addressed to a hidden row meets what a missing row answers; the terminal door; a run sees its owner's scope; a spec is born neither into nor over a hidden room; a spec moved into the scope shows nothing of the room and run it left behind, nor any review written before the move, its findings, their count or a follow-up drafted from them, and is not its owner's to prune, rehearsed or real, while anything belonging to it is filed outside the scope; a room's refusal names only the specs its reader sees; every write route that addresses a row answers one of a hidden project as one nobody holds, held complete against `Operations`; a moved spec is neither seated in nor restored to what it left behind, and shows no question asked in the room it left, nor is a message of that room announced under the spec's project; a run never names the owner of a spec that left the scope; a spec moved into the scope brings none of the talk held in the project it left, through its room, its page cursors, its open question or a run's inbox; a run is delivered nothing of a project its FDE no longer holds; a scoped owner's write on its spec rewrites no review filed outside its scope), `BuildDispatchCoverageTest` (a scoped caller dispatches no spec whose earlier review is filed outside its scope, and its prompt carries no talk filed outside it), `ReadFilterTest` (the read filter; an unrestricted read never asks a row's project), `SseHandlerTest` and `AgentLogStreamerTest` (the event and run-log streams; a scope changed while a run-log stream is open), `OpenStreamRecheckTest` (an open event stream follows a grant and a revoke from the next event a second later, asks once per second, and ends when its FDE is removed or disabled), `ConflictOperationsTest`, `ScopedRosterApiTest` (a session and a token of a scoped FDE both resolve to a scoped caller), `NativeFleetIT` (the gateway's `spec list` with a scoped node's key) |
| S3 | Main decides scope alone, from its grants and the project each change head carries, and remembers nothing of what it sent. | `ScopedHeadsTest` (every type's head carries its project from its first write, through a deletion, a withdrawal, an erasure and a purge; a review and a message stay filed where they were first written when their spec moves and they are written again; the backfill), `MessageStoreTest` (a reply is filed with the message it answers), `ScopedSyncTest` (a thousand foreign heads are paged past by their heads alone, no row loaded, and the checkpoint reaches main's tip), `ProjectScopeTest` |
| S4 | A grant shows after the next round; a revocation removes the project in the same round with its container and directory, unpushed work included, announced once and counting the unpushed rows only when there are any; a narrowing revokes every project it does not grant, and a widening grants every project. | `ScopedSyncTest` (a grant resets the checkpoints and what was held re-adopts unwritten; a revocation with nothing unpushed says so; a revocation drops rows, history, heads, offers, requests and content at the round's start; a project with a run under way here is kept until the run ends; what was erased or deleted before the node first synced leaves with its project; with a spec moved each way between two projects, a revocation takes what main files under the project and leaves what it files under the other, and the node equals main within its scope; a thread begun before its room moved arrives and leaves whole), `SyncScopeTest`, `ScopeChangeRoundTest` (a narrowing and a widening through a whole round; a container Sail launched deleted and one it did not kept; a workspace Incus lists without its keys while it stops never taken for a project; an instance named after a leaving project carrying a workspace's keys kept; one no longer the project's own when re-read under its lock kept; one whose lock another change holds left to the next round; an unreachable Incus leaves the container to the next round; a run under way keeps both; an out-of-scope project's leftovers taken by the first round; an unchanged round's one `incus list`, and none unscoped), `ProjectTeardownTest`, `ScopeTeardownIT` (a real Incus daemon), `WorkspaceIT.aWorkspaceMadeAndStoppedOnANodeWhileItsRoundsRunIsStillThereWithItsKeys`, `NativeFleetIT` (an FDE that joined unscoped narrowed in place, keeping its key) |
| S5 | An unscoped FDE is untouched: a fleet with no scoped FDE behaves as it did. | every sync test, unchanged; `ScopedSyncTest` and `NativeFleetIT` (an unscoped node beside a scoped one equals main), `ScopedSyncServerTest` (the whole roster, with emails) |
| S6 | A welcome that names no scope is an unscoped FDE's: the node holds every project. | `SyncWireTest` (a welcome naming no scope; a key this build does not know), `ScopedSyncTest` (a welcome naming none after one naming an empty scope pages everything), `NativeFleetIT` (two scoped nodes are each sent only their scope and drop the project main revokes) |
| S7 | Scope fails closed: an FDE added or narrowed scoped sees nothing until granted, a session naming no FDE receives nothing, a head of unknown project reaches unscoped nodes only, and a request whose auth stamped no scope reads none. | `ScopedSyncServerTest` (no grant; no token, a blank one and one never issued), `ScopedSyncTest`, `ScopedHeadsTest` (a head pruned before heads carried a project stays unknown), `SyncWireTest` (a scope key that names nothing readable grants nothing), `ProjectScopeTest` (an admin is never scoped; a widening forgets the grants), `FdeCommandTest` (a narrowing keeps the FDE's id and every credential, commits with its grants or not at all, and is refused for this box's own FDE and an admin) |
| S8 | A refusal for scope carries nothing of main's: it names the id, no snapshot and no rev, and is decided before the erasure and staleness checks. | `ScopedSyncTest` (a row still held after a revoke, an id main erased, a message, an id taken in another project: denied with no version, the node withdraws its own, and a denial by another rule carries main's version only inside the scope) |

Every test in the `sync` package that drives a round between boxes ends each scenario by
quiescing every box and asserting each replica equals main — fields, author, revision, head kind
and the merge base it descends from — so a divergence cannot pass unseen: `SyncBox.quiesce` and
`SyncBox.assertEqualToMain`, together `SyncBox.assertConverged`; `SyncBox.assertConvergedWithin`
settles a fleet of boxes round by round first, counting a refusal or a settlement as unsettled.
No scenario is excepted from equality: every entity converges. The fleet lane (`NativeFleetIT`)
asserts after every scenario's final round that every box's change-log heads (id, rev, kind,
author) equal main's for every type.

### Scope: which projects a box holds

An FDE sees every project unless main's roster scopes it (`fdes.scope = 'granted'`, set by
`sail fde add --scoped`, or later by `sail fde update --scoped [--grant <project>]...` in one
transaction with the grants it names; `sail fde update --unscoped` sets it back and forgets the
grants, so a later narrowing grants only what it names), and then exactly the projects main granted it (`project_grants`,
box-local on main like `fde_ssh_keys`; `sail fde grant` and `sail fde revoke`). That set is a
`ProjectScope`, the fifth component of every `Actor`, the value the audience is decided from: a
row in hand is read through `ReadFilter` and a query filters by `Access.audience`, so every door
asks one audience and none keeps a list of projects of its own. A row of no
known project is admitted by an unrestricted scope only. The scope is resolved with the
role, by the one rule every door asks (`RoleRule.principal`): the API's session and token
authentication, and with them the SSH gateway's commands, the host CLI, the socket, the terminal
and main's `_sync` server, which serves no session that no FDE stands behind. Main's own FDE (an
admin, and so never scoped, whatever the roster says of it) and a box's machinery see every
project, and so does every actor on a node: a node mirrors no scope and decides no visibility. It
holds what main sent and drops what main stops sending. The host CLI's operator, the host token,
a machine token, the box credential and a run acting for no FDE see what the box's person sees; a
run's principal sees what the FDE it acts for sees.

**Heads carry their project.** `change_heads.project` is written with every append from
`ChangeLog.projectOf`, the one derivation: the `project` a spec, room or run names, the one a
file's id begins with (a file's synced state is its content alone), a project's own id, and
for a review or a message the project of its parent's head, its spec's or its conversation's,
as that parent stood when the review or message was first written: neither names a project
itself, so its head is filed once and a later write of it never files it anew, where a spec,
room or run is filed again whenever it names another project. A spec moved between projects
therefore leaves its earlier reviews where they were written, however often they are written
again (a re-dispatch supersedes them); a review begun after the move is the new project's.
A reply is filed with the message it answers, before its conversation is asked: a thread is
one project's wherever its room has moved since. A reply must hold the message it answers
(`room_messages.reply_to`), so a reply filed apart from it could neither reach a node that
is not sent the other nor stay on one that loses it; filed together, a thread arrives and
leaves whole.
A state that names none (a withdrawal, a deletion of a row the box never held) keeps the
project the head already has, and `erase` and `purge` carry it across the erasure row, which
has no snapshot to read. A node files what it adopts under the project main's head names,
which every entry carries across the wire (`SyncWire.Entry.project`, `ChangeLog.fileUnder`),
and never under one it works out itself: a tombstone or an erasure of a row it never held
gives it no head to keep a project from, and a review's project is its spec's at the moment
main wrote the review, which is not where the node finds that spec once it has moved. So a
node and main agree, head for head, on which project a row leaves with.
A column and not a join, because a pruned row has no row to join, yet
its erasure must reach the nodes that held it and never one that did not.

**Main's sync server** decides everything from the session's actor and the heads:

- a page passes over a head the scope does not admit without reading its row, and `next`
  moves to its seq all the same, so a page may be empty yet not the last;
- a `Need` omits an id main holds outside the scope exactly as one it does not hold. The node
  then offers it as new, whatever it once heard of it (`ScopedLocalReplica.unseen`), and
  main's denial withdraws it there. What main took from the node earlier (`accepted`) is the
  one answer read from history and not the head, so it is handed back only when that version
  is itself of a project in the scope: a row that moved into the scope since is answered with
  its current state alone, and the older version's content is never the session's to fetch;
- a blob is the session's to fetch only once an entry main sent it referenced it or the
  session sent it whole, and a chunk only once a manifest it was served listed it;
- a hash is no licence to the bytes behind it. Main asks a scoped session for every blob it
  announces and every chunk of it that the two have not shared this session, held on main
  or not (`SyncRpcServer.receiveContent`): answering which hashes main holds would tell the
  session of content outside its scope, and taking a held chunk as sent would let a manifest
  stand in for bytes the session never had. An offer that names content the session neither
  sent nor was served is refused before it is decided, so a hash learned elsewhere is never
  written into a row main then serves. A scoped node therefore sends again the content of a
  row it changes when main already holds it; an unscoped session is asked only for what main
  lacks, as before;
- the roster is everyone `FdeStore.visibleTo` shows (whose own scope admits one of the
  principal's projects, and the principal), each row whole: handle, name, role, status and the
  email they commit under, since one of them may own a workspace there; and every other person
  main holds as their main id alone (`{"id": …}`), nothing else, so the node can tell a person
  main removed from one it no longer shows. A person withdrawn there has their name and email
  cleared again;
- a push is decided for scope first (`ScopeRule.pushed`), before the erasure and staleness
  checks that would otherwise answer about a row the pusher may not see, and its denial
  carries no version; an erase request for an id outside the scope is answered as one main
  does not hold.

**Erasing** takes a spec with everything that belongs to it (`Erasure.closure`), and the walk
follows links, not projects: a spec moved between projects left runs, reviews and its room
in the one it came from. So the one rule both doors ask (`EraseAuthority.spec`: the API's
prune, rehearsed or real, and main's answer to a node's request) refuses a scoped owner a
spec whose closure holds anything filed outside the scope, whole and naming none of it
("Pruning spec 'x' would erase work outside your project scope."); an admin, never scoped,
prunes it. What the box holds no history of, a room the spec never minted, is nothing to
protect.

**The journal** asks `ScopeRule` ahead of each type's own rule, on every lane: what a write
is made over is answered only as a taken id, a project the write itself names as one that
does not exist (`OUT_OF_SCOPE`, a 404 to an API client), and one it reaches through a parent
is not named. A row is born naming only rows inside the scope (`ScopeRule.bornBeyond`): the
conversation a spec is born in and the spec or room a run works are read by the type's rule
for who owns them, and its refusal says so, so a named row filed outside the scope is one
that was not found before that rule is asked. A room is read here as its conversation, which
is its spec's where no room was minted. A spec and the room on its id are one conversation,
so the birth of either over a conversation outside the scope is answered as an id that is
taken, and a scoped actor's spec never adopts a room it cannot see.

**The node** brings itself in line at the start of every round (`NodeRound.rescope`), before
anything is offered or adopted. Every project it holds a head of that the welcome's scope
does not admit is dropped whole (`Erasure.dropLocal`: main's full walk and whatever else its
history files under the project, each row with its conflicts, box-local rows, entries, head
and offer, erasures included; nothing is journalled), and the round's collection frees the
content. What the walk reaches that a head files under another project stays: a spec moved
into the dropped project left its room, its thread and its runs in the one it came from,
which main still sends the node and, their heads being behind its checkpoints, would never
send again. A thread is never split so, a reply being filed with what it answers. It is decided from what the box holds, never from what it was last told, so a drop
put off by a failed round or by a run still under way here happens on the next round that
finds it. So does the content of a row main denied after a revoke: its `denied` tombstone
keeps the row's last state, so its blobs stay referenced until the next round's start finds
the head still filed under the revoked project and drops it, content included. A scope that admits a project the recorded one (`sync_scope`) did not resets the
node's checkpoints (`SyncState.reset`), since the project's history sits below them. A
welcome naming no scope records every project.
A narrowing is therefore a revocation of every project it does not grant, and a widening a
grant of every project; the node needs to know neither which command changed its scope nor
when.

**What else a scoped node holds** follows the same scope, decided from what the box holds and
never from what a round dropped, so what a failed round or an unreachable Incus left
behind is brought in line by the next round, with no migration. Its
roster is exactly the one main lists to it: an FDE main stops listing is removed with its
box-local credentials (`FdeStore.removeUnlisted`), so the box keeps neither its name nor its
email; the box's own FDE is never removed, and one main lists again arrives as a new row with
no credentials. The round's last step (`SyncOperations.tearDownOutOfScope`) takes off the box
each project the scope does not admit and the box holds no head of: its
`~/.sail/projects/<name>` directory, and its container, workspaces and template, through
`ProjectTeardown`, the seam `sail project destroy` without `--purge` tears down through. Each
instance is told positively by the keys Sail wrote on it: a project's own container carries
`user.sail.project` of its own name from its launch (`BoxInstances.Instance.projectsOwn`, kept
through a rename). An instance with a workspace's keys is only ever its project's workspace;
one with no project key is never deleted, whatever device it carries; and one whose project the
box holds is never touched. Each is deleted under its lock, the one a workspace's make, entry,
stop and delete hold, read again immediately before: one whose lock is held is left to the next
round, and one that no longer reads as part of the leaving project stays. An instance Incus
lists without its config, as it lists one it cannot render (for a moment while it stops), is
left as it is and nothing is said of it. A container Sail did not launch is never touched, and
is named once, in the round that drops its project. One `incus list` serves the round, one
`incus list ^<name>$` is asked of each instance to delete, and an unscoped box asks Incus
nothing. When `incus list` fails
(an unprivileged `sail sync`), nothing is deleted and the round that dropped a project says
the next round that can reach Incus deletes its container. A project kept for a run under way
here is still held, so it keeps both until the round after the run ends.

**Main's API** has no single read seam, so one read filter (`ReadFilter`, the Read rule asked of
each row where it is filed) is applied in each read:
a row outside the caller's scope is the same not-found a missing row is, a list leaves it
out, and an open event or run-log stream asks its caller's authentication again through the
door it opened with (`StreamRecheck`), before an event or a heartbeat once a second or more has
passed since it last asked: a grant, a revoke or a demotion holds from that event on, and a
caller that no longer authenticates (removed, disabled, its token or session revoked) ends the
stream with an `error` event saying why. The lookup an
operation addresses a row by is the same for a read and a write, and comes before any rule
that would say whose the row is, so a write addressed to a hidden row meets a missing one,
code and message, before the journal is ever asked: seating or dismissing a room's member,
stopping a run, drafting a follow-up, restoring a spec or pruning one. An event a client
publishes about work outside its scope is decided as one about work this box does not hold
(`EventDoor`), and a message is announced under the project it is filed in, its room's, to
no sender whose scope does not admit that project. A row shown with another row's fields is not that row's licence to them: a
spec's wake, engagement and open question are its room's and its latest run is a run's, each
of its own project, which a spec moved between projects left behind, so each is read through
the filter too; a member is seated through a spec only when its caller may see the room the
spec lives in, a spec is born into a room only when its caller may see that room, a revision
made in another project is one the spec's history does not hold, and a run names the owner
of the spec it worked only to a reader who may see that spec. A review is read by the
project its own head is filed under (`ReviewStore.projectOf`), the one sync pages it by and a
revocation takes it by, never by where its spec is now: a spec moved into the scope shows
none of the reviews written before the move, by id or in its list, counts none of their
open findings, and drafts no follow-up from them. A message is read the same way, by its own
filing (`MessageStore.projectOf`), and a conversation is not one project's: what was said in
a spec's room before the spec moved stays in the project it left. So every read of a
conversation asks the predicate of each message inside its query (`MessageStore.readable`),
where a page's limit counts only what its reader sees: a room's page and its cursors, a run's
inbox, a room's latest message and its open question, and the talk a dispatch puts in an
agent's prompt. A run's credential outlives a revoked grant and its scope does not: the
local socket resolves the run's actor on every request, and the run it addresses is looked up
through the same filter, so a run whose FDE lost the project is answered as a run nobody holds. A
read reads as the actor
its door bound (`Actor.reader`); one no door bound an actor to is the box's own machinery
describing what the box holds, and sees every project. The HTTP and local-socket routers bind
their caller before they route, and a run's principal carries its owning FDE's scope. Every host
command runs through the one command line `SailCommandLine` builds, which reads as the box's person
(`Actor.readingAs`), resolved at the command's first read, so a command that reads nothing needs
no placed person. Only five commands read as the box, each named with its reason: the server,
`sync`, `sync status`, `migrate` and `upgrade` (`SailCommandLineTest`, which also fails a command
line built anywhere else). The commands that read the catalog read it as the box's person; the
container verbs (`project start`, `stop`, `switch`, `containers`, `logs`, `exec`, `shell`,
`connect` and `project snapshot`) act on this box's containers by name with its own privileges,
which its root shell already has, and never consult the catalog.

**A write over a row** is decided by where that row is filed (`ScopeRule`, reading the head
as a push over it is decided), so a review or a message is no more a scoped actor's to
rewrite than to read once its spec has moved, by its id or through its spec. A write that
reaches reviews through their spec does not get past that: a dispatch, which must close every
review of the spec's earlier attempts or the loop would read the last of them as its own, is
refused whole while one is filed outside its caller's scope ("Dispatching spec 'x' would
close a review outside your project scope."; an admin dispatches it once), and resolving
findings as a spec reaches `done` passes over a review its actor could not read.

Known edges. A spec moved between projects is the one row that moves: a review whose spec
left the scope is read there and refused any decision (the decision would move a spec the
actor cannot see), a room that kept a spec which moved away names that spec's owner among
those who may post there, a review the loop begins after the move carries forward the open findings
of the last one before it, and a review a scoped owner could not read keeps open what the
spec shipped with until an admin marks the spec done. A room wake reads the conversation as
the box's own machinery, so the prompt of an agent woken on main carries all of it: main's own
FDE is taken to be unscoped.
A project rename is a new project to a grant, and the rooms, runs, reviews and
messages recorded under the old name keep it. A row an unscoped actor moves out of a scoped
node's project stays on that node, as it was, until the node edits it or loses the project.
A box's own events
(a sync that degraded) carry the stand-in project `sail`, so they reach unscoped readers
only.

### What syncs, and how

`sail sync` runs one bidirectional reconciliation per registered entity type, in the
registry's dependency order — runs first, so an agent's run lands before anything its
principals wrote, then specs, rooms, files, projects, reviews and messages — plus one
one-way roster pull:

| Entity | Direction | Notes |
|---|---|---|
| specs | Bidirectional, field-level three-way merge | The team board |
| rooms and messages | Bidirectional; messages are immutable once posted | The conversation |
| project definitions | Bidirectional | The catalog: one definition per project, each section a field of its own |
| shared workspace files | Bidirectional; what this box wrote of each stays box-local (`MaterializedFiles`) | The `files/` bundle, opaque content |
| runs and reviews | Bidirectional; a run is pushed only by the box that executes it; a review carries its findings as content | Execution provenance |
| FDE roster | One-way, main-authoritative pull | Handle, name, email, role, status, and never keys or tokens |

Content — a spec's body and plan, a shared file's bytes, a review's findings — is not in any
row or snapshot. A synced store names its content fields (`SyncedStore.contentFields`), a
snapshot carries a SHA-256 in their place, and the bytes live once in the `BlobStore`: content-defined chunks
(`FastCdc`, 64 KiB–1 MiB) under a manifest per blob, every chunk hashed before it is written
and every blob assembled only when each chunk is present and the whole hashes right. The
materialized text stays where reads find it (`spec_content`, a file's row carries hash, size,
mode and kind), so no read path opens a blob to answer a listing. History therefore grows by a
hash per revision, an edit to a large file moves only the chunks it touched, two projects
sharing a file store it once, and nothing on any path holds a whole file: ingest, sync,
materialization and download all stream. `sail sync gc` compacts history and frees what no
live row, retained history row or open conflict references; a session or an ingest holds a shared lease
(`BlobRetention`, one file lock beside the database) that GC's exclusive lease waits for, so
a chunk that just arrived is never collected under a round.

A review's findings are its content. Every stage's findings — each field, its resolution and
evidence, what it was carried from, and the follow-up spec drafted from it — are serialized
canonically and hashed into the review's snapshot as `findings_hash`, so every box, main and
Mast hold the same review. `review_findings` is a projection of that content, written only by
applying a review revision, on every box; every finding query reads it, and a stage's
`finding_counts` in the snapshot are counted from it. Adding, resolving, disputing or carrying a
finding is one revision of its review, decided by the review rule like any other write, and a
node adopting main's version takes main's findings exactly. A finding names the follow-up spec
drafted from it in that content, so the link survives the follow-up's delete and restore on
every box, and the follow-up reaching `done` resolves the finding `FIXED` in the same content —
one revision of the source review, written by main: locally when main marks the follow-up done,
and on every spec transition a node commits there and as every session opens (`ShippedFollowUps`,
which resolves the findings of every shipped follow-up, so a run lost to a busy database is made
good as the next session opens; main also catches up before a done spec of its own leaves `done`
or is deleted through the API, and after one reaches it),
since the source review is as often another FDE's, which a node may not write — so the
resolution outlives the follow-up's archive and erasure. Findings two boxes changed at once merge
finding by finding (`ReviewFindingsContent.merge`, the review store's `FieldMerger`): main fixing
one as a follow-up ships while the owner's review rules on another is no conflict; only one
finding both changed differently parks one. A review main denies is
adopted as main's; one main never took is withdrawn, its findings recoverable from the content
its change-log entries name.

One `StoreReplica` adapter implements both `LocalReplica` and `MainReplica` over any synced
store, so the same box acts as the node when it syncs up and as the authority when another
node syncs to it. Every synced store keeps a `change_log` of full snapshots and, beside it, a
`change_heads` row per entity naming its latest entry, so the reads the protocol makes are
O(what it asks for), never O(history). A node records each offer it makes, and the state it was
made from, in `sync_offers` before main is asked and drops it once the answer is heard — or once
main's version is adopted, which is the answer — so an answer lost on the way back is recovered
against exactly that state and main's edits the offer merged in stay. The record is used only
when main's answer is to that offer: main answers the latest version it took from the box, which
is an earlier offer's when the recorded one never reached it.

### The wire: sync protocol 9

A session opens with `hello` (protocol, build, box id) and is `welcome`d or `refuse`d once: a node
on another protocol is refused: told to upgrade main first when its protocol is newer and to
reinstall itself when it is older (protocol 8's run and spec snapshots carry cost and times,
protocol 9's runs the login they started with and who dispatched them, and a database from before
them is not converted). The `welcome` always names the handle main authenticated the
session as and main's `limits.file_max`, and a welcome missing either is a protocol failure; the
node enforces the lower of its own limit and main's before a file ever reaches a sync, and a node
whose configured sync handle is blank or another does nothing that round (`NodeRound.begin`). It
names main's database catalog too, which the node checks before anything else
(`NodeRound.admit`, see Topology). Main records the first box that
syncs as each FDE (`fde_boxes`, never synced; main's own FDE's box is main) and refuses a session
from any other until an admin runs `sail fde release-box`; removing an FDE releases its box. A
node's answer to an offer main took can be lost on the way back. Main records the box each
revision came from (its `peer`), so its answer to a `need` also names, per id, the latest version
it took from the asking box after the version the node last heard of it (`accepted`), ordered in
main's own change log against the latest entry carrying that rev; when compaction has removed
that version, main answers only a version among its newest retained history. A box mints each rev
from the entity's latest entry, tombstones included, so a rev never recurs for one entity; the
latest-entry match covers histories from before that. A resolve adopts main's side of a parked
conflict at main's rev and author, exactly as a pull would, so it is a version heard from main.
Before
each type, the node asks only that (`accepted_only`) for every row it changed, which almost always
answers nothing, and adopts what comes back as the row's merge base, keeping its own row on top
under the author who wrote it; the round then reconciles three-way against exactly what main took,
so a change main made since is never reverted and one the box made since is never lost. Before its first type, the node asks the same of every
run it made (its oldest entry is its own write) that main never acknowledged — a box that was main
holds every box's runs with no base, and another box's run is never its to stamp — and stamps with
its handle every one main does not hold, so main takes it. A handle change asks the same before re-stamping anything, and holds every round of the
box off from the ask until its stamps are written (`FileMutex.holdRounds`, a lock file
beside the database), so no run is offered, and its answer lost, in between. The box id names the node in main's log; who the
node is stays the authenticated SSH principal, bound as the `SYNC` actor around
every commit and erase: it is each revision's `peer`, and its author unless the revision
offers its own `_actor`. The node binds `MAIN` around its round, so what it adopts records
the author main recorded, with `main` as the peer. Wherever main hands the node a revision
that carries no snapshot to name its author in, main says who made it: an `accepted` result
names the author main recorded for the node's own offer (the pusher, when the offer named
none), and a tombstone or erasure `entry` and a `denied` tombstone name theirs. The engine
adopts each under `Actor.main(author)`, so every replica records the same author for the same
revision. The node
then asks `heads` for main's high-water per type and, for each
type whose tip moved past its checkpoint, `pull`s main's change log since that checkpoint one
bounded `page` at a time — a seed from any history size costs the same per page as an idle
round. Each page is its own engine round: every adoption is one atomic store operation, no
transaction spans the wire, and the checkpoint (kept per peer and per type) advances only after
the page and only to what the node has actually seen, so a round that dies mid-page re-pulls it
and re-adopts nothing. After the
pages the node asks `need` for main's current rows of whatever it changed itself, so the
engine sees main's real state for a local edit, and `push`es its offers in batches. Every
message is one JSON line under a single 16 MiB frame bound (`SyncWire.MAX_FRAME`). Content
crosses as bytes announced by a line: the wire is a byte stream with one reader (`readLine`,
strict UTF-8; `readBytes(n)`), and only `chunk { hash, size }` is followed by raw bytes. Before
a page or a `need` answer reaches the engine the node brings each blob it lacks home in turn —
`fetch` → `manifest`, `fetch_chunks` in frame-bounded batches → `chunk`s, assemble — so a page's
content costs one manifest of memory however many files it names, a chunk is stored the moment
it verifies, and a round that dies mid-transfer resumes at the chunk it lost. Before each push
batch the node `announce`s the blob hashes the batch references and main answers `lack`; the
node sends those manifests, main validates every one against its own `limits.file_max` and
answers `lack` again with the chunks it does not hold; the node sends exactly those and main
assembles. `lack` has one meaning in both replies — of what you just named, I hold none of these
— and a commit naming a hash main does not hold is refused. A read-only principal's `announce`
is answered lacking nothing, so main never stores a byte of its content, and each offer it
then pushes is denied. Every protocol-4 message names an `op` and no earlier
protocol did, so a main that answers `hello` with a message naming none is on an older protocol
and the node fails naming the remedy: upgrade main. Anything on the channel that is not a
message at all is reported as that, never blamed on main's version.

Passkeys stay box-local by design: identity crosses boxes via the roster pull, but a
WebAuthn credential is an RP-scoped secret bound to one box's origin and never leaves it.
Each box enrolls its own passkeys, and each box lists and revokes them on its own
(`sail fde passkey list|rm`). `sail fde enroll` prints the two values the Sail app's Enroll asks
for, the control plane and the ticket, and no link, since none opens the app. The control plane is
the private API address the running server says it is bound to; with none bound, it says the app
needs that address too. A person lists and removes their own over HTTP (Keep passkeys,
`PasskeyOperations`): `GET /v1/passkeys` answers each one's `id` (base64url), `label`,
`created_at`, `last_used_at` once used and `current`, true for the passkey the calling session was
signed in with (`sessions.credential_id`, written by the sign-in that minted it, which looks the
passkey up in the write transaction that inserts the session, so a passkey removed mid sign-in mints
none; none for a gateway's session or a token); `DELETE /v1/passkeys/{id}` removes one and ends every
session it signed in, `204`. Only a session signed in with one of the caller's passkeys that still
exists removes one: a person's token at any role, a session that names no passkey and one whose
passkey an admin removed at the host are `403 forbidden`, the same for every id, before the id is
looked up; a session a removal that went first ended is `403 invalid_bearer_token`, as an ended
session always is. Another person's id is `404` as an unknown one is, so ids are not probed; the last
passkey and the one the caller signed in with are `409`, the last said first. The whole decision,
from reading the caller's session and passkeys to the delete and the revoke, is one write
transaction, so two removals at once, in one process or two, never leave a person none
(`PasskeyRoutesTest.twoRemovalsAtOnceLeaveTheirPersonAPasskey`): a person never locks or signs
themselves out; the lost-device case stays the admin's `sail fde passkey rm`. A removal ends the
sessions' next requests; a stream or terminal those sessions already opened is
`sail-an-ended-session-ends-what-it-opened`'s.

### The engine

`SyncEngine.reconcile(local, main)` is entity-agnostic, order-independent, idempotent, and
stateless. All state lives in the replicas. For each entity it feeds three snapshots into
the pure `ConflictDetector`: the merge base (the revision the local row descended from on
main), the local current, and the remote current on main. The detector classifies at field
granularity:

- **Converged.** Both sides already agree, even if they reached the state independently.
  The engine links the shared revision and moves on.
- **TakeRemote or KeepLocal.** Only one side moved. The engine fast-forwards, including
  deletes.
- **Merged.** Different fields changed on each side. The engine auto-merges.
- **Conflict.** The same field changed to different values, or a delete raced an edit. The
  local row is left untouched and the conflict is parked.

Pushes are compare-and-set. Main mints the revision and rejects a stale expected revision,
so the engine re-reconciles against main's fresh state under a bounded retry rather than
overwriting silently. Revisions are content-addressed as `<counter>-<shortHash>`, so two
boxes that independently reach the same content mint the same revision and converge with no
conflict. That property is what makes the migration's baseline revisions and identity scrub safe
across a mixed-version fleet. Reserved snapshot keys prefixed with `_` (such as `_actor`,
which carries author attribution) ride along but are excluded from conflict detection, so
attribution propagates without ever causing a false conflict.

Parked conflicts live in the `sync_conflicts` table, one open conflict per entity, and are
resolved with `sail conflicts`. It takes `--mine` or `--theirs`, and `--merge` for specs. A
file's content and a project's definition are single opaque blobs, so they take mine or
theirs only. A conflict keeps main's side with the rev main holds it at and the author main
recorded (`remote_rev`, `remote_author`). Resolving adopts that version exactly as a pull would
(`RevisionJournal.resolveConflict`, one path for every journal store), so `--theirs` holds main's
revision under main's author, a deletion's deleter included, and `--mine` or `--merge` writes the
choice over it as this box's own revision for the next round to offer. The conflict cannot
re-raise, and every version stays in the change log, so no choice loses work. A conflict parked
before conflicts kept main's revision names none, and every strategy on it is refused until
`sail sync` re-records it.

One rule in sail-core (`Decidability`) names what each offer depends on — a spec on the room it
is born in, a review on its spec, a message on its conversation, its reply parent and the run of
an agent author, any revision on the run its `_actor` names, and every type on the project it
belongs to — and reads each dependency's standing (`Standing`: held, pending or gone) from the
box asked (`Holdings`): main holds a dependency while it has any live or deleted entry for it,
awaits one it has never seen, and has lost one it erased — but a spec or room born or moved into
a project its catalog lacks is gone (C5), which the node keeps; a node reads its copy for what main
holds — a live row main has taken (its `base_rev` set) is held, one main has not taken is
pending, a project included, a deletion heard from main or made over a row main had taken is main's word, and a
withdrawal or a deletion of a row main never took is something main never held and never will.
A deleted dependency main did hold is a fact main knows: an update of something main holds is
main's to decide, while a new spec born in such a room has nowhere to land and is gone. Main's
answer (`StoreReplica.commit`), the node's hold-back (`StoreReplica.dirtyIds`) and the node's
settlement (`Settlement`) all read this rule; no store keeps a copy of it.

Main answers each offer on its own: `accepted` with the rev it minted, `stale` when it moved
since the node fetched, `refused` when a dependency has not arrived yet or a commit throws, or
`denied` when this principal may not make the change. A denial is decided inside the commit's
transaction, after its compare-and-set and before its first write, never thrown, and never fails
the offers beside it; so is a refusal — any exception inside one commit is that offer's refusal
with its reason, and an offer that cannot be taken is refused alone while the batch's others keep
their answers. Main denies what the type's write rule refuses the pusher (below, **One rule per
type**), and a reply to a message in another room. Main refuses, never denies, while a
dependency has simply not arrived — a born-in spec's room, a message's conversation and the
message it replies to, an agent revision's or post's run, a review's spec — because they sync in
order (runs first, and a parent before its replies), so the next round decides it; and the node
holds such an offer back rather than offering it to be refused, through the same rule. The node
reports every refusal (`TypeReport.refusals`, the round's notices, `sail sync --json`), so a
refusal that repeats round after round is seen for what it is: a dependency that will never
arrive. A dependency main has erased is terminal: main denies the offer with no
version and marks it `gone`, and the node settles it that round. The answer carries main's
current version of the entity: a revision, a tombstone, or nothing. The node budgets every offer
for its answer as well as its bytes, and a version that would take the answer past that room is
withheld; the node fetches it with `need`, as it does for a stale offer. A push from a node of
this release therefore never gets results larger than the frame it fit.

The node settles what can never be decided (`Settlement`), reading the same rule at the start
and at the end of every round — so a `gone` answer is settled in the round that heard it, once
the deletions and erasures that round paged are in hand: a born-in spec whose room alone is gone
— deleted before its first sync, denied, or deleted on main before the spec reached it — is
re-homed into its own identity room under its own author, which it may because main never took
it; an edit of something main holds whose dependency is gone reverts to main's version; anything
else is withdrawn as a denial is, kept in the change log under a `denied` entry that no round
offers again. Work still live here is left to its pipeline, and an offer whose answer may merely
be lost to the round's recovery. Each settlement is its own write transaction, and one that
cannot be settled is reported, never a wedge for the rest. Every settlement is announced in the
round's notices and report, as a denial is, naming what became of the work. A file already stored
above main's `limits.file_max`, which the welcome carries, is withdrawn once rather than refused
mid-upload — main is asked first which of them it took, since an oversized offer gets no answer
per offer, only a refused channel, and one main took is acknowledged, not withdrawn — and the
node refuses an oversized file at ingest against the lower of its own limit and main's, naming
both, so one never breaks the channel. Content uploaded for an offer of a
content-bearing type main then denies is collected, never left on main.

The node settles a denial as it settles a pull, and counts it as one: it adopts main's version at
main's rev, or removes its row when main holds none. Adopting a deletion makes main's tombstone the
row's merge base: the box holds main's deletion, never one of its own to offer, so a restore or a
re-add main or another box makes later is pulled, never undone, and parks no conflict however old
the revision it restores. A row written over its own tombstone, restored or re-created, continues
the entity's revision counter and descends from the base that tombstone records. A project
rename's deletion crosses as its resurrection block and is adopted with it. A room adopts every
synced field main holds, its creator and creation time included; both are otherwise written once.
What main recorded with no author is adopted with none, and a message is journaled under the
author it names on every box, whoever posted it there. Equal revisions are converged only under
one author and one head: a box that adopted a revision under an earlier release's reading of it
takes main's again, and a box that minted main's revision itself from the same content
acknowledges it as its base. When a local write lands
while the box's own offer is in flight, the version main took becomes the row's merge base with
the newer row kept on top, and the round offers it, so the box never conflicts with itself. A
conflict parked on an entity whose base then moves this way is settled, and re-parked only if
the row still clashes. A denied message leaves the room with the
replies this box posted under it. Work still under way here is the exception, whether main's
version arrives by denial, by pull or inside a merge with this box's own change: a run this box executes that has not finished (it carries
this box's handle) keeps its row, credential and room guard, is offered again, and settles once it
has finished. One guard in the engine covers every adoption; another box's run is always adopted
as main holds it. The node's own revision stays in its change log, no conflict is parked, and the round
carries on, so the next round has nothing to offer again. Each denial is announced as main
answers it, naming where the node's version is kept, so `sail sync` and a node's running server
print it even when the round then fails; `sail sync --json` and `GET /v1/sync` list them (type,
id, reason). On the wire a denial is a `refused` result marked `denied: true`, and a terminal
denial carries `gone: true`.

A conflict is decided on what the box holds now. Every strategy writes a recorded snapshot, so
a resolve is refused (`409` over the API) when the live row no longer matches the conflict's
recorded local side, ignoring latest-wins fields such as a run's heartbeat; `sail sync`
re-records every parked conflict, after which the same resolve applies. `--mine` and `--theirs`
need no such guard on main's side: the side they choose and the merge base come from the same
row, the recorded remote only becomes the merge base, and the next round runs the three-way
against main's current row, so a disjoint change on main merges and the same field parks again.
`--merge` is different. A merged record is a full record made from the conflict as it was when
the merge started, and a round re-records the conflict with main's news meanwhile; applied to
the fresh version it would read every field main moved as a local edit back to its old value,
and that edit would win main's compare-and-set. So a merge is bound to the conflict it was made
from. `sail conflicts show <id> --template` (and `--merge`, which opens it in `$EDITOR`; `GET
/v1/conflicts/<id>?template=true` over either API) emits the record with a `_conflict` key: a
short SHA-256 over the work in the conflict's recorded base, local and remote snapshots (who
wrote a side is no news, as conflict detection holds), which a re-record that brings no news
keeps. A merge resolve without it is refused (`400`), one made from another version is refused
(`409`) with nothing written, a conflict that is not open is `404`, and the key never reaches
the row, the change log or the wire. A refused `--merge` keeps the edited file and prints its
path, as reference for the redo. Ids are unique only within a type and a spec's room carries
the spec's id, so a conflict is addressed by type and id: `--type` on the CLI, `?type=` over
the API. An id parked under several types is refused naming them (`400`) rather than guessed.

### Archive, delete, prune

Three verbs remove work, and each makes a different promise.

- **Archive** takes a spec off the board and keeps everything. It is a status. `archived_at` and `cancelled_at` record when a spec entered those statuses, which is the time retention ages on.
- **Delete** writes a tombstone that keeps the entity's last state. The spec's runs, reviews and room stay, so a restore from any retained revision, including the tombstone, brings the spec back with the identity room it minted.
- **Prune** erases the entity everywhere, for good. A spec is pruned from archived, cancelled or deleted, never from work still on the board, and never while a run of it is unfinished.

An erasure is a kind of change-log entry, next to revision and tombstone. One transaction removes the live row, its open conflicts, the box-local rows keyed by it (events, Slack threads, run credentials, container leases, what this box wrote of a file) and every history entry, and records one erasure row: an empty snapshot plus a fresh rev naming who pruned and when. The head then points at that row, and an erasure is terminal: the journal (`ChangeLog.append`) refuses any later write to the id, so a pruned spec id or project name is never used again, and every node pages the erasure as the entity's last word however long it was offline.

What a prune takes with it is declared once, in `Erasure.LINKS`:

- a spec takes its runs and its reviews;
- a room takes its messages and runs, and a message takes its replies;
- a project takes its specs, rooms, files and runs;
- the room a spec minted goes once that spec is erased or going and no spec left behind, live or restorable, still converses in it, so a room other specs were born into outlives the spec that minted it.

The journal reads the same links: a revision whose state names an erased owner is refused, whoever writes it (a local create, a file import, main's commit of a push). Rows that belong to a single entity go with it through the database's own cascades: a spec's content and dependencies, a run's principals and delivery ledger, a review's stages and findings. There are deliberately no foreign keys between synced entities. A tombstone deletes its row, so such a key would cascade a delete through dependents without a log entry. It would also make adopting a child depend on its parent's page and on the parent's parked conflicts.

Main is the only author of erasures. `SpecPruner.prune` serves the CLI, the API, Mast and `project destroy --purge`: on main it erases in bounded transactions, each selecting, authorizing and reading what belongs to its targets inside its own write transaction, and then collects content. A node discards on the spot what main never acknowledged (nothing to ask, and asking would publish it), and records the rest in `erase_requests`. The first type of its next session offers every pending request as an `erase` offer before main's tips are read, so the erasure rows main writes for them and for everything that belongs to them page in that same round. A request whose entity has a change main has not taken yet (a spec archived on the node a moment before its prune) waits for that type's push, since main decides on its own copy; the types after it read main's tips afresh. Main decides each offer against its own copy (`EraseAuthority`), erases, and answers the erasure's rev.

A node applies an erasure the moment it arrives, whether in a page, a `need` answer or the refresh after a stale push. It does this outside the engine, so no conflict is ever parked against one, and it counts as pulled, so the board hears of it.

- An erasure the node already holds changes nothing.
- An entity the node never held gets only the erasure row.
- The node removes with the entity only what main never acknowledged, and replies, which cannot outlive their message. Everything main held gets an erasure row of its own, decided on main's copy, so a link that differs between the boxes (a spec main moved to another project) never takes what main kept.
- Main answers every commit to an erased id as stale against its erasure, so a stale push cannot bring it back.

A dry run is the erasure itself, rehearsed in a transaction that is rolled back (`Sqlite.rehearse`), so it reports what the real run does on this box's copy; on a node, main decides the apply on its own.

Retention is opt-in. A `retention` block in main's `host.yaml` sets the ages: archived specs, messages, and finished runs. With the block, main's daily `RetentionSweeper` erases by that policy through `SpecPruner.retain`, in bounded transactions; it never takes a spec with an unfinished run, an agent's question still awaiting its answer, or a message a younger reply main holds still needs. A reply written offline to a message retention then retires cannot outlive it and goes with it when the node adopts the erasure. Without the block the sweeper only compacts and collects. Nodes never evaluate retention.

History compaction never crosses the wire. It is a compiled constant (`ChangeLog.HISTORY_REVISIONS`), so no two boxes can disagree. Every box keeps each entity's newest 20 entries, its synced base (the merge base of an open conflict included), and every tombstone and erasure. A node compacts what each round touched; main compacts daily and from `sail sync gc`. Protocol 4 pages the latest entry per entity, so a node whose checkpoint predates main's compaction still converges. Compaction runs under the exclusive content lease and is refused inside a transaction. Once a revision's row is gone its blob is unreferenced, and the collection that follows frees it.

A purge erases a project's rows everywhere, not other boxes' containers: their project directories and materialized files stay on disk with the container, and the materializer never touches the files of a pruned project again.

### The transport: pure SSH keys, no network enroll

A node reaches main over a single SSH subprocess, `ssh sail@main sail _sync`, using that
process's stdio as a newline-framed JSON RPC pipe. Auth is pure SSH keys, with
`PasswordAuthentication=no` and `IdentitiesOnly=yes` pinning the sail-managed key that `sail
join` generated, so a missing key fails fast. Host keys are checked in batch mode against the
account's `known_hosts`, where join pinned main's ed25519 key (see Onboarding); a round that
fails on it quotes ssh's own last stderr line ("ssh said: Host key verification failed.") and
names the whole recovery in `MainHostKey.rebuiltRecovery`'s words, the same sentence join's
refusal of a changed key carries: if main was rebuilt from a copy of its database, remove the
old pin with `sudo ssh-keygen -R <host>`, re-run `sudo sail init --main <target>` and compare
the fingerprint it prints with main's (`sudo ssh-keygen -lf
/etc/ssh/ssh_host_ed25519_key.pub` on main). When ssh closes the round with "Permission denied
(publickey)" for the box's own sync key, main has not authorised the node yet. The join keeps the
`fde add` line it printed beside the host config (`SshSyncChannel.keep`, `join.yaml`: the handle,
the roster name and email the join was given, the key and the pinned fingerprint, each one shell
word), and the sync repeats it (`SshSyncChannel.authorisation`) while it still names this box's
handle, key, main and pin, telling the node to send it to main's operator and sync again, before
ssh's words. On main, that key sits on the locked `sail`
user's `authorized_keys` as a forced command,
`command="…/sail _gateway --fde-id <id>",restrict …`. The gateway resolves the FDE by that id and
admits the `_sync` session. The write gate lives next to the write: every commit of a `_sync`
session is denied to a read-only viewer role, which may still pull.

### A project's definition

A project is one typed definition (`ProjectDefinition`) held in its catalog row as a JSON
document, its only copy. It holds a name and ten sections (`ProjectDefinition.Section`):
`description`, `image`, `resources`, `runtimes`, `repos`, `services`, `processes`, `packages`,
`agent` and `pipeline`, the review loop's stages and limits. `ProjectDefinitionJson` is the one
codec, for the whole document and for each section's JSON value, and every definition it reads
is checked whole, so whatever any door writes is a definition the catalog can hold.

A section is written on its own over the version its writer read. Each section has a tag, a
hash of its JSON value (`ProjectStore.tagOf`); `ProjectStore.writeSection` takes the tag its
writer last read and refuses a section changed since as `StaleSection`, leaving the project as
it is, and `writeSections` writes several in one revision or none. `sail project create` writes
a new definition, from flags, prompts on a terminal or a whole document on stdin
(`--definition -`), refused when the name is catalogued; `sail project edit` opens the
definition or one `--section` in `$EDITOR` as JSON and writes each section that changed;
`sail project config show|get|set` shows the definition and reads or writes one section. Over
HTTP, `GET /v1/projects/{p}/definition` answers the document with each section's tag,
`PUT /v1/projects/{p}/definition/{section}` writes `{"value": …}` (null unsets it) over the tag
its `If-Match` names and answers 412 when the section changed, and `POST /v1/projects`
creates one, 409 when the name is taken or an instance holds it and 422 `invalid_request` when
the project-name rule refuses it, its `field_errors` naming `name` so a client says it under the
name. A definition that clones two repositories to one path (`app` and `app/` are one), or lists
one before the repository whose path holds it (`app/web` before `app`; `app` before `app/web` is a
nest a run branches in by its deepest repository), is refused where it is written, as a port
claimed twice is (`ProjectDefinition.requireWritable`): at the create and at the section's write
alike, with 422 and a `field_errors` entry for each such row's `repos[i].path`, the second clone
never reaching the build. A definition stored or synced before the rule is still read, listed,
repaired, deleted and synced. A section's write is decided before its value is checked, so one who
may not write learns nothing of the definition from the refusal. Each is a project not found to a
caller whose scope does not admit it
(`ProjectDefinitionTest.twoRepositoriesClonedToOnePathAreReadButRefusedWhereTheyAreWrittenNamingEachRow`,
`ProjectDefinitionTest.aRepositoryListedBeforeTheOneHoldingItIsRefusedNamingBothRowsAndANestInOrderIsKept`,
`ProjectStoreTest.aDefinitionStoredWithTwoRepositoriesAtOnePathStaysReadableRepairableDeletableAndSynced`,
`ProjectDefinitionOperationsTest.aSectionWriteIsDecidedBeforeItsValueIsChecked`,
`ProjectDefinitionOperationsTest.anInvalidNameAndTwoRepositoriesAtOnePathAreRefusedUnderTheirFields`,
`ProjectStoreTest.aSectionWriteIsOneRevisionOverTheSectionItsWriterRead`,
`ProjectStoreTest.aWriteOfSeveralSectionsIsOneRevisionOrNone`,
`ProjectStoreTest.createRefusesANameTheCatalogHolds`,
`ProjectDefinitionOperationsTest.aSectionIsWrittenOverTheTagItWasReadAtAndAStaleOneIsRefused`,
`ProjectDefinitionOperationsTest.aProjectIsCreatedOnceAndAnExistingNameIsAConflict`,
`ProjectDefinitionOperationsTest.aProjectOutsideTheReadersScopeOrNotHeldIsNotFound`,
`ProjectEditCommandTest.anEditOfOneSectionReplacesItAndKeepsTheRest`). A sync round names the
projects new to the box with the `sail project apply` that provisions each
(`SyncOperations.announceNewProjects`); no definition is written to disk, only the
project's shared files the materializer writes under `files/`.

**Runtimes (`ProjectDefinition.Runtimes`, `RuntimeCatalog`, `RuntimeInstaller`).** There are no
hard-coded per-tool installers. `runtimes` is an ordered map of up to 32 named entries, each
either an Ubuntu package (`apt`, checked with `dpkg -s` and installed with `apt-get install -y
-qq -- <pkg>`) or a root install script (`install`, up to 16 KiB UTF-8, with optional `version`
and single-line `check`). A small catalog of starter recipes (`jdk`, `maven`, `node`, `bun`) ships
as classpath resources under `runtimes/` in `sail-core` (`RuntimeCatalog`); `sail project create
--runtime <name>=<version>` and `sail project runtime add <p> <name>=<version>` copy a recipe into
the definition, and provisioning never reads the catalog. Existing definitions stored with scalar
`jdk`, `node` or `maven` values are expanded through `RuntimeCatalog` on read, and the expanded form
is what the definition's next write stores. Nothing rewrites a stored definition at `sail migrate`:
a rewrite is a revision main would hand every node, and a node still on the release before this
one refuses the new shape, so its sync would fail until it is upgraded (`NativeFleetIT`, the node
on the release syncing with the upgraded main). Until a definition is next written, the form it
expands to is this release's recipe for that name. A
scripted runtime runs inside the template or project container as `root`, pushed byte-identically
as a `0700` temp file (removed in `finally`, never interpolated into argv) with `RUNTIME` and
`VERSION` in the environment; its `check` runs as `dev` through `bash -lc` with the same
environment and matches `version` by whole components (`RuntimeInstaller.matchesVersion`) across
stdout and stderr together. That carries the same root-in-template trust as `template edit` (only
definition writers can set `runtimes`), and runs in `RUNTIMES_INSTALLED` after `GIT_CONFIGURED`
and before `REPOS_CLONED`, so no builder forge tokens are on disk while runtime scripts run in a
template (a template is stripped at the end of every build, so a later build starts clean too; the
project's own container, converged by `project apply`, holds the box's git credentials from its
first apply on). A failed install is a `Remedied` failure: the build's record names the runtime,
the exit code and the last 20 lines its script wrote, never its environment.

### Identity isolation in synced projects

A project definition is shared infrastructure only. It has no field for the two things that
are inherently per-developer, the git identity commits are authored with and the SSH key
authorized into a box's containers, so neither can ride onto a teammate's box: a definition
naming a `git` or `ssh` key is refused like any key no definition has
(`ProjectDefinitionTest.aDefinitionHoldsItsNameAndItsSectionsAndNothingElse`).

Each box supplies both itself, when it provisions or applies. The git identity is the box's
own `git config --global user.name` and `user.email` (`LocalIdentity.detect().git()`): on a
box `sudo sail init` set up, root's, which init gives the `--name` and `--email` it is passed
(or asked for) when root has none, never overwriting one. A missing value fails before
anything is provisioned, naming the command that sets it for the account it is read from,
`sudo git config --global …` when root's identity is read for a `sudo` caller
(`LocalIdentityTest.aBoxWithoutGitFailsNamingTheCommandThatSetsTheValue`,
`LocalIdentityTest.rootsMissingIdentityUnderSudoNamesTheSudoThatSetsRootsGitConfig`). The
git step writes it into the container's global git config, so everything that commits there,
an agent included, commits as the box's owner. Repos clone over https with the box's forge
token; a repo URL in ssh form is refused when the definition is read, naming its https form
(`ProjectDefinitionTest.aRepoIsClonedOverHttpsAndAnSshUrlIsRefusedNamingItsHttpsForm`).

The one key a container trusts is the box's registered workstation key at
`.sail/workstation_key.pub` in the box owner's home (`SailPaths.workstationPublicKeyPath`, the
one resolver a pairing, `host config set ssh-public-key`, connect's warning and the key a
container trusts all read), which is the laptop key the box owner connects to containers
with. This is a different key from the machine sync key that a node presents to main. Because
each box has a single owner, one workstation key authorizes that owner into every container the
box provisions. It is registered once with `sail host config set ssh-public-key`, which
auto-detects it from the box's `authorized_keys` when no value is given and writes it under
`PairingTrust`, as a pairing does, so an apply never reads the key on one side of a change and
installs it on the other. A box with none registered provisions containers that trust no
laptop, and connect warns of it; a key file that holds no readable key is refused rather than
read as none (`WorkstationIdentity.registered`). The result is that each engineer's containers
commit as them and trust only their own key.

This is the project's own container. A template holds none of it (T1), and a workspace holds its
owner's alone (T2): their name and email from the roster, their git tokens from `sail git login`,
their `fde_ssh_keys`, and the workstation key only when they are the box's person.

### A project's size reaches every container it has

A project's `resources` (cpu, memory, disk) are the size of everything it runs in on a box: its
template, each of its workspaces and its own container. `ProjectResourceReconciler` is the one
place that makes it so, for `sudo sail project resources set <p> --cpu/--memory/--disk` and for
a sync that pulled or merged a project (the field syncs like any other: bump it on any box and it
propagates). It lists the box's containers once, takes those that are the project's by their keys
(`BoxInstances.Instance.belongsTo`: never a copy, never another project's workspace, never an
instance that merely has the project's name), and for each, under its config lock, reads its
limits and root quota again and writes what differs.

- **A size is checked where it is made.** `ProjectDefinition.Resources` refuses, in its
  constructor, a `cpu` outside 1 to 1024 and a `memory` or `disk` that is not a whole number of 1
  or more and a unit Incus reads (`8GB`, `512MB`, `12GiB`), saying what one looks like. Every door
  builds one before it writes: `resources set`, `project config set`, `project create` and
  `PUT …/definition/resources`. So no value every container would refuse reaches the catalog.
- **No restart, nothing created.** Incus applies `limits.cpu` and `limits.memory` to a running
  container (both are "Live update: yes" in its instance options), and a root disk `size` on ZFS is
  the dataset's quota, set at once whether the container runs or not. A stopped container starts at
  its new size. The project's own container is sized when it exists and is never required.
- **Each container answers for itself.** One that fails, or whose disk ZFS will not shrink below
  what it holds, is refused with Incus's words and the rest are still sized. One whose lock a
  template build or another change holds for more than ten seconds is refused as busy, not queued
  behind. A container with no disk quota of its own keeps none. Running it again sizes what was
  refused and leaves the rest alone.
- **The command** writes the definition first, then prints one line a container: what changed
  (`memory 16GB -> 32GB`) and `applied live` or `applied, takes effect at next start`, `already
  at …`, or the refusal. `--json` carries the same list; `--dry-run` reads Incus for real and
  prints the commands. It exits non-zero when any container refused, after trying them all.
- **A sync** is best-effort and never fatal: with no Incus access (an unprivileged sync) it is a
  quiet no-op, and a refusal is reported and the container keeps its size.
- **A change of size alone needs no template build.** The digest a template records
  (`user.sail.template.inputs`) is of the whole definition, so a new size would make it stale.
  When the template records exactly the definition as it is but for the size the template has
  now, the reconciler records the new digest once every part of the new size is on it
  (`WorkspaceTemplate.recordBuiltFrom`); a template that differs in anything else, was sized by
  hand, or refused part of the size stays stale and is built as before. A version's snapshot keeps
  the size and the record it was made with, so a clone states the definition's size itself (below)
  and a template restored to a version is stale until it is sized again.
- **The API** (`PUT /v1/projects/{p}/definition/resources`) and `sail project config set <p>
  resources` only record the definition: the box that wrote it sizes nothing until
  `resources set` runs there, and every other box sizes its containers at the sync that brings it.
- **Proof.** `ProjectResourceReconcilerTest` (each container kind, a refusal, a busy lock, the
  template's record), `ProjectResourcesSetCommandTest` (the lines, `--json`, `--dry-run`, the exit
  code, a second run), `WorkspacesTest` (the copy's size), and on a real Incus and ZFS
  `WorkspaceIT.aChangeOfSizeReachesARunningWorkspaceWithNoRestartAndTheTemplateStaysCurrent`: the
  running workspace's `memory.max` and its dataset's quota move while its init's start time does
  not, and the next workspace is cloned at the new size with no build. The fleet's storage group
  changes acme's memory on main and reads it on client's node after its sync.

### No GitHub in the project loop

Project definitions are distributed entirely by DB sync. There is no `project pull` or
`project push`, and no project is bundled in the binary: a catalog holds only what was created
in it. The remaining git-token plumbing exists only to
clone a project's source repos into its container at provision time, not to move definitions.

## Runtime modes: host vs client

`Main` chooses a mode at startup through `RuntimeMode.detect()`:

- **Host mode.** A host config (`/var/lib/sail/host.yaml` or `~/.sail/host.yaml`) exists, or
  nothing else applies, which is the default. Commands execute locally:
  lifecycle commands drive `incus` and `podman`, and API commands hit the local `sail-api`.
- **Refused.** The box's `sail-api` is root's system unit (`/etc/systemd/system/sail-api.service`),
  the account is not root, names no `SAIL_DATA_DIR`, and sees no host config, neither
  `/var/lib/sail/host.yaml` nor its own. Its `~/.sail` would silently diverge from root's state,
  so `Main` runs nothing: it prints "sail-api on this box runs as root, so <user>'s sail would
  see none of its specs, projects or FDEs. Run it with sudo: sudo sail <args>" and exits 1.
  Only `--version`, `-V`, `--help` and `-h` are exempt, when picocli reads them as a request for
  help (not after `--`, where they belong to the command), and what only this machine runs: the
  account's own terminal host (`_pty-host --local`), its shim (`_pty-child`) and the self-test
  (`Main.refuses`). The `sail` gateway account reads
  `/var/lib/sail/host.yaml` and is Host; an account with its own `~/.sail/host.yaml` keeps its
  own box. For such an account, `sudo` resolves a project's personal placeholders from that account's
  home (`SailPaths.identityHome`), even beside root's system unit. Every `sail` command a box
  prints for its operator to type is rendered by `OperatorCommand`: a `sudo` caller reads it
  with `sudo`, since root's sail acts on root's state and the caller's own plain `sail` never
  reaches it; root logged in directly reads it plain; a non-root process reads its own plain
  `sail`, and `sudo` for a verb only root runs.
  - **A remedy is data until the door that prints it renders it.** Code that cannot see who
    reads what it says (`sail-core`'s stores, migrations, sync and authority, `sail-harness`,
    the `api` package, sail-api, the pty host, an agent watcher, the sync lane) never holds an
    `OperatorCommand`: it names a command as a `Remedy` (words, and commands each a verb and its
    arguments), a failure carries one through `Remedied` (`Result.Failure.remedy()` for an API
    answer, a refusal's `fix`), and a stored sync error keeps it as data. The CLI's doors
    (`Main.report`, `CliCommand.run`) render it with `OperatorCommand.here()`, the reader typing;
    the API serialises it (`remedy` beside a verb-only `action`, no `sail` sentence), and the
    terminal that reads the answer renders it for its own reader, so a `sudo` caller, a thin
    client's gateway account and root logged in directly each read the command they type. A
    daemon's log line prints the plain reading (`Remedy.plain`). `OperatorCommand` lives in
    `sail-infra`, so neither `sail-core` nor `sail-harness` can reach it, and
    `OperatorHintsTest.codeThatCannotSeeItsReaderNeverRendersACommand` fails on any use in the
    `api` package or a daemon's classes.
  - The operator is resolved once per command, at the command's door (`OperatorCommand.here()`
    in the command class), and a class only the CLI runs may take it as a parameter.
  - A refusal of a verb only root runs names the caller's own command, every word as typed,
    shell-quoted, with `sudo` in front (`RootRequired`); `RootRequiredTest` runs every root-only
    verb with every option it has and parses the re-run back.
  - No literal in `src/main` spells a `sail` command: `OperatorHintsTest` scans every string
    literal for `sudo sail` and for `sail <verb>` outside `OperatorCommand`, and parses every
    command rendered through the seam, a `Remedy`'s included, against the command tree.
- **Client mode.** Only `~/.sail/config.yaml` exists. Commands are forwarded to a box over
  SSH by `RemoteCommandRunner`, in lanes:
  - Local commands (`--version`, `upgrade`, `init`, `client`, `login`, `enroll`) run on the
    client, and so do the terminal host of the client's own person (`_pty-host --local`), the
    shim it spawns sessions under (`_pty-child`) and the binary's self-test (`_pty-selftest`),
    which have nothing to do on a server (`RemoteCommandRunnerTest`).
  - Host-only commands (`host …`) error with guidance to SSH in.
  - FDE-gateway commands (`spec`, `events`, `fde`, and `agent stream|sessions|review`) target
    `sail@host`; the other `agent` verbs read the control plane directly as the box's own
    person, so the gateway refuses them and the client sends them to the plain host. The
    engineer's SSH key hits the forced command `sail _gateway --fde-id <id>`, which
    resolves their FDE by this box's id for them, mints a short-lived session token, and re-executes the command, so
    the loopback API sees who is acting and asks `Access` for each thing they do.
  - Everything else (project lifecycle, interactive `shell` and `exec`) is forwarded as the
    plain SSH host, because it needs host privileges the `sail` user must never have.

This is why a loopback-only API is not a limitation for a Mac client: gateway commands run
on the host, where the API is reachable at `127.0.0.1:7070`.

## Onboarding

There is one convergent, idempotent, root-aware command per box, `sail init`:

- `sudo sail init --as-main --handle <you>` makes this box the org's source of truth, with you
  as its operator.
- `sudo sail init --main <target>` joins an existing main as a node.

It requires root and figures out what is missing and does only that, decided by a pure,
unit-tested `InitPlan`: provision the host if needed, install and start `sail-api` as the
system service (whoever invoked `sudo`; init never runs a step as another account), and take
on identity. A `sudo` user who already runs `sail-api` as a user service is refused before
anything is written, since a second control plane would contend for its port. On main that
means publishing the SSH identity and declaring `--as-main` with its operator's handle
(`--handle`, else the one the box already acts as, else asked for; a box acting as another
handle is refused before any step): `host sync --as-main --handle` writes the role and the
sync handle in one identity change and adds that FDE as admin when the roster lacks it. On a node it means `join`, which
first pins main's ed25519 host key into the invoking account's `known_hosts` (`MainHostKey`:
`ssh-keyscan -H` on port 22, appended when absent, kept when equal, refused when it differs or
cannot be read, all before the host config is written), prints "Pinned main's host key
SHA256:…. Check it on main: sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub", then
generates the box's sync key and prints the `sudo sail fde add … --key … --main-host-key
SHA256:…` line for the operator to run on main. A re-join with the sync key the box already had opens one sync session to main as the
joined handle (`SyncOperations.welcomedAs`): a welcome as that handle means main holds the key,
and the join says so instead of printing the line (`--json` still carries it); anything else,
main unreachable included, is no evidence, and the line is printed. The probe prints nothing of
its own.
Each step runs through `Main.report`, so a refusal inside init is printed once with no trace,
then "Setup stopped" once. Main's `fde add` compares that fingerprint to its own host key before its
transaction and refuses a mismatch, so a join that something else answered is never
authorized. The granular commands it orchestrates (`host init`, `host
service install`, `host ssh-identity`, `host sync`, `join`) all remain usable on their own.

A thin client, a Mac that drives a box but runs no control plane, is set up separately with
`sail client <host>`, which writes `~/.sail/config.yaml` pointing at the box by IP,
hostname, or `~/.ssh/config` alias. The release pipeline builds `sail-darwin-arm64` alongside
`sail-linux-amd64`. `install.sh` detects the platform, verifies the magic bytes and the
SHA-256, and strips the Gatekeeper quarantine flag. Every download it makes rides out a short
outage of the release host: curl retries a failed connection or transfer, and an HTTP 408, 429,
500, 502, 503 or 504, with growing waits for about a minute; it gives up on a connection not made in
10 seconds and on a transfer that has stalled for about 15. Any other HTTP answer (a 404, a 403, a
501) is refused at once; a host still failing after the minute is refused naming the URL and curl's
reason. A version that is not one (`1.2.3`, `v1.2.3`, `1.2.3-rc.1`) is refused before anything is
fetched, and a checksum that is not a SHA-256 is refused, so nothing is installed unverified.

## Provisioning and execution engine

`sail` is a thin orchestrator. It drives `incus`, `podman`, `systemd`, and `ssh` through
`ShellExecutor`, and every command maps to calls the operator could run by hand.

**Container provisioning** (`ProjectProvisioner`) is an idempotent, resumable pipeline of
seventeen steps, one per `ProjectPhase`, and a `ProvisionTracker` lets a failed run pick up where
it stopped. The network wait (step 4) is never taken as done while a later step will run: the
container may have been started again since, and its address is waited for anew. A run that
resumes then finishes what dpkg was left doing (`dpkg --configure -a`), since a run cut short while
apt installed leaves every later apt step refused; every apt call, and that finish, waits up to five
minutes for dpkg's lock a container's own apt timers may hold (`/etc/apt/apt.conf.d/90sail-lock-wait`,
which a template's workspaces inherit, harmlessly). A repo is cloned beside its
directory and renamed into place, so a run cut mid-clone resumes to a whole repo. Every step is
safe to run twice: none asks on a terminal or collides with what a run before it left. A failed
clone is said by how far its repo could be read, asked by exit status (`git ls-remote
--exit-code` through the same credentials, then the host's own 401 to a plain request): read
but not finished (a cause no status names: a dropped connection, a timeout, the disk), no such
branch, refused (the token sentence, with the typed remedy that stores one), or not reached. The tracker resumes only for the definition it was written for: its state carries the
SHA-256 of the definition's JSON document (`ProjectDefinitionJson.write`) and the workstation
key's fingerprint (`ProjectProvisioner.inputs`), and progress recorded for another (or by a release that recorded none)
restarts the run from the first step, each step re-checking its own effect. A finished run records
that SHA-256 on the container itself (the Incus key `user.sail.inputs`) and deletes its progress
file: root, which provisions, and the operator, whose plain apply only converges, read the one
record on any box, and a deleted container takes its record with it. A run clears that record
before it changes an existing container, so a run that fails part way leaves none. An apply whose definition
differs from the container's record, or finds none, runs every step again and installs only the
difference. The container's user is always `dev` (`ProjectDefinition.USER`) at uid 1000, and a
definition has no field that names another; step 6 is recorded only once that user exists at
that uid.
It launches the Incus container from the configured image, bind-mounts the host `sail-api`
Unix socket in, installs the in-container `spec` CLI and event hooks, applies the disk quota
(the root disk's `size`: advisory on `dir`; on `zfs`, Incus sets it as the dataset's ZFS
`quota`, which counts the container's own snapshots, since Sail sets no `zfs.use_refquota`; see
**Storage**) and the cpu and memory limits (with
`security.nesting` and unconfined AppArmor so rootless Podman runs inside), installs
packages, the SSH user and the workstation key it trusts, Podman (with linger and a restart
service), Testcontainers wiring, configures the box's git identity, installs the definition's
runtimes (`RuntimeInstaller`), writes forge credentials and clones the source repos over https, pushes the project's
shared files as the catalog's file store materialized them (`SailPaths.projectFilesDir`), starts
the Podman services under `--restart=always`, installs the agent CLIs, and installs the
project's skills and sail's.
`ProjectApplier` is the live-delta path for `sail project apply` on an already-running
container. CPU and memory changes are applied by the dedicated resources path (`project
resources set`), not silently here. Neither path deletes or re-clones a checkout already in the
container, which may hold work: one whose `origin` is not the definition's repository, or that
is no git checkout, is refused before the step is recorded (`RepoOrigin`, which reads the same
host and path as one repository whatever the scheme, user, port or `.git`).

**Storage** (`HostProvisioner`, `IncusStorage`, `PoolDevices`, `ZfsCacheCap`). Incus owns
every pool: `host init` has it create the pool with one `incus storage create`, built only by
`IncusStorage.createCommand`, and Sail makes no dataset of its own inside one. The sources are
`--storage dir` (the host filesystem, `incus storage create <pool> dir`), and for `--storage zfs`
a whole disk or a partition (`--disk <device>`, `source=<device>`), a mirror of two (`--disk <a>
--disk <b>`, `source=mirror=<a>,<b>`), a sparse file Incus makes
under `/var/lib/incus/disks/` (`--pool-file-size <size>`, `size=<n>MiB`), slower than a disk and
said once to be meant for trials. Incus runs `zpool create -m none -O compression=on` itself,
never with `-f`: Sail never passes `source.wipe`.

- **Z1. What `host init` reports as done is what Incus has.** The base profile's root disk is
  converged (added when missing, an existing one kept) and the pool it names must be one Incus
  lists, else init fails; `host.yaml` states that pool, its driver and its source
  (`pool_source`) as Incus has them. A pool Incus lists under the name as `Pending`, `Errored` or
  `Unavailable` is never taken for one that exists: refused at the flags and again at step 5, for
  every driver, before any profile is touched and with no "ready", naming the status and the
  remedy. If incusd stops between its driver's create, a zfs pool's `zpool create`, and marking the
  pool created (`storagePoolCreateLocal`), the record stays `Pending` while it runs and Incus 7.6
  reports it `Unavailable` once restarted, the zpool's name not yet written to it (the real-device
  proof, case D2): such a zfs record naming no zpool names `incus storage delete <pool>`, which
  removes the record and leaves the zpool (only its root dataset in it), then `zfs list -r` and
  `zpool destroy`; any other `Unavailable` pool was made, and names `incus storage show` and, for
  zfs, `zpool status`, to mend it. `incus storage delete` of a `Pending` pool removes only Incus's
  record and runs no driver delete, so its zpool is left for the operator to see and destroy; of an
  `Errored` one it runs the driver's delete, which destroys the zpool its record names when it
  holds only Incus's own datasets. Every other status, `Unknown` among them, is kept as 0.67.0
  kept it.
  *`HostProvisionerTest.aZfsPoolOnAWholeDiskIsIncussOwnAndTheProfilePutsContainersOnIt`,
  `HostProvisionerTest.aProfileThatNamesAPoolIncusLacksIsRefused`,
  `HostProvisionerTest.aPoolIncusLeftUnfinishedIsNeverTakenAsMadeNorMadeOver`,
  `HostInitCommandTest.aReRunFindingAPoolIncusDidNotFinishSaysSoAndTakesItForNoPool`,
  `HostInitCommandTest.aReRunFindingAPoolIncusReportsUnknownKeepsItAsBefore`,
  `HostInitCommandTest.aReRunFindingAPoolIncusCannotStartIsRefusedBeforeAnythingAndSaysWhatToRun`,
  `HostProvisionerTest.aPoolIncusCannotStartStopsInitBeforeAnyProfileOrReady`,
  `HostProvisionerIT`.*
- **Z2. Sail erases nothing.** No command of Sail wipes, repartitions or overwrites a signature:
  it never passes `source.wipe`, so Incus never runs `zpool create -f` (Incus runs `-f`, after
  zeroing the device's headers, only for `source.wipe`: `driver_zfs.go` `Create`, v6.0.0 and
  v7.6.0 alike). Incus's own `zpool create` is then a last guard, not the decision: Sail's own checks decide.
  Without `-f`, zpool refuses a device on which libblkid sees a filesystem, swap, a member's or a
  pool's label at the whole-device level (OpenZFS 2.2.2 `check_disk`, `check_slice`); it does not
  look inside an MBR disk's partitions, and it takes an empty partition table and content libblkid
  cannot read unambiguously. The window it guards is the moment between Sail's re-check and
  Incus's create. `PoolDevices.cleared`
  resolves the named device (a `/dev/mapper` name by its kernel name) and reads the whole device
  tree (`lsblk --json --tree --bytes`; a flat list fails closed), then takes the device only when
  all of this holds, each refused by name otherwise: it is a plain disk (at the top of the tree, of
  type disk; not an array, a loop device, a mapping, a ZFS volume, a zram or nbd device, or a disk
  built on another, as bcache is) or a partition of one, not removable and not empty; a
  partition's extent (its START and size from the same lsblk call) lies inside its disk and
  overlaps no other partition, and a disk with an overlapping pair refuses every partition of it,
  since writing one destroys the other, and the disk itself names the pair; a partition with no
  type udev can read that ends at its disk's last byte is one the kernel cut there, and is refused
  as reaching past the disk's end; every
  partition's type, on the device or for a disk on any of its partitions, is Linux filesystem data
  (GPT `0fc63daf-…`, MBR `0x83`) or ZFS (`6a898cc3-…`, `0xbf`), compared without case, and any
  other type or none refuses it, since a boot, firmware, reserved or extended partition may carry
  no signature; nothing is mounted on it, used as swap or built on it; neither lsblk nor `wipefs`'s
  listing of it shows a signature of any kind (a filesystem, swap, a partition table, or a member's:
  any `*_member` (a RAID, LVM or zfs member, an exported pool's included), `bcache`,
  `ceph_bluestore`, LUKS), nor for a disk any partition; the exclusive open `wipefs --all --no-act
  --types sail_exclusive_probe` makes finds no other holder (`--no-act` skips the writes, and the
  type filter matches no signature, so wipefs neither reports anything erased nor re-reads a
  partition table, as an unfiltered `--no-act --all` does; udev may re-read one when the device is
  closed, which writes nothing, so a disk's partitions are probed before the disk, Sail waits for
  udev to settle after a disk's probe, at most 10 s, and a partition gone while it is probed or a
  table that does not settle is refused as a partition table that is changing); no process has it,
  any of its partitions, or for a partition its disk, open at
  all, read from every `/proc/<pid>/fd` and matched by device number, so a holder is seen through
  any node or path it opened the device by, in any mount namespace (a process whose open files
  cannot be read refuses it too, and an exclusive holder the walk cannot find is said to be one
  Sail cannot name);
  and neither it nor another partition of its disk is a device of an imported pool,
  whatever class it is listed under (`zpool list -vHP <pool>`), named with the pool and with
  Incus's pool when Incus holds it. Where it sits does not matter: a blank partition on the
  system's disk is taken, and everything the system uses there carries a signature, a mount or a
  boot type. A device whose only obstacle is a filesystem, swap or a bare partition table names
  the `sudo wipefs --all <device>` the operator may run; one in use names the use, and a member
  of anything the command that frees it (a zpool `zpool import` lists: import it or `zpool
  labelclear -f` it, since labelclear refuses an exported pool's device without `-f`; the labels
  of a pool it does not list, destroyed: `zpool labelclear`, never import), never wipefs; a pool's
  whole disk is named by its pool. A whole disk that holds only what a destroyed zpool left there,
  zpool's own layout (a GPT of a ZFS data partition, with no labels or a destroyed pool's, and its
  8 MiB reserved partition) and nothing else, names the commands that return it to blank, in order:
  `zpool labelclear <data partition>`, then `wipefs --all <disk>` (`DeviceRules.zpoolLeftovers`;
  verified on a loop device by `PoolDevicesIT`). Of two devices named, each is asked every rule
  until one refuses it, the other going on, and one refusal names what is wrong with each, in the
  order named. A refused device that holds a filesystem unmounted names it. What
  neither the open nor the walk sees is a consumer that does not keep the device open while Sail
  looks, a stopped virtual machine's raw disk or a closed dm-crypt volume with no header. A disk
  with no partition table and no signature is blank to Sail, even where a filesystem survives
  further in after its table was erased. The check runs when the flags are read and again just
  before the pool is made, which refuses unless the device is the one first cleared (its or its
  disk's WWN or serial, its major:minor and its size in bytes), and once more before the create
  that follows Incus restarting to see ZFS; each re-check is the last command before its create.
  The walk of `/proc` takes seconds on a busy box, so it runs after lsblk is read and before the
  device is probed: the device's own probes, then its by-id name, are the last look at it before
  Incus is handed it.
  A device whose disk has a hardware identity (a WWN, or an NVMe EUI, NGUID or vendor id) is handed
  to Incus by the path udev names from it (`/dev/disk/by-id/wwn-…`, `nvme-eui.…` or `nvme-nvme.…`,
  with `-partN`), only when that path resolves to the device checked, so no other disk
  can stand under the name the pool is made on; a disk with none, as on GCP, is handed by its
  kernel path. There, a disk physically replaced under the same name between Sail's last check and
  the pool's creation is judged by `zpool create` alone, which refuses a filesystem, swap, a pool
  member or a device in use, but not an empty partition table or filesystems inside MBR
  partitions: do not change disks while `host init` runs. Zpool's offer to force a create it
  refused is never passed on: the refusal says what zpool found and that Sail erases nothing.
  Offered disks (none named) are only whole blank ones.
  A pool on one partition or one disk has no redundancy: losing that device loses every container
  on the pool, however the system's own disks are mirrored.
  *`PoolDevicesTest` (on lsblk, wipefs and zpool output captured from this devbox, a GitHub
  runner and four GCP proofs taken through blank, partitioned, RAID, pool, swap, btrfs,
  swapped-disk, overlapping-partition and pivoted root-on-ZFS and btrfs layouts, plus hand-written
  layouts marked as such),
  `PoolDevicesIT` (the runner's own disks, read-only; the probe on a loop device mounted and
  mapped; a `/dev/mapper` path refused as a dm device; a pool with every vdev class; Incus making
  the pool Sail asks for on a blank loop device, and zpool refusing one that took ext4 after the
  checks, its ext4 kept; a loop device a process holds open plainly, through a device node of its
  own, refused until it lets go, and a partition of one whose whole device a process holds), `HostProvisionerTest.aDeviceMountedSinceItWasNamedIsRefusedAndUntouched`.*
- **Z3. One pool, one owner.** Sail only reads ZFS (`zpool list`, `zpool status`); every pool,
  dataset, snapshot and copy is made or removed by Incus. *`HostProvisionerTest.aZfsPoolOnAWholeDiskIsIncussOwnAndTheProfilePutsContainersOnIt`.*
- **Z4. The ZFS cache cap is set before ZFS can take memory.** Step 3 writes
  `/etc/modprobe.d/sail-zfs.conf` (`options zfs zfs_arc_max=`, a tenth of memory, at most
  16 GiB and at least the 64 MiB ZFS honours, with `zfs_arc_min` lowered to half the cap where
  the ceiling falls under ZFS's default floor of a thirty-second of memory) before installing
  zfsutils-linux, and to the loaded module when ZFS is already in, so it holds from the next load
  and across reboots. Where `/` is on ZFS the module loads from the initramfs, which carries a
  copy of `/etc/modprobe.d`, so init runs `update-initramfs -u`. It decides from what the next
  boot applies, the merged configuration `modprobe --showconfig` lists from every file modprobe
  reads and the kernel command line: a cap the operator set there that Sail did not write, or a
  value in Sail's own file other than the one Sail writes for this box (the operator's edit), is
  kept, nothing written, and the step names it; a value only the loaded module holds is gone at
  the next boot, so Sail writes its own;
  the cap Sail wrote before is removed, so the operator's is the one modprobe applies whichever
  file sorts last.
  *`HostProvisionerTest.theZfsCacheIsCappedBeforeTheToolsThatLoadZfsAreInstalled`, `ZfsCacheCapTest`.*
- **Z5. A `dir` box keeps working unchanged.** A re-run of `host init --storage zfs --pool <new>`
  on a box whose profile exists adds the pool beside the old one and touches no container, no
  profile device and `host.yaml`'s storage; `host status` lists it. A project's workspaces and
  its template go on it (**Workspaces**). A pool name Incus already has with another
  driver is refused before anything is installed; a zfs pool Incus already has is kept, and a
  source flag that re-run would ignore is refused by name, while the command that made it, a disk
  or a file of the same size, runs again as a no-op: `--disk` and the pool's source are compared as
  the devices `realpath -e` resolves them to, so any name of the pool's device (its kernel path, the
  by-id path Incus holds, another link of the disk) is the same device, and a source that resolves
  to nothing is refused as the pool's device gone. A zfs pool Incus no longer has when the pool is made is never made from its
  zpool. A dry run reads the profile, pools and packages the box has, so it shows the base
  profile staying where it is and says whether Incus and ZFS would be installed, which bridge, pool
  and profile it would create, whether the image would be cached and the bridge rules added, and
  ends "Dry run done: nothing was changed" rather
  than "Server ready".
  *`HostProvisionerTest.aDirBoxWithContainersAddsAZfsPoolBesideItsOwnAndTouchesNoContainer`,
  `HostProvisionerIT`.*
- **Z6. A mirror is two disks, made whole or not at all.** Two `--disk` flags make one pool that
  mirrors them, and nothing else: Incus's own source `mirror=<a>,<b>` (`driver_zfs.go`
  `parseSource`, API extension `storage_zfs_vdev`, Incus 6.0.1 and later; an Incus without it is
  refused before the devices are cleared again), which Incus turns into one `zpool create -m none
  -O compression=on <pool> mirror <a> <b>`, never `-f`. Sail makes no zpool and hands Incus no
  existing one. Zpool checks both devices (`is_device_in_use`, `check_replication`) before it
  labels either (`make_disks`), and the kernel creates no pool unless both open, so every refusal,
  Sail's or zpool's checks', leaves both devices untouched, and no path makes a one-device pool
  where a mirror was asked for. A failure inside `make_disks`, which writes the devices one after
  the other (a partition's first 4 KiB zeroed, a whole disk given a new table), can leave the
  first written and the second not, with no pool: both were cleared blank, so nothing is lost,
  and a re-run refuses what it finds by name. A failure after the create is Incus's own revert,
  which destroys the whole pool. Because `make_disks` writes before the kernel finds a pool name
  taken, a zpool already imported under the pool's name is refused at step 5 before Incus is
  asked (`zpool list -H -o name`), for one device and a mirror.
  Each device is cleared by `PoolDevices.cleared`'s one decision, every rule asked once of each:
  the names resolved, lsblk read once and judged per device, the pair judged, the `/proc` walk read
  once and matched per device, each device's listings and pool reads, then each device's
  exclusive probes, then each by-id path; so at the re-check before the create the probes of both
  are the last commands, then the by-id `realpath`s, and the window before Incus's `zpool create`
  is one device's plus the other's probe and those `realpath`s. The pair is refused when it is not two physical disks (one device, partitions of
  one disk, disks with one WWN or one serial, NVMe namespaces `nvme<C>n<N>` of one controller), or
  when the sizes differ by more than the 16 MiB `zpool create` mirrors without force (`ZPOOL_FUZZ`):
  a pair the spec wanted taken at 40 and 60 GiB cannot be made without force, so it is refused
  naming both sizes; within the 16 MiB the output says how much of the larger goes unused. A
  re-run compares the `--disk` devices and Incus's `volatile.initial_source` as sets of the devices
  `realpath -e` resolves them to: either flag order is a no-op, one of the two or another pair is
  refused naming the flags, a member that resolves to nothing is named as gone. The devices
  compared are the pool's members as ZFS lists its imported zpool now (`PoolMembers`: `zpool list
  -vHP`, and `-vH`, in which ZFS names a whole-disk vdev by its disk), not Incus's record, whose
  kernel names can move across a reboot or outlive a `zpool replace`; `host init` and `host status`
  say the same, and Incus's record is used only for a zpool ZFS says is not imported or that does
  not answer (Z7), said as recorded at creation. Members are the data vdevs, the rows before the
  listing's first class header (`ImportedPools.classes`, the one parser of `zpool list -vH`): a
  log, cache, spare, special or dedup device an operator adds with `zpool add` is no member, so
  the re-run of the two-disk command keeps the pool; `host status` names those on a row of their
  own (`plus a log device /dev/sde and a cache device /dev/sdf`) and `--json` as
  `auxiliary_devices`, by class (`{}` when ZFS listed none; the key is absent for a pool said as
  Incus recorded it, not imported or not answering, since ZFS listed nothing); `ImportedPools`
  still counts every class as a device in use. The NVMe rule refuses two persistent disks of a cloud VM that shows
  every disk as a namespace of one controller (GCP); SCSI-attached disks there are separate.
  `host.yaml`'s `pool_source` is Incus's string, `mirror=<a>,<b>`, said as `a mirror of <a> and
  <b>`. *`PoolDevicesTest.twoBlankDisksAreAMirrorOfTwoDevicesEachClearedAsOneIs`,
  `PoolDevicesTest.twoPartitionsOfOneDiskAreRefusedAsAMirrorBeforeAnyProbe`,
  `PoolDevicesTest.twoNamesOfOnePhysicalDiskAreRefusedAsAMirror`,
  `HostProvisionerTest.aMirrorIsOneIncusCreateOfBothDevicesEachProbedLastAndNeverForced`,
  `HostProvisionerTest.aSecondDeviceThatTookASignatureRefusesTheMirrorAndNoPoolOfOneDeviceIsMade`,
  `HostInitCommandTest.aReRunOfAMirrorInEitherOrderOfItsDisksKeepsIt`,
  `HostInitCommandTest.aReRunOfTheTwoDiskCommandKeepsAMirrorTheOperatorGaveALogOrCacheDeviceByHand`,
  `PoolMembersTest`, `PoolDevicesIT`.*
- **Z7. What Sail says of a pool's health is what ZFS says now.** `PoolHealth` reads `zpool status
  -P <zpool>` in the C locale: the ` state:` line is the pool's, and each leaf of the config table
  not ONLINE (a path, or the GUID of a device absent at import, named by the path it `was`) is
  named with its state; "no such pool" is not imported. Every read Sail makes of zpool (`status`,
  `list`, the `import` listing) is given the one bound, `Zpool.BOUND`, 10 s: one that does not
  answer in time, fails, or says no state is "did not answer" and why; one that cannot be run
  (ZFS not installed) says nothing. Once zpool has not answered for a pool, that command asks it
  nothing more about the pool, so a hung pool costs one bound, not one per read: `host status` on
  a box with two hung pools answers in about 20 s, each pool said as Incus recorded it, "zpool
  <pool> did not answer within 10 s", with `health did not answer within 10 s`; `host init`'s
  flags check and its pool step refuse, changing nothing, since what the pool is on and whether a
  device is in use cannot be told; a read that decides whether a device is free (`ImportedPools`)
  refuses too, and is never read as no pools.
  `host status` puts it in rows under each zfs pool's (`health <state>`, each device not online
  with its state, and when DEGRADED what mends each: `zpool online` for a device taken offline,
  `zpool replace` for one gone or failed; the banner's rows a pool may run
  to) and `--json` carries `health` and `unhealthy`. The verbs that change a workspace or a
  template (create, start, stop, delete, template build) read the health of the mirror they act
  on: DEGRADED goes on, said once on stderr; any other state, and a mirror whose health zpool does
  not tell (it cannot be run, does not answer or fails), is refused naming it and `sudo zpool
  status <pool>`, never waved through. A pool of one device or a file is left to Incus there as in 0.67.0, its
  health shown by `host status`. Sail replaces and resilvers nothing. *`PoolHealthTest`,
  `HostStatusCommandTest.aDegradedMirrorNamesTheMissingDeviceAndTheReplaceThatMendsIt`,
  `WorkspacesTest.aFaultedPoolRefusesEveryVerbThatChangesAWorkspaceOrTemplateAndChangesNothing`,
  `WorkspacesTest.aMirrorWhoseHealthZpoolDoesNotTellRefusesEveryChangeAndChangesNothing`,
  `HostStatusCommandTest.aZpoolThatHangsCostsOneBoundPerPoolAndThePoolIsSaidAsIncusRecordedIt`,
  `HostInitCommandTest.aReRunFindingAZpoolThatHangsRefusesAfterOneBoundAndChangesNothing`,
  `HostProvisionerTest.aPoolWhoseZpoolHangsRefusesThePoolStepAfterOneBound`,
  `PoolDevicesTest.aZpoolThatDoesNotAnswerRefusesTheDeviceAfterOneBoundAndIsNeverTakenForNoPools`,
  `PoolDevicesIT`.* CI's incus suites run Zabbly's current stable Incus, unpinned, as a new box
  installs it; Ubuntu's own 6.0.0, which a box keeps when it came with it, is covered only by the
  unit tests of the mirror's refusal of it (`IncusStorageTest`, `HostProvisionerTest`).

Incus finds the ZFS tools when a pool is created, not only when it starts (its driver looks
them up on each load until one succeeds; only `incus info`'s list of supported drivers is read
at start), so a box whose Incus started first needs no restart. If Incus still says a tool is
missing, init restarts it only on a box with no container, saying so, and otherwise names
`systemctl restart incus` and stops. On a `zfs` pool a container's disk limit is the root disk's
`size`, which Incus sets as the dataset's `quota` (`zfs.use_refquota` would make it `refquota`;
Sail leaves the Incus default), so a write past it fails inside the container with "Disk quota
exceeded" and the snapshots of that container count against it. A copy of an instance's
snapshot on the pool is a `zfs clone` whose `origin` is the snapshot. `sail host status` lists
every pool with its driver, source and free space (`incus storage list`, `incus query
/1.0/storage-pools/<pool>/resources`). A paused container (`incus pause`) reads as
`ContainerState.Frozen`, `frozen` at the API and counted in `host status`; apply and `project
start` resume it with `incus start`, and stop, restore, rename and resize treat it as live.

**Workspaces** (`BoxInstances`, `WorkspaceTemplate`, `Workspaces`, `ProjectWorkspaceCommand`,
`ProjectTemplateCommand`). A project runs several workspaces on one box, each its own container
with its own tree, services and ports, cloned from the project's template. On a 4-vCPU cloud VM
the clone takes about half a second and a whole create, the clone, the start and making it its
own, about three (2.9 to 4.3 s over 32 creates, median 3.2 s).

- **The template** is the instance `<project>--tmpl`, built by the project's own
  `ProjectProvisioner` run against that name (`ProjectProvisioner.Instance`: the name every step
  addresses, the pool the launch puts it on, and the keys it is born with:
  `user.sail.template.of=<project>`). Its progress is kept in `template-provision-state.yaml`
  beside the project's own. Once built it is stopped, records three keys and is snapshotted as
  `v<n>`, so each version's snapshot carries its own record:
  - `user.sail.template.current=v<n>`;
  - `user.sail.template.inputs=<digest>`, the digest apply already records
    (`ProjectProvisioner.inputs`: the definition and the workstation key);
  - `user.sail.template.last`, the highest version ever given, so a number is never given twice.
- **Commands.**
  - `sudo sail project template build <p>` builds it unless its current version was built from the
    definition as it is.
  - `POST /v1/projects/{p}/template:build` (an admin, Access's Build a template) builds it the same
    way, through the same lane (`TemplateBuild`, one implementation behind both doors), cloning with
    the caller's own stored git tokens; the CLI clones with the box's person's and records them as
    the builder. Every refusal is answered before anything changes: an admin's role, on a node its
    own person's (others are told templates are built on main), resources in the definition, a
    set-up runner (the command line's build refuses those two in the same words, from
    `TemplateBuild.requireResources` and `hostOf`), and a token for every repo host that asks
    (`login_not_stored`, its remedy typed). A member is told "Only an admin builds <p>'s
    template.", a node's own person who is a member among them. The build then runs on a thread of sail-api's (`TemplateBuildService`), so it outlives
    the request: `202` once it holds the template's lock, `200` when its version was built from the
    definition as it is, answered as a read right after would answer with `outcome: current`
    beside it. A second request while one
    runs joins it (`202`, `build.joined`) and needs no token of its own, the CLI's build included;
    one that arrives before this process's build holds the lock waits for it. Builds of different
    projects run side by side.
  - `GET /v1/projects/{p}/template` changes nothing and waits on nothing: a probe of the lock, the
    record, one Incus read. It answers `state` (`ready` while a version is current, `building`,
    `failed` when none is current and the last build failed or was cut short, else `missing`),
    `version`, `stale`, `steps` (20), `step_names` (`TemplateBuild.STEP_NAMES`: step n is the n-th,
    the `ProjectPhase`s lower-cased in their order, then `template_finished`; the provisioner numbers
    each step by `ProjectPhase.step()`, the same order), `build`, the last
    build's record, so a rebuild that failed
    while an older version serves is told beside that version, and when present the hand-saved facts
    (`saved_by`, `saved_at`, `note`) and an open edit session (`editing: {by, since}`). `GET /v1/projects` gives each
    project's `template` state, Incus listed once for all. `sail project template status <p>` reads
    the same status (`--json` prints the exact map the route answers).
  - **Template edit sessions** (`TemplateEdit`). An admin prepares a template's disk by hand and
    saves it as the next version:
    - `sudo sail project template edit <p>` and `POST /v1/projects/{p}/template:edit` (same
      `BUILD_TEMPLATE` gate as `template:build`) refuse a missing template, a template with no
      current version, an active or cut-short build record, an unproven template, or a credential
      that names no person; otherwise they start the template if stopped, without giving anyone's credentials, and
      record `user.sail.template.editing.by`, `user.sail.template.editing.since` and
      `user.sail.template.editing.editors` (everyone who entered the edit, by handle in the order
      they did, comma-separated: here its opener) in one `ContainerConfig.set`. The CLI then opens a login shell as the workspace user (`ShellCommand.runShell`)
      and prints the save and discard commands when it exits.
    - `edit` on a template whose edit is already open (a dropped shell, a reboot, a save refused
      for a token found) puts the caller back in that edit, whoever opened it, since the gate is
      who may build the template: under the template's lock it lists the caller among the edit's
      editors when they were not in it before (one `ContainerConfig.set` of the editors key, before
      anything is started, since they type in it), starts the template if stopped and gives
      nobody's credentials, so the recorded opener and time stay. The route refuses another admin
      (`409`, "Someone else is editing this template from its channel: take the edit over in the
      channel's Environment.") while the server holds the edit as someone else's in the channel
      whose Environment the project is (`TemplateEditDoor`), and so do the save and discard routes;
      the command line does not. The CLI
      says whose edit it is and since when before the shell opens (`enteredLine`); the route
      answers 200 with the same map and `already_open: true` (`TemplateEditResponse`; `false`
      when this call opened it, and `--json` prints the same). No lock is held across a shell, so
      several can be in one edit at once (Incus runs each `exec` on its own); a save or discard
      stops the container, which ends every shell still in it.
    - `sudo sail project template save <p> --note "..."` and `POST /v1/projects/{p}/template:save`
      validate the note once before anything is read or changed (stripped, 1 to 200 characters, no
      ISO control characters, at least one letter or digit), then under the template's lock start
      the template if stopped, run `WorkspaceCredentials.clean` with the stored git tokens of the
      saver, of whom the edit mark names and of everyone the editors key lists (`OpenEdit.searched`:
      an edit handed over, or entered by another admin, is searched for all of them; the route's
      and the channel's, fail-closed through `TemplateTokens`: an editor the roster no longer holds
      refuses the save, since their tokens cannot be named; the command line's save searches the
      same way, through `HostIdentity.templateTokens`, from the roster on the box), stop
      it, write `user.sail.template.current`, `.last`,
      `.saved.by`, `.saved.at` and `.note` in one `ContainerConfig.set` (leaving
      `user.sail.template.inputs` untouched so an unchanged definition stays current) that also
      clears the edit mark, snapshot `v(max(existing vN snapshots, last) + 1)`, and only then clear
      the editors key: a version's snapshot carries its own record and no edit mark (it may carry
      the editors of the edit it saved, which nothing reads there). A save cut between that key
      write and the snapshot (sail-api restarted, the box rebooted) leaves the saved facts with no
      version current and the editors listed, which `save` and `discard` take for the edit it still is, so either
      finishes it; until then creates are refused, and `edit` enters nothing and names the two. Every restore clears
      the mark as well (`WorkspaceTemplate.restoreNewest`). A token
      found or a clean that fails leaves the edit open without marking the template unproven,
      stopping a template the save started and leaving one found running running; a failed key
      write or snapshot puts every changed key but `last` back, the edit mark with them. A later build clears the three
      saved keys.
    - `sudo sail project template discard <p>` and `POST /v1/projects/{p}/template:discard` stop
      the template if live, restore the newest version's snapshot (sharing `WorkspaceTemplate.restoreNewest`
      with `rollBack`), clear the three edit keys and leave it stopped.
    - A channel's verbs (`TemplateBox`) run each of `save`, `discard`, `takeOver`, `resume` and
      `rest` on one edit alone, the one whose mark its row keeps (`TemplateEdit.only`): the mark is
      compared under the template's lock, a save that was cut being the edit of whoever saved it,
      and a verb that finds another edit is refused (`TemplateEdit.NotThatEdit`) having changed
      nothing. `takeOver` stops the template, marks it its new editor's since the time the server
      recorded and adds them to the editors; asked again of a template marked so already it does
      nothing. A lane that names no edit (the command line, the project routes) acts on whichever
      is open.
    - While an edit is open, workspace creates keep cloning the current `vN`, a build of a changed
      definition is refused in `WorkspaceTemplate.buildIfStale`, and server restarts or host reboots
      leave the edit open for `save` or `discard` to finish (`endCutShort` leaves open edits alone,
      and both `save` and `discard` work when the template was stopped meanwhile). The six edit and
      saved keys are in `Workspaces.TEMPLATE_KEYS` so clones drop them with the ready mark.
    *`TemplateEditTest`, `TemplateEditHandOverTest`, `TemplateEditRoutesTest`, `RouteGateSweepTest`, `ScopedReadsTest`,
    `ProjectWorkspaceCommandTest`, `RootRequiredTest`,
    `WorkspaceIT.anEditSessionSavesToTheNextVersionAndDiscardRestoresIt`.*
  - **The record.** Each build, from either door, keeps `<projects>/<p>/template-build.json`, written
    whole and durably (a temporary file beside it, flushed, renamed over it, the directory flushed)
    at every step: `by`, `started_at`, `step` of `steps`, `step_started_at`, `kept` (steps a
    resumed build found done), and once it ends `outcome` (`built`, `failed` or `interrupted`),
    `ended_at`, `reason` and `remedy`. Steps 1 to 17 are the provisioner's; step 18 is the lane's
    finish (strip, check, stop, record, snapshot). A failure's reason is its words when written for
    a person (`Remedied`); any other, a tool's output, goes to the log, and the record says the
    runner could not finish. A template is building while its lock is held and its record has no
    outcome: a create checking the version holds the lock too.
  - **A build cut short** (sail-api restarted, a command-line build killed) leaves a record with no
    outcome and a free lock. A read says it as it is, at once: `interrupted`, its template being
    cleaned or cleaned within a minute. sail-api ends every one as it starts and then once a minute
    (`TemplateBuildService.CLEANUP_EVERY`), so a command-line build killed while sail-api runs is ended
    within a minute, never left running with its builder's token until a restart: under the lock,
    the template is started if stopped, stripped, searched for its builder's tokens (as stored
    then; the values a build is given live only in its process and are never written) and
    stopped, and only then is the record ended `interrupted`. A build whose process still holds
    the lock is never touched. While it ends one, a read says the build was cut short, not that it
    runs. The strip needs no dev user, so a template cut before step 6 made one is stripped too.
  - **No token survives in a template, structurally.** Workspaces clone a version's snapshot
    (`<p>--tmpl/v<n>`), made only after that build's strip and its search for the tokens it was
    given passed; never the template as it stands. A build that failed or was cut short, whose
    strip or search failed or found a token, or whose template could not be stopped after them (its
    record says which), marks its template `user.sail.template.unproven`, and
    the next build never builds on it: it restores the newest version's snapshot (or, with none,
    deletes the template and launches it anew), clears the mark and runs every step. A strip and
    search that passed is proof enough, as it is for a build that finished: the strip removes every
    file a build writes a token to.
  - `sudo sail project workspace create <p> <name>` builds it first when there is none or it is
    stale. It then clones it with `incus copy <p>--tmpl/v<n> <p>-<name>`, passing the workspace's
    keys at the copy: `-c user.sail.project=<p> -c user.sail.workspace=<name> -c
    user.sail.template=v<n> -c user.sail.created_ms=<ms> -c user.sail.creating=1`, and the
    definition's size, which the version's snapshot holds only as it was when it was made: `-c
    limits.cpu=<n> -c limits.memory=<size> -d root,size=<size>`.
  - It starts the clone and makes it its own in one `incus exec` (`Workspaces.PREPARE`, constant
    text with the project, the workspace and each repo's path and base branch as its arguments):
    a new machine-id, the project's name as its hostname (which the in-container helpers read the
    project from), new SSH host keys made under that name, each repo fetched and on the branch
    named after the workspace, sshd restarted onto the new keys once systemd answers (it boots
    while the repos are fetched), and the dev user's bus. Before any fetch it waits up to 30 s for
    `eth0` to get an IPv4 address; a clone that gets none is not made: the script fails naming
    the wait, `systemd-networkd`'s state of the link when it has one, and what to check
    ("acme-try got no address on eth0 within 30 s (networkd says carrier, failed), …"), and the create
    removes it as any failed create does. Each fetch first waits, up to 10 s, until
    its remote's host resolves, asking the resolver itself (`getent hosts`, `Workspaces.FETCH`, a
    deadline on bash's `SECONDS`), never reading a failed fetch's words: a clone's address comes up
    a fraction of a second before its resolver, and more when several start at once. The script prints
    `sail-step <step> <epoch ms>` as each step ends, and `sail-count fetch_retries <n>`, how many
    times its fetches asked again.
  - Then come the shared files and the machinery, as `project start` reconciles them, and last one
    write: `user.sail.ready`, clearing `user.sail.creating` and the template's own keys
    (`user.sail.template.of`, `.current`, `.inputs`, `.last`, `.editing.by`, `.editing.since`,
    `.saved.by`, `.saved.at`, `.note` and `user.sail.inputs`), which the
    clone carried from the copy: a workspace is no template.
  - It says `Created <name> from v<n> in 3.2 s (clone 0.5 s, start 0.4 s, ready 2.3 s)`, and
    `--json` adds `timings.ready_steps`, the readiness step by step in milliseconds (`identity`,
    `network`, `repos`, `sshd`, `bus`, `files`, `machinery`, `mark`), and `fetch_retries`, a count.
  - One create of a workspace runs at a time, under `<p>-<name>.workspace.lock`, and the template
    is read inside its own lock, so two creates of one stale or missing template build it once.
  - `list`, `shell`, `start`, `stop` and `delete` act on the workspace the seam finds.
    `delete` asks first, once the workspace is found, naming it and that its uncommitted work is
    lost (`--yes`); a missing workspace or `main` is refused without a question.
    `create`, `delete` and `template build` are root's, as `apply` and `destroy` are.
  - `GET /v1/projects/{p}/workspaces` lists the same rows, read in scope.
- **The seam.** `BoxInstances` reads the box's instances in one `incus list` and says what each one
  is, from its keys and its name:
  - a **workspace**: the one named `<p>-<w>` that carries `user.sail.project=<p>` and
    `user.sail.workspace=<w>`;
  - a **template**: the one named `<p>--tmpl` that carries `user.sail.template.of=<p>`;
  - a **stray**: either set of keys under another name, as a hand copy carries them;
  - **plain**: no workspace or template key. This is the container of the project it is named
    after when the box holds that project, and otherwise not Sail's. Sail launches a project's own
    container carrying `user.sail.project=<p>`, which tells it positively (`projectsOwn`), the
    only way a deleting rule may take it.

  Every command that walks the box's instances goes through the seam, and each takes the kinds
  below:

  | Command | Takes |
  |---|---|
  | the sync round's teardown | the own containers of leaving projects (`projectsOwn`); their workspaces and template |
  | `project apply --all` | plain only |
  | `GET /v1/projects` | plain only |
  | `project list` | templates, for their current version, and workspaces, counted by project and whether each runs |
  | the server's switch to channels (`SwitchPass`) | whole workspaces labelled for an active person by id, each read again under its lock before it becomes its owner's thread; an instance listed with none of its keys is waited for, never acted on |
  | `agent status` | plain only |
  | `snaps prune` (all projects) | plain only |
  | the boot sweep | plain containers of held projects, and whole workspaces of them |
  | the authorized-keys rewrite | every container on remove; a project's container and whole workspaces on add |
  | `project resources set`, and the sync round's resize | the project's own container, its template and its workspaces, each by its keys (`belongsTo`); an instance of the project's name that is another's is not the project's and is passed over |
  | `project stop --all`, `host status`, the overcommit hints, `host init`'s restart check | every instance, as before |
  | every verb that addresses a container by a project's name (`project start`, `stop`, `switch`, `shell`, `exec`, `logs`, `connect`, `containers`, `snapshot create`, `list`, `restore`, `delete`, `rename`, `config show`, `install-agent`, `repo add`, `service add`, `service remove`, `apply`, `files`, `agent run`, `attach`, `logs`, `report`, `status`, `sweep`, `watch`) | plain only: `ContainerManager.queryState` and `queryInfo`, which each passes through, refuse an instance of the project's name that is a workspace, a template or a copy (`BoxInstances.Taken`), naming what it is and what frees the name; `snapshot prune`, `create` and `destroy`, which read no state, ask `BoxInstances.requireNotTakenFor` |
  | every API door that reaches a container by a project's name: every run launch that names no spec (ad hoc, a spec-less room's member), serve and ports, snapshots and restore, skills share, agent status, logs and report, through `ProjectLoader` | plain only: the loader's `queryState` refusal is `409 conflict` with the reason and remedy |
  | dispatch and every run launch of a spec (build, review, fix, resumed build, room wake, live member), through `RunPlaces` | the spec's own workspace alone: the instance `RunPlace` names that carries the project's and the spec's keys; a person's workspace or another spec's under that name is refused, naming it |
  | the terminal host's open (`PtyAdmission.instance`, `HostLanes.Pty.admitInstance`) | plain only: asked once per open, outside the host's lock, of the one instance by name (`incus list ^<p>$`, `BoxInstances.lookup`) within 3 s, and refused, saying so, when Incus does not answer in that time; an attach and a ticket ask Incus nothing, an attach joining a session an open already admitted |
  | `skills ls`'s read of hand-made skills, `project create`, `POST /v1/projects` | plain only, by the same one-name lookup within 3 s (`BoxInstances.namedIfReadable`); an Incus that does not answer in time holds no instance of the name |
  | the resource reconcile after a sync round | plain only: a project whose name is another's instance has no container here, and is skipped |
  | the sync round's arrival notice | names once, in the round that brings it, a project whose name is another's instance, with what frees the name |
  | `project create` and `POST /v1/projects` | refuse a name this box holds as a workspace's, a template's or a copy's instance |

Each row with the tests that prove it:

- **W1. The project's container is untouched.** No verb writes to, copies from, snapshots or
  restarts the instance named after the project, which is the default workspace `main`. `main` is
  listed, and every other verb refuses it, naming the project verb that does it (`project start`,
  `stop`, `shell`, `destroy`).
  *`WorkspacesTest.noVerbWritesToCopiesFromSnapshotsOrRestartsTheProjectsOwnContainer`,
  `WorkspacesTest.theDefaultWorkspaceIsRefusedByEveryVerbThatWouldTouchItNamingTheProjectVerb`,
  `ProjectProvisionerTest.aTemplateIsProvisionedIntoItsOwnInstanceOnItsPoolAndTheProjectsContainerIsNeverNamed`,
  `WorkspaceIT` (the container's state, snapshots and config unchanged).*
- **W2. A workspace is a clone of a template snapshot.** Its dataset's ZFS `origin` is the
  template's `v<n>`. Sail copies only from a snapshot, never from an instance (whose snapshots
  would be sent whole), and refuses a template that is not on a ZFS pool.
  *`WorkspacesTest.aFirstCreateBuildsTheTemplateAsV1OnTheZfsPoolThenClonesItsSnapshotAndSaysWhatItTook`,
  `WorkspacesTest.aTemplateThatIsNotOnZfsIsNeverCopied`, `WorkspaceIT`.*
- **W3. The instance is the record.** A workspace is the instance the seam says it is, with its
  keys set as the copy makes it. Listing reads only Incus, deleting the instance deletes the
  workspace, and no row is written.
  *`WorkspacesTest.theListShowsTheDefaultWorkspaceThenEveryCloneWithItsStateTemplateTimeAndAddress`,
  `BoxInstancesTest.eachInstanceIsOneKindToldFromItsKeysAndItsName`.*
- **W4. Names are validated once and never parsed.**
  - A workspace name follows the project-name rule, is not `main`, and does not end in `-`.
  - `<project>-<name>` and `<project>--tmpl` are at most 63 characters.
  - A new workspace is no instance Incus has, no project the catalog holds, and no name ending
    `--tmpl`. A copy carrying its keys under another name refuses it too.
  - A template is no project's name.
  - In the other direction, no project takes a template's name (`NameValidator.requireNewProjectName`,
    at create and in `ProjectStore.create`). A project created on this box, by `project create` or
    `POST /v1/projects`, is refused when the box holds an instance of its name that is a workspace,
    a template or a stray. A box that holds none cannot know, so such a project can still reach a
    box that does, by sync or through another box's API. There it never takes the instance: the
    round that brings it says once that project `<p>-<w>` cannot take instance `<p>-<w>` because it
    is workspace `<w>` of `<p>`, naming `workspace delete` or another name, and every door that
    resolves a container from the project's name refuses it (W10). A run of such a project cannot
    exist here, since its launch is refused, so the doors that act on a run's project are never
    reached.
  - A workspace is found only as the one instance whose name and keys both match. Several, or a
    keyed instance under another name, are refused, naming them all.

  *`WorkspacesTest.aNameThatCollidesIsRefusedNamingWhatItCollidesWith`,
  `WorkspacesTest.aWorkspaceIsTheOneInstanceNamedForItAndCopiesCarryingItsKeysAreRefusedByName`,
  `ProjectCreateCommandTest.aProjectTakesNeitherATemplatesNameNorTheInstanceOfAWorkspace`,
  `ProjectDefinitionOperationsTest.aProjectIsNotCreatedUnderTheNameOfAWorkspaceOrTemplateThisBoxHoldsAndIsWhereNoneIsHeld`,
  `ScopeChangeRoundTest.aProjectThatSyncsInUnderAWorkspacesNameLeavesTheWorkspaceAloneAndSaysSoOnce`,
  `BoxInstancesTest.noProjectIsGivenAnInstanceThatIsAWorkspaceATemplateOrACopy`.*
- **W5. A clone shares no machine identity.** The per-workspace step regenerates the machine-id
  and the SSH host keys, which every clone otherwise has from the template, the keys after the
  hostname, so their comment names the project. The machine-id is written beside the template's
  and renamed over it, so the clone's `systemd-networkd`, which reads it while it configures
  `eth0` and fails the link for good when it finds none, never does. The new keys are made beside
  the template's and renamed over them, so an sshd systemd starts meanwhile never finds none, and sshd is restarted
  onto them only once its unit has finished starting, within 30 s or the prepare fails saying the
  state it was still in; a restart that fails says the unit's result and its last journal lines. Its template's keys are cleared with the ready mark.
  *`WorkspaceIT` (`aWorkspaceTakesItsOwnMachineIdWithoutEverBeingLeftWithNone`: a watcher in the
  clone from its boot records no moment without one); the script is pinned by
  `WorkspacesTest.theScriptThatMakesACloneItsOwnIsPinnedWhole`.*
- **W6. Times are measured and said.** `create` and `start` print each phase and return it in
  JSON (`timings.clone_ms`, `start_ms`, `ready_ms`, `total_ms`), measured on `System.nanoTime`;
  a create's `ready_steps` breaks the readiness down, the script's steps as it timed them in the
  container and the host's after them.
  *`WorkspacesTest.startResumesAStoppedWorkspaceAndSaysWhatItsResumeTook`,
  `WorkspacesTest.aFirstCreateBuildsTheTemplateAsV1OnTheZfsPoolThenClonesItsSnapshotAndSaysWhatItTook`,
  `ProjectWorkspaceCommandTest.aCreateSaysEachPhaseItTookInSeconds`.*
- **W7. A template version is current only once it is whole.**
  - The record moves to `v<n>` after the build and the stop, and the snapshot follows it, so the
    snapshot's own keys are true. A version is current only when it is recorded and its snapshot
    exists: one recorded whose snapshot failed is stale, and the next build is the one after it.
  - A failed build leaves the previous version current, makes no snapshot, and stops a template it
    started or launched; one it found running is left running.
  - A record that cannot be written makes no snapshot.
  - A stale template is converged on its disk, as apply converges a container: packages, repos and
    services the definition dropped stay in it. It is not built again from nothing.
  - The template's lock is held while it builds, and the template is read inside it, so a create
    that waited for another's build clones what it built. A create, from either door, waits for
    another's build no longer than `CREATE_WAIT` (60 s), then is refused `runner_busy` naming the
    build's step of 18 and how long it has run, by its record.
  - Whatever deletes a template holds that lock: a project's destroy, and a node's round that takes
    a project main no longer grants it off the box (`Workspaces.holdIfFree(Instance)`), which
    leaves a template whose build holds it to the round after.

  *`WorkspacesTest.aFailedBuildLeavesThePreviousVersionCurrentMakesNoSnapshotAndStopsTheTemplateItStarted`,
  `WorkspacesTest.aFailedBuildLeavesATemplateItFoundRunningRunningAndOneItLaunchedStopped`,
  `WorkspacesTest.aVersionWhoseRecordCannotBeWrittenIsNeverSnapshottedSoThePreviousStaysCurrent`,
  `WorkspacesTest.aVersionRecordedButNeverSnapshottedIsStaleSoTheNextBuildIsTheOneAfter`,
  `WorkspacesTest.theTemplatesLockIsHeldWhileItBuilds`,
  `WorkspacesTest.twoCreatesOfOneStaleTemplateBuildItOnceAndBothCloneThatVersion`,
  `WorkspacesTest.twoCreatesOnABoxWithNoTemplateBuildItOnceIntoAFreshInstanceAndBothClone`,
  `WorkspacesTest.aVersionNumberIsNeverGivenTwiceEvenWhenEverySnapshotIsGone`,
  `WorkspacesTest.aCreateMeetingABuildOfItsTemplateIsBusyPastTheWaitNamingItsStepAndTime`,
  `TemplateBuildServiceTest`, `ScopeChangeRoundTest.aTemplateBeingBuiltIsLeftToTheRoundAfterItsBuild`,
  `WorkspaceIT.aNodesRoundLeavesATemplateItsBuildHoldsAndTheRoundAfterDeletesIt`,
  `WorkspaceIT.aBuildThroughTheServiceIsJoinedRefusesACreateAndEndsWithItsTokenStripped`,
  `WorkspaceIT.aKilledBuildIsCleanedOfItsTokenAsSailApiStartsAndBuildAgainBuildsIt`,
  `WorkspaceIT.aRefusedCloneThenAStoredTokenResumesAtTheCloneAndEndsBuilt`.*
- **W8. ZFS or nothing.**
  - A new template goes on the base profile's pool when it is ZFS, else on the one ZFS pool beside
    it. Several ZFS pools beside a pool that is not ZFS are refused, naming them.
  - An existing template stays on its pool.
  - On a box with no ZFS pool, every verb that makes or changes a workspace or a template is refused
    before anything changes, naming `sudo sail host init --storage zfs`. Listing answers the default
    workspace alone.
  - A run of a spec is a verb that makes a workspace: on a box with no ZFS pool its dispatch, and
    every lane of the spec, is refused before anything is reserved, naming the same command.

  *`WorkspacesTest.everyVerbThatMakesOrChangesOnABoxWithNoZfsPoolIsRefusedBeforeAnythingChanges`,
  `SailOperationsTest.aSpecsDispatchIsRefusedOnABoxWithNoZfsPoolAndReservesNothing`,
  `WorkspacesTest.aRunOfASpecIsRefusedBeforeAnythingChangesOnABoxWithNoZfsNoTemplateOrAFaultedPool`,
  `WorkspacesTest.aBoxWithNoZfsPoolListsItsDefaultWorkspaceAlone`,
  `WorkspacesTest.anExistingTemplateStaysOnItsPoolWhateverPoolsWereAddedSince`.*
- **W9. One decision.** Every verb first reads the project from the catalog as the box's person,
  through `ReadFilter`, which is what `project apply` asks. A catalog this account cannot read is
  said to be one. The read route declares `Gate.READS_IN_SCOPE` and reads through
  `ProjectGate.readable`. Making, starting, stopping or deleting a workspace, or asking what starts
  in it, is then **Enter a workspace** on its owner (R10): one decision,
  `WorkspaceDoors.refusal` over `Resources.workspace`, for the host CLI verbs, the API routes and
  the terminal alike, taken on the instance the workspace's locked entry found
  (`Workspaces.Entry`). Its owner is the person whose id its label stores (`user.sail.owner_id`,
  read in one place, `Workspaces.ownerOf`); a label with no id, an id that is not its handle's
  active person's, or a person gone makes it no one's. Its owner or an admin enters; a viewer and
  every agent never; one no one owns, an admin alone. Its shell, terminals and files are **Use a
  workspace** on its owner, through the same decision (`project workspace shell` through
  `WorkspaceDoors.startExisting`, `HostLanes.Pty.admitWorkspace`, `admitFiles`, and the host's
  attach, listing, kill and drop, `PtySessionHost.inWorkspace`): its owner alone, an admin no more
  than anyone, and one no one owns, no one. A chat or an agent in a workspace is a second decision
  outside the table: it starts only as the workspace's person (`AgentStarts.notTheirs`), so an
  admin who enters another person's workspace starts none there; one being made is its caller's, and a
  credential that names no person makes none. On a node every person but the node's own acts as a
  viewer (the role rule's cap), so there they are refused naming main, where other people's
  workspaces live. The node's own person keeps a workspace no one is labelled for (one made by
  hand, or one the pass has made nobody's), deciding it as an admin decides it on main, and **N1**
  holds on a node at every door (`WorkspaceDoors.labelledForAnother`, after Access, for the shell
  and the ticket, start, stop, delete with or without force, what can start, and an agent start): a
  workspace labelled for a person the node does not hold by the id its label stores is no one's to
  act on there, its own person included, until the box's disown pass strips it and clears its
  label. On a node, one labelled for a person gone is refused `owner_gone` ("gone is zed's workspace, and
  zed is no longer active here, so it is not stopped until the box's pass leaves it nobody's."), one for
  another person of the handle `not_your_workspace` ("old is labelled for a person this box does
  not know as ada, so no terminal opens in it; …"), and one with no id `not_your_workspace` too
  ("old is labelled for ada without the id that says which ada, …"), each before Incus is asked
  to change it; `sail agent attach` of a spec's workspace asks the same before it starts or enters
  it. Access never takes such a workspace for the node's person's: it is no one's to Access, which
  refuses only what the asker may not do whoever owned it (a viewer, an agent lane, a project out
  of scope), so another member on the node is refused it in these words, never as the node's
  person's. A node offers no delete of it: the box's root acts as the node's person, and the pass is the
  only way such a workspace leaves its label (`MissedStopReconciler`, which lists Incus for it once
  at start, when the roster loses a person or gives a handle to someone new, and when a failed
  strip is due again; an admin on main brings it about by removing the person, and a label edited
  by hand waits for one of those). The pass never gives up on it: a strip that fails is tried again
  an idle period later, then at twice the wait each time, at most an hour apart, until it is
  reached, and each failure writes on the workspace why and when it tries next
  (`user.sail.unreached`, cleared by every write of its label), so meanwhile its doors say "the
  box's pass has not been able to leave it nobody's (Error: …) and tries again at …"; with no such
  word on it, a try not yet made or one whose word Incus refused, they say only that the act waits
  for the pass, never that the next pass reaches it. The word's reason is the strip's error on one
  line, cut at 200 characters, so Incus takes it. A label's handle and id are always written together. N1 refuses new
  entries and attaches: a session opened in the workspace before its label stopped resolving runs
  on, after the host's handover too, until it ends, but no one attaches to it again, its opener
  included, since every attach asks the workspace's door as it is labelled now
  (`PtySessionHost.inWorkspace`), which refuses everyone there; the pass strips
  the workspace's files under it, and what a running process already read stays with it until it
  exits. On main an admin still stops and deletes it
  (`owner_gone` there names the forced delete); a start is refused so, and a terminal or a chat
  in a gone person's workspace is refused as one with no owner ("Workspace 'try' has no owner, so no
  one may enter it. ..."), an admin's too, so its person's credentials stay unread. The
  routes are `POST /v1/projects/{p}/workspaces` (`{"name"}`, from the current template, which the
  server never builds: none is refused naming its build, a stale one is cloned and the answer says
  so), `POST …/workspaces/{w}/start` and `…/stop`, and `DELETE …/workspaces/{w}[?force=true]`,
  each declaring `Gate.decides(ENTER_WORKSPACE)`. A start, a stop, a delete and a terminal's open
  hold the workspace's lock from their decision to their act, waiting for it no longer than 60 s
  (the sweep stopping or deleting it holds it), then `runner_busy`. A start of a workspace whose
  labelled person is no longer active here is refused saying so, and that the next pass leaves it
  no one's. A delete, at the CLI (`--force`) and the API alike, first reads under that lock what
  the workspace holds, with the idle sweep's reads (`WorkspaceHoldings`: `WorkspaceGit`, a
  stopped one started for it and stopped again when refused), and who is in it (Incus's running
  operations: a terminal, an attach, an exec), and is refused (`workspace_holds_work`, 409)
  naming it, its owner when the caller is not, or why it could not be read, unless forced; it is
  read again for a live run immediately before the delete, and a live run of its spec refuses it
  whatever is passed. A stop, and a delete with force, end the workspace's terminals once every
  check that could refuse them has passed, just before they act, each told "Workspace try of acme
  is being stopped by ada, which ends this terminal." (or deleted), which stays true if Incus then
  fails the act; the act's failure goes to whoever asked. Every door that makes, starts, stops or deletes a workspace goes
  through `WorkspaceDoors`; today those are the API and the host CLI, its dry runs included, as
  the SSH gateway serves no `project workspace` command (`SshGateway.API_COMMANDS`). A gateway verb
  for workspaces is added only through `WorkspaceDoors`, so its delete reads what the workspace
  holds as the other doors do.
  *`RouteGateSweepTest`, `ScopedReadsTest`, `OneDecisionSweepTest`, `AccessDoorsBaselineTest`,
  `WorkspaceDoorsTest`, `WorkspaceRoutesTest`, `AccessTest.aWorkspaceIsEnteredByItsOwnerOrAnAdminAlone`.*
- **W10. Every instance on a box is exactly one kind, told from its keys.** No command takes a
  workspace, a template or a stray for a project: each one that walks the box's instances asks
  `BoxInstances`, the only class that lists them.
  *`BoxInstancesSweepTest`, `ProjectVerbsTakeNoWorkspaceTest` (each single-name verb run against
  a workspace, an unfinished workspace and the template, and refused having only read Incus;
  `apply <p>` and `destroy <p>` included; dry runs read Incus for real), `WorkspaceIT` (the same
  verbs on a real workspace and template), `ProjectRenamerTest`, `ProjectLoaderTest`,
  `HostPtyTest.aTerminalNeverOpensInAWorkspaceForAProjectNamedLikeIt`, `SkillOperationsTest`,
  `ContainerManagerTest.aContainerAddressedByAProjectsNameThatIsNoProjectsIsRefusedNamingWhatItIs`,
  `ProjectApplyCommandTest.aBulkApplyNeverTakesAWorkspaceOrATemplateForAProject`,
  `SailOperationsTest.projectsNeverListAWorkspaceOrATemplateAsAProject`,
  `ScopeChangeRoundTest.aScopedRoundLeavesTheWorkspacesAndTemplateOfAProjectInScopeAlone`,
  `ContainerSetupSweepTest`, `ContainerAuthorizedKeysTest`.*
- **W11. A project's instances go with it.** `project destroy <p>` removes the project's
  workspaces, its specs' run workspaces among them, and its template with its container, naming each
  in its confirmation; a run live in one ends as any killed run does. It deletes them under each
  workspace's lock, the template's build lock and the box's create lock (`Workspaces.whileDestroying`,
  each waited for at most 60 s, then refused saying what holds it), read again there: one made
  after it read them refuses it, naming it, and a create that had not cloned yet finds no
  template, so no workspace outlives its project. When a project
  leaves a box's scope, the sync round removes them the same way, and only then. A copy carrying
  the project's keys under another name is not Sail's: it stays, said once, in the round that
  drops the project.
  *`ProjectDestroyCommandTest.destroyTakesTheProjectsWorkspacesAndTemplateAndNothingElse`,
  `WorkspacesTest.aDestroy…` (read again under its locks; a workspace made meanwhile; a create or a
  change that outlasts the wait), `ProjectTeardownTest`,
  `ScopeChangeRoundTest.aProjectThatLeavesTheBoxTakesItsWorkspacesAndTemplateWithIt`.*
- **W12. A workspace is whole or it is not one.** `user.sail.ready` is written last, in the write
  that clears the copy's `user.sail.creating`. A workspace without it:
  - is listed as `incomplete`;
  - is refused by `start` and `shell`;
  - is deleted and made again by `create` when it carries `user.sail.creating`, a create that did
    not finish; one without either had its mark taken off by hand, and `create`, `start` and
    `shell` refuse it alike, naming `workspace delete`;
  - is removed by `delete`;
  - is never swept, and never given a new key.

  One create of a workspace runs at a time: of two of one name, one makes it and the other is
  refused, and the workspace is never deleted under the one that made it.

  *`WorkspacesTest.aWorkspaceIsMarkedWholeLastAfterItsFilesAndMachinery`,
  `WorkspacesTest.anIncompleteWorkspaceIsListedAsSuchNeverStartedOrEnteredAndReplacedByTheNextCreate`,
  `WorkspacesTest.aWholeWorkspaceWhoseMarkWasTakenOffByHandIsNeitherReplacedNorUsedButNamesItsDelete`,
  `WorkspacesTest.twoCreatesOfOneNameMakeOneWorkspaceAndTheOtherIsRefusedLeavingItWhole`.*
- **W13. A spec's workspace stops when no run needs it and goes when its spec is done.** One
  box-local sweep, `SpecWorkspaces`, runs on its own pass each minute (a pass still running when
  the next is due skips it, said once), so it never holds up the missed-stop pass. It walks the
  whole workspaces carrying `user.sail.spec` that `BoxInstances` lists and decides each under the
  workspace's own name lock, the one a run's entry takes: tried, never waited on, a held one left
  to the next pass, the instance looked up again inside it. A failure decides nothing (below), and
  the pass goes on to the next workspace.

  **An entry waits for the sweep.** Every entry of a spec's workspace (a dispatch, a review, a
  fix, a room wake, `agent attach`) takes the same name lock for its check and its entry, waiting
  for a stop or delete the sweep holds it for, no longer than the create lock's 60 s on the same
  clock, past which it is `runner_busy` with its lane's remedy. An instance Incus lists without its
  keys, as it does while another change holds it, is busy too, never taken for a stranger's, and
  the refusal names `sudo incus info <instance>` for one that stays so. `agent attach` creates
  nothing and needs nothing a dispatch needs: `Workspaces.startExisting` takes the same lock, as
  bounded, finds the spec's workspace and starts it when stopped, with no pool or template read
  and the kept mark left as it is; one that is not there (a done spec's is deleted) is refused
  naming `sail spec dispatch -p <p> --spec <id> --restart`, whose run makes it and which reopens
  a done spec. An entry that finds stopped a workspace its check saw
  running, the sweep having stopped it between, starts it only within the box's cap, counted over
  the other whole spec workspaces. A stopped or frozen workspace any other door meets names `sail
  project workspace start <p> <w>`.

  A workspace is **idle** when nothing is in it and 10 minutes have passed since the latest of
  four times: its spec's last run here ending, Incus last starting it (`last_used_at`), this
  sail-api process starting, and the last pass that found something in it (held in memory,
  nothing persisted). Nothing in it means no run of its spec is live on this box (a room's live
  member is one), and no operation Incus is running names the instance. That second check is one
  `incus operation list` per running workspace per pass, `BoxInstances.inUse`: an exec held open
  by `workspace shell`, `agent attach`, a terminal the pty host opened in it (live or detached), a
  live process or a person by hand keeps the workspace for as long as it runs and ten minutes after
  the pass that last saw it. An Incus that does not
  answer counts as one that says something is in it. One held so with nothing run or started in
  it for 12 hours is logged once, naming `sudo incus operation list`. The process start holds a
  restart's first passes off, so the loop that replays a missed stop has the workspace first. The
  last start gives a workspace started by hand, and not yet entered, its ten minutes.

  | The spec is | The workspace is |
  |---|---|
  | erased: the change log holds the erasure of the spec or of its project | deleted at once, ending any agent still in it; nothing is read or pushed |
  | `done` or `archived`, not kept, idle | decided once, below |
  | anything else, or kept, or not one of the project's on this box, idle | stopped; never deleted by the sweep |
  | not idle | left as it is |

  - **The decision.** The project's definition is read first, so an unreadable one starts
    nothing. A stopped workspace is then started through `Workspaces.start`, since nothing runs
    in a stopped instance, and is given its recorded owner's credentials as every start is (T2),
    so the push uses the owner's current token; a give refused (an owner disabled on this box)
    is a failure like any other. A workspace with no owner, one T3's disown took back, is given
    nothing, and a push its read cannot make keeps it at once, said as "(its owner is no longer
    on this box, so it holds no token)": no later try can push until a run re-owns it, and that
    re-own clears the kept mark as any entry does.
    Each run's unread report is read and recorded through `RunReports.finish`, as every
    finisher's is. Then `WorkspaceGit.LEFT` runs once in the workspace, within 3 minutes, over the repos the project's definition configures,
    never found by search. In each repo it pushes the runs' branch once, within a minute, when the
    branch holds commits `origin` lacks. It then reads every place git itself names: each
    worktree `git worktree list --porcelain` gives (one under an ignored `.claude/worktrees/`, or
    outside the repo, included), and each submodule `git submodule foreach --recursive` reaches in
    each. In every place it runs the same three reads: `git status --porcelain
    --untracked-files=all` (uncommitted changes and untracked files said apart), `git stash
    list`, and one read of commits over every ref, whatever its namespace: `git rev-list
    --exclude=refs/stash --all --not --remotes=origin` (branches, tags, every worktree's
    checked-out commit, another remote's refs). In a configured repo only `origin`, the remote the
    project clones from, counts as a copy; in a submodule, any of the submodule's own remotes. Covered is everything git tracks or could track in the spec's repos: every
    ref, every worktree, every stash, every submodule. Not covered are commits only the reflog
    holds (counting them would keep nearly every workspace, since every amend leaves one), files
    git ignores, and files outside the repos. Nothing is fetched, so a branch the forge deleted
    after its merge counts as pushed and is not pushed again. All three empty in every place, and
    the spec still done with nothing live when read again just before the delete: the workspace is
    deleted. A spec reopened, or a run started, during the reads leaves it as it is, unkept, for a
    later pass. **Kept is final only when the reads found something:** a place that holds
    something, a configured repo that is missing, or a push `origin` answered and refused. A
    failure decides nothing: a start that fails, an Incus read, git command or usage read that
    errors or times out, a definition this box cannot read, a worktree or submodule git cannot
    read, or a push that does not reach `origin`. The workspace is left as it is, stopped again
    when the sweep started it, logged once per workspace per cause, and tried again once idle,
    the failure counting as the sweep's own time in it; no mark is written and nothing is said in
    the room. A cause that fails three times (`SpecWorkspaces.TRIES`) keeps the workspace on the
    third, said once in the room in Sail's plain words ("could not reach origin to push <branch>
    from <repo>, 3 times"; "could not read the definition of project <p>"; "Incus did not
    answer"; "git could not read <place>"), so a cause that cannot change costs three starts, not
    one every idle period for ever. The count is per workspace and cause and held in memory: a
    sail-api restart starts it again. A run's report the sweep reads late is said as for a done
    spec: reopen it with `sail spec dispatch -p <p> --spec <id> --restart`, never "build it
    again". The read waits at most 3 minutes (a push 1 of them), so one slow repo can hold its
    pass that long, never the missed-stop pass.
  - **Kept is final for the sweep.** A kept workspace is stopped and carries
    `user.sail.kept=<what each repo holds>`. The spec's room is told once, as Sail, through the
    door every lane tells a room through, before the mark is written. The message names each repo
    and what it holds (uncommitted changes, untracked files, a stash, commits origin lacks, a push
    origin refused) and the commands `sail project workspace start`, `shell` and `delete`. The
    sweep never starts, reads or deletes a kept workspace again; it stops it when idle, as any
    other. A removal outranks that promise: a removed person's kept workspace is started for the
    strip that takes their credentials out, stopped again, and its kept mark left as it was. Its person deletes it, or a run of the spec enters it (`Workspaces.enterSpec`), which
    clears the mark, so a spec done again is decided again; an attach is not a run and leaves the
    mark.
  - **A deleted workspace takes its sessions.** The next run of the spec's conversation, a room's
    member or wake, resumes only a session started since the spec's workspace was made
    (`user.sail.created_ms`, `RunPlaces.holdsSession`), and none when the spec has no workspace,
    so one deleted by the sweep, by `workspace delete`, by `project destroy` or by hand starts a
    new conversation rather than resume one that is not there. An Incus that cannot say starts a
    new one too.
  - **R4. Nothing a run produced is lost by deleting its workspace.** Its usage is recorded, its
    configured repos hold nothing origin lacks, and its row survives; a workspace whose reads find
    something is kept, and that is said once, and one that cannot be read is left for a later
    pass.
  - **R8. The lifecycle is reconciled from facts, not events.** The sweep takes no event bus. A
    runner that restarts, a status that arrives by sync, or an instance stopped by hand converges
    in a later pass.
  - **R13. A workspace with a live run or member, or an exec running in it, is never stopped or
    deleted by the sweep,** except one whose spec or project was erased.
  - **R14. The sweep never touches a person's workspace** (one without `user.sail.spec`), nor one
    without a ready mark (W12).

  *`SpecWorkspacesTest` (every row; the reads in their order; kept is final; the restart race in
  the reviewer's order; an exec running on it and a shell just closed, on the injected clock; a
  start by hand; the latest end of any run; a spec reopened and a run started during the reads;
  a timeout, a failure, nonsense, a failed start, an unanswered usage, an unreadable definition
  and an unreached push each deciding nothing, logged once and tried again once idle; a cause
  failing three times keeping the workspace, said once, in 66 passes; a status written
  straight to the store and one arriving by a `SyncBox` round; an erasure adopted from main; the
  name lock; the notice's commands parsed as printed), `WorkspaceGitTest` (the read against real
  repositories: a nested path, a branch not checked out, a stash, an untracked file, a tag-only
  and a detached commit, a missing repo, the push, a merged and deleted branch, a refused push and
  an unreachable remote, a linked worktree under an ignored directory and one outside the repo, a
  submodule's unpushed commits and one pushed to a remote not named `origin`, a worktree git
  cannot read), `RunReportsTest.aDoneSpecsLateReportSaysToReopenItNotToBuildItAgain`,
  `AgentAttachCommandTest.anAttachStartsItsSpecsIdleStoppedWorkspaceAndRefusesAMissingOne`,
  `PeriodicPassTest`, `RoomWakeLaunchTest` and `LiveMemberTest` (a session a deleted
  workspace took is not resumed), `WorkspaceIT.aDoneSpecsWorkspaceIsPushedThenDeletedAndItsDatasetGoes`,
  `WorkspaceIT.aDoneSpecsWorkspaceHoldingWhatNoRemoteHasIsKeptStoppedWithItsDataset`,
  `WorkspaceIT.anExecHeldOpenKeepsTheWorkspaceRunningAcrossAPassAndItStopsOnceTheExecEnds`,
  `WorkspaceIT.editsInALinkedWorktreeTheRepoIgnoresKeepTheDoneSpecsWorkspace`,
  `WorkspacesTest.anAttachStartsItsSpecsStoppedWorkspaceAndReadsClearsAndMakesNothingElse`,
  `WorkspacesTest.anAttachWaitsForTheSweepsLockAndThenStartsTheWorkspace`,
  `WorkspacesTest.anEntryThatStartsAStoppedWorkspaceCountsTheCapOverTheOthers`,
  `BoxInstancesTest.anInstanceARunningOperationNamesIsInUse`,
  `WorkspacesTest.aRunEnteringItsSpecsKeptWorkspaceClearsTheMark`.*

- **T1. A template holds no one's credentials.** A build provisions with the box person's stored
  tokens (T6) for its own clone and fetches, with no git identity and no trusted key. After the provisioner and before the stop, one root step
  (`WorkspaceCredentials.STRIP`) removes `/home/dev/.git-credentials`, gh's `hosts.yml`, the dev
  user's `user.name` and `user.email`, and every line of its `authorized_keys`. A check
  (`WorkspaceCredentials.HELD`) then proves the template holds nothing by content, not by a list
  of paths: (a) no token the build was given appears in any file of its root filesystem, grep
  reading on stdin, as fixed-string patterns, the tokens the build was given and no one else's,
  never on a command line (an empty pattern, which would match every file, fails the check),
  and nothing mounted in it at any depth is searched or taken for its own: a mount is not in the
  snapshot, and the host's directory every container is given (`/var/lib/sail/run`) holds the
  marker of the API's open door, which a container's root cannot read. A directory with a mount
  below it (the kernel's table, `findmnt`, never the device, which a host directory on the pool's
  own file system shares) is searched child by child, each mount among them left out; one of
  those directories that cannot be listed, or a table that cannot be read, fails the check;
  (b) git reports
  no user name or email at system or global level; (c) no `authorized_keys` under any home has a
  line; (d) gh holds no login file (`hosts.yml`), read by existence, never by what gh prints. A search or a git or gh command that errors fails the build, as
  does anything found. The template runs while it is stripped and searched (each is an `incus
  exec` in it), so both wait first for its boot to finish (`WorkspaceCredentials.clean`:
  `systemctl is-system-running --wait`, at most 120 s, `running` or `degraded`), since its boot
  cleans `/tmp` and makes directories there; one that never settles fails the build saying
  systemd's state, once (the build's failure path marks it unproven without waiting again), and
  one with no `systemctl`, or whose `incus exec` fails, says so at once. Both scripts run with `PATH=/usr/sbin:/usr/bin:/sbin:/bin`, so no tool the template installed
  earlier on its path answers for them. As a guard against later churn, grep's "No such file or
  directory" alone is no failure, since a file gone holds nothing; its errors are kept in a `0600`
  file of their own on `/dev/shm`, removed on every path and never walked by the search (`/dev` is
  a mount), read in the C locale and matched to the end of each line, so a file named for that
  error cannot pass for one; any other error, an exit 2 that says nothing, and no file for the
  errors each fail the build. What the check promises is about a template that has stopped changing:
  one that changes itself during the search (a process that moves a file from a directory not yet
  read to one already read) can move a token past it, as it always could; the check catches a
  credential a build left by accident, not one a hostile definition hides: nothing is recorded or snapshotted and the version before stays current. A
  failed build is stripped too; what the strip does not remove is named, never its value, at most
  three files and how many more, with the remedy to remove what wrote it, a step of the
  definition or a hand change to the template, and build again.
  *`WorkspaceCredentialsTest` (both scripts run by real bash, grep and git: each of a–d found, the
  token hidden in `.netrc`, a gh temp file, a repo's remote URL and `/etc`, an unreadable git
  config failing as "cannot tell", a mount below the top never searched whatever it holds, a
  token beside it found at any depth, and what cannot be read beside it failing as "cannot
  tell"),
  `WorkspacesTest.aBuildTakesItsBuildersCredentialsOutAndChecksNoneIsLeftBeforeItIsSnapshotted`,
  `WorkspacesTest.theCheckIsGivenTheBuildsTokensOnStdinNeverOnACommandLine`,
  `WorkspacesTest.aTemplateStillHoldingACredentialFailsItsBuildAndTheVersionBeforeStaysCurrent`,
  `WorkspaceIT.aTemplateBuiltWithItsBuildersCredentialsIsSnapshottedHoldingNone` (read from a copy
  of the snapshot), `WorkspaceIT.aTemplateStillHoldingACredentialFailsItsBuildAndVersionOneStaysCurrent`,
  `WorkspaceIT.theCheckFindsAGhLoginOnARealContainer`,
  `WorkspaceIT.aTemplateBuiltWhileTheApisDoorIsOpenIsSnapshotted`; the fleet's storage group builds
  main's template while main's API listens on its private address.*
- **T2. A workspace holds only its owner's credentials.** Its owner (`user.sail.owner`) is the
  person its runs act for (every lane of a box runs for its person, `boxFde()`), or the creator of
  a person's workspace. The owner step (`WorkspaceCredentials.give`) runs after the clone's start
  and before its prepare, so the fetch already uses the owner's token: it strips the four, sets
  `user.name` (display name, else handle) and `user.email` from the owner's FDE row, or the email
  the owner set for that one project on this box (`WorkspaceOwner.emailIn`, below), writes their
  `fde_ssh_keys` as `authorized_keys` (with the box's workstation key only when the owner is the
  box's person), and their git tokens for the project's https hosts as the token store. gh is
  logged in once the prepare has the network up. Only hosts the owner keeps a token for are
  written, so no token of the process's environment ever lands in a workspace. A workspace is
  refused before a run's reservation, or before a person's copy, when it will be made or re-owned
  for someone with no email, or who keeps no token for a host that asks for credentials, naming
  `sail fde update <h> --email <email>` or `sail git login <host>` (a host with a port included).
  What is written is what is true when it is written: the owner is read again at the give, and a
  token or email gone since the check is refused there as the same refusal, the run given back.
  The no-email remedy is the command for an admin and "Ask an admin to run on main: …" for anyone
  else. A person commits in one project with another email than the roster's when they set one
  for it (`sail git email <project> <email>`, `PUT /v1/projects/{p}/commit-email {"email"}`), for
  a forge that takes only commits of its own domain; `--clear` or `DELETE` goes back to the
  roster's, and `GET` answers `{"project", "email", "override"}`, the email that project's
  workspaces are given and whether it is one set for the project. Each decides Keep preferences on
  the caller's own, for a project the caller reads: no door names another person, an admin's
  neither, and no agent or container credential reaches one. The email is one plain address
  (`NameValidator.requireValidCommitEmail`: ASCII letters, digits and `._%+-`, never a leading
  `-`, a dotted host), stored by a bound statement and handed to git as an argument. It is a
  box-local row (`commit_emails`, `PreferenceStore`), never synced, erased with its person (the
  roster's cascade) and with its project (`Erasure`); a project renamed is another project and
  starts with none. It is written by the give alone, so a new workspace has it, a stopped one
  takes it at its next start, and a running one keeps the email it was given until it is stopped
  and started. The single project container of `sail project apply` commits with the box's own
  git identity and reads none of this. `fde_ssh_keys` is box-local (the storage table), never synced: a key registered on main reaches
  no node's workspaces. On a node its person reaches their workspaces with the box's workstation
  key (a pairing, or `host config set ssh-public-key`), and any other key is registered on that
  node with `sudo sail fde key add`, which reaches that person's workspaces there.
  *`WorkspacesTest.aNewWorkspaceIsGivenItsOwnersCredentialsBetweenItsStartAndItsPrepare`,
  `WorkspacesTest.anOwnerWhoKeepsNoTokenGetsNoTokenStoreAndNoGhLogin`, `WorkspaceOwnerTest`,
  `RunPlacesTest.aWorkspaceItsOwnerCannotFetchIsRefusedBeforeItsReservationNamingTheLogin`,
  `WorkspaceIT.twoWorkspacesOfTwoPeopleEachCommitAsTheirOwnerWithTheirOwnStore`,
  `RunPlacesTest.aTokenRemovedBetweenTheCheckAndTheGiveIsRefusedThenAndNothingIsWritten`.*
- **T3. A re-own replaces them all before the new owner's run is staged.** A workspace is never
  labelled one person's while it holds another's: its owner is cleared first, then it is
  stripped and given the new owner's (gh too), and only then is `user.sail.owner` written. A
  re-own cut short between is stripped again and left nobody's, so it holds nothing of anyone's,
  and the next entry, whoever's, strips and gives again. A workspace being made carries its
  owner's id beside the handle from its clone on (`incus copy -c user.sail.owner_id=…`), so no
  label is ever a handle alone. Every act that decided from a listing and then waited for a
  workspace's lock (the removal pass's strip and disown, a token change's renewal) reads it again
  under the lock and leaves it alone when its owner is now one it must not touch.
  *`WorkspacesTest.aReOwnCutShortLeavesTheWorkspaceNobodysSoThePreviousOwnersNextEntryGivesTheirsAgain`,
  `WorkspacesTest.aWorkspaceOfAnotherIsStrippedAndGivenItsNewOwnersBeforeItIsRecordedTheirs`,
  `RunPlacesTest.aWorkspaceOfAnotherIsReOwnedOnlyForAPersonWithAnEmail`.*
- **T4. A template's digest is its definition alone** (`ProjectProvisioner.inputs(config,
  Optional.empty())`): a workstation key revoked or replaced leaves it current. The project's own
  container keeps the key in its digest.
  *`WorkspaceVerbsTest.aTemplateIsBuiltFromTheBaseProfilesPoolAndItsDigestIsTheDefinitionsAlone`.*
- **T5. A git token is kept like a harness login.** `sail git login <host>` reads it from stdin;
  it is `/var/lib/sail/logins/<fde-id>/git/<host>`, `0600` under `0700` directories, written whole
  and renamed, one line under the login value rule, never in the database, a log, an argv or an
  answer, and erased with the person's logins. A git token is a login of `git` named by its host,
  served by the login doors themselves: `GET /v1/logins[?fde=]` lists it beside the harness logins,
  `PUT /v1/logins/git/{host}` stores it and `DELETE /v1/logins/git/{host}[?fde=]` removes it; it
  has no default, so `POST /v1/logins/git/{host}:use` is refused. `sail git login` makes the same
  client calls as `sail agent login`, and both lists print through one renderer. A token
  stored, replaced or removed reaches each running workspace of its person at once, by the owner
  step (`Workspaces.refresh`, over `BoxInstances.wholeWorkspacesOf`, the walker `fde key add`
  reaches a person's workspaces by); a stopped one takes it when it next starts, since every start
  Sail makes (`workspace start`, a lane's re-entry) runs the owner step again. A workspace a
  change did not reach is said in the answer.
  A token change for an owner a workspace already has is renewed in place under the workspace's
  lock: the store written beside the old one and renamed over it, or removed when none is left,
  and gh logged in again or out, never stripped, so a live run's fetch or push never meets the
  workspace without a token. Strip-then-give stays for a create, a re-own and a start.
  *`LoginStoreTest`, `LoginRoutesTest.aPersonKeepsTheirOwnGitTokensByHostAndOnlyAnAdminReachesAnothersSeeingNoValue`,
  `GitCommandTest`, `WorkspacesTest.aReplacedTokenReachesTheOwnersRunningWorkspacesAloneByTheOwnerStep`,
  `WorkspacesTest.aStoppedWorkspaceTakesItsOwnersCredentialsAsTheyAreNowWhenItStarts`,
  `LoginOperationsTest.aGitTokenChangeReachesThePersonsWorkspacesAndSaysEachItDidNot`,
  `WorkspaceIT.aReplacedTokenReachesARunningWorkspaceAtOnceAndAStoppedOneWhenItStarts`.*
- **T6. A git token goes only to the host it was stored for.** The one source of a token is a
  person's `sail git login <host>`, keyed by the host as the command takes it, port included
  (`GitCredentials.forRepos`, `resolveTokenForHost`): no substring, prefix, suffix, provider guess
  or wildcard, so a definition naming any host gets nobody's token for it, and a URL that carries
  a credential is refused naming its host alone. A spec's workspace takes its owner's (T2); the
  host commands that clone (`project apply`, `repo add`, `template build`, `workspace
  create`) take the box person's (`HostIdentity.gitTokens`, `WorkspaceVerbs.Keeper`) as
  `CheckedTokens`, which only `CheckedTokens.of` makes, past the refusal, bound to the repos it
  was checked for, and which the applier, the provisioner and a template's source take instead of
  a map: a host command cannot write a token without the check, nor for other repos than those
  checked. A command hands the keeper a definition; the keeper asks each repo's host with the real
  probe. Each command checks first, before it creates, starts, writes or asks
  anything. The project's container is given them by the workspace's own renew step
  (`WorkspaceCredentials.renew`): the store replaced whole, or removed when nothing is to be
  written, and gh left logged in to exactly the GitHub hosts with a token, in place: a host with
  none logged out by its own name, a kept host logged in again only when its token changed and
  never logged out on the way, so a live run's `gh` never meets a gap. A token removed, or for a
  host no repo names any more, thus leaves it at the next apply; what an apply removes with
  nothing in its place, which may have been made by hand, is said in its output; `repo add` writes
  the store an apply writes. Nothing is read from a process's
  environment: a repo whose host asks for credentials with no stored token is refused
  (`login_not_stored`, under `--json` too), naming `sail git login <host>`, or on a box that names
  no person the setup that makes one first, and when `GITHUB_TOKEN`, `GITLAB_TOKEN` or
  `BITBUCKET_TOKEN` is set the refusal says Sail does not read it (only whether it is set is read).
  A template is searched for the tokens its build was given alone. No command takes a token on
  its command line. A host the probe cannot reach asks for nothing, so its clone fails with git's
  own words.
  *`GitCredentialsTest.aTokenGoesToItsOwnHostAloneAndToNoHostThatMerelyContainsIt`,
  `GitCredentialsTest.aBoxWithNoPersonIsToldToNameOneBeforeStoringALogin`,
  `GitCredentialsTest.aRepoUrlThatCarriesACredentialIsRefusedWithoutEchoingIt`,
  `ProjectApplierTest.anApplyWithNoTokenToGiveTakesTheStoreAndGhsLoginOut`,
  `ProjectApplierTest.aTokenForAHostNoRepoNamesAnyMoreIsGoneAfterTheApply`,
  `ProjectApplyCommandTest.anApplyWhoseRepoAsksForATokenNoneIsStoredForIsRefusedBeforeItTouchesAnything`,
  `WorkspaceVerbsTest.aTemplateIsSearchedForTheTokensItsBuildWasGivenAndNoOther`,
  `ProjectAddRepoCommandTest.addingARepoOnAnotherHostKeepsTheEarlierHostsTokenAndAddsNoOther`,
  `RootRequiredTest.noCommandTakesAGitTokenOnItsCommandLine`.*
- **Keys follow owners.** One walker (`BoxInstances.wholeWorkspaceOf`) finds a person's
  workspaces for keys and tokens alike. A pairing and `host config set ssh-public-key` both
  (`ContainerAuthorizedKeys.rekeyWorkstation`) take the old workstation key out of every container and
  give the new one to the project's containers and the box person's workspaces; `sail fde key add`
  reaches that person's whole workspaces; a key removal (`fde key rm`, a replaced or unpaired
  workstation key) reaches every container and workspace; a stopped workspace takes its owner's
  keys as they are at its next start. A person removed (`fde rm`, or a scoped node's roster round)
  has every workspace they owned lose its token store, gh login, identity and keys, and its owner:
  the give's own strip (`WorkspaceCredentials.STRIP`, one list of what a give writes,
  `WorkspaceCredentials.FILES`) runs in the container, a stopped workspace started for it and
  stopped again, each removal idempotent and checked by what is left, never by what a failed
  command said; and their stored logins and git tokens on the box are erased. A workspace's label
  holds its owner's id on this box beside the handle (`user.sail.owner_id`), so the pass judges it
  by that stored id, at every pass and after a restart, and a handle main gave to someone new
  never makes the old holder's workspace theirs. A workspace the pass cannot strip (it will not
  start, or its strip fails) is said once with its cause and tried again at a doubling wait, an
  idle period first and at most an hour apart, until it is reached (W9); on main its next start,
  by anyone allowed one, strips it first, then makes it nobody's
  when its handle is now another person's (never giving it to them), or refuses as before when
  its person is not active here. Every start passes through one place (`Workspaces.giveOrStop`:
  `project workspace start`, an attach, a run's entry), and one that cannot give the owner's
  credentials stops the workspace again before the failure leaves, so a running workspace with an
  owner always holds what their last successful start, create or re-own gave, and a run entering
  one it finds running needs to give nothing. A node
  knows each person by main's id (`fdes.main_id`): each roster round lists the people main shows
  the node and, by id alone, everyone else main still holds. A person main described whose id main
  no longer holds at all, removed or their handle given to someone new under a new id, is removed
  there with every credential of theirs (`FdeStore.removeUndescribed`); one main still holds but no
  longer shows the node, who left its projects, is withdrawn (`FdeStore.withdraw`): disabled, their
  name and email forgotten, what they stored kept, and enabled again when listed again. Nothing
  is removed or withdrawn by a round that does not name the box's own person. The people a scoped node
  is shown come with the emails they commit under there; the bare ids tell it how many others
  main holds and their opaque ids, nothing else. A row made on the box
  before main described it takes main's id on first sight only when it is the box's own person or
  has the same, non-blank email; otherwise it is someone else. At the box's first round with a main
  (it holds no one that main's ids describe) that is refused before anything changes, naming both
  emails and the commands that fix it, or only the removal where the box cannot see both emails. A
  person main never described exists on this box alone, so correcting or removing them is the
  box's own matter: its own person may do it there whatever their role on main (`sudo sail fde rm`,
  `sudo sail fde update --email`), and anyone else only if they may manage people; people main
  described are main's, and a node adds no one. In a later round main's person takes
  the handle and the local row is moved aside, renamed `<handle>.local-<4 hex>` and disabled with
  everything it stored, said once with the command that removes it, naming handles only: a round never deletes a person
  main never described, and only an id main no longer holds at all erases anyone. Main mints an id when a person is added and never
  changes it, so a main rebuilt by adding its people again gives each a new id, and every node
  takes them as new people who store their logins again; only a main whose database file is
  restored keeps them. The box's own person is never removed or disabled by a round and takes a
  new id in place. A stored git token is at least 16 characters, a sanity floor no forge's token
  is under. sail-api's pass
  reads the roster each minute and lists Incus only on its first
  pass, when someone stopped being active or their handle went to someone else, or to retry a
  workspace it could not reach, said once. Nobody stores a login for another person: a store
  naming one (`?fde=`) is refused.
  *`ContainerAuthorizedKeysTest`, `FdeCommandTest.aWorkstationKeySetByHandReplacesTheOldInEveryContainerAsAPairingDoes`,
  `WorkspacesTest.aRemovedPersonsWorkspacesLoseTheirStoreGhLoginKeysAndOwnerAndNoOneElsesDo`,
  `MissedStopReconcilerTest`.*

**Known limits.**
- **Key lines added to `authorized_keys` by hand** are replaced by the owner step of a re-own, a
  start and a token change.
- **A workspace's snapshot at rest keeps what the workspace held then.** A guardrail's
  `snapshot-and-stop` snapshot holds its owner's token store, identity and keys at that moment,
  readable by the host's root alone; deleting the workspace deletes its snapshots. No Sail door
  restores one (`project snapshot restore` refuses a workspace), and one restored by hand brings
  its old owner label back with it, so the current owner's next entry is a re-own: stripped whole,
  then given theirs, then labelled theirs. Every give strips first.
  *`WorkspacesTest.aWorkspaceRestoredByHandToAnotherOwnersSnapshotIsStrippedThenGivenAtItsOwnersNextEntry`,
  `ProjectVerbsTakeNoWorkspaceTest`.*
- **Hand copies are not Sail's.** A copy of a workspace made with `incus copy` carries the
  project's keys under another name: every verb refuses it, and it outlives its project, keeping
  the project's tree and the owner's credentials (and, through `deleted/`, the dataset of a
  template version it was cloned from). Its owner deletes it.
- **The resolver wait is exercised by the fleet alone.** A test body reaches no network, so the
  wait for a repo's host to resolve (`Workspaces.FETCH`) is pinned and run against a stand-in git
  and resolver in `WorkspacesTest`. The fleet's storage row runs it against a real resolver: it gives acme the
  public `octocat/Hello-World` for the row, makes ten workspaces at once, checks each is whole
  with the repo on its own branch, and writes each one's ready steps and fetch retries into the
  report. Until that row has run green on this release, the wait is not proven against one.
- **Version numbers live with the template instance.** `user.sail.template.last` keeps a number
  from being given twice only while `<p>--tmpl` exists: deleting it by hand starts again at `v1`,
  while older workspaces still record the `v1` they were cloned from.
- **Older dry runs read through the dry shell.** `project destroy`, `stop` and `switch` read Incus
  for real in a dry run, and so does `spec dispatch`, through the operations' project loader
  (`ShellExec.observer`); `project start`, `snapshot create`, `delete` and `restore`, `snapshot
  prune` across every project, `agent run` and `agent sweep` (each at its own container check),
  still read what a dry run is told (nothing), as on main before this work.
- **What the digest does not see:** the base image moving under its alias, package, runtime and
  harness versions drifting with time, the sail binary (machinery is re-stamped per workspace), and
  git tokens.
- **Deleting a template version by hand** (`incus snapshot delete <p>--tmpl v1`) while workspaces
  were cloned from it keeps them running: Incus renames the snapshot under `deleted/` until the last
  clone goes, and frees its space only then.

**The stack** (`ProjectServer`, `StackOperations`): a project's services and its processes,
each process an app the dev user runs, declared with the port it listens on. `sudo sail project
serve`, `POST /v1/projects/{p}/serve` and the container's `portal` run one `StackOperations`
verb; Mast's Portal forwards what it reports. Each row with the tests that prove it:

- **I1. The definition says how the project comes up.** `processes.<name>` holds `command`,
  `workdir`, `port` and `env`, checked when it is read: a port is 1024 to 65535 and claimed by
  one process or service. *`ProjectDefinitionTest.aPortIsClaimedByOneProcessOrServiceOnly`,
  `ProjectDefinitionTest.aProcessThatCannotRunAsDeclaredIsRefusedNamingItsField`.*
- **I2. `serve` brings the stack up and says what listens where.** Services start as apply
  starts them; each process is a script and a `systemd --user` unit `sail-process-<name>`
  whose command is the script's last line, so systemd never expands it; a changed unit restarts,
  an unchanged one only starts, an undeclared one is removed; every port is watched, one
  container command a look, until it listens or its process exits. Only `serve` starts a
  process. *`ProjectServerTest`, `ProjectServeIT`.*
- **I3. Both doors serve the same.** The API and the container's socket answer `serve`,
  `DELETE serve` and `ports` through `StackOperations`, for a project the caller may read;
  serving and stopping are writes, refused to a read-only caller.
  *`StackOperationsTest`, `ApiRouterTest.aViewerReadsThePortsButMayNotServe`,
  `LocalApiStackTest`, `ScopedReadsTest`.*
- **I4. A forward lives in Mast and needs nothing on the Mac.** Mast binds each listening port,
  or the next free one above it, on `127.0.0.1` and pipes each connection over the container's
  session to `localhost:<port>` inside; its backend's retirement closes them. *Mast
  `forward.rs` tests, `PortalPanel.test.tsx`.*
- **I5. The portal is one click and tells the truth.** Mast's Portal brings the stack up, opens
  the browser at the first process that listens, once, looks again while a port is starting or
  has not listened yet, shows an exited port's line with a Copy for it, and shows the box's
  own sentence for a refusal, a stopped container's included. *`PortalPanel.test.tsx`.*
- **I6. A scoped FDE sees their projects' ports and no other**, at both doors.
  *`StackOperationsTest.aProjectOutsideTheCallersScopeIsOneTheCatalogDoesNotHold`,
  `LocalApiStackTest.aRunReachesOnlyItsOwnProjectsStack`.*
- **I7. A project that declares no process port serves its services as before**, and nothing
  starts a process but `serve`. *`ProjectServerTest.aDefinitionWithoutProcessesServesItsServicesAsBefore`.*
- **I8. Any agent can bring the stack up, see it fail and fix it.** Sail's `sail-portal` skill
  (`scripts/portal up|ports|log|stop`) is installed beside `spec-board` for every harness.
  *`PortalSkillTest`, `SailSkillsTest`, `ProjectSkillLaunchTest`.*
- **I9. The socket serves the stack to the project's own agents only**: a run reaches its own
  project, a read-only room member reads the ports and may not serve or stop. *`LocalApiStackTest`.*

**The `sail-api` service** (`SystemdServiceInstaller`) is the per-box control plane: a `sail
server start` systemd unit, in system scope under root (`/etc/systemd/system`, which `sail
init` always installs) or in user scope (`systemctl --user` with linger) for an account that
owns a box in its own home and runs `sail host service install` itself. It opens the control-plane SQLite database,
runs registered migrations, ensures an admin token, and serves the REST API and the SSE
event stream (`/v1/events/stream`) on loopback, the passkey endpoints when configured, and
a Unix-socket listener so project containers publish events and drive `spec` over the
bind-mounted socket with no TCP. Requests on that socket authenticate with the per-run
credential minted at dispatch (`SAIL_RUN_CREDENTIAL`), which resolves to the run's agent
principal; a missing or revoked credential is refused with 401. Every box runs it, and it
is what lets an engineer dispatch agents locally.

What changed is read from the change feed (below). A spec's own event history is
`GET /v1/events?spec=<id>[&since=<eventId>][&limit=]`, served from the `EventStore`:
RECORD-class events only (telemetry is pruned by retention and never served from history),
oldest first, with `since` an exclusive event-id cursor. The record is **node-local** — there is no event replica,
so events recorded on another FDE's box never land in this box's audit store (same
provenance posture as agent logs). The route serves the local record completely; the
fleet-consistent room content is and remains the durable synced stores — messages, reviews,
runs.

**Dispatch and agent execution** (`DispatchCommand` plus `sail-harness`): autonomous
dispatch reads the next ready spec from the database, honoring `depends_on` and assignee,
marks it `in_progress`, puts it in its spec's own workspace (*Where a run lives*, below), puts
each repo there on the work branch, and launches the agent headless under `systemd-run --user` with `SAIL_SPEC_ID`, `SAIL_AGENT`,
`SAIL_RUN_ID`, and the run's `SAIL_RUN_CREDENTIAL` in its environment so in-container hooks
correlate events back to the spec and authenticate as the run's principal. The credential, and
the login of the person a spec's run acts for (*Harness logins*, below), are never on a command
line: the launch pushes them as the run's `launch.env` and the agent's wrapper reads and removes
it before the harness starts. The agent's
output streams to the log live (Claude Code via `--output-format stream-json`), which also
feeds the watcher's liveness signal. Agents inside the container manage specs through a
dependency-free `spec` shell script that talks to `sail-api` over the bind-mounted Unix
socket, needing no `sail` binary or files — it presents the run credential on every
request, so every write is attributed to the run's minted principal. `sail spec dispatch --restart` re-runs a
spec whose status is no longer pending, resetting it to pending and recording the restart as
a lifecycle event.

**Where a run lives** (`RunPlace`, `RunPlaces`, `Workspaces.checkSpec` and `enterSpec`). A run
that names a spec lives in that spec's own workspace, and every run of the spec (build, review,
fix, resumed build, room wake and live member) in the same one; a run that names none, an ad hoc
session or a spec-less room's member, lives in the project's own container, as before. `RunPlace`
(sail-core) is the one answer: `RunPlace.of(project, specId)` is a `ProjectContainer` or a
`SpecWorkspace`, and `RunRow.place()` reads it from the run's row, so every class on a run's path
addresses the run's container as `place.instance()` and none by the project's name
(`RunPlaceSweepTest`). The workspace is named after the spec id, `<p>-<id>`, when that fits Incus's
63 characters, is not `main`, does not end in `-` and is no template's name; otherwise the id is
cut to fit, any trailing `-` dropped, and `-` with six hex characters of its SHA-256 added. A
project name of more than 54 characters leaves no room for a cut id, so a spec whose id needs the
cut is refused naming that limit; one whose `<p>-<id>` fits keeps its id. The name is never parsed back: the instance carries `user.sail.spec`, and is found only as
the one whose name and keys match.

- **Checked before the reservation.** `RunPlaces.check` reads the box and refuses before anything is
  written: no ZFS pool (naming `sudo sail host init --storage zfs`), no template (naming `sudo sail
  project template build <p>`), a pool ZFS calls neither online nor degraded (naming `zpool
  status`), and an instance of the workspace's name that is a person's workspace or another
  spec's. A workspace not running yet is refused `runner_busy` (503, `ErrorCode.RUNNER_BUSY`, SailKit's `runnerBusy`) when its pool is under 10%
  free, or when as many spec workspaces hold a live run of this box as its memory (`HostDetector`,
  through `Workspaces.memoryMb`) holds of the project's memory limit, and at least one; the count is
  made again under the create lock, of the spec workspaces the box holds whole. A stale template is cloned
  as it is, and the spec's room is told once, naming the build that freshens it; dispatch never
  builds a template, and reads it under the template's lock, so one a build holds is waited for and
  the version it built is cloned (W7). A degraded mirror goes on, said once.
- **Entered after it.** `RunPlaces.enter` reuses a whole workspace as it is (starting it when
  stopped), or makes it from the checked template version under the box-wide
  `workspace-create.lock`, one create at a time, and refuses `runner_busy` when another create holds
  it past 60 s. The copy carries `user.sail.spec` and `user.sail.owner`; a reused workspace becomes
  the owner's of the run before anything of the run is staged. A create that fails releases the
  run. Dispatch says `Workspace <w> created in 3.2 s` or `Workspace <w> reused`, and `--json` carries
  the instance, whether it was reused and its timings.
- **One branch rule** (`WorkBranch.enter`). With B the run's branch: a fresh build whose B already
  exists, locally or on the remote, is refused naming `--restart`; a repo on B is left as it is,
  uncommitted work included; a repo elsewhere with uncommitted work is refused naming where it is;
  a clean one is put on B, the local one, else the remote's, else, for a build, a new one from the
  latest base. A made workspace's repos start detached at their fetched base, so the build's B is
  the spec's, never the workspace's name.

  *`RunPlaceTest`, `RunPlaceSweepTest`, `RunPlacesTest`, `DispatchGateTest`,
  `BuildDispatchCoverageTest.aSpecsDispatchMakesItsWorkspaceAndLaunchesItsRunThereAndNowhereElse`,
  `BuildDispatchCoverageTest.twoSpecsOverOneRepoBothRunAtOnce`,
  `BuildDispatchCoverageTest.aBoxAtItsCapOfLiveRunWorkspacesIsBusyNamingTheCountAndTheCap`,
  `BuildDispatchCoverageTest.aDispatchThatWaitsPastTheCreateLocksLimitIsBusyAndItsRunIsReleased`,
  `WorkspacesTest.aSpecsFirstRunClonesTheCurrentTemplateWithItsSpecAndOwnerAndLeavesItsReposDetached`,
  `WorkspacesTest.aWorkspaceALiveRunOfItsSpecIsInIsNeitherStoppedNorDeleted`,
  `WorkspacesTest.aSpecsRunWaitsOnABuildOfItsTemplateUnderWayAndClonesWhatItBuilt`,
  `WorkspacesTest.aSpecsRunOnADegradedPoolIsMadeAndThePoolIsSaidDegradedOnce`, `WorkBranchTest`,
  `StopOperationsTest.aProjectTargetWithTwoSpecsLiveIsRefusedNamingEachAndTheSpecFormStopsOne`,
  `ConcurrentDispatchIT` (two specs on one repo at once, each in its own workspace under its own
  unit), `ReviewAgentLoopIT` (every run of a spec in one workspace), `RunLoginIT`.*
- **The workspace is the rollback.** Dispatch takes no snapshot (`--snapshot` and
  `agent.auto_snapshot` are gone; a definition naming the key is refused like any key `agent` does
  not have): the project's container is never touched by a spec's run, and the spec's tree is its
  workspace's. `sail project workspace list` shows each workspace's spec and owner, the owner by the id its
  label stores: one no active person holds is shown as `removed`, never under the handle someone
  else now holds (a label with a handle alone is shown by it); `stop` and
  `delete` refuse a workspace a live run of its spec is in, and `project destroy` takes the run
  workspaces with the rest (W11). A spec's workspace stops by itself 10 minutes after its last
  run, and goes once its spec is done and nothing its runs made would be lost (W13).
- **Every door that reads or attaches to a run goes where it lives.** `sail agent stop`, `log`,
  `status`, `report` and `attach` take one selector (`RunSelector`): `--spec <id>`, or `--run <id>`
  for a run of no spec, and every printed command for a run carries it, built in one place (`RunStore.RunRow.addressed`), resolved one way
  (`RunSelector.resolve`, the newest run it picks that the reader may operate). A stop of a project
  with several live runs and neither named is refused, naming the command that stops each, and so
  is any of the five verbs given a spec with several live runs (a room turn beside its build),
  naming each run's `--run`; `--run` names a run of the project it is given with. `watch` takes `--spec`, and the
  watcher is told the spec on its command line, so it probes the run's own workspace. `agent log`
  and `GET /v1/runs/{run}/log` read the run's log, `agent status` and `GET /v1/projects/{p}/agent`
  its session and commits, and `agent report` (`POST /v1/projects/{p}/agent/report`) its session,
  commits and guardrail, each in the run's place. Each door is in `RunPlaceSweepTest`.
- **A terminal on a spec's conversation is no run, and any claim of the workspace ends it, as on
  main.** `agent attach` of a spec's run resumes it in the spec's workspace over a raw tty (the
  terminal host opens sessions only in the project's container, W10): `incus exec -t <workspace>
  -- bash -lc "echo $$ > ~/.sail/terminal.pid && cd ~/workspace && exec <harness attach>"`, which
  `attach --dry-run` prints as it runs. A dispatch, reviewer, fix or full room turn that claims
  the workspace ends that process (`RunReservation`, `AgentUnit.TERMINAL`) before it launches, so a
  person's open terminal never holds the loop and the conversation stays resumable; a live member
  starts no second process on that session while it lives (`LiveMembers.terminalHolds`), while a
  read-only member's turn on its own conversation runs beside it, as on main (`DispatchGate.decide`:
  a read-only chat turn is never in a working lane's way); and the
  attach is refused while a run of the spec lives there. The race between a terminal and a claim
  is closed by order, with no lock between them: a claim takes its run row, then ends the
  terminal its pid file names; the terminal names its process, then asks for a run claiming the
  place (`RunReservation.yieldToAClaim`) and, finding one, ends itself. Whichever comes second sees
  what the first did. A terminal that cannot name its process within 10 s is ended. A
  conversation of the project's container is resumed in a host session as before.
- **A member of a spec's room is seated in the spec's workspace.** An engagement is checked as a
  dispatch's run is, and a running workspace asked for its harness, but nothing is made: the
  member's first turn makes the workspace once its run is reserved (R3), so nothing is cloned on an
  HTTP request. The project's container is neither required running nor snapshotted, and an engage
  snapshot is refused for a spec's room. A
  room with no spec seats its member in the project's container, as before.
- **A lost build is a failed build.** A run the missed-stop sweep finds gone while still recorded
  running, with no exit or reason observed, is lost (`MissedStopReconciler.lost`,
  `Event.WellKnownData.LOST`) only when it never recorded a process or its instance is stopped or
  missing when the sweep looks: a lost build starts no review, and its room names the dispatch
  that builds it again (`--restart`). One that recorded a process and exited unseen (sail-api
  restarted under it) is finished and reviewed, as on main.
- **A refusal is said in the spec's room too, with its lane's remedy.** Every refusal of
  `RunPlaces` (no ZFS pool, no template, a faulted pool, a name another holds, `runner_busy`) is
  said in the spec's room in the words the CLI and the API give, once, through the room seam a
  refusal for want of a login uses, its remedy ending in the one sentence that fits its lane
  (`RunPlaces.again`): a build is dispatched again, a reviewer or fix is retried by the loop, and a
  room's turn is engaged or posted again, never told to dispatch. A degraded pool's notice is said
  once, by the dispatch that made the workspace. A dispatch whose run cannot launch after its
  reservation gives its claim back while the spec is still that claim's (a compare-and-set, its
  newest run this one), so the spec is pending and the dispatch the refusal names works as
  printed, and a cancel made meanwhile wins. A review or fix lane that meets `runner_busy`, after
  at most 60 s on the create lock, ends its review in error, which the loop retries at the
  reconciler's pace and escalates to a person after three, as any errored review.

**Sail writes no context file.** How a codebase is built, tested and verified is the
repository's own `AGENTS.md` to say, which both harnesses read natively (Claude Code from the
working directory and every directory above it, Codex from the git root down to the cwd); the
loop's rules are in the two prompts sail writes (below, *Prompts, briefs and skills*), which
every harness reads on every run; and what used to be generated from the definition (runtimes,
repos, services) is discoverable in the container. Sail generates no home-level file, no
methodology skill and no language rule. The one skill it ships, `spec-board`, is installed
beside the project's own skills so an interactive session finds the `spec` CLI.

**The harness contract** (`ai.singlr.sail.harness`): sail drives three coding harnesses,
Claude Code, Codex and Antigravity, and will drive more. Everything that differs between them sits
behind one interface, `Harness`, with one package-private adapter per harness (`ClaudeCode`,
`Codex`, `Antigravity`) and a registry, `Harnesses`, that resolves the name a definition uses (`of`), lists every
harness (`all`) and names the default (`DEFAULT`). No main code outside the adapters names
one, compares a harness with a name or switches on one: a capability is an answer the
adapter gives, not a name a caller recognises. Adding a harness is adding one adapter.

| `Harness` method | What it answers |
|---|---|
| `yamlName()`, `binaryName()`, `displayName()`, `installCommand()` | identity: the name a definition uses (`agent.type`, `agent.install`), the binary on PATH, the name people read, how to install it |
| `skillsDir()`, `skillFolder(name)` | where skills live under `$HOME`, and the folder of one |
| `headless(Launch)` | the command for a build, a reviewer, a fix agent or a full chat turn; fresh when the launch's `resumeSessionId` is null, resumed otherwise |
| `readOnly(Launch)`, `readOnlyRefusal()` | the room lane's harness-restricted command, or why the harness has none |
| `live(LiveLaunch)`, `liveSettings()` | the argv of a live member (one process prompted over stdin, read over stdout) and the settings file it runs under, or empty for a harness with no live mode |
| `interactive(fullPermissions)`, `attach(sessionId)` | the TTY session, fresh or resuming a recorded conversation exactly by id |
| `efforts()`, `requireEffort(effort)` | the reasoning efforts the harness takes, and the one refusal, naming it, of any other (M15) |
| `usage(agentLog, transcript)` | what a run cost, from the harness's own report: tokens, dollars and model, or empty for none |
| `loginKinds()`, `loginKind(kind)` | the static credentials the harness reads from its environment (`LoginKind`: its kind, the variable, how a person makes one), the first its default, and the one refusal of a kind it does not declare |
| `loginTunnelPort()`, `interactiveTip()` | which port the login flow needs forwarded, what to tell an engineer before an interactive session |
| `hooks()`, `runRefusal()` | the harness's `HookFile`: which of its events run which of sail's `SailHook`s; none for a harness that cannot run them, on which Sail then starts no run, a spec's or a room's, refusing in the harness's words (`LaunchAdmission.resolveAgent`, `headless`). Antigravity is the one: `agy` rejects a hook file of the shape Sail writes and gives its hooks other fields, so it is a session a person starts, in a terminal |
| `isSafeSessionId(id)`, `requireSafeSessionId(id)` | whether a hook-reported, replicated session id may touch a shell string, and the one check every adapter makes before it does |

A `Launch` carries the task file, whether every action is auto-approved, the model, the
reasoning effort, the session to resume and whether to stream. A malformed session id throws
before it can reach a shell string, in `headless`, `readOnly` and `attach` alike; `readOnly`
ignores permissions, and a harness with a refusal throws rather than
build one. The login port is the adapter's alone to name: `sail agent run`
prints the tunnel for the harness it starts, and `sail project connect` for each harness sail
knows that needs one.

Hooks are data. `SailHook` names the eight things sail runs at a harness's events:
`SESSION_STARTED`, `SESSION_REPORT`, `TOOL_STARTED`, `TOOL_FINISHED`, `ROOM_RELAY`,
`STOP_GATE`, `BATCH_RESOLVED`, `SESSION_ENDED`; the first six are required of every
harness, and a `HookFile` whose groups do not name one cannot be built, nor one whose path
is not absolute inside a directory. `HarnessHooks`
(`sail-harness`) renders the file from the adapter's declaration, one switch giving each hook
its script and timeout, and `ContainerSailSetup` installs and fingerprints the file of every
harness in `Harnesses.all()`.

| Claude Code event (`~/.sail/claude-settings.json`) | Matcher | Hooks |
|---|---|---|
| `SessionStart` | `startup` | `SESSION_STARTED` |
| `SessionStart` | none | `SESSION_REPORT` |
| `PreToolUse` | none | `TOOL_STARTED` |
| `PostToolUse` | none | `TOOL_FINISHED`, `ROOM_RELAY` |
| `PostToolUseFailure` | none | `TOOL_FINISHED` |
| `PostToolBatch` | none | `BATCH_RESOLVED` |
| `Stop` | none | `STOP_GATE` |
| `SessionEnd` | none | `SESSION_ENDED` |

The file also carries `includeCoAuthoredBy: false` and the `permissions.deny` read rules
(`ClaudeCode.readDenyRules`, the one list): the box credential, `~/.ssh` (which holds no private key, only the
owner's public keys in `authorized_keys`; its rule costs nothing), `~/.git-credentials`
and the `~/.git-credentials.sail-new` Sail writes before moving it in, `~/.config/gh` and the
`~/.sail/gh-token` Sail hands `gh` its token in, a run's `launch.env` and a session's login file
under `~/.sail/sessions`, each an absolute path written `Read(//…)` (the git store, its
`.sail-new` and the `gh` token file are named by `ContainerExec`'s constants, the ones their
writers and the strip use). The harness's own stored
login (`Harness.storedLogins`: Claude Code's `~/.claude/.credentials.json`, `~/.claude.json` and
`~/.claude/backups`, Codex's `~/.codex/auth.json`) is not in the list, and an agent can read it;
closing that is the boundary spec `sail-an-agent-cannot-read-what-its-workspace-holds-in-trust`.
Nor does a file's owner or mode keep any of these from an agent: its user has passwordless `sudo`.
A live member runs under a second file,
`~/.sail/claude-live.json`, with those two entries and no `hooks` key: sail reads a live process,
so nothing in it reports back. The rules stop an agent's ordinary reads of those files; they are
not a boundary. Recorded on Claude Code 2.1.332 for `~/.ssh` (`chat-probe3`, `chat-probe4`), in
every permission mode, `--dangerously-skip-permissions` included (a deny rule outranks bypass), a
`//` rule refuses the Read tool, directly, through a symlink to the file or its folder and in a
subagent, and the Bash commands whose file arguments Claude Code checks against it: `cat`, `head`,
`tail`, `cp`, `base64`, `od`, `grep -r`, `find -exec cat`, `awk`, `sed` and `git diff --no-index`,
the path spelled with `$HOME`, `..` or after `cd` too. It does not stop `less` or `more` piped on,
`python3 -c` with `open()`, `tar`, `dd`, `xxd`, `sh -c` or `bash -lc` around a `cat`, `git
hash-object` then `git cat-file`, a hard link into the workspace then Read, or a command that only
uses the file (`ssh-keygen -y -f`). In the full lane those run unasked, so a full-permission agent
that sets out to read these files still can; in the asking lane a person is shown each such command
before it runs, except the Read of a hard link, which runs unasked as any read inside the workspace
does. Keeping a file from an agent that tries is the boundary spec's to do, not a rule's. One leading `/` is
read from the settings file's own folder (`chat-probe2`), so the rules for `~/.ssh` and
`~/.git-credentials` (since 0.24.0), `~/.config/gh` (0.47.0) and `launch.env` (0.69.0), all written
so until this release, matched nothing: a full-permission agent read all four unasked, and a
read-only member was kept from them only because they lie outside its workspace and nobody can
answer its prompt (`chat-probe3`). The box credential's rule was always `//`. A Read refused by a
rule reaches a live member's stream as an `is_error` tool result alone, with no
`system/permission_denied` line before it; a refused `cat`, an unanswerable prompt, a Read through a
symlink and a `cat` after `cd` write one first. `LiveStream` reads each as the call coming back
(`LiveChatTest.eachRefusalClaudeCodeMakesItselfIsAFailedRow`,
`LiveChatTest.aRuleThatSaysPermissionDeniedBeforeItsResultIsAFailedRow`).

| Codex event (`~/.codex/hooks.json`) | Matcher | Hooks |
|---|---|---|
| `SessionStart` | none | `SESSION_STARTED`, `SESSION_REPORT` |
| `PreToolUse` | none | `TOOL_STARTED` |
| `PostToolUse` | none | `TOOL_FINISHED`, `ROOM_RELAY` |
| `Stop` | none | `STOP_GATE` |

Golden tests (`HarnessGoldenTest`, `HarnessHooksGoldenTest`) pin every launch command and
both hook files as text; `HarnessContractTest` runs what every harness must answer over
`Harnesses.all()`.

**Guardrails and rollback:** a guardrails block sets a `max_duration`, a `max_idle` stall
window, and an action (`snapshot-and-stop`, `stop`, or `notify`), and each lane reads its
own: `agent.guardrails` bounds a build, a fix run, an ad-hoc run and a chat turn (default
`4h` / `20m` / `stop`), `pipeline.guardrails` a reviewer (default `45m` / `20m`
/ `stop`). Both parse through the one `Guardrails` record, which refuses an invalid
duration, a zero limit or an unknown action where the definition is read, naming the block,
the key and the accepted forms. A watcher (`sail agent watch`, started with every run; the
loop is `RunWatch`) waits on the project's event stream for the sooner of the wall-clock
deadline and the stall deadline, and asks the container whether the unit is still active at
least every 15 seconds, on the clock, so a busy project never delays noticing that a run
ended. Progress events of its own run (its tool calls starting and finishing) push the stall
deadline out, so an agent that keeps calling tools is never killed for a stall and a silent
one is. A tool call in flight is work, not a stall: the watcher counts its run's calls that
started and have not finished, and while one is in flight and a `max_duration` bounds the
run there is no stall deadline; the window starts again when the last call in flight
finishes. A call that ran is told finished whether it succeeded or failed: Claude Code fires
`PostToolUse` only for a call that succeeded and `PostToolUseFailure` for one that failed (a
command that exits non-zero), and both publish `agent_tool_finished`; Codex fires
`PostToolUse` for both. A call Claude Code denies before running it fires neither, and a
finish can be lost on its way to the daemon, so the count is also set to none whenever the
main agent's batch of calls resolves: `PostToolBatch` publishes `agent_tool_finished`
carrying `batch: true`, for the main agent only, since a subagent's batch says nothing of
the calls its parent still waits on. A count that went wrong is right again at the next
batch. The count is the run's, not each agent's: the main agent's batch resolving also ends
a call a background subagent still has in flight, which is then bounded by the stall window
from its last event like any call the watcher did not count. A call that began where the watcher could not hear it — before a re-armed watcher
started, or while its feed was down — is not counted, and has one stall window from then.
Codex has no batch hook; there a lost finish leaves the wall clock as the bound. With no
`max_duration` the stall window is the run's only bound, so it runs through a tool call
too. The stall window counts only time the watcher could see: a watcher outlives the daemon it listens to, and
when its event stream ends with a daemon restart it opens the stream again at its next poll
and starts the window afresh, the calls in flight still counted, while the wall clock runs
on (a daemon that accepts the connection and does not answer is given a few seconds, not
the watch). The watcher is handed its run's
limits on its command line when it is spawned (`--max-duration`, `--max-idle`, `--action`)
and never reads the project's guardrails itself, so an edit applies to the next run; it is
handed the run row's `started_at` the same way (`--started-at`), which anchors the wall
clock, and never reads the run's session file for it, which the agent can write. On a
trip with a stopping action it kills the unit's whole cgroup in the container and, once the
container itself answers that the unit is gone, records the trigger beside the run
(`~/.sail/runs/<runId>/guardrail-triggered.yaml`) and publishes the run's stop carrying the
reason (`time limit (45m)`, `stall (20m)`). The kill says what it did (`AgentSession.Halt`):
`Ended` when a signal was delivered and the container answered that the unit is gone,
`Survived` when both signals were sent and it answered that the unit is still active, and
`Unanswered` when the signal could not be delivered or the unit's manager did not answer
afterwards. Only on `Ended` is the unit reset and the run's pid file removed, so a run whose
kill nothing answered for still probes as alive. A foreground session, which has no unit, is
halted by its pid file the same way: its signals and the question of whether the process is
gone run as one script in the container, and only what that script prints is believed, so a
pid file that could not be read, a signal that could not be delivered and an exec that came
back with no answer are each `Unanswered`. Silence is never an agent's death: a unit that
survives the kill is not reported ended and is killed again at the next poll, no kill is
tried while the container cannot say whether it worked, a kill counts as tried only on
`Ended` or `Survived` (an agent no signal reached that then ends exited on its own, and its
stop says so), and a watcher whose unit's manager gives no answer while the agent is known
gone — its container stopped, or its process dead in a container that answers — ends its
watch with no stop, since nothing there says how the run ended; the missed-stop reconciler
speaks for that run. How a unit that answers ended is its manager's to say, and that is
what a watcher publishes a stop on. Where nothing else says, whether an agent is gone is
one reading (`AgentPresence`), shared by the watcher whose manager went silent or that
finds no session to watch, the reconciler, an operator's stop and a failed launch's
cleanup: one script in the container looked for the run's process, by its pid file or
else its unit, and printed that it is gone — or incus lists the container stopped or
absent. Only the printed word is believed, so no number of lost commands reads a live
agent as gone; a container that runs no command says nothing of its agents. The watch
ends with its run: its run's authoritative stop or cancel, published by anyone, ends it
with nothing published and no trigger written. A spec's run needs no snapshot to roll back:
its tree is its own workspace, and the project's container is never touched by it.

The watcher runs detached, as the systemd transient unit `sail-watch-<runId>` — the same
mechanism that runs the agent — so it survives Ctrl-C on the dispatch stream, the SSH
session ending, and daemon restarts. Every run has its own identity end to end, whichever
lane launched it:
the agent runs as `sail-agent-<runId>` with its pid, session, task, and log files under
`~/.sail/runs/<runId>/`, the run records the unit it was launched with, and every later
consumer (stop, probe, reconciler, watcher) addresses that recorded unit — which is what
lets runs share one container concurrently, refused only when their repo sets overlap. The
overlap gate is scoped by place (`DispatchGate.decide` takes the target's `RunPlace` and compares
only the running runs in it): two specs are never in one container, so runs of different specs
never block each other whatever repos they name, and the gate decides between runs of one spec, or
spec-less runs in the project's container. It is an atomic reservation: one `BEGIN IMMEDIATE`
SQLite transaction checks every running local run and inserts the new run with its reserved
repos, so concurrent dispatches — even a CLI and the server in separate processes — can never
both claim the same repo of one place, and a reservation failure aborts the dispatch before any spec is
claimed or branch checked out. An ad-hoc `sail agent run --task` session is a run like any
other: it mints a `role='adhoc'` row with no spec and an empty repo set — the
whole-container reservation of the project's container — through the same transaction, so
ad-hoc runs and the spec-less runs beside them exclude each other atomically and are stopped, listed, and reconciled by the same run-scoped
machinery. Coverage is probed rather than bookkept, per run, and the periodic
re-armer — whose coverage probe is process-level, seeing units in
any user's systemd scope and plain fallback processes alike — relaunches unit-or-nothing for
any running agent nothing covers, resuming the original deadline rather than granting a
fresh budget. The missed-stop sweep still replays the stop of any agent that manages to
finish unobserved. Units launch with `Type=exec` so exec-phase failures fail the spawn
loudly, and the `SAIL_*` environment is forwarded explicitly since transient units start
from systemd's clean environment. Where no systemd scope is available (busless test
environments) the spawn falls back to a plain detached process, loudly marked degraded.
Every lane — CLI dispatch and API dispatch — spawns through the one `WatcherSpawner`, so
their survival properties cannot diverge.

**Multi-agent review loop:** review is agent-agnostic across claude-code and codex. When the
coder's dispatch stops cleanly, the spec moves to `review` and a secondary reviewer runs at
spec completion (falling back to self-review when only one agent is installed; a per-spec
`agent` overrides the project default). The reviewer is read-only and emits findings; if a
stage's gate fails, a fix agent addresses the open findings on the same branch and the
reviewer runs again, bounded by `max_iterations`, after which the spec `escalates` and parks
in `review` for a human.

Findings have identity across iterations. The re-review receives the previous review's open
findings and must return a verdict envelope — `{"verdicts": [...], "findings": [...]}`, the
only response shape the parser admits — ruling each carried finding `fixed`, `still_open`, or
`disputed`, with evidence required for `fixed` and `disputed`. Fail-closed: an unmentioned
carried finding defaults to `still_open` and re-attaches to the new review as a fresh row
chained through `carried_from`, so the gate keeps failing on a high the reviewer stopped
mentioning, and a passed review resolves nothing implicitly. The fix agent has a dispute lane:
it argues a wrong finding in the spec room instead of coding around it, the re-review rules on
the argument, and a `disputed` finding is excluded from the gate but listed in the room verdict
for the human. A gate-blocking finding still open after `max_finding_age` fix iterations
(default 2) escalates by name — a convergence measure that catches a stuck loop long before
`max_iterations` burns down.

A gate pass is not completion: the PR is still open on whatever forge hosts the repo, so the
spec parks in `awaiting_merge`. Sail never talks to the forge — the FDE reviews and merges
the PR there, then closes the loop with `sail spec update <id> --status done`. Deciding about
escalated findings (parks in `review`) and merging a passed PR (parks in `awaiting_merge`)
are different human acts and get distinct states. Because only `done` satisfies
`depends_on`, a dependent spec never dispatches against a main that lacks its parent's
unmerged work.

**The loop lanes.** A build, a reviewer, a fix agent and a chat turn are the same kind of
process — a headless coding agent in the project container — and sail runs them one way. The
lane (`Lane`: `build`, `adhoc`, `review`, `fix`, `room`, `room-full`) is data: it names what
the run's stop means to the loop and whose limits bound it, never how the run launches or
ends. The contract, each row with the tests that prove it (`ReviewLanesTest` and
`ReviewLoopRecoveryTest` drive the production launch path, watcher loop, pipeline, tracker,
reconciler and bus over a fake container shell and clock; `ReviewAgentLoopIT` runs the launch
path, the units, the pipeline and the tracker against a real container, standing in for the
watcher):

- **P1. One run per invocation, one launch.** Every agent sail starts is its own run row with
  its own `AgentUnit.forRun(runId)` (unit `sail-agent-<runId>`, session, task, pid and log
  under `~/.sail/runs/<runId>/`), launched through `RunLauncher.launchSession` with a
  `LaunchSpec` naming its lane. A reviewer's and a fix agent's run rows name the review they
  serve (`runs.review_id`); the review id is not a run id. No lane runs an agent through a
  blocking exec, and no lane has a log, unit or pid path of its own shape. The one run that is
  not a unit is a live room member's (below): the same row and the same files, under a unit
  name systemd never knows.
  *`aReviewerThatCompletesHasItsStopRoutedByLaneAndItsStageResolvedFromItsOwnLog`,
  `twoSpecsPipelinesInOneContainerEachAdvanceOnlyOnTheirOwnRunsStop`,
  `RunStoreTest.aReviewerAndAFixAgentAreEachTheirOwnRunNamingTheReviewTheyServe`,
  `ReviewAgentLoopIT.theReviewLoopReachesAwaitingMergeWithEveryAgentAsItsOwnUnit`.*
- **P2. One supervisor.** Every such run has a watcher (`sail agent watch --run --unit`),
  spawned the way the build lane spawns it, enforcing that run's lane's guardrails. A trip
  kills the unit in the container, records the trigger beside the run, then publishes the
  authoritative `agent_session_stopped` with `run_id`, `run_role` and `reason`. No host
  process waits on an agent. A run's end is its watcher's to report: the reconciler never
  publishes a stop for a run while a `sail agent watch` process for it is running on the host
  (`WatcherCoverage.watching`; the re-armer asks the same record whether to arm one).
  *`RunWatchTest.aRunPastItsTimeLimitIsKilledThenItsTriggerRecordedThenItsStopPublishedWithTheReason`,
  `RunWatchTest.aRunThatSurvivesTheKillIsNeverReportedEndedAndIsKilledAgainAtTheNextPoll`,
  `RunWatchTest.aBusyProjectNeverDelaysNoticingThatTheRunEnded`,
  `RunWatchTest.aFeedThatEndedIsOpenedAgainAndItsSilenceIsNeverCountedAsAStall`,
  `RunWatchTest.aContainerThatDoesNotAnswerIsNeverTakenForAKilledAgent`,
  `RunWatchTest.aStoppedContainerEndsTheWatchWithNoStopSinceNothingSaysHowTheRunEnded`,
  `RunWatchTest.aRunWhoseUnitManagerDiedWithItsAgentEndsTheWatchWithNoStop`,
  `ReviewLoopRecoveryTest.aSweepNeverSpeaksForARunItsWatcherStillCovers`,
  `aDaemonRestartWhileAReviewerRunsFailsNothingAndReArmsAWatcherThatDiedWithIt`.*
- **P3. One stop, one router.** A run ends exactly one way: the watcher's, or the
  reconciler's, authoritative stop (`RunStops`). `RunTracker` finishes the row as it does for
  a build, and `ReviewPipelineController` routes the stop by the lane of the run that
  stopped, read from this box's own row: a build's stop starts the review the spec is due; a
  reviewer's resolves its stage from the findings in that run's own log; a fix agent's runs
  `ensureCommitted` and starts the re-review as the next iteration; a room run's is ignored.
  Never by a return value, and never by the spec's status, which is `in_progress` both while
  a build runs and while a fix agent does.
  *`aFixAgentThatCompletesIsFollowedByTheReReviewAsTheNextIterationWithItsOwnRun`,
  `aBuildsStopWhileTheSpecsFixAgentRunsIsNotTakenAsTheFixAgentsStop`,
  `aPlainReviewerAndAStreamingOneAreEachJudgedOnTheirOwnRunsLog`.*
- **P4. One hook set.** Every lane's agent runs with the same hooks and the same
  `SAIL_SPEC_ID`, `SAIL_RUN_ID`, `SAIL_RUN_ROLE`, `SAIL_RUN_CREDENTIAL` environment, so
  progress (`agent_tool_*`) resets every lane's stall timer the same way. The one stop gate
  asks by lane: a build, and a fix agent held to the same protocol, for a clean, pushed tree
  behind a pull request whose checks it watches; a reviewer for nothing, since its last
  message is the verdict the pipeline parses. The pipeline's router, not a missing hook, is
  what keeps a reviewer's stop from starting a review.
  *`SailStopGateTest.aFixRunIsHeldToTheBuildsProtocolAndToldToWatchItsChecks`,
  `SailStopGateTest.aReviewerIsNeverBlockedByADirtyTreeNorByTheRoom`, and the launch
  environment asserted in P1's first test.*
- **P5. One guardrails record, per-lane values.** `Guardrails` is the only limits type,
  parsed one way; `ProjectDefinition.guardrailsFor(lane)` is the one place a lane is mapped to
  its block and its defaults, and `lifetimeFor(lane)` beside it bounds the run's credential.
  The watcher receives its run's limits at spawn.
  *`aReviewersLimitsDefaultTo45MinutesAFixRunTakesTheBuildLanesAndAnEditAppliesToTheNextRun`,
  `ProjectDefinitionTest.eachLaneReadsItsOwnGuardrailsAndItsOwnDefaults`,
  `ProjectDefinitionTest.aRunsLifetimeIsItsLanesLimitAndABuildNothingBoundsHasNone`,
  `ProjectDefinitionTest.aReviewLaneGuardrailsValueThatIsNoBlockIsRefusedRatherThanReadAsTheDefaults`,
  `GuardrailsTest.anInvalidDurationIsRefusedWhereTheBlockIsParsedNamingItsKeyAndTheAcceptedForms`.*
- **P6. The loop's state is rows that already exist.** Which stage a review is in is its
  stage rows' statuses; which iteration, the review row's `iteration`; which run it waits on,
  the newest live run of this box that names it. What a review is owed next is one reading of
  those rows (`LoopFacts.Rows.owed`) that the pipeline acts on and the reconciler rescues
  by, so the two never disagree. Nothing is held on a thread across an agent's lifetime, and
  nothing at daemon start marks a running review failed: a run still going whose watcher
  died is re-armed with one (`WatcherRearmer`), and one that ended unobserved has its stop
  published by `MissedStopReconciler`, which reconciles a reviewer and a fix agent as it does
  a build.
  *`aDaemonRestartWhileAReviewerRunsFailsNothingAndReArmsAWatcherThatDiedWithIt`,
  `aReviewerThatExitedWhileTheDaemonWasDownHasItsStopPublishedAtStart`,
  `aFixAgentThatExitsUnwatchedIsReconciledAsABuildIsAndTheLoopGoesOn`,
  `aReReviewWhoseReviewerNeverLaunchedGoesOnWhenItsFixAgentsStopIsReplayed`,
  `aStageWhoseReviewerNeverLaunchedIsNeverJudgedOnTheStageBeforeItsLog`,
  `aGateFailedReviewWhoseFixAgentNeverLaunchedGetsItAtTheNextSweep`,
  `ReviewLoopRecoveryTest.aFinishedFixWhoseReReviewWasNeverWrittenIsRescued`,
  `ReviewLoopRecoveryTest.aWaitingReviewIsRescuedOnceItsHolderEndsWithNoStopOnTheBus`,
  `ReviewLoopRecoveryTest.aReviewWaitingToLaunchIsNeverReplayedWhileARunHoldsItsClaim`,
  `ReviewLoopRecoveryTest.aStageHeldUpByARunThatEndedBeforeAnySweepSawItIsStillRescued`,
  `ReviewLoopRecoveryTest.aRescueThatNeedsNoClaimIsNotHeldUpByARunThatHoldsTheRepo`,
  `ReviewLoopRecoveryTest.aReviewWithNoStageRowsWhoseFirstStageIsAPersonsIsOpenedWhoeverHoldsTheRepo`,
  `ReviewLoopRecoveryTest.aPersonsStageLeftUnopenedIsOpenedWhoeverHoldsTheRepo`,
  `ReviewLoopRecoveryTest.aStaleBuildStopStartsNoReviewBesideTheBuildThatReplacedIt`,
  `ReviewLoopRecoveryTest.aReviewRescuedOnceThatThenErrorsIsStillRetried`,
  `ReviewLoopRecoveryTest.aStopElsewhereNeverRelaunchesAReviewerWhoseOwnStopIsStillOnItsWay`,
  `MissedStopReconcilerTest.aRunningReviewNoRunServesHasItsNewestLoopStopReplayedOnce`.*
- **P7. A reaped agent is dead.** After a trip there is no live agent process for that run in
  the container, nothing of a killed fix agent's is committed, and the room says why:
  `review_errored` (`reviewer killed: time limit (45m)`, `reviewer failed: exit 1`) and
  `review_iteration_failed` (`fix agent killed: stall (20m)`), both narrated in Slack and in
  Mast's room. That holds however the stop is heard: the watcher's own, a replay of one it
  recorded, or — when the kill's stop never reached the daemon — the reconciler's, which
  reads the trigger the watcher left beside the run and the exit code a failed unit still
  holds.
  *`aReviewerPastItsTimeLimitIsKilledAndItsReviewErrorsWithTheReasonWithinTheRetryBudget`,
  `aFixAgentPastItsTimeLimitIsKilledNothingOfItsLandsAndTheRoomIsToldWhy` (both run the real
  watcher loop to its trip), `ReviewLoopRecoveryTest.aKillWhoseStopNeverReachedTheDaemonIsStillAKill`,
  `ReviewLoopRecoveryTest.aKilledReviewersHalfWrittenVerdictNeverPassesItsReview`,
  `ReviewLoopRecoveryTest.aCrashedFixAgentNoWatcherCoversIsReconciledWithTheExitCodeItsUnitStillHolds`,
  `ReviewAgentLoopIT.aKilledReviewerLeavesNoAgentProcessBehindAndItsReviewErrorsWithTheReason`.*

**Live room members.** A human posts in a room and its engaged agent answers. Where the
agent's harness has a live mode (`Harness.live`, Claude Code's streaming mode; Codex has none)
the member is one process that stays up between turns: `LiveMembers` starts it over pipes
(`AgentProcess`, in production `ContainerAgentProcess`: one `incus exec` client whose stdin
and stdout are the agent's), writes each prompt to its stdin as a JSON line the moment a
message lands, and reads every line it writes (`LiveStream`). Sail is the only thing that
speaks for it: the member runs no hook and posts no answer of its own. The words: the
*member* is the agent on the room's roster (`Engagement`); the *live member* is the process
serving it while it is awake; a *turn* is one prompt (or several queued) up to its `result`;
a *wake* is the one-off run of a spec's own agent when nobody is engaged, and of a member
whose harness has no live mode. The contract, each row with the tests that prove it
(`LiveMemberTest`, `LiveMemberLanesTest`, `LiveMemberDisplacementTest` and
`LiveMemberEdgesTest` drive the production `SailOperations`, `RoomWakeReactor`, `RunTracker`
and bus over a fake container shell, a fake process and a fake clock; a test named without a
class is `LiveMemberTest`'s):

- **L1. One live member per room with a member, prompted at once.** `RoomWakeReactor` hands a
  human message in such a room to `LiveMembers.deliver` with no debounce and no cooldown, under
  the same `wakeable()` and `RoomWakePolicy` that decide a wake. A member with no process gets
  one on that message; a message that arrives during a turn is written at once and starts the
  next turn; the member's own reply prompts nothing. What is written is the room's human
  messages the run was not yet handed, so a message that arrived while the member could not
  start is in its next prompt. Messages are written oldest first, as many to a prompt as
  `PromptConversation.MAX_CODE_POINTS` holds and none cut or left out: what does not fit is
  the next prompt, written straight after, and a message longer than a prompt is written
  across several, each part saying that more follows (`LiveMemberPrompt.messages`). A message
  is recorded on the run's ledger (`run_delivered_messages.state`) as *handed* before the
  prompt that ends it is written, and taken back if that write fails, so one a process took
  part of, or never took, is handed whole to the next; a run that is not `running` is handed
  nothing; a fresh session's room follows its opening the same way. Recording before the write
  is what orders it before the turn: Claude Code prints a turn's `init` only after it read the
  message, so Sail's reader always finds the message handed when it sees that `init`. The
  `init` *takes* every message handed and not yet taken (Claude Code takes everything waiting
  into one turn, `LiveStreamTest`), and the turn's first answer marks what it took *done*. A
  turn that answers what it was handed with no `init` of its own takes nothing, so what it
  answered is handed again; the log says so once per run, at the first such turn, naming the
  run, so a harness whose stream stops marking its turns is loud at once
  (`LiveMemberDisplacementTest.aTurnAnsweredWithNoInitIsSaidOncePerRunInTheLog`).
  Every finish of the run, whoever makes it (its member's end, a restart's reclaim, the
  missed-stop sweep, a stop), gives back in its own transaction what is handed or taken and not
  done (`RunStore.giveBack`): one no turn took is owed again; one a turn took is owed again
  marked *unanswered*, and the member that resumes that session is told in one line that its
  session may already show it. A message the process read but whose turn's `init` Sail never
  saw before the process ended is given back as never taken, without that line: the next
  member may answer it a second time but never not at all, since only the session transcript
  could say whether the session holds it, and a repeated reply costs the room less than an
  unanswered message.
  *`aHumanMessageStartsOneLiveProcessAndIsItsFirstPrompt`,
  `LiveMemberDisplacementTest.aTurnsInitReadBeforeItsWriteReturnsTakesTheMessageItAnswers`,
  `LiveMemberDisplacementTest.aRunFinishedElsewhereIsHandedNothing`,
  `LiveMemberDisplacementTest.aMessageATurnTookAndNeverAnsweredIsHandedAgainWithItsLineAcrossARestart`,
  `LiveMemberLanesTest.aRunReclaimedAtStartGivesBackWhatItWasHandedAndNeverAnswered`,
  `RunStoreTest.aFinishGivesBackWhatTheRunsTurnsDidNotAnswer`,
  `RunStoreTest.aFinishBySweepGivesBackToo`,
  `aMessageDuringATurnIsWrittenAtOnceAndStartsTheNextTurn`,
  `aMessageAfterATurnGoesToTheSameProcess`,
  `LiveMemberEdgesTest.aMessageLongerThanAPromptIsWrittenAcrossPromptsAndIsDeliveredOnceAllOfItIs`,
  `LiveMemberEdgesTest.aMessageAProcessTookOnlyPartOfIsHandedWholeToTheNext`,
  `LiveMemberEdgesTest.aFreshSessionIsShownARoomLongerThanAPromptOnePromptAfterAnother`,
  `LiveMemberPromptGoldenTest` (pages),
  `RoomWakeReactorTest.aRoomWhoseMemberIsLiveIsPromptedAtOnceAndNeverWoken`,
  `RoomWakeReactorTest.aLiveMemberIsPromptedOnlyByWhatWouldWakeIt`,
  `LiveStreamTest.aPromptIsOneUserMessageLine`.*
- **L2. Sail reads the process; the agent's reply is its text.** `system/init` records the
  session on the run (`session_source` `stream-json`) and publishes `agent_session_started`;
  the first line of a turn, a thinking one included, publishes `agent_turn_began`, so a room
  can say the member is working before any of its answer is written;
  a `text_delta` becomes `agent_text_delta`, fragments within 50 ms of one another told as
  one; a `tool_use` block becomes `agent_tool_call` `started` with the tool and its first
  string argument clipped to 120 code points, its `tool_result` the `finished`; `result` ends
  the turn: the turn's text is posted through `postRoomMessage` as the run's principal under
  the run's actor — the door and the actor the `spec` CLI gets, so the message rule, the
  announcement and the sync trigger are the same — and `agent_turn_ended` names the message.
  A turn failed when the harness flags its result `is_error`, or when it ended before its
  answer because the process died or sail ended the member (stop, `max_idle`, `max_duration`,
  a membership change): its text is still posted,
  in the agent's own words, marked `error` on the message row (a synced mark beside `question`),
  and the end's `reason` is the result's subtype only when it names a failure, never `success`.
  Nothing reads the text.
  Every live event's `spec` is the room id and its data carries `run_id`, `room_id`,
  `principal` and `turn`. A subagent's lines, a line over 1 MiB and a line that is not one of
  these say nothing. The member's settings file (`~/.sail/claude-live.json`) carries the
  read-deny rules and `includeCoAuthoredBy: false` and names no hook; it is installed and
  fingerprinted beside the hooks file.
  *`sailReadsTheProcessAndPostsTheTurnsTextAsTheMember`,
  `aTurnsBeginningIsToldBeforeAnythingOfItIsAndOnceForEachTurn`, `LiveStreamTest`,
  `LiveMemberEdgesTest.textBlocksAreParagraphsAndLinesThatSayNothingAreIgnored`,
  `LiveMemberEdgesTest.aTurnThatStreamedNothingPostsItsResultAndAnEmptyOnePostsNothing`,
  `LiveMemberEdgesTest.whatTheAgentWritesIsBoundedWhereItEnters`,
  `LiveMemberEdgesTest.aFragmentHeldBackIsToldWhenItsWindowElapses`,
  `LiveMemberEdgesTest.aRoomThatRefusesTheReplyEndsTheTurnInError`,
  `LiveMemberEdgesTest.aTurnItsHarnessSaysFailedIsKeptInItsOwnWordsAndMarkedAnErrorAndAnAnswerIsNot`,
  `LiveStreamTest.aResultTheHarnessFlagsAnErrorFailedWhateverItsSubtypeSays`,
  `MessageSyncTest.theErrorMarkRidesTheSnapshotToEveryBoxAndAPlainRevisionIsWhatItWas`,
  `LiveMemberPromptGoldenTest`, `HarnessGoldenTest.claudeCodeLiveFullMember`,
  `HarnessHooksGoldenTest.claudeCodeLiveSettingsNameNoHook`,
  `ContainerSailSetupTest.fingerprintCoversEveryInstalledFile`.*
- **L3. The room is the record.** `agent_turn_began`, `agent_text_delta`, `agent_tool_call` and
  `agent_turn_ended` are `EPHEMERAL`: on the bus and the stream, never persisted, and no client
  may publish one (they are absent from `EventAuthority`'s list, so an admin's and a run's
  publish are both refused). `GET /v1/events/stream?room=<id>` scopes a stream to one room beside `project` and
  `type`, and its first frame, with no `id`, is `agent_turn_state`: where the room's live member
  stands, read under the member's lock after the stream subscribed (an event published while it is
  read follows it, older than it says; Mast takes nothing of a turn the frame names over) — `{run_id, turn, principal,
  open}` and, when the turn is not open, what its `agent_turn_ended` carried; `{open: false}`
  alone for a room with no live member. A reader who opens the room mid-turn, or reconnects
  after missing a turn's end, is told the truth rather than left to infer it. A stream the bus
  drops an event for is ended, so its client reconnects and is told again.
  *`EventTest.aLiveMembersStreamIsEphemeralAndNothingElseIs`,
  `SpecStoreAuditPersisterTest.aLiveMembersStreamIsNeverPersisted`,
  `EventDoorTest.aTypeTheRuleDoesNotListIsRefusedFromEveryone`,
  `EventDoorTest.aRunPublishesNothingButItsHooksOverTheSocket`,
  `EventAuthorityTest.aTypeTheRuleDoesNotListIsNoClients`,
  `SseHandlerTest.parseFilterScopesByRoomBesideProjectAndType`,
  `SseHandlerTest.aRoomsStreamIsFirstToldWhereItsMemberStandsWithNoIdAndOnlyWhatItsReaderMaySee`,
  `SseHandlerTest.aStreamTheBusDropsAnEventForIsEndedSoItsClientReconnects`,
  `SseHandlerTest.anEventPublishedWhileARoomsStateIsReadFollowsTheStateAndIsNotLost`,
  `LiveMemberTest.aRoomsStreamIsToldWhereItsMemberStandsAsItsLastEventLeftIt`,
  `RoomStreamIT`.*
- **L4. A live member is one run.** One row (`room` or `room-full`), one credential, one
  reservation and one pid file for the life of the process, under `AgentUnit.live(runId)`
  (`live-<runId>`), so no watcher is armed for it and the missed-stop reconciler, which reads
  the pid file first, leaves it alone while it lives. `LiveMembers.sweep` ends it when nothing
  was written or read for the lane's `max_idle` (a turn open that long is a `stall`) or at the
  lane's `max_duration`; a change of the room's seat, a restart or stop of sail and L5 end it
  too. Ending closes its stdin, so it finishes and exits; it is given 60 s to exit when it was
  only idle, 30 s to answer an open turn otherwise, then `kill -INT`, 10 s, `kill -TERM`. A
  turn cut short is posted as far as it got and told with `is_error` and the reason. Every end
  is `running` to `stopped` (or `failed`, for a process that died unasked while it owed an
  answer or before its run recorded its pid, with the end of its log as the reason) as one
  compare-and-set that revokes the credential and gives back what the run did not answer (L1), then the `agent_session_stopped` its watcher
  would have published, `source` `live`. The next message starts a process that resumes the
  newest session a live run of the same member and lane recorded. A process is prompted only
  for a run that still holds what it reserved and a seat that is still its member's: once it
  is registered, sail waits up to 30 s for the pid its wrapper writes, stamps it on the run
  with the compare a launched run is verified by (`RunStore.updateProcess`, which lands only
  on a `running` row) and reads the room's seat again; a process that wrote no pid, a run that
  was ended or a seat that changed while it started ends the process with nothing written to
  it, and one that wrote no pid has its run ended at once, as a launch that failed. So a live
  run that records no pid was never prompted, and one that records a pid has a
  pid file to be asked through. What a run reserved is freed on those two facts alone, by
  whoever does not hold its process: a run with no pid is ended by a compare the stamp loses
  to (`RunStore.transitionUnstarted`), and a run with one only when its container answers that
  the process is gone. On start, `LiveMembers.reclaim` ends by that rule the live runs reserved
  before this sail started (run ids are time-ordered, so a run this sail reserved as a message
  landed during start is its own, registered or not), signalling a pid only while it names the
  process the wrapper recorded beside it (`ProcessEnd.halted`, as a chat's); a run whose process
  it cannot prove gone stays `running` with its reservation, is named on the server's stderr, and is finished by the
  missed-stop reconciler once its container says the process is gone. A prompt is written
  outside the member's lock, so a process that stopped reading its stdin is still read and still
  ended, its stdin closed on a thread of its own while the signals go on; the reader finishes
  the run only when no prompt is mid-write. A member whose output ended is over and gone from
  its room whatever its last look or its finish met: a guard that cannot look loses that look
  alone, and a run a store refused to finish is left to the claim that displaces it or the
  sweep that finds its process gone, never behind a member that takes no prompt.
  *`anIdleMemberEndsAndTheNextMessageResumesItsConversation`,
  `theGraceEachEndWaitsWithIsPinned`,
  `aProcessThatDiesMidTurnFailsItsRunAndTheNextMessageResumes`,
  `LiveMemberEdgesTest.aProcessThatExitsBeforeItAnswersFailsItsRunAndSaysWhy`,
  `LiveMemberEdgesTest.aPromptNobodyAnswersForTheIdleWindowIsAStall`,
  `LiveMemberDisplacementTest.aMemberPastItsLifetimeIsCutShortAndResumes`,
  `LiveMemberDisplacementTest.aTurnSilentForTheIdleWindowIsAStall`,
  `LiveMemberLanesTest.aRestartOfSailFinishesTheMembersItLeftAndTheyResume`,
  `LiveMemberLanesTest.aRestartKeepsTheRunOfAMemberItCannotProveGone`,
  `LiveMemberLanesTest.aRestartNeverSignalsTheProcessTheBoxGaveItsMembersPid`,
  `LiveMemberLanesTest.aRunLeftWithNoProcessRecordedIsReclaimedWithoutAskingItsContainer`,
  `LiveMemberLanesTest.aRunThisSailReservedIsNotOneItReclaims`,
  `LiveMemberLanesTest.aReadOnlyMemberWhoseGuardCannotLookAsItExitsIsStillFinishedAndGone`,
  `LiveMemberLanesTest.theMissedStopReconcilerLeavesALiveTurnAlone`,
  `LiveMemberLanesTest.aMemberInAnotherLaneOrFromAWakeIsNotResumed`,
  `LiveMemberEdgesTest.aMemberThatWillNotEndTakesNoPromptAndNothingStartsBesideIt`,
  `LiveMemberEdgesTest.aMemberDismissedWhileItStartedIsEndedBeforeItIsPrompted`,
  `LiveMemberDisplacementTest.aMemberWhoseRunAClaimEndedWhileItStartedIsNeverPrompted`,
  `LiveMemberEdgesTest.aMemberIsPromptedOnlyOnceItsRunRecordsThePidItsWrapperWrote`,
  `LiveMemberEdgesTest.aProcessThatNeverWritesItsPidIsEndedUnpromptedAndItsRunIsFreedAtOnce`,
  `LiveMemberEdgesTest.aProcessThatEndsBeforeItWritesItsPidFailsItsRunAndSaysWhy`,
  `LiveMemberEdgesTest.aMemberWhoseStartFailsIsEndedAndNeverPrompted`,
  `LiveMemberDisplacementTest.aMemberThatStoppedReadingItsStdinIsStillReadAndIsStillEnded`,
  `RunStoreTest.aRunThatRecordedNoProcessIsEndedAsUnstartedAndItsStampThenLosesTheCompare`,
  `RunStoreTest.aRunThatRecordedItsProcessIsNotEndedAsUnstarted`,
  `ContainerAgentProcessTest`,
  `ReviewAgentLoopIT.aLiveMembersProcessStartsUnderItsInvocationAndIsPromptedOverItsStdin`.*
- **L5. A claim or an attach displaces a live member; nothing else does.** A build, ad-hoc,
  reviewer or fix claim that a live member's run holds ends that member
  (`RunReservation.Displaceable`, outside the claim lock) and is made again, for up to three
  holders; a chat lane's own claim, a claim another run holds and a member that would not end
  are refused as before. `sail agent attach` on the member's run ends the member and then
  opens the terminal on its session, and while that terminal is live no process is started
  over the same session; the pty host's dispatch authority may list sessions for that
  question, and a host that is there and cannot be asked has not said the session is free: the
  member is not started, any claim it made is given back, and the room's next message asks
  again. The member resumes on the room's next message once its repos, or its session, are
  free. A process is owned by the sail that started it: another process on the box (a CLI
  dispatch, the attach) cannot close its stdin and ends it by signal through its pid file, and
  whichever sees it gone finishes its run. It frees the run by L4's two facts: a member that
  has written no pid yet is ended as never started, and its owner, whose stamp then fails,
  ends the process unprompted; a member that recorded its pid is signalled and its run kept
  until the container answers that it is gone.
  *`LiveMemberDisplacementTest` (an idle member, a turn that answers, one that never does, a
  member that will not end, a build's hold, another room's member, a fix claim, a terminal,
  the race with one, a session host that cannot be asked, another process, one that displaces
  a member before its pid is written, and one as it is first prompted),
  `RunReservationTest.aClaimEndsThreeMembersInTurnAndIsThenRefusedAsAnyHeldClaimIs`,
  `RunReservationTest.aChatLanesClaimAndAClaimAnotherRunHoldsDisplaceNoOne`,
  `AgentAttachCommandTest.aLiveMembersRunIsTakenOverNotRefused`,
  `PtyHostYieldTest.aSessionIsLiveWhoeverOpenedItAndNoHostMeansNoSession`.*
- **L6. The lane's guard is the lane's, per turn.** A read-only member runs under the
  read-only invocation with every prompt denied (`--permission-prompts none`); its commit
  baseline is saved before each prompt, and as a turn opens that no prompt armed, and consumed
  by `guardRoomRun` at each `result` and at the run's end, so a change is caught in the turn
  it happened in. A full member holds its repo reservation.
  *`LiveMemberLanesTest.aReadOnlyMemberIsGuardedTurnByTurn`,
  `LiveMemberLanesTest.aTurnAQueuedMessageStartsIsGuardedFromItsFirstLine`,
  `LiveMemberLanesTest.aReadOnlyMemberThatEndsMidTurnIsStillLookedAt`,
  `HarnessGoldenTest.claudeCodeLiveReadOnlyMember`.*
- **L7. Spec-less rooms are rooms.** A member of a room with no spec has a live member keyed
  by the room id: its run names the room, its session is found through the room's runs, and
  its events and stop carry the room id.
  *`LiveMemberLanesTest.aRoomWithNoSpecHasALiveMemberKeyedByTheRoom`.*
- **L8. The wake lane is untouched.** A spec whose agent is not engaged is woken as before:
  the debounce, `RoomWakePrompt`, the hooks, the relay and the stop gate.
  *`RoomWakeReactorTest`, `RoomWakeLaunchTest`, `RoomWakePromptTest`,
  `aMemberDismissedMidTurnIsCutShortAndTheRoomFallsBackToItsWake`.*
- **L9. A member whose harness has no live mode is woken per turn.** A Codex member keeps the
  whole per-turn engaged path: the short debounce, the engaged prompt, the resumed session,
  the owed-turn refire and the engagement sweep, none of which a live member's room uses.
  *`LiveMemberLanesTest.aCodexMemberKeepsThePerTurnWake`,
  `RoomWakeReactorTest.aMemberWhoseHarnessHasNoLiveModeKeepsThePerTurnWake`,
  `RoomWakeReactorTest.aLiveMembersRoomOwesNoTurnOnAStopOrASweep`,
  `HarnessGoldenTest.codexHasNoLiveMode`.*

**Home rooms.** Every FDE has one standing conversation per project with the project's agent:
the room `<project>--<handle>` (`HomeRoom.idOf`: when a room id cannot carry the pair verbatim,
with upper case, '.', '_', a `--` in the handle (so `acme--ada`/`bob` and `acme`/`ada--bob`
never share an id) or too many characters, it is `home--` and the pair's SHA-256, 64 hex
characters no handle can spell), titled with the project's name, assigned to the FDE, its
roster the *project's member* (`agent.member` in the definition: `agent` defaulting to
`agent.type`, `model` to the agent's default, `mode` to `full`). `sail project apply` makes it
(`HomeRoom.ensure`, the last step of `ProjectApplyCommand.converge`) through the door the API
takes, `POST /v1/rooms` with a `member`, as the box's FDE: the member is admitted as
`addRoomMember` admits one, and the room is written with it seated, in one revision. Each clause with the tests that prove
it (`HomeRoomTest` unless another class is named):

- **H1. A project's home room exists on the box that applies it.** Once the container runs with
  the member's harness installed, the apply leaves the room created and engaged; a second apply
  changes nothing. A box that names no FDE and a definition with no agent have none, and the
  apply says why once; every valid handle has one. A refused member creates no room, so nothing
  syncs and the next apply creates it seated: a room that seats no one is always its owner's
  choice, never a refusal's.
  *`theFirstApplyCreatesTheFdesRoomEngagedWithTheProjectsMember`, `aSecondApplyChangesNothing`,
  `aRefusedMemberCreatesNoRoomAndTheNextApplyCreatesItSeated`,
  `aBoxThatNamesNoFdeHasNoHomeRoom`, `aHandleARoomIdCannotCarryVerbatimStillGetsAHomeRoom`,
  `theLongestProjectAndHandleStillNameARoomOfTheirOwn`,
  `HomeRoomIT.anApplyEngagesOnceAndThenTheRoomIsTheFdes`.*
- **H2. The home room is the FDE's.** Its assignee is the FDE, so their box serves its member,
  and only they or an admin on main change its roster.
  *`eachFdeGetsTheirOwnRoomAndNeitherMayChangeTheOthers`.*
- **H3. A home room is a room.** Nothing in the loop, the harness, the journal, sync or scope
  reads its id; it syncs, is scoped and wakes as any room. Only a room of that project, owned by
  the FDE, under an id no spec holds is a home room: an id a spec holds (its own room included)
  refuses the apply with the API's sentence, a room of another project under the id refuses it
  naming that project, and a room someone else owns refuses it naming the owner.
  *`anIdTakenByASpecRefusesTheApply`, `aSpecCreatedThroughTheApiUnderTheIdRefusesTheApply`,
  `theFdesOwnRoomInAnotherProjectRefusesTheApply`,
  `aRoomSomeoneElseTookUnderTheHomeRoomIdRefusesTheApply`.*
- **H4. The definition decides, once.** `agent.member` is read when the room is created; a later
  definition does not rewrite an engaged roster, and an FDE's disengage wins. A member the
  project does not install, declared or the `agent.type` default, an unknown mode or a model
  that is not one shell-safe token is refused when the definition is read, before anything is
  provisioned.
  *`aLaterDefinitionDoesNotRewriteAnEngagedRoster`, `aRoomTheFdeDisengagedStaysDisengaged`,
  `ProjectDefinitionTest.aMemberTheProjectDoesNotInstallIsRefusedNamingTheField`,
  `ProjectDefinitionTest.anImplicitMemberTheProjectDoesNotInstallIsRefusedNamingTheField`,
  `ProjectDefinitionTest.aMemberWithAnUnknownModeOrAnUnsafeModelIsRefused`.*
- **H5. Mast shows one conversation per project.** `GET /v1/projects/{p}` names the project's
  `member` and the reader's `home_room` id, so the id is derived in one place; Mast places that
  room first under the project's name and presets its agent selects to the member. A reader
  with no FDE, a machine token, reads the project with no `home_room`.
  *`SailOperationsTest.projectReturnsContainerAndAgentStatus`,
  `SailOperationsTest.aMachineTokenReadsTheProjectWithoutAHomeRoom`.*
- **H6. A box applied before this release gets its home room on its next apply, and nothing
  else moves.**

The loop closes: every wait is recorded, every review ends, and every stop says only what
happened. Each clause with the tests that prove it (`ReviewLoopRecoveryTest` unless another
class is named):

- **C1. A wait is a recorded fact.** A review whose launch was refused its claim records the
  run that holds it (`reviews.waiting_on`, local to the box like a run's pid, never synced),
  and the room is told in the same write, so once per (review, holder): "Review is waiting
  for run `<runId>` (`<role>` of `<specId>`) to finish." A wait whose line could not be
  written is not recorded; a review that changes status, is superseded or is approved waits
  on nothing.
  *`aReviewerRefusedItsClaimRecordsTheRunItWaitsOnAndIsLaunchedByThatRunsStop`,
  `aWaitIsSaidOncePerRunWaitedOnHoweverManyStopsFindItStillHeld`,
  `aFixAgentRefusedItsClaimWaitsOnItsHolderAndIsReplayedOnceWhenThatRunEndsWithNoStop`,
  `ReviewStoreTest.aWaitIsRecordedOnceAndWhatTellsOfItIsWrittenWithIt`,
  `ReviewStoreTest.aWaitWhoseTellingFailsIsNotRecorded`,
  `ReviewStoreTest.aWaitOnASyncedReviewIsThisBoxsOwnNeverDirtyARevisionOrOnTheWire`,
  `ReviewStoreTest.aReviewThatChangesStatusIsSupersededOrIsApprovedWaitsOnNoRunAnyMore`,
  `ReviewStoreTest.adoptingMainsRevisionKeepsTheRunThisBoxWaitsOn`,
  `ReviewAgentLoopIT.aReviewerRefusedTheRepoARealRunHoldsWaitsOnItAndStartsWhenItStops`.*
- **C2. Recovery acts on the record, once.** The reconciler rescues a waiting review once
  the run it waits on has been terminal for longer than the launch grace, or is gone from
  the store, once per (review, holder). It samples no gate and has no retry budget.
  *`aWaitingReviewWhoseHolderEndsWithNoStopIsReplayedExactlyOnce`,
  `aHolderThatOnlyJustEndedIsNotRescuedOverWhileItsOwnStopMayStillBeOnItsWay`,
  `aReviewRefusedThreeTimesRunningByRunsThatEndWithNoStopWaitsOnEachAndIsReplayedOncePerWait`,
  `aReviewTheDaemonDiedBeforeLaunchingIsReplayedOnceAndARefusedReplayBecomesARecordedWait`,
  `MissedStopReconcilerTest.aRunningReviewNoRunServesHasItsNewestLoopStopReplayedOnce`.*
- **C3. A stage is `running` only when a run exists for it or a person owns it.** The stage
  row turns `running` once its reviewer's claim has landed and before that reviewer's unit
  starts; a refused claim leaves it as it was, so main announces no stage that has no
  reviewer.
  *`aRefusedReviewersStageStaysPendingAndMainIsToldNoStageStarted`,
  `aLaunchedReviewersStageIsRunningAndItsRunRecordedBeforeItsUnitStarts`,
  `ReviewLaneLauncherTest.whatMustHoldOnlyWhileARunServesTheReviewIsWrittenOnceTheClaimLandedAndBeforeTheUnitStarts`,
  `ReviewLaneLauncherTest.aClaimTheGateRefusesWritesNothingOfTheLaunchThatDidNotHappen`.*
- **C4. Every review ends.** From every state the stores can hold, one pipeline step leaves
  the review served by a run, waiting on a recorded run, owned by a person, passed, or
  escalated with a reason. A failed gate with nothing left open is reviewed again as the next
  iteration. A review the project's pipeline can no longer judge is escalated saying so: the
  pipeline lost its stages, a stage the review holds is not the pipeline's stage in that
  place any more (renamed, removed or retyped while the review ran), or the project's
  definition in the catalog cannot be read — which is never taken for a project with no
  pipeline. A build that ends while the definition cannot be read gets its review written and
  escalated for that reason, not a review under the default pipeline and not a stop replayed
  until the row heals; a failure of the store itself is not an unreadable pipeline and is
  replayed. What runs a project reads its definition from the catalog row (`ProjectReader`,
  handed to commands as `HostCatalog.definitions`): the loop's pipeline and reviewer, every
  API lane, Slack and webhook notifications, and `agent watch`, `status`, `report`,
  `attach` and `run`. The row is the definition's only copy, with no file beside it, so a
  revision that reaches the catalog by sync or by a command is what the next loop event,
  dispatch and notification use, with nothing else run; a watcher already running keeps the
  notifications it started with. An escalation closes any stage still `running`.
  *`ReviewLoopEveryStateTest.everyStateTheStoresCanHoldIsOneStepFromServedWaitingOwnedPassedOrEscalated`
  (every review status and error × stage statuses × pipeline as written or changed × spec
  status × serving run × recorded wait, walked on `LoopDecision.next`),
  `ReviewLoopEveryStateTest.aStateForEachStepTheLoopTakesEndsInTheRealStoresWhereTheDecisionSaidItWould`,
  `ReviewLoopEveryStateTest.theWalkEndsWhereTheRealStoresDoAcrossTheSpace` (every state of a
  spec the loop moves, and every thirteenth of the rest, through the real stores and a real
  stop),
  `aFailedGateWhoseFindingsAPersonResolvedBeforeTheFixLaunchedIsReviewedAgainNotFixed`,
  `aRunningReviewWhosePipelineLostItsStagesIsEscalatedSayingSo`,
  `aRunningReviewWhosePipelineLostItsStagesClosesTheStageItsReviewerRan`,
  `aStageThePipelineNoLongerHasWhenItsReviewerStopsEscalatesItsReviewSayingSo`,
  `aSecondStageThePipelineReplacedEscalatesItsReviewNamingTheStageItHolds`,
  `aStageThePipelineMadeAPersonsWhileItsReviewerRanEscalatesItsReview`,
  `anErroredReviewIsNotRetriedUnderAPipelineThatChangedSinceItsStagesWereWritten`,
  `aFixIsNotReReviewedUnderAPipelineThatChangedWhileItRan`,
  `aDefinitionThatCannotBeReadIsNeverTakenForAPipelineThatChanged`,
  `aBuildThatEndsWhileItsProjectsDefinitionCannotBeReadIsHandedToAPersonNotReplayed`,
  `CatalogRevisionBySyncTest.aRevisionAppliedBySyncIsWhatTheNodesNextReadTheLoopAndTheNextNotificationUse`,
  `ProjectReaderTest.aRowThatDoesNotParseIsUnreadableNamingTheProjectAndWhatTheParserSaid`,
  `ReviewLoopRecoveryTest.aPipelineRevisionInTheCatalogIsWhatTheNextLoopEventRunsUnderWithNothingElseRun`,
  `LoopFactsReaderTest.aProjectsPipelineIsNoneStagedOrUnreadable`,
  `CatalogNotificationsResolverTest.aProjectsNotificationsAreItsCatalogRowsAndARevisionIsWhatTheNextEventIsSentUnder`.*
- **C5. A review's end is one write.** The review's final status, its reason, its spec's
  status and the room line commit together or not at all (`ReviewStore.pass` and
  `escalate`); a person's sign-off is one write too (`approve`: the stage that waited on
  them, the review and its spec). The spec moves only if it is still the loop's
  (`SpecStore.moveFromLoop`), whoever ends the review. Events are published, and the sync
  triggered, after the commit. The room line is cut to what a room message holds, so a verdict or a reason of
  any length still lands; the reason is kept whole on the review.
  *`aPassWhoseWriteFailsHalfwayLeavesTheReviewRunningTheSpecInReviewAndTheRoomUntold`,
  `anEscalationWhoseWriteFailsHalfwayLeavesTheReviewAndItsSpecAsTheyWereAndTheRoomUntold`,
  `anEscalationWhoseReasonOutgrowsARoomMessageStillLandsWithItsReasonKeptWhole`,
  `aPassWhoseVerdictOutgrowsARoomMessageStillLands`,
  `ReviewStoreTest.aReviewsEndIsWrittenWithWhatEndsBesideIt`,
  `ReviewStoreTest.aReviewsEndWhoseCompanionWriteFailsLeavesTheReviewAsItWas`,
  `MessageStoreTest.aBodyTooLongForARoomIsCutBetweenCharactersAndSaysSo`,
  `ReviewOperationsTest.anApprovalWhoseSpecCannotBeMovedLeavesTheReviewAndItsStageAsTheyWere`.*
- **C6. A stop says only what happened.** A run is reported ended for a limit, or finalized
  as stopped by an operator, only after a signal was delivered to it and the container
  answered that the unit is gone. An unanswered question is never an answer, and there is
  one reading of whether an agent is there where nothing else says (`AgentPresence`):
  running, gone — one script in the container looked for the run's process and printed so,
  or incus lists the container stopped or absent — or unanswered. The stop that records an agent already gone, the sweep that finishes a run
  nobody reported, the watcher whose unit's manager went silent and the launch that releases
  a claim all act only on gone; unanswered fails the stop with nothing written and leaves
  the others to ask again.
  *`RunWatchTest.anAgentNoSignalReachedThatThenExitsOnItsOwnIsReportedAsThePlainExitItWas`,
  `RunWatchTest.aKillNothingAnsweredForKeepsThePidFileAndIsAskedAgainAtTheNextPoll`,
  `AgentSessionTest.aSigtermThatCouldNotBeDeliveredIsUnansweredAndNothingElseIsTouched`,
  `AgentSessionTest.aManagerThatDoesNotAnswerAfterTheSigtermIsUnansweredAndThePidFileIsKept`,
  `AgentSessionTest.aUnitStillActiveAfterBothSignalsSurvivedAndItsPidFileIsKept`,
  `AgentSessionTest.aUnitThatDiesInTheGraceIsEndedWithNoSigkillAndItsPidFileRemoved`,
  `AgentSessionTest.aContainerLostAfterThePidWasReadIsUnansweredAndThePidFileIsKept`,
  `AgentSessionTest.aPidFileThatCouldNotBeReadIsUnansweredNeverAnAgentTakenForGone`,
  `AgentSessionTest.aProcessAlreadyGoneWhenTheSignalIsSentWasNotEndedByIt`,
  `AgentSessionTest.aRealProcessThatIgnoresTheSigtermIsEndedByTheSigkill`,
  `AgentSessionTest.aContainerThatRunsNoCommandSaysNothingOfItsAgent`,
  `AgentSessionTest.commandsLostWhileAnAgentLivesNeverReadItAsGone`,
  `AgentSessionTest.anAnswerThatIsNeitherWordIsNoAnswer`,
  `AgentPresenceScriptTest.aPidFileNamingAProcessThatEndedIsAnAgentGone`,
  `AgentPresenceScriptTest.aUnitWhoseManagerDoesNotAnswerAndWhosePidFileNamesNothingIsNotKnownGone`,
  `AgentPresenceScriptTest.aUnitItsManagerSaysHasNoProcessIsGone`,
  `AgentWatchCommandTest.aRunWhoseContainerGivesNoAnswerAboutItsAgentIsWatched`,
  `AgentPresenceTest.aRunningContainerThatRanNoCommandLeavesTheQuestionOpen`,
  `AgentPresenceTest.aContainerThatIsStoppedRunsNoAgent`,
  `StopOperationsTest.anOperatorsStopTheManagerDoesNotAnswerFailsAndKeepsTheClaimForARetryToFinish`,
  `StopOperationsTest.aStopWhoseContainerGivesNoAnswerAboutTheAgentFailsWithNothingWritten`,
  `StopOperationsTest.aRetriedStopWhoseContainerStillGivesNoAnswerKeepsItsClaim`,
  `StopOperationsTest.oneLostLivenessCommandNeverRecordsALiveAgentAsGone`,
  `StopOperationsTest.aHaltTheAgentSurvivedRestoresTheSpecAndLeavesTheRunReconcilable`,
  `RunReservationTest.anAgentAContainerThatRunsNoCommandCannotSpeakForIsTreatedAsLive`,
  `RunLauncherTest.aLostLaunchWhoseAgentSurvivedItsHaltIsNeverSaidTornDown`,
  `RunLauncherTest.aRunFinishedUnderItsLaunchInAContainerThatGivesNoAnswerIsNotTakenForOneThatEndedItself`.*
- **C7. Every watcher ends** when its run's authoritative stop or cancel is published, by
  anyone.
  *`RunWatchTest.aWatcherPollingASilentManagerEndsWhenItsRunsStopIsPublishedByTheReconciler`,
  `RunWatchTest.aWatcherEndsWhenItsRunsCancelIsPublished`,
  `RunWatchTest.theAgentsOwnTurnEndStopAndAnotherRunsEndNeverEndTheWatch`.*
- **C8. A run's wall clock comes from its run row.** The spawner passes the row's
  `started_at` to the watcher, first and at every re-arm; nothing in the container, which the
  agent can write, moves it, and a session file the agent wrote nonsense into still reads.
  *`ReviewLanesTest.aRunIsHeldToItsTimeLimitFromItsRowsStartWhateverItsSessionFileIsRewrittenToSay`,
  `ReviewLanesTest.aDaemonRestartWhileAReviewerRunsFailsNothingAndReArmsAWatcherThatDiedWithIt`,
  `AgentWatchCommandTest.theWatchHoldsItsRunToTheStartItWasGivenWhateverTheAgentsSessionFileSays`,
  `AgentWatchCommandTest.refusesToStartWithoutTheRunRowsStart`,
  `AgentSessionTest.aSessionFileTheAgentWroteNonsenseIntoNeverStopsItsStatusBeingRead`,
  `WatcherSpawnerTest.watchCommandForRunAddressesTheRunAndItsRecordedUnit`.*
- **C9. A run with a tool call in flight is not stalled** when a wall-clock limit bounds it.
  The watcher counts the calls it heard start. A call is over at its own finish, or when the
  main agent's batch resolves: Claude Code fires no finish for a call it denies, and a finish
  can be lost on its way to the daemon, so the hook for a resolved batch (`PostToolBatch`,
  posted as `agent_tool_finished` with `batch: true`, the main agent's only) sets the count
  to none. A call that began where the watch could not hear it — before a re-armed watch
  started, or while its feed was down — is not counted and gets one whole stall window from
  then. Codex has no batch hook: its count rests on each call's own finish.
  *`RunWatchTest.aToolCallLongerThanTheStallWindowIsWorkNotAStall`,
  `RunWatchTest.aToolCallThatNeverFinishesIsEndedAtTheWallClockLimit`,
  `RunWatchTest.aToolCallThatNeverFinishesIsAStallWhenNoWallClockLimitBoundsTheRun`,
  `RunWatchTest.oneOfTwoToolCallsStillInFlightIsNotAStall`,
  `RunWatchTest.aRunThatCallsNoToolForItsStallWindowIsKilledForTheStall`,
  `RunWatchTest.aToolCallInFlightIsStillInFlightAfterTheFeedOpensAgain`,
  `RunWatchTest.aToolCallTheCliDeniedIsOverWhenItsBatchResolvesAndTheSilenceAfterItIsAStall`,
  `RunWatchTest.aBatchThatResolvesSaysNothingOfACallTheNextBatchStarts`,
  `RunWatchTest.aFinishNoStartWasHeardForNeverHidesACallThatStartsAfterIt`,
  `RunWatchTest.whatTheAgentLogsWhileACallIsInFlightTakesNothingOffTheCount`,
  `SailEventHelperScriptTest.theMainAgentsBatchEndIsPostedAsAToolFinishThatMarksTheBatch`,
  `SailEventHelperScriptTest.aSubagentsBatchEndIsNotPosted`,
  `HarnessHooksTest.aToolCallThatFailedIsToldFinishedAsOneThatSucceededIs`,
  `HarnessHooksTest.aBatchThatResolvedIsToldThroughItsOwnHook`,
  `ReviewAgentLoopIT.aRealToolCallLongerThanTheStallWindowIsNotKilledAsAStall`.*
- **C10. Main says what the driving box said, and a replayed stop is not said again.** An
  escalation's reason rides the synced review row (`reviews.error`) into main's
  `review_escalated`; a stop the reconciler publishes for a run whose stop was already said
  carries `replay: true`, which the pipeline routes and Slack and webhooks skip. A run's
  first stop carries none, however long ago its row ended. A stage closed for an error —
  its reviewer could not run, or its review was escalated under it — is told on main by its
  review's error or escalation, as on the driving box, never as a stage that failed its
  gate.
  *`anEscalatedReviewsSyncedRowCarriesItsReasonAndMainSaysWhatThisBoxSaid`,
  `aReplayedStopOfABuildThatHadAlreadyStoppedMovesTheLoopAndIsNotSaidAgain`,
  `theFirstStopOfARunThatDiedUnwatchedIsSaidThoughTheReconcilerPublishesIt`,
  `theOnlyStopOfARunFinishedInPlaceWithNoneIsSaidHoweverLongAgoItsRowEnded`,
  `SyncTransitionEventsTest.anEscalatedReviewBecomesReviewEscalatedSayingWhyAsItsRowRecordsIt`,
  `SyncTransitionEventsTest.aStageClosedForAnErrorIsToldByItsReviewNotAsAFailedGate`,
  `SlackReactorTest.aStopTheReconcilerReplaysIsNotSaidAgainAndItsFirstStopIs`,
  `WebhookReactorTest.aStopTheReconcilerReplaysIsNotNotifiedAgainAndItsFirstStopIs`.*
- **C11. A definition written then read is the definition it was.** `ProjectDefinitionJson`
  is the one codec: the document `write` gives and each section's JSON value read back to the
  same definition, and a section written alone leaves the rest as they were. A review limit
  left at its default is not written, so rewriting a project's `pipeline` never pins it to
  today's defaults, and an empty list of notification events is no list.
  *`ProjectDefinitionJsonTest.aDocumentIsReadWholeAndWrittenBackAsTheSameDefinition`,
  `ProjectDefinitionJsonTest.eachSectionIsTheJsonValueItHoldsAndAnUnsetOneIsNull`,
  `ProjectDefinitionJsonTest.aSectionWriteSetsOrUnsetsItAndChecksTheDefinitionWhole`,
  `ProjectDefinitionTest.toMapRoundTripsCompleteConfig`,
  `ReviewPipelineConfigTest.aLimitTheProjectLeftAtItsDefaultIsNotWrittenIntoItsBlock`,
  `NotificationsTest.anEmptyListOfEventsIsNoListOfEventsSoItIsWrittenBackAsItWasRead`.*
- **P1. Two prompts, sail's, fixed.** The work prompt and the judge prompt are pinned whole
  by golden tests, and every paragraph of the three prompts and three skills of 0.46.5 is in
  one of them or named as reworded or deleted by the coverage test. Nothing in a project's
  definition or files replaces, prepends or appends to either; `FindingParser` and
  `LoopDecision` are untouched.
  *`WorkPromptGoldenTest.theBuildPromptIsThisTextWhole`,
  `JudgePromptGoldenTest.theDefaultJudgePromptIsThisTextWhole`,
  `PromptCoverageTest.theWorkPromptSaysEverythingTheBuildPromptAndItsSkillSaid`,
  `PromptCoverageTest.theJudgePromptSaysEverythingTheReviewPromptAndItsSkillSaid`,
  `PromptCoverageTest.theWorkPromptSaysEverythingTheFixTaskAndItsSkillSaid`,
  `aProjectThatConfiguresNothingRunsTheLoopUnderTheTwoPromptsAndSailsSkill`.*
- **P2. Build and fix are one agent reading one prompt, held to one protocol.** The fix
  run's prompt is the build's with one section added, the findings (rendered with the carried
  ruling's evidence as a reproduction claim, and the dispute lane: a finding is retired by
  argument in the room, never by omission). Both end the same way — commit, push, a pull
  request open, CI green, checked in short polls because the stall guard counts from the
  agent's last tool call — and `SailStopGate` holds a fix run to the pull-request check and
  to the build's reason. The fix lane runs under `agent.guardrails` and the lifetime that
  follows (`ProjectDefinition.guardrailsFor`, `lifetimeFor`: only `REVIEW` reads
  `pipeline.guardrails`); it keeps its own run row and its own stop.
  *`WorkPromptGoldenTest.theFixPromptIsTheBuildPromptWithTheFindingsSection`,
  `SailStopGateTest.aFixRunIsHeldToTheBuildsProtocolAndToldToWatchItsChecks`,
  `SailStopGateTest.aFixRunIsAskedToOpenAPullRequest`,
  `ProjectDefinitionTest.eachLaneReadsItsOwnGuardrailsAndItsOwnDefaults`,
  `ProjectDefinitionTest.aRunsLifetimeIsItsLanesLimitAndABuildNothingBoundsHasNone`,
  `ReviewLanesTest.aFixAgentPastItsTimeLimitIsKilledNothingOfItsLandsAndTheRoomIsToldWhy`,
  `ReviewLanesTest.aReviewersLimitsDefaultTo45MinutesAFixRunTakesTheBuildLanesAndAnEditAppliesToTheNextRun`.*
- **P3. The brief is the only agent-facing text a project writes,** one per judging stage,
  at most `PromptConversation.MAX_CODE_POINTS`, refused on a human stage. It goes in the
  judge prompt where the stage skill's body went; the verdict contract follows it, and a
  brief that asks for prose is still read by the contract (prose is `review_errored`, as
  ever). A stage with no brief judges under `JudgePrompt.DEFAULT_BRIEF`.
  *`JudgePromptGoldenTest.aStagesBriefGoesWhereTheDefaultWentAndNothingElseDiffers`,
  `aStageWithABriefJudgesUnderItWhereTheDefaultWentAndNothingElseDiffers`,
  `aVerdictUnderABriefThatAsksForProseIsStillReadByTheVerdictContract`,
  `ProjectDefinitionTest.aBriefIsTextOnAnAgentStageWithinThePromptBudget`.*
- **P4. The judge reads the spec.** The judge prompt carries the spec's title and body, cut
  at a markdown section boundary to the prompt budget and saying what it left out — the
  sections omitted whole, and the rest of a section it had to cut inside — so a stage can find
  drift from the spec's stated design, bar and non-goals, and never takes a cut body for whole.
  *`JudgePromptGoldenTest.aBodyLongerThanTheBudgetIsCutAtASectionBoundaryAndSaysSo`,
  `JudgePromptGoldenTest.aSpecOfOneSectionOverTheBudgetIsCutInsideItAndSaysSo`,
  `JudgePromptGoldenTest.aFirstSectionAloneOverTheBudgetIsCutInsideItAndEveryOtherSectionIsCounted`,
  `JudgePromptGoldenTest.aSpecInOneRepoWithNoRoomNoBodyAndNothingCarried`.*
- **P5. Skills are installed, never pasted.** Every valid folder under `.sail/skills/` and
  `spec-board` are installed whole into the skills folder of every harness the project
  installs (`agent.install`, else `agent.type`): at provisioning (`SKILLS_INSTALLED`), at
  `project apply` and before every launch, for the launching harness. Each folder is stamped
  with the fingerprint of its files, so an unchanged skill is not pushed again; a changed one
  is built beside the skills directory and put in place whole under `flock`; a stamped folder
  the project no longer holds is removed and an unstamped one is left alone — and never
  replaced: a held skill whose folder is unstamped fails the install naming the folder, so a
  person's own skill under a name the project later takes is not deleted. The one unstamped
  folder sail replaces is a copy of the skill, known by its content: nothing in it but folders
  and regular files, each at a path the skill holds and byte for byte that file, so sharing a
  skill from the agent's folder it was made in, or copying it into another's, loses nothing;
  for `spec-board` the files releases wrote before it stamped count as its own
  (`SpecSkillGenerator.UNSTAMPED_HASHES`). A file of other content, a path the skill does not
  hold, or a link anywhere in it makes it someone's, and it is refused.
  An interactive `agent run` installs the same way before its
  `ssh`; a preview installs nothing. A folder that is
  no skill — no `SKILL.md`, over its bounds, a reserved name (`spec-board`, `sail-*`) — is
  skipped, the valid ones install, and the room is told once which and why; a file whose
  content changed under the launch or is not on this box fails the launch naming it. No
  prompt names a skill.
  *`aProjectSkillIsInstalledWholeForTheLaunchingHarnessAndNeverNamedInThePrompt`,
  `aSkillLaunchedTwiceIsPushedOnceAChangedOneIsReplacedWholeAndARemovedOneIsRemoved`,
  `aFolderThatIsNoSkillIsSkippedTheOthersInstallAndTheRoomIsToldOnce`,
  `aSkillFileWhoseContentIsNotOnThisBoxFailsTheLaunchNamingIt`,
  `theSkillsAreInstalledAfterSailsOwnHelpersAndBeforeTheRunsFilesAreStaged`,
  `anAdhocRunAndARoomTurnInstallSailsSkillAndNoPromptNamesIt`,
  `ProjectSkillInstallerTest.installAllInstallsEverySkillWholeRemovesAStampedFolderNoLongerHeldAndLeavesTheRest`,
  `ProjectSkillInstallerTest.aSkillIsInstalledWholeWithEachFilesModeAndStampedLast`,
  `ProjectSkillInstallerTest.twoLaunchesReplacingTheFolderAtOnceTakeTurnsAndNeitherBuildLandsInTheOthers`,
  `ProjectSkillInstallerTest.anUnstampedFolderUnderAHeldSkillsNameIsNotReplacedAndTheInstallSaysSo`,
  `ProjectSkillInstallerTest.theSpecBoardSailWroteBeforeItStampedIsReplacedWholeAndStamped`,
  `ProjectSkillInstallerTest.aSpecBoardOfSailsFileNamesWithSomeoneElsesContentIsNotReplaced`,
  `ProjectSkillInstallerTest.aFolderUnderOneOfSailsFileNamesIsNotSailsFileAndWhatItHoldsSurvives`,
  `ProjectSkillInstallerTest.aLinkUnderOneOfSailsFileNamesIsNotSailsFileWhateverItPointsAt`,
  `RunCommandTest.anInteractiveSessionInstallsTheProjectsSkillsForItsHarnessBeforeTheSsh`,
  `ProjectSkillsTest.everyFolderIsReadWithItsFilesHashesSizesAndModesInNameOrder`,
  `ProjectSkillsTest.aFolderUnderAReservedNameIsInvalidSayingWhichNamesAreSails`,
  `ProjectApplierTest.applySkillsInstallsTheProjectsSkillsAndWarnsOfAFolderThatIsNoneAndALongBody`,
  `ProjectApplierTest.applySkillsInstallsForEveryHarnessTheProjectInstalls`,
  `ProjectProvisionerTest.provisioningInstallsSailsSkillAndWritesNoContextFile`,
  `ProjectSkillsCommandTest`, `ReviewAgentLoopIT.theReviewLoopReachesAwaitingMergeWithEveryAgentAsItsOwnUnit`.*
- **P6. Sail writes no context file and generates no rule.** `Harness` names no context
  path and no rule channel; provisioning, apply and a launch push nothing named `CLAUDE.md`
  or `AGENTS.md`, in the home or the workspace. `spec-board`'s front matter is pinned whole:
  a description a model acts on, and nothing keeping the harness from invoking it.
  *`ProjectApplierTest.applySkillsInstallsSailsSkillsForTheProjectsHarnessAndWritesNoContextFile`,
  `ProjectProvisionerTest.provisioningInstallsSailsSkillAndWritesNoContextFile`,
  `HarnessContractTest.everyPathAHarnessNamesUnderTheHomeDirectoryIsRelativeToIt`,
  `SpecSkillGeneratorTest.theFrontMatterSaysWhenToUseTheSkillAndLetsTheHarnessInvokeIt`.*
- **P7. Zero configuration is the whole loop.** A project with an `agent.type` and nothing
  else builds under the work prompt, is judged by one stage named `review` under sail's brief
  by the roster's reviewer, gated `no_critical`, fixed under today's limits, and parks in
  `awaiting_merge`. A `pipeline` section with no stages runs the default's stages under
  the default's limits.
  *`aProjectThatConfiguresNothingRunsTheLoopUnderTheTwoPromptsAndSailsSkill`,
  `ReviewWiringTest.aBlockWithNoStagesRunsTheDefaultStagesUnderTheDefaultsLimits`,
  `ReviewWiringTest.aBlockWithStagesIsThePipelineWholeBriefIncluded`.*
- **P8. A key no section has is refused, naming the section's keys.** A definition holds its
  name and its sections (`ProjectDefinition.Section`) and nothing else, and each block reads
  only its own keys (`Fields.only`): `git`, `ssh`, `agent.review_pipeline` or
  `agent.build_skill` fail `ProjectDefinition.fromMap` with "X is not a key of Y. Its keys are:
  …", and a value of the wrong type names its field. Every door reads through it, so an edit is
  refused before it is written and a row that arrives by sync with such a key is
  `ProjectReader.Unreadable` with that sentence.
  *`ProjectDefinitionTest.aDefinitionHoldsItsNameAndItsSectionsAndNothingElse`,
  `ProjectDefinitionTest.aValueOfTheWrongTypeIsRefusedNamingItsField`,
  `ProjectReaderTest.aRowThatSetsAKeyNoDefinitionHasIsUnreadableNamingTheProjectAndTheKey`,
  `ProjectEditCommandTest.anEditThatIsNoDefinitionIsRefusedNamingWhatIsWrong`,
  `ProjectDefinitionOperationsTest.aSectionThereIsNoneOfOrAValueThatIsNoneIsRefused`.*
- **P9. The forge CLI the prompt relies on is authenticated by sail.** Where provisioning
  or `project apply` writes a token into `~/.git-credentials` for a GitHub host
  (`github.com`, or a repo marked `repos[].forge: github`), `ForgeCliLogin` logs `gh` in for
  that host as the dev user with the token the store resolved
  (`GitCredentials.resolveTokenForHost`): the token is pushed to a `0600` file under the dev
  home and consumed on stdin by one command that removes it, success or not, so it is never
  an argument and never in a process list; a failed login fails the step naming the host.
  Other forges get nothing: the work prompt's last sentence tells a run with no authenticated
  forge CLI to say so in the room instead of claiming CI green. Claude Code's read-deny
  rules name `~/.config/gh/**`.
  *`ProjectApplierTest.applyReposRefreshesCredentialStoreInsteadOfInjectingToken`,
  `ProjectApplierTest.applyReposLogsGhInForAGitHubEnterpriseHostMarkedAsGitHubAndNotForGitLab`,
  `ProjectApplierTest.applyReposWithOnlyAGitLabTokenNeverTouchesGh`,
  `ProjectApplierTest.aFailedGhLoginFailsTheStepNamingTheHost`,
  `ProjectProvisionerTest.gitTakesTheBoxsIdentityAndTheTokenSetsCredentialsWithNoSshKeyScan`,
  `ProjectProvisionerTest.aFailedGhLoginFailsTheGitStepNamingTheHost`,
  `GitCredentialsTest.githubHostsAreGithubComAndEveryHostMarkedAsGithub`,
  `ProjectDefinitionTest.aRepoMayBeMarkedAsAGitHubHostAndNothingElse`,
  `HarnessHooksTest.claudeCodeDeniesReadsOfTheContainerCredentialsAndKeys`, `HarnessHooksGoldenTest`.*

**The loop machine.** From a build's stop to `awaiting_merge`, one pure function decides every
step of the loop and one class carries each step out. Each part has one job, all in
`ai.singlr.sail.api`:

| Class | Its one job |
|---|---|
| `ReviewPipelineController` | routes: an authoritative stop, or a post in a spec's room, becomes a trigger for one spec's loop |
| `LoopFactsReader` | reads the stores into `LoopFacts`, the only reader for a decision |
| `LoopDecision.next(LoopFacts, LoopTrigger)` | decides the one `LoopStep`; no store, clock, bus or container |
| `LoopSteps` | acts: one method a step, every write of a review, a spec's status or a wait, and every launch |
| `StageVerdicts` | reads a reviewer's verdict from its run's log, writes what it ruled and closes the stage it judged |
| `LoopNarrator` | says what happened, on the bus and in the room (`ReviewNarration` words it) |
| `StrandedReviewRescue` | the reconciler's rescue of a review owed something nothing is coming to give it |

`LoopFacts` is what a decision reads of one spec. Its `Rows` are what the spec's rows say: its
status; its latest review that is not superseded, with that review's stage rows in order; the
runs this box executed that serve the review, newest first; the spec's newest loop run; and
whether the run the review waits on has ended. `owed()`, `due()` (a wait gives way to the step
it holds once its holder has ended), `awaited(run, statuses)`, `stageReviewedBy(run)` and
`drivenHere()` are pure methods over the rows, and the rows are all the reconciler's rescue
reads. Beside them `LoopFacts` holds the pipeline reading (`Staged` with the project's roster
reviewer, `None`, or `Unreadable(why)`), the count of errored attempts of the review's
iteration, and, only when a fix is due, the review's open findings and the findings its first
failed stage holds, with their ages: no decision on any other review weighs a finding, and
none is read for one. And once the spec's newest loop run, this box's, has ended, `asked` is
the newest question that run asked in the spec's room (`MessageStore.lastQuestion`, under every
identity the run posted as, whatever it said after), with whether someone who steers the room's
agents (`RoomStore.steering`) has answered it since, as the board's "needs reply" reads it, and
whether such an answer is on the run's delivery ledger: whether the run heard it.
`resumableHere()` says the spec is `in_progress` and assigned to this box's FDE, as a dispatch
from here requires. The pipeline is resolved once per event, at the first read of
one of the project's specs, and serves every decision and step of that event.

A trigger is what happened; it carries no decision:

| Trigger | When |
|---|---|
| `BuildEnded(runId, exitCode)` | an authoritative stop of a build or ad-hoc run, or of a run with no known lane; `runId` only when this box holds the run's row |
| `ReviewerEnded(run, failure)` | an authoritative stop of a reviewer; `failure` is the guardrail it was ended for (`killed: time limit (45m)`) or its non-zero exit (`failed: exit 1`), else empty |
| `FixEnded(run, failure)` | the same, for a fix agent |
| `OperatorStopped(run)` | `agent_cancelled`, or a stop of a run an operator's stop claimed |
| `Freed` | a stop freed whatever its run held; raised, after the stop's own loop is driven, for every spec of the project in `review` or `in_progress` |
| `Answered(messageId)` | a post in a conversation (`spec_message_posted`, local or synced); raised for every spec of that conversation in `in_progress` |
| `GoOn` | a gate just failed: the loop goes on from what the rows owe |
| `ReviewRunning` | a step left the review `running` with its spec in `review` |
| `StageJudged(reviewId, stage, outcome)` | a step judged a stage of that review: `Passed`, `GateFailed`, `Errored(why)` |
| `ReviewerNotStarted(reviewId, stage, why)` / `FixNotStarted(reviewId, why)` | a launch for that review (building its prompt or task included) threw and no live run serves it |
| `FixCommitted(run)` / `FixNotCommitted(run, why)` | a step tried to commit and push what fix agent `run` left |

The first four, `Freed` and `Answered` are raised by the router, the rest only by `LoopSteps`. A step is
what to do, and a stage is named by its place in the pipeline, which is its row's place in the
review:

| Step | What `LoopSteps` does | Follow-up trigger |
|---|---|---|
| `Nothing` | nothing | none |
| `SayBuildFailed(exitCode)` | publishes `agent_failed` with `exit <code>` | none |
| `ParkForAPerson` | moves the spec to `review` | none |
| `AwaitAnswer(lane, question)` | says in the room, unless sail said exactly that among its recent messages, that nothing is reviewed until the question is answered, and publishes `agent_awaiting_answer`, which the missed-stop reconciler counts as the stop acted on; the spec stays `in_progress` | none |
| `ResumeBuild(told)` | `ReviewLanes.resumeBuild`: for the roster-trusted box of the spec's assignee, a build run on the spec's branch in the spec's own workspace, entered by the one branch rule (`WorkBranch.enter`: a repo on the branch keeps the tree its last build left; one elsewhere is put on it only when clean, else the resume fails naming where it is), with nothing claimed, snapshotted or superseded and no `spec_restarted`, its prompt a dispatch's, so the room's question and answer are in it; says so in the room. A refused claim defers it, and the stop that frees it retries (W2). A deferral or failure is said in the room and publishes `agent_held_on_question` when `told` (the post is the newest answer, or it is the run's own stop), and only logs on a quiet retry. A failure after the run was written is final (that run is `failed`, which nothing retries), so it is always said | none |
| `CannotResume(lane)` | says in the room that the run ended before it heard the answer and this box no longer holds the spec; publishes `agent_held_on_question` | none |
| `ResumeFix(review)` | `LaunchFix` with the review's open findings; once the run serves, also says so in the room | as `LaunchFix` |
| `StartReview(iteration)` | writes the review `running`, then moves the spec to `review` | `ReviewRunning` |
| `EscalateNew(iteration, reason)` | writes the review and escalates it in the next write | none |
| `Resume(review)` | sets a legacy `pending` review `running`, then moves the spec to `review` (`SpecStore.moveFromLoop`, also when it is there already) | `ReviewRunning` |
| `LaunchReviewer(review, stage, agent)` | completes the review's stage rows, launches through `ReviewLanes`; the stage turns `running` when the claim lands; once the run serves, clears any recorded wait and publishes `review_stage_started`; a refused claim records the wait and its room line in one write | `ReviewerNotStarted` only as defined above; none when started, when refused, or when it threw with a live run serving the review (treated as started) |
| `AwaitAPerson(review, stage)` | completes the stage rows, opens the human stage, publishes `review_stage_started`, tells the room | none |
| `Pass(review)` | `ReviewStore.pass` with the spec's move to `awaiting_merge` and the room verdict, then publishes `review_completed` | none |
| `ReadVerdict(review, stage, run, error)` | with an `error`, closes the stage `failed` for it; else `StageVerdicts.read`: reads the run's log, reconciles findings, closes the stage `passed` or `failed`, publishes `review_stage_passed` or `review_stage_failed` | `StageJudged` |
| `ErrorReview(review, stage, why, closed)` | unless `closed`, completes the stage rows and closes the stage `failed` with the reason; fails the review with the error, publishes `review_errored` | none |
| `FailGate(review)` | marks the review failed, posts the verdict to the room | `GoOn` |
| `LaunchFix(review, findings)` | launches through `ReviewLanes`; a refused claim records the wait and its room line in one write; once the run serves, clears any recorded wait, moves the spec to `in_progress` and publishes `review_iteration_started` | `FixNotStarted`, as for `LaunchReviewer` |
| `CommitFixLeftovers(review, run)` | `ReviewLanes.ensureCommitted`; publishes the guardrail event when it committed something | `FixCommitted` or `FixNotCommitted` |
| `FailFix(review, why)` | escalates with `ReviewNarration.fixFailed`, then publishes `review_iteration_failed` and `review_escalated` | none |
| `Escalate(review, reason)` | `ReviewStore.escalate` with the spec's move to `review` and the room line, then publishes `review_escalated` | none |

The decision is the table below, tried in order; the first row that matches wins. "Awaited in
X" means: the run is this box's, no newer run of the spec's loop exists, the spec is
`in_progress` or `review`, and the review the run names is the spec's latest and its status is
in X. "The loop's" means the spec is `in_progress` or `review`. "Due" is what the rows owe, a
wait counting as the step it holds once its holder has ended. Rows marked **P** first ask
`facts.unfit()`: when it is present the step is `Escalate(review, that reason)`
(`ReviewNarration.noStages`, `pipelineUnreadable(why)`, `pipelineChanged(stage)`). A
follow-up trigger a slow step raises is about the review that step acted on and no other:
`StageJudged`, `ReviewerNotStarted` and `FixNotStarted` name it, `FixCommitted` and
`FixNotCommitted` name the fix run that served it, and when that review is no longer the
spec's latest, because a re-dispatch superseded or replaced it while the step ran, the step is
`Nothing`. `ReviewRunning` and `GoOn` follow a write with nothing slow before it, name no
review and go on with the latest.

| # | Trigger | When | Step |
|---|---|---|---|
| A1 | `BuildEnded` | the spec is missing or not the loop's (a stop that names no spec is routed to no trigger) | `Nothing` |
| A2 | | the stop names a run this box holds, and that run is not the newest build, review or fix run of its spec | as `GoOn` |
| A3 | | exit code present and non-zero | `SayBuildFailed` |
| A4 | | the spec has a review | as `GoOn` |
| A4b | | the stop names a run this box holds, and that run's newest question is one no one who steers it has answered | `AwaitAnswer(build, question)` |
| A4c | | that question was answered and the run was not told every answer: `ResumeBuild(told)` when the spec is `resumableHere`, else `CannotResume(build)` | as said |
| A5 | | pipeline `Staged` | `StartReview(1)` |
| A6 | | pipeline `None` | `ParkForAPerson` |
| A7 | | pipeline `Unreadable` | `EscalateNew(1, pipelineUnreadable)` |
| W1 | `Freed` | this box did not execute the spec's newest loop run | `Nothing` |
| W2 | | the rows owe anything but a recorded wait | as `Answered`, untold: a deferred resume retried quietly, else `Nothing` |
| W3 | | otherwise | as `GoOn` |
| G0 | `GoOn` | the spec is not the loop's | `Nothing` |
| G1 | | due `Nothing` or `Stop` | `Nothing` |
| G2 | | due `Waiting`: its holder has not ended | `Nothing` |
| G4 | | due `Retry`, errored attempts of the iteration ≥ `MAX_ERRORED_RETRIES` | `Escalate(erroredOut)` |
| G5 | | due `Retry` (**P**) | `StartReview(same iteration)` |
| G6 | | due `Advance` (**P**) | `Resume` |
| G11 | | due `Fix` (**P**): a finding of the failed stage that its gate blocks has age ≥ `maxFindingAge` | `Escalate(stuckOn)` |
| G12 | | due `Fix` (**P**): iteration ≥ `maxIterations` | `Escalate(iterationsExhausted)` |
| G13 | | due `Fix` (**P**): no open finding | `StartReview(iteration + 1)` |
| G14 | | due `Fix` (**P**) | `LaunchFix(open findings)` |
| G6b | `ReviewRunning` | the spec has no review: a re-dispatch superseded it | `Nothing` |
| G6c | | (**P**) a stage has yet to pass, and the spec is no longer the loop's: someone took it while the step before ran | `Nothing` |
| G7 | | (**P**) the stage the review is in is human and not running | `AwaitAPerson` |
| G8 | | (**P**) the stage the review is in is human and running | `Nothing` |
| G9 | | (**P**) the stage the review is in is an agent stage and no reviewer resolves for it | `ErrorReview(stage, "no reviewer agent resolved; set pipeline.stages[].agent or agent.install in the definition")` |
| G9b | | (**P**) the stage the review is in is an agent stage | `LaunchReviewer` |
| G10 | | (**P**) every configured stage has a row and it is `passed` | `Pass` |
| R1 | `ReviewerEnded` | not awaited in `pending`, `running` | as `GoOn` |
| R1b | | its harness refused its login (`stop_source` `login`): the review is owed its reviewer (due `Advance`), held while that login is still its person's (`Rows.heldForLogin`) | `Nothing`; once replaced, what is due |
| R2 | | (**P**) no running agent stage was started while this run was live | as `GoOn` |
| R3 | | (**P**) `failure` present | `ReadVerdict` with the error `"reviewer " + failure` |
| R4 | | (**P**) otherwise | `ReadVerdict` |
| J0 | `StageJudged` | the review judged is no longer the spec's latest | `Nothing` |
| J1 | | `Passed` | rows G6c–G10 |
| J2 | | `GateFailed` | `FailGate` |
| J3 | | `Errored(why)` | `ErrorReview(stage, why)`, its stage already closed |
| F1 | `FixEnded` | not awaited in `failed`, or the review failed by error | as `GoOn` |
| F1b | | its harness refused its login: the review is owed its fix (due `Fix`), held while that login is still its person's | `Nothing`; once replaced, what is due |
| F2 | | `failure` present | `FailFix("fix agent " + failure)` |
| F2b | | the run's newest question is one no one who steers it has answered | `AwaitAnswer(fix, question)` |
| F2c | | that question was answered and the run was not told every answer: `ResumeFix(review)` (**P**) when the spec is `resumableHere`, else `CannotResume(fix)` | as said |
| F3 | | otherwise | `CommitFixLeftovers` |
| F4 | `FixCommitted(run)` | `run` no longer awaited in `failed`, whether or not anything was committed | `Nothing` |
| F5 | | (**P**) otherwise | `StartReview(iteration + 1)` |
| F6 | `FixNotCommitted(run, why)` | `run` no longer awaited in `failed` | `Nothing` |
| F7 | | otherwise | `FailFix("fix agent's work could not be committed: " + why)` |
| Q1 | `Answered` | the spec is not `resumableHere`, or this box did not execute its newest loop run | `Nothing` |
| Q2 | | that run is live, failed, exited non-zero or was stopped by an operator, or its newest question is not answered, or the run was told every answer | `Nothing` |
| Q3 | | that run is a build: the spec has no review | `ResumeBuild(told)`, told when the post is the newest answer |
| Q3 | | that run is a build: the spec has a review | `Nothing` |
| Q4 | | that run is a fix agent awaited in `failed`, its review not failed by error (**P**) | `ResumeFix(review)` |
| Q5 | | otherwise (a reviewer's stage is judged on what it said) | `Nothing` |
| L0 | `ReviewerNotStarted`, `FixNotStarted` | the review the launch was for is no longer the spec's latest | `Nothing` |
| L1 | `ReviewerNotStarted` | otherwise | `ErrorReview(stage, "reviewer could not start: " + why)` |
| L2 | `FixNotStarted` | otherwise | `FailFix("fix agent could not start: " + why)` |
| O1 | `OperatorStopped` | the run's row is not terminal | `Nothing` |
| O2 | | not awaited in `pending`, `running`, `failed` | `Nothing` |
| O3 | | otherwise | `Escalate(stoppedByAnOperator(lane))` |

"The stage the review is in" is the first configured stage whose row is missing or not
`passed`; its kind comes from the configuration, and a missing row counts as not running: a
review just written has no stage rows, and is in its first stage. The spec's move to `review`
is its own step, `Resume`, which is why a review that was just started, and a stage that just
passed, go on from their stages without a second move.

The controller routes one event this way:

1. it ignores an event that is not authoritative;
2. for `agent_session_stopped` only, and only for a run this box owns, it finishes the run's
   row before anything else, whatever its lane; the row read back after that write is the one
   judged. `agent_cancelled` skips this;
3. it maps the event to a trigger by the lane of the run's row, else of the stop's `run_role`.
   Room lanes, retired roles, a review or fix stop naming no run this box holds, an
   `agent_cancelled` naming none and a stop naming no spec map to no trigger. `BuildEnded` is
   for build, ad-hoc, and a role that is null or unknown and not retired. A run an operator's
   stop claimed maps to `OperatorStopped` whatever its lane;
4. it drives: read facts, decide, act, and repeat with the follow-up trigger until a step
   returns none. More than 8 steps for one event throws `IllegalStateException` naming the
   spec and the steps taken;
5. then, always, even when steps 2–4 threw, it raises `Freed` for every spec of the project in
   `review`, then `in_progress`, and drives each the same way. A failure here for one spec is
   logged, never published, never replaces the routed event's failure, and never costs the
   specs after it;
6. on a failure of steps 2–4, it publishes `review_pipeline_error`.

The sync trigger tells main of what a box wrote, at these places and no others:

| Place | When |
|---|---|
| routing, after finishing the stopped run's row | when it wrote |
| every spec move outside a review-end write | when it moved |
| `StartReview`, `EscalateNew` | after the review row is written |
| the first step that needs stage rows | after creating the missing rows |
| `Pass`, `Escalate`, `FailFix` | after the write, before the events |
| `AwaitAPerson` | last, after the event and the room line |
| a launch that was refused | after the wait is recorded |
| a launch whose run serves | after the wait is cleared |
| `ReadVerdict` | after the stage is closed, before the outcome is acted on |
| `ErrorReview` | after the review is failed, before the event |
| every room line posted outside a review-end write (`FailGate`'s verdict, a person's stage, a ruling set aside) | after it is posted; `FailGate`'s status write rides this one |
| `Resume` of a legacy `pending` review | with the spec's move, when it moved |

*`LoopDecisionTest.theLoopTakesTheStepItsTableNames` (one case a row of the decision table,
on facts built in memory), `LoopStepsTest` (each step leaves the rows in the state its name
says and tells main where the table above says:
`startReviewWritesTheIterationRunningAndMovesItsSpecToReview`,
`launchReviewerRefusedItsClaimRecordsTheWaitAndItsRoomLineAndStartsNoStage`,
`launchReviewerWhoseLaunchFailsAfterItsAgentStartedWaitsForThatAgentsStop`,
`passEndsTheReviewParksItsSpecAndSaysTheVerdictInOneWrite`,
`escalateEndsTheReviewClosesItsRunningStageAndMovesItsSpecInOneWrite` and one for every other
step), `LoopFactsReaderTest.findingsAreReadOnlyForAReviewAFixIsDueFor`,
`ReviewLoopRecoveryTest.aKilledFixAgentEscalatesItsReviewThoughAFindingOfItCannotBeRead`,
`ReviewLoopRecoveryTest.anUnheardFixStopIsReplayedThoughAFindingOfItsReviewCannotBeRead`,
`ReviewLoopRecoveryTest.aStopWhoseOwnLoopCannotBeDrivenStillWakesTheReviewItFreed`,
`ReviewLoopRecoveryTest.aStopThatFreesTheRepoTwoReviewsWaitForWakesTheSpecInReviewBeforeTheOneInProgress`,
`ReviewLoopRecoveryTest.theStoppedRunIsFinishedAndMainToldOfItOnlyWhenTheRouterWroteIt`,
`ReviewPipelineControllerTest.aLoopThatWouldTakeMoreStepsThanItsTableAllowsIsAFaultNamingTheStepsItTook`,
`ReviewLoopRecoveryTest.aSpecWhoseRowsCannotBeReadCostsTheWaitingReviewsOfItsProjectNothing`,
`LoopNarratorTest`.*

**Recovery without losing work.** The git branch is the durable record: every coding agent
(build and fix) commits before it stops, and neither a guardrail stop nor an escalation ever
discards it. So an FDE always recovers by returning to the branch. The loop recovers itself
from a daemon restart or a dead watcher (P6): the missed-stop sweep publishes the stop of
any loop run that ended with no watcher left to report it, and replays the newest loop stop
for a review that is owed something nothing is coming to give it, and the pipeline goes on
from the review's rows. Every such rescue is one-shot, keyed by what is owed: a spec in
`review` with no review at all, by the spec (the dropped kickoff); and, by the review, an
errored review (the retry); a reviewer or fix agent that ended with nothing coming
of it; a review `running` with no run serving it, no person to wait on and no wait recorded
(per stage); a failed gate with no fix agent and no wait recorded; and a recorded wait whose
holder has ended, per holder (C2). A wait is rescued only once the run it names is terminal
for longer than the launch grace, or gone: while that run lives its own stop is what wakes
the review, and a replay would only be refused. Nothing is sampled and nothing is retried:
a replay whose launch is refused again records the new holder, and that new wait is rescued
in its turn. A replay of a stop already said carries `replay: true` and is not narrated
again (C10). When a spec is stuck: a guardrail-killed or
failed dispatch leaves the work committed, so `sail spec dispatch --restart` resumes on the
branch; an escalated review parks in `review` with its findings (in the review store), each
reviewer's and fix agent's own run log, and every fix commit intact, so the FDE reads it with
`sail agent review <project>` plus `sail agent logs <project> --review` (or `--fix`), then
resolves with `sail spec update <id> --status done` (accept the work as-is) or `--status
pending` (send it back to be re-dispatched). Nothing is deleted along the way.

**Measures of a change.** What a spec's change took is computed on read, by one pure function
(`SpecMeasures.of` over the spec's `MeasureRows`), from rows a box already holds and nothing else:
the spec's own record (`SpecStore.recorded`: its times and the sums this box kept of its finished
runs), its reviews and their findings, its runs as `GET /v1/runs?spec=` lists them, the minutes
this box saw people give its conversation, and its project's `agent.budget`. Each kind is one
read for every spec measured, so a listing costs the same statements for one spec as for a
hundred.

- **What a run cost.** Each harness answers `Harness.usage(agentLog, transcript)` from its own
  report: Claude Code from the last `result` line of the run's stream-json log that reports
  anything (tokens summed over `modelUsage`, so subagents count; dollars from `total_cost_usd`;
  the model that cost most), Codex from its rollout transcript's last `token_count` and
  `turn_context` model (no dollars; its cached input taken out of its input). `RunReportReader`
  reads, in the run's container and in one command waiting at most 10 s, for each of its markers the
  last 16 lines of the one file the harness reports in that hold it (`tac | grep -m 16 -a -F` per
  marker, so Codex's many `token_count` lines never crowd out its one `turn_context` a turn), and
  the finish writes the usage, the reported model and the effort passed in the
  update that makes the row terminal: the tracker, the pipeline, the foreground launcher and the
  reconciler finish that way. An operator's stop never waits on a container: it leaves the
  report unread. A harness session's report is its running total, so a run records its share:
  the report less what the session's other runs were given, kept per session in the box-local
  `session_usage` row (the highest total the session reported and what its runs were given),
  written in the finish's transaction, never touched by retention and erased with the spec or
  room it is of. A resumed run's session is stamped at launch from the session it resumes. A
  report below the session's highest in any figure (an earlier run finishing late, a harness
  that started counting over) tells no share: the run is `usage_source = unattributable`, adds
  nothing, and its spec's tokens and dollars are a lower bound. A live member sets each turn's
  share on its run, and its finish keeps the last in the one write that ends it. A report that
  says nothing, or a report file that is not there, is `usage_source = none` with every count
  null. What the container answered is final, so it is recorded once: a file holding no marked
  line, however long, is `none`, and so is a last report line that does not parse, said once on
  stderr (a character JSON takes raw in a string and YAML refuses, a C1 control, U+FFFE or
  U+FFFF, is read as its escape, so it parses). Only a container that did not answer (stopped,
  missing or silent past 10 s) leaves the usage unrecorded: retention keeps that run's directory,
  and each reconciler sweep of the box that ran it reads it again until it is answered. Usage
  syncs with the run, its executing box's fact.
- **Times.** Ready is the spec's first move into `pending`, written once; awaiting merge its
  latest move into `awaiting_merge`, kept as it moves on to `done` and `archived`; done its
  latest move into `done`, kept as it is archived and cleared on any other move. The status
  triggers stamp each from the moving revision's `updated_at`; the snapshot carries them
  (`_ready_at`, `_awaiting_merge_at`, `_done_at`, metadata outside the comparison, tied to
  `status` like `_status_since`), and every box that applies the revision writes them verbatim,
  so every box holds the author's times. Verified is when the current attempt's latest review
  completed, if it passed.
- **Counts and cost.** Rework is reviews that reached a verdict, reviews that errored (served
  apart as `review_errors`), build runs (a resumed build is one more), fix runs and findings
  carried forward. Runs, their usage and their dollars are kept on the spec: box-local columns of
  `specs` that SQLite triggers on `runs` fold as a run's row becomes finished on this box, and
  take back as it stops being finished; erasing a row folds nothing out. A spec that arrives
  after its runs starts from the finished ones held. Builds and fixes still running are added as
  rework under way. Every box in scope holds the same run rows, so every box keeps the same sums,
  with nothing to merge. A box that may lack a run cannot vouch it counted every run, and there
  the run figures are a lower bound (`at_least`): one that first held the spec after main erased
  a run of its project made after the spec was, and one that adopted main's erasure of a run it
  never saw finish (`uncounted_runs`: that run's spec when the box held its row, every spec of
  its project made before it when not). Tokens and dollars are exact only when every run counted
  reported them: a lower bound when some did not or a run was unattributable, and `unknown`
  (`runs_not_reported`) when none did. A run main's retention erased before its node read the
  report late is counted on main as it last held it, unread, so main may serve `unknown` or a
  lower bound where the node serves an exact number: two answers that never disagree as exact
  numbers. A review or run the reader may not see leaves every
  number of its kind `hidden_rows`. Over budget is true once what was reported passes a limit the project sets,
  false only when every run reported the figure that limit is of; display only.
- **Human minutes.** `attention(person, conversation, minute, channel)` is box-local and never
  synced: a person's accepted input in a room-bound terminal (`terminal_input`, told by the pty
  host once a minute per connection), a post (`post`), a review decision or a status move
  (`review_act`), and a client's focus heartbeat (`focus`, `POST /v1/attention`). Only a person on
  a person's own lane is counted (`Access.attendee`: the host CLI or an HTTP credential), never
  the credential in a container or a run's principal. Human minutes are the distinct (person,
  minute) pairs in the spec's own conversation (its id: activity in a room the spec was born in
  that other specs share is not its), by channel and in all, with the count of people and the
  box named; always a lower bound, since reading leaves no row and another box's minutes are not
  here. "No recorded human code act" is a done spec no person decided a human stage of, in any
  attempt, and no person typed in a terminal bound to its own conversation: an upper bound.
- **Where it is read.** `GET /v1/specs/{spec}/measures` serves the record. `GET
  /v1/specs/{spec}?measures=true` carries it as `measures`, with no ETag; `sail spec show` and its
  `--json` ask for it, and no other read of a spec pays for it. Reading measures is the permission
  table's Read measures: a person's as reading the spec; an agent's for its own work alone, in its
  work's project; and none for the credential in a container, which is answered the detail as
  without asking. `GET /v1/specs:measures`, behind `sail spec list --status done --measures
  [--done-since] [--done-until]`, lists it per spec with the nearest-rank median and p90 of every
  number over the values known exactly, counting what each left out as unknown, as a lower bound
  or as an error. Human minutes are summarized as this box counted them: one spec's are served
  as a lower bound, since another box may hold minutes this one never saw, and the listing's
  median is over this box's counts, with the box named.

| | Invariant | Proven by |
|---|---|---|
| M1 | A finished run records its usage once, from its harness's own report, in the update that finishes it or, when it could not be read then, in the sweep that reads it; a harness that reported nothing, or whose last report does not parse, records `none` with null counts, never zeros nor an earlier running total; a report its container did not answer is never `none`. | `HarnessUsageTest` (a recorded stream-json log and a Codex rollout, golden; their marked lines alone; a last line cut mid-write; a raw C1 control), `YamlUtilTest` (a raw C1 control, U+FFFE and U+FFFF read as JSON), `RunReportReaderTest` (a container stopped, missing or silent; a missing file; a long log with no result line, in one command; a last line that does not parse, said once), `HarnessContractTest`, `RunUsageStoreTest`, `ReviewLanesTest` (Claude Code, Codex and an empty log through the production finish), `LiveMemberTest` (three turns), `MissedStopReconcilerTest` (the sweep's read), `StopOperationsTest` (a stop reads nothing) |
| M2 | A run's usage is its executing box's fact: it syncs with the run and no other box writes it. | `SpecMeasuresSyncTest` (main holds the node's usage after one round), `BoxRunsSyncTest`, `JournalDecidesEveryWriteTest` |
| M3 | Retention never removes the directory of a finished run whose usage was not read, and the read is tried again until its container answers; what it answers is recorded once and never asked for again. | `ReviewLanesTest` (past the newest twenty), `MissedStopReconcilerTest` (a long log with no result line, a cut last result and a raw C1 control each recorded in one sweep through the box's own reader; a silent container asked again) |
| M4 | Ready, awaiting merge and done are the moves' own times, the same on every box. | `SchemaManagerTest` (the triggers), `SpecMeasuresSyncTest` (made ready, restarted, reopened, done on a node, read on both boxes) |
| M5 | An attention minute comes only from a fact the server observed, for a person on a person's own lane, once per tuple. | `AttentionStoreTest`, `AttentionTest`, `PtySessionHostTest` (once a minute, room-bound only) |
| M6 | A heartbeat speaks only for its caller, in the server's minute, about a conversation it may read; one it may not read answers as a missing one. | `AttentionTest`, `ScopedReadsTest`, `RouteGateSweepTest`, `AccessDoorsBaselineTest` (`infra-doors`) |
| M7 | Nothing about a person is stored beyond (person, conversation, minute, channel). | `AttentionStoreTest` (the table's columns), `PtySessionHostTest` (the host tells a name and a session, nothing typed) |
| M8 | A measure is computed only from recorded rows: a number missing an input is `unknown`, with its reason; nothing is estimated or zero-filled; a row the reader may not see is never counted as none; a figure a box cannot vouch for (runs it may lack, runs that did not report it, a run whose share could not be told, human minutes) is a lower bound, and no two boxes serve two different exact numbers. | `SpecMeasuresTest` (a figure some runs or none reported, in the detail and the listing), `SpecMeasuresSyncTest` (a node that joins after an erasure; a run made and erased between a node's rounds, held or not), `SpecMeasuresRouteTest` |
| M9 | No fact is counted twice: a run is folded once as it finishes; a run records its share of its harness session's running total, the report less what the session's other runs were given, kept where retention never reaches, whatever order its runs finish in; a report whose share cannot be told adds nothing; a minute seen two ways once. | `SchemaManagerTest`, `RunUsageStoreTest` (an erased earlier run, a later run finishing first, a resumed row whose hook never named its session, a harness restarting at zero), `HarnessUsageTest`, `SpecMeasuresTest` |
| M10 | One computation: the route, the spec's detail and both CLI verbs serve the one record. | `SpecMeasuresRouteTest`, `SpecMeasuresCommandTest` (the section and the listing pinned whole; each `--json` is the record) |
| M11 | A negative interval is an error naming both instants, never clamped; a listing leaves it out of the median and counts it. | `SpecMeasuresTest` |
| M12 | Served measures name no individual. | `SpecMeasuresTest` |
| M13 | Reading is reading: a measure read writes no row but the door's stamp of the credential's last use, and a spec the caller may not read is one that is not there; reading measures is the table's Read measures, an agent's own work alone. | `SpecMeasuresRouteTest`, `ScopedReadsTest`, `RouteGateSweepTest`, `AccessDoorsBaselineTest` (`infra-doors`), `OwnWorkSocketTest`, `AccessTest`, `PolicyTableTest`, `DoorParityTest` |
| M14 | Erasing a run by retention changes no measure of its spec. | `SchemaManagerTest`, `SpecMeasuresRouteTest`, `SpecMeasuresSyncTest` (three of five runs erased on main, read on both boxes) |
| M15 | An asked effort is never silently dropped: a harness takes it (`--effort` for Claude Code, `model_reasoning_effort` for Codex) or it is refused naming the harness, as `invalid_request`, before any run is reserved: at the spec door when the agent or the effort changes, at the dispatch door, at a room wake and at the launch. | `HarnessUsageTest`, `HarnessGoldenTest`, `AgentSessionTest`, `GlobalSpecOperationsTest` (a stored refused effort still moves and is retitled), `BuildDispatchCoverageTest`, `RoomWakeLaunchTest` |

**Events:** an in-process `EventBus` (lock-light, with bounded per-subscriber queues that
are lossy by design so publishers never block) fans out to the SSE stream and to startup
reactors: audit persistence, the webhook reactor, and the spec lifecycle reactor, which
advances a spec from `in_progress` to `review` when its agent session ends. A
`board_updated` event after a sync that changed the board surfaces an updates-available
banner in the CLI and in GUI clients.

**What a client may publish.** The bus's subscribers act on every event as this box's
machinery (`SYSTEM`), which the write rules let through, so the doors are where an event is
held to what its sender may drive (A3). `POST /v1/events` and the in-container socket hand
every event to one `EventDoor`, which asks one rule in sail-core, `EventAuthority`, as the
bound actor. The rule is deny by default: a type it does not list is the server's own,
emitted after the write it describes (`spec_status_changed`, the engagement and snapshot
restore/delete types, presence, log chunks, pty facts, `agent_session_completed`,
`guardrail_triggered`, `review_pipeline_error`, `spec_stranded`, the sync health pair), and
is refused from every client, an admin included.

Two kinds of sender speak about work. This box's FDE, whom the host token acts as, reports
what this box did and observed: the host CLI and the watcher. Anyone else only *retells*
what another box did, marking the event `source: sync`: that is main's sync server relaying a
node's transitions, and it speaks as the FDE who pushed them, whose session the gateway hands
it. A retold event starts no review, sends no webhook and finishes no run here. So a member is
never taken at their word for what this box observed, and a run another box pushed is never a
key to the spec it names: its pusher wrote that row, and only the spec's own owner speaks for
the spec. Each listed type names the one action its sender must be allowed on what it is about
(`EventAuthority.publishable`, decided by `Access`; the Access section above), and the rule keeps
whether its sender speaks for this box, whether it retells, and whether this box executed the run:

| Action | Types | Published by |
|---|---|---|
| Operate a run | `agent_session_stopped`, `agent_cancelled`, `agent_failed` | the watcher (`agent_session_stopped`); the host CLI's stop (`agent_cancelled`); main's sync bridge, retelling what a node's synced transition tells (`SyncTransitionEvents`) |
| Dispatch | `spec_dispatched`, `spec_restarted` | the host CLI's dispatch; main's sync bridge |
| Approve | `review_iteration_started`, `review_stage_started`, `review_stage_passed`, `review_stage_failed`, `review_completed`, `review_errored`, `review_escalated` | main's sync bridge |
| Narrate | `agent_session_started`, `agent_stop_nudged`, `agent_tool_started`, `agent_tool_finished` | the in-container hooks over the socket; the host CLI's dispatch and `sail run` (`agent_session_started`) |
| Post | `spec_message_posted` | a node's sync, for each message it pulled |
| Operate the box | `board_updated` | a node's sync, for a round that changed the board |

Those the machinery acts on are taken first-hand only from whoever speaks for this box (its FDE,
or an admin), and retold only by one who may take the action on the work, about a run this box
did not execute. A run's narration is a person's only on the box that executed it; a run's own
principal narrates its own run alone, and publishes nothing else that is taken at its word. An
announcement is retold by any voice that acts for an FDE, about a conversation.

The host token acts as the box's FDE: an admin on main or a standalone box, the synced
roster role on a node. The socket's event route takes a run credential only; the box
credential has no run to speak for. A member's own session on main's gateway is not the
box's FDE, so lifecycle events from a `sail` command run through it are refused and the
missed-stop reconciler finishes its run.

Holding a relayed run to the owner of the spec it works, never to the FDE who pushed it,
has one cost: a spec an admin reassigns while another FDE's box is still running it loses
that run's relayed stop on main. The run finishes on its own box and main takes its stop as
that box's; nothing of it is announced there, and since that box's move of the spec to
review is denied on the sync lane, the spec stays `in_progress` on both boxes until an admin
moves it. A run itself proves at its birth that its box's FDE owned the spec it names (the
run rule, below), so no run main holds was ever started against a spec its pusher did not
own, and the next run that box starts on the reassigned spec is denied on its push, where
the node sees it.

What each type drives, which is why its sender is checked: `SpecLifecycleReactor` moves a spec
to `review` on `agent_session_stopped`; `ReviewPipelineController` starts a review on one this
box observed; `RunTracker` finishes the run it names, revoking its credential and releasing
its repos, on `agent_session_stopped` and `agent_session_completed`; `RoomWakeReactor`
prompts a room's live member or launches a wake on `spec_message_posted`, ends the live member
of a room whose seat changed on `spec_engaged` and `spec_disengaged`, and runs the room commit
guard on a room run's stop;
`RunActivityStamper` and the watcher's stall timer read the tool and log-chunk types as
progress; `SlackReactor` and `WebhookReactor` notify on the dispatch, stop, failure, nudge,
snapshot, guardrail, sync-health and review types; and the audit persisters record every
event, where `MissedStopReconciler` reads `agent_session_stopped`, `agent_failed`,
`review_stage_started`, `review_stage_failed`, `review_errored` and `review_escalated` as
evidence that a stop was observed and acted on.

The door then stamps what the server knows, so nothing a subscriber acts on or the log records
rests on the sender's word. A run this box holds decides its event's conversation, so a sender
cannot pair a run with another spec; a sender may leave the conversation out, as the hooks of
a run that works only a room do. The spec or room, worked by the run or named directly, decides
the project. `ts` is the server's clock. `publisher` (handle, role, lane) is the authenticated
actor, stored with the event (`events.publisher`) and served on every read; an event the
server emitted itself carries none, and `agent` is a label, never proof of who published. A
`spec_message_posted` announcement names a message and nothing else: sync writes messages
straight to the database and announces each, and the door decides it on the conversation that
message is in, never on a run named beside it, and rebuilds the event whole from the stored row, as the messages route emits it
for a local post, refusing a message this box does not hold. A refusal is a 403 through
`Refusals`, naming the event type and what the sender may not drive.

### The change feed

A client keeps a copy of the rows it shows and stays current without reading them all again:
it reads a list, which answers a `Seq` header, then asks `GET /v1/changes?since=<position>` (or
holds `GET /v1/events/stream` open with `Last-Event-ID: <position>`) for every row that changed
after. A position is one opaque string, `<catalog>.<seq>.<fingerprint>` (`FeedPositions`): the
database's catalog id, a `change_log.seq`, and the first 6 bytes of a SHA-256 of the type, id
and rev of the entry at that seq, as the log holds it or compaction kept it (`0` where none ever
stood). The `Seq` header, `since`, `next`, the SSE `id:`, `Last-Event-ID` and `after` all carry
one; a change's own `seq` in its envelope stays an integer. A revision's rev is
`<counter>-<content hash>`: a reader who held a row's content can test a guess at a later
revision of it, never enumerate one.

One seam, `ChangeFeed`, serves both. A page reads the heads after the position from
`ChangeLog.changesAfter`, each type's range (and, for a scoped reader, each of its projects'
ranges of it) in seq order through an index and cut at the limit, then each fed type's rows in
one read, in one read snapshot. It serves a reader a row it may read now, or `gone` or `erased`,
without content, for a head filed where it may read now; nothing else, and a change to one row
never re-sends another. A fed row is shaped by its type's list record less the fields that list
derives from other rows (`RoomsListResponse.DERIVED`, `GlobalSpecsListResponse.DERIVED`), which
a client derives from the rows it holds (SailKit's `HeldRows`):

| Field | Derived from |
|---|---|
| room `spec_ids` | the spec rows whose `room_id` is the room |
| room `last_activity_at` | the newest message held of the room |
| room `needs_reply`, `question_message_id` | the room's latest question an agent asked, of the messages held, that no person spoke after |
| spec `wake`, `engagement` | its room row's `wake` and first member |
| spec `needs_reply`, `question_message_id` | its room's open question |
| spec `last_activity_at` | the later of its `updated_at` and the newest message held of the conversation named as the spec is |

A spec whose room its reader may not read is listed with none of the room's fields, as the client,
holding no such room, derives none. Deriving without the box's roster has known limits, where a
client's copy disagrees with the list: the server counts a question answered only by a voice that
steers its room, and a client any person's message, so a reply from someone who does not steer
the room clears the client's `needs_reply` while the list shows it; a client that rebuilt from the
lists holds only the newest page of a room's messages, so a question older than that page, with no
person's message since, is open on the list and not on the client; and a reader that hears only a
room's steering voices is listed with the time of the room's newest message of any voice, which it
is never sent.

A client follows the feed only from the position of the reads it holds, and applies changes in
the order told. A stream reads one page per turn of its loop, as the caller is now: it asks the
door that opened it before a page is read and again before it is written, so a caller refused
since is ended with none of it. It reads on from its own cursor without checking that cursor's
entry again. It reads when this process commits an append to the change log (`ChangeLog.watch`)
or when another process announces one through `POST /v1/changes:wake`, a burst of either waking
it once; never on a timer and on no other event. The wake carries nothing, is delivered to no
client, and any caller who authenticates may send it (gate `WAKES`). A command other than the
server binds a `CommitAnnouncer` to every database it opens (`Sqlite.ANNOUNCING`, bound by
`Main`; the server binds none), which sends the wake after each commit that appended. Bus events
carry no `id:`, so they never move a cursor.

A change of what a reader may read raises a **floor** (`FeedFloors`): an entry of the change
log's own type `feed`, filed under no project, that no sync pages and every other reader of the
log passes over by naming its types (`FeedFloorTest` sweeps the sources for it). Raising one
moves it to a new entry with a fresh random rev, so a position standing on it says nothing of
whose floor rose, and keeps the entry it replaces as a compacted one, so a position standing on
that still checks. The box's floor rises when history is rewritten with no newer entry
(`ChangeLog.purge`, `forget`, on a node); an FDE's when what it reads changes
(`FdeStore.restrict`, `unrestrict`, `grant`, `revoke`, its removal, an erased project's grants
taken back); a project's when a spec, room or run moves into or out of it (both projects), when
main refiles a head on a node (`fileUnder`), and when a message filed apart from its
conversation is deleted or erased: every message said in a room before the room moved stays filed
under the project it left, as does a later reply in one of its threads, so retention or a prune of
a moved room's old history resyncs every scoped reader of the project it left, though none of
them can read any of it, rather than tell them the end of a message that was never theirs. A reader of every project answers to no
project floor. A position that does not parse, names another database, lies past the newest
seq, stands where no entry now stands as it was handed out (a copy restored from an older backup
and grown again; an entry erased since), or below its reader's floor is `409 resync_required` on
the feed and one `event: resync` with an `id:` on the stream, each naming the newest position;
a stream told so after it started is then ended. An older binary run against the database raises
no floor while it runs.

| | Invariant | Proven by |
|---|---|---|
| F1 | A position is opaque and names the database, the `change_log.seq` and the entry standing there: durable across restarts, strictly increasing, assigned where the revision is written, with no second counter. One from another database, from a copy restored from an older backup, standing on an entry no longer there, or a bare number is `resync`, never served. | `ChangeFeedTest` (a restart; a reinstall; a restore, before and after the entry at the seq is erased; the same row at the same seq with another revision; an old client's bare id), `FeedFloorTest` |
| F2 | For any reader and position, replay then live delivery is every readable change after it, each once a page, in order, including a change committed during the replay; a page's `next` passes what it read and told nothing of; a stream's cursor survives the erasure of its entry. | `ChangeFeedTest` (a change committed between two replay pages; a row changed three times; 5,000 changes paged; a skipped tail; an erased cursor) |
| F3 | A change is told only to a reader of its row, by its own read route's rule; a scoped reader's feed and stream are the same changes with and without another project's activity, positions aside; no position names a floor that rose. One erasure is seen by readers who could read nothing of it: the deletion or erasure of a message filed apart from its conversation, which is every pre-move message of a moved room, resyncs the scoped readers of the project it is filed under. | `ChangeFeedTest` (a scoped viewer; a reply in a moved room's old thread; a run's credential; the floor fingerprints), `ScopedReadsTest`, `OneDecisionSweepTest` |
| F4 | A change of what a reader may read raises a floor for the readers it can affect, who are answered `resync` and whose open streams end; a caller refused before a page is written is sent none of it. | `ChangeFeedTest` (a revoked member; a disabled one; a disable, a deleted session and a revoke landing between the door and the page), `FeedFloorTest` |
| F5 | An erased row is told as `erased` with its id and type, never its content, to a reader of where it is filed; a reader that hears only a room's steering voices is never told the erasure of a message, so it keeps one it was told. | `ChangeFeedTest` (a pruned spec; erased messages and a steering-only reader), `FeedFloorTest` |
| F6 | A page holds at most 500 heads (100 by default), reads each range through an index in seq order, and costs the same statements however many it holds; each page is its own read, so a replay never holds a write, and a stream reads one page a turn. | `ChangeFeedTest` (statements; twenty streams over 60,000 hidden messages; a 200,000-change replay), `FeedFloorTest` (query plans at 200,000 heads) |
| F7 | `/v1/changes` and the stream's row events are one read through `ChangeFeed`; a fed row carries what its own journal entry holds, shaped by its list record less the fields derived from other rows, and a change to one row never re-sends another; a client deriving those fields from what it holds agrees with the lists. | `ChangeFeedTest` (scenario 7 on the derived view; a room's wake change), `ClientGoldensTest` (`changes.json`, `board-*.json`), SailKit `ChangeFeedTests` |
| F8 | A client that names no position is served as before, but for the `Seq` header and the ids row changes carry; bus events, turn deltas, pty facts and a room's turn state carry no id, and no client is sent a wake. An idle stream reads nothing, and only commits and wakes make a stream read. | `ChangeFeedTest` (no position; deltas on a resumed stream; an idle stream; a member's wake; wakes in a burst and door events), `SseHandlerTest`, `ClientGoldensTest` (`stream.sse`) |

## Access

One rule, `Access.decide(actor, action, resource)` (`ai.singlr.sail.access`), answers whether a
principal may take an action on a resource, and words every refusal it gives. Its answer is
allowed, not found (the resource is outside the principal's scope, so the door answers as for an
id it does not hold and a list leaves the row out), or refused with a kind, a message and a fix.
It reads nothing but its three arguments and the permission table, so a list decides each row from
the row in hand. It is reached in this order, so one principal hears the same reason at every door:

1. Sail itself, main's decisions as a node adopts them and this box's machinery, is allowed.
2. Audience: a resource filed under a project outside the principal's scope is not found. A box and
   the org's people are filed under none. A project or one of its workspaces reached as a member of
   the channel whose Environment it is (`Resources.throughChannel`, a fact its door selects in the
   same read) is in the member's audience whatever their scope (V5 rule 5, "membership is the
   grant"): a channel's Environment read, its thread's computer start, and the doors of a
   thread's own computer for its owner (`ChannelComputers`: the instance's thread label names the
   thread, the store says it is the person's, of a channel they are still a member of, whose
   Environment the project is) build one; no other door widens.
3. Role: the role's cell says no: refused, read-only or admin-only; unless the agent's lane grants
   the action as its own, which decides it alone whatever the role, so a room agent, read-only by
   construction, posts in its room and narrates its run.
4. Lane: the lane of an agent or of the in-container credential says no: refused, naming the
   lane; or an agent's lane narrows the action to its own work, and the resource is not: refused,
   naming the work.
5. Ownership: the role's cell says owner and the principal is neither an admin nor acting for an
   owner, or it says owner alone and the principal acts for no owner, an admin no more than anyone
   (Use a workspace: a thread's computer is its owner's, MODEL.md threads rules 1 and 5), or it
   starts work in the room a spec was born in (creates or claims the spec there)
   without acting for that room's owners: refused, naming the owners.
6. Otherwise allowed.

A write is answered in one order (`WriteAuthority`): what lies outside the actor's audience is
not found, which the scope rule says before any type rule is asked, from the project the journal
files the row under, the one audience a write has; what this box does not hold, a project or a
conversation, is not there; then `Access` decides the actions the revision takes, every step
after the audience (`Access.withinAudience`, which only `WriteAuthority.refused` asks); last come
the rule's own facts. A deletion of an id this box holds no head of is decided as the rule decides
a birth, as on main. A door's placement comes after `Access` too. The table is
`Policy`, and this copy of it is generated (`PolicyTableTest`):

| Action | Covers | Viewer | Member | Admin | Work agent | Read-only room agent | In-container credential |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Read | specs, rooms, messages, runs, files, projects | yes | yes | yes | yes | yes | yes |
| Read a definition | a project's definition | no | yes | yes | own work | no | yes |
| Read measures | a spec's times, rework and cost | yes | yes | yes | own work | its own | no |
| Post | a message in a conversation | no | yes | yes | own work | its own | yes |
| Create | a spec, a room, a project | no | yes | yes | own work | no | yes |
| Change | edit, delete or restore a spec or room; settle a parked conflict | no | owner | yes | own work | no | yes |
| Claim | take an unassigned spec; one born in a room also needs that room's owners | no | yes | yes | no | no | yes |
| Assign | give or move a spec to someone | no | no | yes | no | no | no |
| Approve | move a spec's status (promote, done, archive, cancel) or create it ready; approve or dismiss findings | no | owner | yes | no | no | no |
| Dispatch | dispatch or resume a spec; seat or remove a room agent | no | owner | yes | no | no | no |
| Operate a run | stop it; attach to it; read its log | no | owner | yes | no | no | no |
| Narrate | a run's reports about itself: events, session, inbox acks | no | owner | yes | its own | its own | no |
| Enter a workspace | create, start, stop or delete a workspace; ask what starts in one, where a chat or an agent starts only as its own person (on a node, never one labelled for a person the node does not hold by id: N1) | no | owner | yes | no | no | no |
| Use a workspace | open or attach to a terminal in a workspace; read or change its files (on a node, never one labelled for a person the node does not hold by id: N1) | no | owner alone | owner alone | no | no | no |
| Build a template | build or rebuild a project's template, which its workspaces are created from | no | no | yes | no | no | no |
| Share | add, change or remove project files and skills | no | yes | yes | no | no | no |
| Serve | start and stop the project's processes | no | yes | yes | own work | no | yes |
| Restore | restore or delete a snapshot | no | yes | yes | no | no | no |
| Configure | change a project's definition | no | yes | yes | no | no | no |
| Prune | erase a spec everywhere, once archived, cancelled or deleted | no | owner | yes | no | no | no |
| Purge | erase a project everywhere; a retention sweep | no | no | yes | no | no | no |
| Keep logins | store, replace, choose the default of, list or remove your own harness logins and git tokens | yes | yes | yes | no | no | no |
| Keep passkeys | list or remove your own passkeys | yes | yes | yes | no | no | no |
| Keep preferences | read or set your own preferences | yes | yes | yes | no | no | no |
| Manage people | add, change role, grant, remove, pair, mint tokens | no | no | yes | no | no | no |
| Operate the box | sync now; read sync health and bus stats; point the box at another main | owner | owner | yes | no | no | no |

`GET /v1/whoami` shows a principal its role, its lane and its `capabilities` (`Whoami`): `read`,
`write` and `admin` from its role's column, and `build` when its role and lane may build a
template, `Access.atAll` of the action the template's build route decides, so a client offers a
build, or a create that ends in one, only to whom the route lets build
(`AccessTest.whoamiSaysBuildExactlyWhenTheTemplateBuildIsAllowed`), and the control plane's
`version`, which a release of the Mac app follows.

A person reads the column of their role on every lane they come in by, a push over sync included.
An agent reads its role's column too (its person's, capped by the lane), and its lane's column
narrows it: a lane cell is yes (it narrows nothing), no, own work (the agent's own work alone, as
its role allows, asked after the role and before the owner), or its own (the lane's own grant on
its own work whatever the role: a run narrating itself, a room agent posting in its room); whose
the work is, is the role column's to say. An agent's work (`Actor.Work`, which only `RoleRule`
builds from the run) is its spec, in that spec's room, for a build, review, fix or a room member
of a spec's room; its room for a spec-less room member; its whole project for an ad-hoc run; and
every spec it made, read from the journal's first revision of the spec (`ChangeLog.bornBy`) with
that spec's own room, all within its work's project. It files a spec only under its project,
born in no room or its own, moves none out of it (a revision that moves a spec's or a room's
project is a Change where it lands as well as where it was), posts in the room of none a person
moved out of it (the room stays filed where it was, so the post is decided where the spec is as
well), and creates no room but a spec's own. A read-only room agent reads its room's project
alone, which `RoleRule` narrows its scope to, so the table's Read stays yes. A run credential readable by
another run of the same person gains only that run's agent column, which is accepted until runs
are isolated. A cell holds today's answer where the
agreed design changes it, and `Policy` names the spec that does. The box credential presented in
a project container on a node is its person, narrowed by its own column (`Actor.Lane.CONTAINER`, the
`In-container credential` column): whatever runs in the container can read it, so it carries no
human gate (assigning, approving, sharing skills, operating the box), whoever presents it, and the
role column still says whose the work is; its refusals name the door outside the container that
takes the action (the host CLI, or Mast). Only a node, one person's box, holds one: the file
rides the socket's mount, which every container on the box reads, and main hosts every person's
workspaces, so main and a standalone box hold none, retire one they held, and refuse one at the
socket (`BoxCredentialFile.reconcile`, `SailOperations.boxActorForCredential`). A session in a
workspace on main that sail did not launch presents no credential: its person acts through the
Sail app, and a run sail launches there presents its own. A question asked before there is one resource, a prune by policy or of a whole
project, a conflict's resolution, or again once an erased spec has nothing left to own, is the
role and lane alone (`Access.atAll`), answered as a refusal or none, never not found; a lane's
grant on its own work alone is refused there, since no work is in hand.

**Outside the table**, because they are not permissions:

- A spec runs only on its assignee's box, and a room's agents only on its owner's box: placement
  (`DispatchPolicy`, `LaunchAdmission`), asked after `Access`.
- Opening a terminal in a project's own container needs the project on your own box: its person
  operates this box (Operate the box on it, the question attaching asks of a session's opener's
  box: the box's own person, or an admin) and holds the project, whatever their role
  (`HostLanes.Pty.admitBox`, then `admitProject`, through `ProjectGate.readable`), asked in one
  place (`PtySessionHost.openRefusal`) at the unix socket and for a ticket alike. A viewer on their
  own box opens one too.
- Opening one in a workspace (`workspace` on the create, the ticket and `POST
  /v1/terminal/tickets`; blank or `main` is the project's container) is using it, a permission:
  the project's audience, then Use a workspace on its owner (`HostLanes.Pty.admitWorkspace`), its
  owner alone, never operating the box, so a member opens one in their own workspace on another person's
  runner. Its own instance is found by name and keys, started when stopped and given its owner's
  credentials (`Workspaces.startExisting`, the attach's door), and the session runs there (R15).
  A ticket opens only the project and workspace it was issued for (R16). A personal runner's host
  has no workspaces and refuses one.
- Reading a workspace's files (a `files` ticket) is using it, the same decision
  (`HostLanes.Pty.admitFiles` asks the one `decide` an open asks, N1 on a node included, in its
  own words): Use a workspace, its owner alone, so no admin reads the files under another
  person's workspace home, their harness login and git token included, as no admin has a shell
  there. The decision is asked again at every sweep of the host, for each files connection's workspace
  as it is labelled then, as well as for its credential, so a re-own, a disown or a relabel ends
  a connection its person may no longer enter (F8). Each live session in a template (`-tmpl`) is
  asked of the template's door again the same way, by whom it was started for
  (`PtySessionHost.recheckTemplates`): its person removed from the channel, deactivated, no longer
  an admin, or the edit taken over, the session ends in the door's words (V5 rule 27).
- Admins are never scoped.

**Whose a resource is.** `Resources` builds each resource from the row in hand, with the project
it is filed under and its owners, each owner rule once:

- A spec is its assignee's, or its creator's while it is unassigned (`Ownership.ownerOf`). A spec
  born in another room also names that room: its conversation's owners for a create or a claim,
  which give a voice there. Seating an agent for it writes that room's roster, which the journal
  decides as a change of the room (`MembershipService` asks it before anything starts).
- A room's settings (roster, wake, title, assignee) are its owner's (`RoomStore.ownerOf`): a
  spec's identity room its spec's owner's, as this box last knew the spec, live or deleted; any
  other room its own row's. Its conversation is every owner of the work in it (`RoomStore.owners`):
  the room's owner and the owner of every spec born in it.
- A message is decided as a post in its conversation; a review is filed under its own first
  write's project and owned by its spec's owner.
- A run is the FDE it acts for and its spec's owner (as the reader sees that spec at the doors,
  and unfiltered on the journal and in the event rule), or for a
  spec-less run the box that ran it (`Resources.run`), so a run's own FDE keeps it after its spec
  is reassigned. A run being born answers to whoever's box runs the work it names: its spec's
  assignee, a spec-less room's owner, or else the FDE it acts for (`Resources.launched`).
- A project is its creator's (`projects.created_by`); a box is its FDE's; the org's people are
  no one's, so an admin's alone.

**Type rules name actions.** Each synced type's `WriteAuthority`, declared by its store
(`SyncedStore.authority`), names the actions a revision takes, every one of which `Access` must
allow (`WriteAuthority.refused`, the one seam from a decision to a write's refusal). What this box
does not hold is answered before that, and the rule's own facts after it:

| Rule | Actions | Its own facts |
| --- | --- | --- |
| `SpecAuthority` | a birth is Create, plus Claim or Assign for one born in another room naming an assignee; an edit, tombstone or restore is Change; moving a live spec's assignee is Claim (an unassigned spec, for the FDE the actor acts as) or Assign; a move of its status, and a birth in any status but draft, then Approve, of the role and lane alone (`Access.atAll`), since whose the spec is the other actions asked | not held: a project this box holds, a conversation it holds to be born in (what no one here can own is an admin's, `Access.unowned`); taking a room's reserved id from its owner is Assign of the room; facts: a push names only its pusher; `room_id` never changes; a spec's id is reserved for its own room |
| `RoomAuthority` | a birth is Create; every later revision, tombstone included, is Change of its settings | not held: a project this box holds; facts: attribution |
| `MessageAuthority` | Post in its conversation | not held: a conversation this box holds; facts: a credential acting for no FDE posts nothing; both are of what no one here can own, an admin's (`Access.unowned`); as whom a pusher posts |
| `RunAuthority` | a run's own session report by its own principal is Narrate; every other revision is Change | its principals are its own; attribution; spec and room never change; a run names a spec or a room, never both; a pushed run is its executing box's |
| `ReviewAuthority` | Approve | attribution; a review never moves to another spec, a stage never to another review |
| files, projects (`WriteAuthority.table`) | a file is Share; a project's definition is Configure, and a rename Configure plus Purge of the old name | attribution |
| `EraseAuthority` | a spec named by id is Prune (one this box erased already, Prune at all); a whole project or a policy's sweep is Purge | a prunable status; nothing of the spec's outside the actor's audience; no unfinished run, bar a project purged whole |

Ahead of every rule, `ScopeRule` answers a write that reaches outside the actor's audience in the
words a write has always heard ("already exists" for an id taken outside, "was not found" for a
project it names, "is in no project this FDE is granted" on a push), asking `Access` whether the
actor reads each project. One translator (`Refusals`) turns a refusal into the error clients get,
a kind one code at every door: `READ_ONLY` → `read_only_credential`, `NOT_OWNER` →
`forbidden_not_assignee`, `NO_CONVERSATION` → `room_not_found`, `ADMIN_ONLY` →
`forbidden_admin_only`, `LANE_FORBIDDEN` → `agent_lane_forbidden`, `NOT_AUTHOR` →
`forbidden_not_author`, `FIXED` → `invalid_request`, `NOT_PRUNABLE` → `spec_not_prunable`,
`NOT_PUBLISHABLE` → `forbidden`, `OUT_OF_SCOPE` and `UNHELD_PROJECT` → `not_found`. A not-found
carries no text: the door that asked supplies its own answer for an id it does not hold.

**Events.** Each type a client may publish names one action (`EventAuthority.publishable`): a
run's reports of itself are Narrate, a run's stop or failure Operate a run, a dispatch or restart
Dispatch, the review types Approve, a message's announcement Post, and an event about the box
Operate the box. The rule keeps three facts: whether its sender speaks for this box (Operate the
box) or only retells what another box did, whether this box executed the run (a person's
narration, an admin's included, is believed only of a run this box executed, and a run's own
principal of its own run, whose credential only the executing box holds), and that an agent's
announcement is never taken at its word: it retells nothing, since the socket strips `source`. An
agent is decided like anyone, the run it names as Narrate's resource, and hears its own words: an
agent narrates only its own run, and every other type but an announcement is not for agents.
Work outside the sender's scope is not found.

**Reads and sync.** Read is yes in every column, so a read is the audience alone. One read filter
(`ReadFilter`) decides each row by the project it is filed under and asks that project only of a
reader whose audience is restricted, so a list an unscoped reader reads adds no query per row; a
filter inside one query takes the same scope (`Access.audience`). A node receives a row only when
its person may read it (`SyncRpcServer`'s pages, current rows and handed-back versions), and main
accepts a push only when the pusher may write it, by the type's rule at main's commit. An agent's column hears a conversation only
through the voices that steer it (`Policy.hearsOnlySteering`; the filter is `RoomStore.steering`'s
query): its owners, an active admin of main's roster, sail and the runs working for them.

**Doors** ask `Access` for the side effects no row's rule decides: dispatch and seating
(`LaunchAdmission`: Dispatch on the spec, its assignee's, then placement; an unassigned spec is
asked only of the role and lane, and placement says it runs on no box until it is claimed;
seating an agent for a spec then asks the journal whether it will take the spec room's roster,
while a spec-less room's seat is Dispatch on the room, which its owner alone and an admin take, so
it implies the room rule's Change), stop (Operate a run), posting into a room without a message
(the terminal's room pin and a room session's report ask the message rule's own post,
`MessageAuthority.post`, the one decision of a rule a door asks, since a post with no message to
journal still answers to the rule's fact that a post is someone's), serving a stack, restoring a
snapshot, reading a definition, and sharing or removing a skill before its folder is read
(`ProjectGate`, the one project gate), pruning, resolving a
conflict, reading a run's log and attaching to it (Operate a run, then placement, as a stop), sync
now, sync health,
bus stats and pointing the box at another main (Operate the box), managing people (the passkey
ticket and registration without a ticket, `fde` at the host CLI and at the SSH gateway, asked
before whether the roster lives on this box). Every door reads the row it acts on in its caller's
scope first, the host CLI's operator included, who sees the projects main's roster gives the box's
FDE. The terminal opens a session only on a box its person operates, in a project they hold on it,
whatever their role, as the catalog holds it and their scope admits it.
A terminal session is its shell: the session shim (`_pty-child`) leads it, and when the shell
exits the session ends once what is already in the terminal has been read (`Pty.DRAIN_GRACE_MILLIS`
of quiet); a job the shell left running keeps nothing it says afterwards
(`PtySessionTest.aJobTheShellLeftKeepsWhatItSaidBeforeTheExitAndNothingAfter`). Until 0.67.0 a
Linux session lived until every holder of its terminal let go. Ending a session (a kill, a stop
for good, a dispatch displacing it, the sweep reaping one never attached) hangs it up first, as a
closing terminal does: its shim is sent `SIGHUP`, which it
passes to the command, so an interactive shell ends at once with its history written; one still
running after `PtySession.HANGUP_GRACE` (1 s) is sent `SIGTERM`, and one still running 5 s later
is killed with everything under it. The terminal is read throughout, so what the command says on
its way out is kept, and the jobs an interactive shell started end with it, as it passes the hangup
on (`PtySessionTest`, `PtySessionHostHandoffTest` for a session adopted across a restart).

**One way in.** Six doors reach Sail: the web API, the container socket, the host CLI, the SSH
gateway, the terminal host (its unix socket, and TCP by ticket) and sync. Each door's credential code finds whom its credential names
and the lane it came by, and asks `RoleRule.principal`, which answers the principal (its handle,
role, lane and scope) or refuses it; no door names a role or resolves a scope. A token bound to an
FDE, a passkey session and the gateway's session are that FDE. A credential that names no one is
the box's own person, its role capped by what the credential was minted with: the host CLI's
operator, the host token, a terminal's blank token, a run acting for no FDE, and the box
credential, while the box is still the FDE it was minted for. A machine token acts for no one,
with the box's person's role, capped by what it was minted with, and their scope, so it owns
nothing and operates the box only when that role is admin. A run is its own principal, for the FDE it acts for.
Scope is always the person's the credential resolves to. A disabled or unknown FDE, a session
whose FDE is gone and a node that cannot place its own FDE are refused, and sync serves no session
that no FDE stands behind. A credential is resolved again at every request, command and sync
session, and an open stream asks again each second, so a change to the roster takes effect at
main's doors on the next request and on a node after its next round. The terminal host resolves a
connection at its hello and again at each sweep (every 30 seconds): until the sweep, an open
connection opens sessions and pins rooms as the principal it was admitted as; the sweep severs one
whose credential is refused or now stands for another principal, its role or scope changed, and
severs nothing when the store cannot answer (`RosterChangeTest`). The same person with the same
kind of credential gets the same answer in the same words at every door that offers an action
(`DoorParityTest`).

**Route gates.** Every route of the web API and of the container socket declares one `Gate` in its
router's table (`RouteTable`), and a route cannot be built without one: its operation decides
an action, which the gate names; it reads in scope; the journal decides its write; the terminal
host decides it, as it decides an open or an attach (`Gate.TERMINAL`, the ticket route); it
operates the box; it manages people; or it is served before any credential is asked, for a reason (the
liveness probe, passkey login, the enrollment and sign-in pages, and registration with an
enrollment ticket). One dispatch (`RouteTable.serve`) matches a method and path for every table to
its route, a method the path does not serve, or nothing. Every router that authenticates applies
its matched route's gate before the route's handler runs; only the gates no row decides, Operate
the box and Manage people, refuse there, and both routers decide the box gate on the box's person
the role rule resolves (`RoleRule.boxFde`). The pages authenticate no one and declare only
unauthenticated routes. A deciding gate is a declaration: the router admits every caller and the
operation refuses, as its own tests and the permission snapshot prove. `RouteGateSweepTest` pins
every table the server mounts, and the socket's, whole; fails a context created anywhere but
`SailApiServer.serve`; and drives the API's box routes. What a handler answers beside its table
is proven by that router's own tests, not by the sweep. The socket's table also carries what it
has always answered a method a pattern does not serve, each pattern's last route.

The facts that read a lane or role to know which applies are the allowlist of
`OneDecisionSweepTest`. It sees every such read compiled code makes: of a role, a lane (`peer` and
`owner` included), a scope, an agent's work or whom an actor acts for, a scope or a work widened
(`withScope`, `withWork`), a principal minted with its role
(`agentPrincipal`, `roomPrincipal`, `main`), whoami's view of a role outside the two whoami
handlers, a role constant, resolver (`values` and `valueOf` included) or `switch`, a type check
of the socket's run or box caller, and an audience asked of a project in Java (`Access.audience`
with `ProjectScope.admits` or `unrestricted`), a lambda counted with the member it is written in.
The classes that define what is read are exempt by their exact names. It does not see a read
made by reflection, a door that binds `Actor.system()`, which this box's own machinery binds in
about twenty places, nor a read made as data, in SQL or from a map, which is why a filter inside
a query takes its scope from `Access.audience`. The sync server's tracking of
the content a scoped session was served, by hash, where no row names a project, stays on its
allowlist as the Read rule's own shape there.

## Security model

**One ingress by design.** The only network surface a box exposes is sshd, which the
operator runs anyway. `sail-api` binds `127.0.0.1` and is never network-reachable by
default. There are exactly two identity doors, and both land on the same `fdes` row, the
principal `RoleRule` resolves for it, and `Access`:

1. **Terminal: SSH key to FDE.** Each registered key is pinned in the `sail` user's
   `authorized_keys` to `command="…/sail _gateway --fde-id <id>",restrict`, with no shell
   and no forwarding. The pin is the key's person by this box's id for them, never a handle:
   a sync round can move a handle aside or main can give it to someone new, and a line written
   before must then fail, not open the door for whoever holds the name. A line whose id is no
   active person's is refused with one sentence (`SshGateway.authorizeById`). The file holds a
   line for active people's keys only (`FdeSshKeyStore.list`), and every sync round brings it into
   line with the roster it leaves, rewriting it only when it differs (`AuthorizedKeysSync`); a
   round that cannot write it fails and the next round tries again. A line written before keys
   were pinned by id (`--fde <handle>`) is still read by handle, in `GatewayCommand`, so an
   upgraded box works until `migrate` regenerates the file, which the upgrade runs; no release
   writes one any more. Command classification is default-deny: only `spec`, `agent`, and
   `events` reach the loopback API, `fde` is admin-gated at the gateway (with two
   self-service carve-outs: any active FDE may `fde passkey list|rm` and `fde enroll` its
   own pinned handle, which is what lets `sail enroll` self-mint an enrollment ticket),
   `_sync` is admitted, and everything else is refused. A short-lived session is minted per invocation. `sail fde
   add <handle> --key "<pubkey>"` is the whole enrollment, and removing the key revokes SSH
   and API access in one step.
2. **Web, opt-in and off by default: passkeys and WebAuthn.** For GUI and browser clients
   only. Until the operator configures the `webauthn` block (RP id and origins) the
   endpoints answer `503`. Login start and finish are unauthenticated by design.
   Registration needs an enrollment ticket or an authenticated admin.

**Three SSH key roles.** A box's sync key (`~/.sail/sync_ed25519`) is what a node presents to
main for the sync lane. An FDE's gateway key (stored in `fde_ssh_keys` and pinned in the
`sail` user's `authorized_keys`) authorizes CLI and API access through the forced-command
gateway. A box's workstation key (`~/.sail/workstation_key.pub`) is authorized into that
box's project containers so its owner can SSH from their laptop into a container. Keeping
these roles distinct is what lets the synced catalog stay identity-free.

**The private network.** A client on a private network the box shares reaches it with no SSH,
through two host settings, each an IP address and a port (`ListenConfig`, the `listen` block of
`host.yaml`, set and closed with `sail host config set api-listen|terminal-listen <address>|none`):
`api-listen`, one more address the HTTP API serves besides loopback, with the same routes, gates and
credentials (`SailApiServer.PrivateNetwork`), and `terminal-listen`, where the terminal host takes TCP
connections beside its unix socket (`PtyTcpDoor`). With neither, nothing more is bound and every
answer is as before, on the unix socket too. An address must be private: loopback, RFC 1918,
100.64.0.0/10, or an IPv6 unique-local address (`fc00::/7`), written in full, with a port that has
no leading zero; a wildcard, link-local (with a zone or without: it binds only on one interface),
deprecated site-local (`fec0::/10`), multicast, broadcast, public or unparseable one is refused at
start naming its setting, and so are both settings naming one address and port, when they are set
and at start. A private address that cannot be bound yet (the private network is not up at boot)
takes nothing down: that door binds once it can (`Rebinding`, with backoff, said once per change),
loopback and the unix socket serve meanwhile, and a door whose listener is lost later is not
listening until it is bound again the same way. Each door says what it is bound to in a file beside
its socket (`api.listening`, `pty.listening`) while it is, and `sail host status` reports that, the
running services, never the config: a door listening, with the setting its next restart takes when
that differs, or one set and not listening, or refused at start and why. With neither setting and
no door bound, its `--json` has no `listen` key, as before.

These doors speak plain HTTP and TCP: use them only on an encrypting overlay (Tailscale,
WireGuard). On a LAN, a VPC or a bridge, every host on the segment reads the bearer tokens and the
tickets in the clear. Whoever can reach the address is a peer: every project container on the box
can, since a packet to the box's own address is delivered locally. Nothing is filtered by address;
the doors authenticate every request instead. The web door takes no run credential and no box
credential, and the TCP door nothing but a ticket, so a container gains no identity there it does
not hold (`DirectTerminalTest`).

A terminal connection is admitted by a ticket. The caller asks `POST /v1/terminal/tickets` with
`{"action": "open", "project": ...}` or `{"action": "attach", "session": ...}`, and is answered
`{ticket, address, expires_at}` (`TerminalTickets`). The API asks the terminal host on its unix
socket as the box's own process, carrying the caller's credential in the request
(`PtyMessage.IssueTicket`), which the host answers only on a connection that presented no token, so
a session token's connection keeps main's vocabulary; the host resolves it itself, a login session or an API token bound to an
FDE (`HostAccess.holder`), for that decision alone, and decides it as it decides that open
(`openRefusal`, a project being required: the network opens no shell on the host) or that attach
(`attachRefusal`, the one decision an `Attach` frame asks too), so there is no second rule. Its
refusal carries a kind (`PtyMessage.TicketRefused`): not found is `404`, refused `403`, a cap `429`,
an outage or a door not listening `503` (`terminal_unavailable`); a box that offers no terminal over
the network answers the route `404 terminal_not_offered`. A ticket to attach hears every
refusal as one sentence, "There is no session 'x' on this box that you may attach.", so the network
cannot tell a session that is not the caller's from one that does not exist; the unix socket keeps
its words. A ticket (`PtyTickets`) is a record that the decision was made, never a credential that
widens it: kept only as its hash and found by a constant-time compare, naming its credential only by
that credential's hash (`Secrets.hash`), spent by its first presentation, refused once older than
`PtyMessage.TICKET_LIFE` (30 s), bound to the credential, the action and the target; at most
`Limits.connections()` are held unpresented, and at most 8 for one credential. On TCP the door
serves nothing before a `Hello` whose token is a ticket it issued. Until then it reads at most 256
bytes, closes the connection 5 s after its connect (`PtySessionHost.tick`, each second), holds at
most 8 such connections for one peer (an IPv6 peer counted by its /64, since a host chooses its
addresses from one) and all of them in a pool of a quarter of `Limits.connections()`, whose oldest
(the first to connect: each is taken into the pool on the accept thread) is closed for a newcomer, so a peer with many addresses never fills the door and a ticketed client
always has room; the door serves `Limits.connections()` in all, apart from the unix socket's, and
closes anything but a `Hello` unanswered. Refused connections are counted by why and logged once a
tick, never once each. An accept that fails while the listener stays bound (out of descriptors) is
passed over after 100 ms and never ends the door. A presented ticket's credential is resolved
again against the roster. The connection then keeps `TCP_NODELAY` and TCP keepalive (a vanished peer
found dead within about a minute, its slot, attachment and write token released), speaks the unix
socket's `SAILPT10` frames for its ticket's one action on its one target alone (an open ticket
creates one session in its project and attaches to it), and may end that one session only while it
holds its write token, so an observer never ends one (`PtyTickets.Ticket#refusal`, the host's
ownership check still deciding the kill), each frame decided again as on the unix
socket, and is resolved again at every sweep and severed as a unix connection is. No ticket is
issued for no credential, for the host's own token (the box's person exists only on the unix
socket) or for a machine token. `sail _pty-selftest`, the release smoke test, opens a loopback
door, issues a ticket, presents it and hears one echo (`tcp-selftest: ok`), so the native binary
runs the door and its keepalive options.

A client finds its sessions again with `GET /v1/projects/{p}/workspaces/{w}/sessions` (`main` the
project's container), which the terminal host decides, as a ticket's. The API first reads the
workspace as its list does, so a project the caller may not read, or a workspace this runner does
not hold, is not found. It then asks the host on its unix socket, as the box's own process, for a
`ListSessions` carrying the caller's credential; the host resolves it as it resolves a ticket's
(`Network#holders`), refusing in a ticket's words one that stands for no person, and keeps the
sessions that person governs (`governs`, then the project read as them): in a workspace, every one
in it for the person the workspace's door admits now (its owner alone, whoever opened the session,
so an owner lists and ends a shell someone else opened there), and none for anyone else, an admin
included; in a project's container, their own, or every one for an admin. Attaching needs both: the
session's opener (`admitted`) and, in a workspace, the workspace's door now (`inWorkspace`). The
API keeps that workspace's, no ended one made before the workspace's instance (an earlier workspace
of the name; a live one can only be the present workspace's, whatever the wall clock said). Each says whether it lives, its clients, its keyboard's holder, its opener, its command, when
it was opened (`created_at`) and, once ended, what happened, once and in the past tense
(`ended_reason`: the record a yield gave, such as "Workspace dock of harbor was stopped by ana.",
apart from the line its live terminal was shown; else `PtySession.recordOf` its reason), newest
first. An ended one is listed for `CORPSE_RETENTION` (10 min) or until the host restarts (a handoff
carries only live sessions), a workspace's stop included: the yield that ends it deletes its ring
and keeps it ended, so a client back later says why it ended rather than that it is gone. An ended
entry counts toward no cap and holds its name for no one. For `JUST_ENDED` (30 s, by the host's
clock) after its end, a session whose ring is still kept (one that ended on its own, not one a
yield or a kill ended) is attached still: the attach hears its geometry, its replay and its
`SessionEnded`, holding no keyboard, sent by a sender of its own as a live attach's are, so a client
that does not read holds up no other (the host attaches under the session's lock, which its close
takes); until its end is sent it counts as attached, so the subscriber cap bounds how many replays
are under way and the session is not reaped under one. So a session that ends before its
opener's `Attach` arrives (a harness's sign-in in a workspace whose template predates the harness
exits within milliseconds) shows what it printed and how it ended, never "No live session"; past
that, or with its ring gone, the attach is refused as before. A sign-in's ended entry (`agent.sign_in`)
is kept only `JUST_ENDED`, its ring with it, since that ring holds the code its person pasted, which
Claude Code echoes; while the sign-in runs (at most 15 minutes) its ring holds it too, accepted: the
code is single-use and worthless once its sign-in ends. A listing asked while the host closes is
refused, never a short page. Attaching to one is the ticket above. The same listing names the caller's own
chats in the workspace beside them ("A chat in its workspace's listing", below).

**Whose keyboard (`PtySession#attach`, `SAILPT10`).** An `Attach` that asks to write names its
client, which keeps its name across its own reconnects, and says whether the person asked now
(`takes`: an open, an explicit attach). A keyboard no client holds goes to one asked now, or to the
session's opener; anyone else (an admin's restore) watches until it takes it. A keyboard the same
person holds goes to one asked now, to the client's own lost connection's successor, or past a
holder whose connection is gone (a handoff keeps no client name); an automatic reconnect or a
restore never takes it from the person's other live client, and watches. Another person's
keyboard is taken only by `TakeWrite`. When the holder detaches, every client still attached hears
`WriterChanged("", false)`, and the opener's client that asked to write takes the free keyboard as
it types. Every
`WriterChanged` says whether the keyboard is the receiving connection's (`yours`), so two clients
of one person pressing Take Keyboard at once each know which of them types.

**Files dropped or pasted into a session.** A file, folder or image dropped on a terminal, or
pasted into one, goes over the drop stream (D1 to D6 below) on a `files` ticket's connection of its
own, never on the terminal's: `DropBegin.session` names the session, and the drop lands in
`~/.sail/drops/<session>/` as the dev user, only while that session is live, in the ticket's
workspace, and one its person may attach (`PtySessionHost.dropPlace`), at most 32 items as a person
dropped them (a folder is one, whatever it holds) and 256 MB (`DropDeclared.SESSION_ITEMS`,
`SESSION_BYTES`). The client names each item `<n>-<name>`, the name
reduced to `[A-Za-z0-9._-]` (SailKit's `DropRequest.terminal`, `UploadName`), and types the stored
paths once the drop landed (`DropRequest.typed`); the host checks every name as it does any drop's
(`DropDeclared.name`) and keeps a taken one both. The folder goes with its session (D6). The
terminal protocol is `SAILPT10`: the in-band upload it replaced is gone (`PutBegin` 12, `PutStored`
36 and `PutRefused` 37 name no frame and their numbers are not used again); `PutChunk` 13, `PutEnd`
14, `PutCancel` 15 and `PutAck` 35 carry a save's bytes (`FilesWrite`) and nothing else, on a files
ticket alone.

**Files attached to a chat.** What a person drops or pastes on a chat is uploaded at once over the
same drop stream: `DropBegin.session` names the chat, and `PtySessionHost.dropPlace` admits it
when no terminal session has that name and it is an open chat that person opened in the ticket's
workspace (`PtyAdmission.chat`, `HostLanes.Pty.chat`: one read of `ChatStore`; an admin who may
enter the workspace is not its person, and a host that cannot read the chat refuses, saying so:
`DropGate` is open, closed or unread, and unread is never closed). It lands in
`~/.sail/drops/<chat>/` (`AgentUnit.DROPS`, the one spelling of that folder), which the drop's
stage makes `0700` (a session's drops folder is its person's alone, a terminal's or a chat's) and
the chat's launch gives the harness to read (`--add-dir`, so "Asks first" does not ask for
it). The send names the stored paths (`attachments`): `ChatAttachments.checked` takes at most 20,
each once, each of the exact shape `<that chat's folder>/<n>-<name>` (422 otherwise, nothing
read); `present` then asks the workspace, in one exec as the dev user, that each is its own
`realpath` and a file or a folder (a link anywhere in it is refused; no answer is a
`container_error`, never "not there", and nothing is logged or started). The workspace is asked
with the chat's lock free (`ChatHost.send`: what the chat took under the send's id and whether it
ended are read before, and again under the lock), so a workspace slow to answer holds none of the
chat's other sends. The log stores the
paths on the message, never bytes, and only when there are some: a message that carries nothing
has no `attachments`, on the wire and in the log, and none means none. At hand-over the harness is told the person's words, then
`Attached:` and each path, and is handed as an image block each regular file of at most 5 MB
whose first bytes are a PNG's, JPEG's, GIF's or WebP's and whose header says at most 8,000 pixels
a side (`ImageHeader`: the size read from the header's bytes, nothing decoded; a larger one would
have the harness's API refuse the request, and every later turn of the resumed conversation), at
most 20 MB of images a message. The read is one exec whose script asks each file's size before a
byte of it and prints no more than those bounds, so no more than a message's images cross into the
host; what it prints is checked again in Java. The rest, and everything when the workspace does
not answer that read, go as their paths alone. The folder goes with the chat's own
(`ChatLaunch.forget`, once the chat ended and its process is known gone), and the sweep keeps an
open chat's as it keeps a live session's (D6). A drop is asked about its session or chat again once
it landed (`Drop.stillItsSessions`): one whose chat or session ended while it was on its way is
refused and the folder it made removed, so nothing waits for a sweep; one whose chat could not be
read then is refused too, and only what it landed is removed, never an open chat's folder. In the clients one
class holds what the next message carries (`SailChat.ChatAttachments`, one per chat, owned by
`ChatConversation`): each item its own `FileDrop` into `.session(<chat>)` under
`<n>-<UploadName.reduce(name)>`, one at a time, the limits (20 items, 256 MB) refused before a byte;
a new chat is opened at its first attachment (the open starts no process); `ChatConversation.post`
waits for the uploads and sends once with the paths the runner answered; `ChatModel`'s `said` row
carries a message's `attachments`, absent meaning none. The stored name the runner answers is the
truth: a landing under another name than was sent (the folder held that name: a file a box landed
and never sent before the app quit) is deleted and uploaded again under the next number, so a path
the send's shape refuses is never kept; a box that ends deletes what it landed and did not send;
Try Again and a sign-in send a logged message again with its own attachments, which are in the
chat's folder still. On the Mac the chat's pane (`ChatPane`, an `NSView`) and its box's field
(`ComposerField`, an `NSTextView`) are both the drop target (`ChatAttach.swift`): the pane's
overrides call no `super` (an `NSView` has none), the field passes a drag of files to the pane and
calls `super` only for a drag of text, so a file is never typed as its path; ⌘V asks the chat
first. The chips are one kit control (`SailControls.FileChip`, its numbers in
`SailDesign.FileChipMeasure`), in the box (`AttachedChips`) and on the sent message (`SaidRow`); a
chip's upload is a `FileDrop` of its own beside the tab's `Drops` (`WorkbenchView.attachments`), and
a removed chip's file is deleted over a one-shot `FilesSession`.

**A workspace's files, through its terminal door (`FilesConnection`, `FileScripts`).** A `files`
ticket (`{"action": "files", "project", "workspace"}`) names a workspace, never the project's own
container, and is decided as an open there (`PtySessionHost.filesRefusal`: the project, then
`PtyAdmission.files`); a stopped workspace is refused `workspace_stopped` (409) with the remedy
that starts it, and nothing is started by looking. The connection it admits speaks only the files
frames, 40-49 and 60 (lists, stats, reads, cancels, the watch, the writes, `FilesChanges` and
`FilesDiff`), answered by 50-59 and 61 (among them `FilesRefused`, a kind and a sentence naming
the file), for that workspace (`PtyTickets.Ticket#refusal`). Two classes, one
job each: `FileScripts` is the shell (four bash scripts as constants, their exit statuses, one
`incus exec` as the dev user each, `FileScripts.Place.asDev`), `FilesConnection` answers one
connection's frames.
- **F4/F9. Under the home, by standard input.** A path travels on a script's standard input,
  NUL-terminated, never on a command line or in a log; the host refuses one not under `/home/dev`
  or not spelled plainly (a `.` or `..` part, an empty one) before running anything, and every
  script resolves it (`realpath`; the watch each path of its set) and refuses or drops one that
  leaves the home, a link's target included. The home rule keeps a client where it means to be;
  the boundary is the dev user's own permissions (every script runs as it, never root), since the
  workspace's own programs, that same user, can swap a path between a check and its use. Nothing
  is installed in the workspace: the host that speaks the frame sent the script.
- **Names are bytes.** A name or path in the files frames is carried as its bytes, whatever they
  are (`FileNames`: valid UTF-8 as itself, each byte of an invalid sequence as `U+DC80`-`U+DCFF` in
  Java, `FileName` in SailKit, shown with `U+FFFD`), so a name a listing carried addresses that
  file and no other, and two names a lossy decoding would merge stay two.
- **Versions.** A version is one `stat -L` of the resolved file, `dev:ino:size:mtime:ctime`, mtime
  and ctime in ns; opaque to a client. A listing carries its folder's, a stat and a read their
  file's. A stat's size, time and mode are the resolved file's too, so a link to a file in the home
  says the size a read of it sends; its kind stays a link's. Folder versions and the watch stay this cheap `stat`.
- **Reads are the file at one moment, and say so by content.** A read hashes (SHA-256) the bytes
  it sends as it sends them, then, in the same exec, hashes the same range of the file again and
  stats it again; it ends with its bytes only when both digests and both versions agree, and its
  last frame carries that digest as the content version of what it read. Otherwise it is
  answered `changed`, and the client drops what it had of it and reads again. A read spliced
  across a write would need the same splice twice, so a coarse filesystem clock (two stats inside
  one write's tick agree; measured on ext4, never on ZFS) lets none through. The stated limit: a
  writer that leaves the file half-written for the whole of both passes is read as that
  half-written file, which is what the file holds then. A read hashes the range it sends; a read
  from 0 that reaches the file's end hashes the whole file, which is the only base a save takes:
  a base from any shorter range differs from the whole file's digest the save compares, so it can
  cost a needless conflict, never an overwrite. The last frame says which it was (`whole`: from 0
  to the file's end), so neither side infers it. A digest is a SHA-256 in lowercase hex or it
  proves nothing: the script checks both of its own and exits otherwise, and the host checks the
  one it puts on a frame; a workspace with no `sha256sum` is said so ("dock has no sha256sum, so
  Sail cannot prove what it reads of …; nothing was changed."), and no two empty digests ever
  agree. A failing `dd` fails the read (`pipefail`), never mislabelled `changed`.
- **Over 20 MiB a file is said, not shown, and is never saved.** One read takes at most 20 MiB, so
  a file larger than that has no whole read and no whole-file digest: the app says its size and
  shows none of it as text, and since a save's base is a whole read's digest, no save of it is
  ever offered or accepted.
  The evidence, a tight in-place writer against stat, read, stat, 2,000 reads a run
  (`files1-tools/torn_probe.py` in the PR's report):

  | Filesystem | reads torn with both stats equal | of those, a second digest differs |
  |---|---|---|
  | ext4, a devbox (4 runs) | 634, 681, 271, 807 | 634, 681, 266, 806 |
  | ext4, a GCP runner's root (2 runs) | 33, 51 | 33, 51 |
  | ZFS, a GCP file pool (3 runs) | 0, 0, 0 | none to differ |

  A script's bytes go out on a descriptor duplicated from its output, never reopened by a path
  such as `/dev/fd/3`: `incus exec` gives a script a socket for its output, which Linux will not
  open again, and every script test runs on one (`FileScriptsTest.onASocket`).
- **F1. The watch.** One loop a connection (`FileScripts.WATCH`), started by its first set, stats
  only the paths of the set every 250 ms and prints those whose version is not the one held, then
  a NUL; it prints a NUL alone each second (`FilesTick`), and ends when its input closes. A set
  replaces the last whole, each path from the version the client holds of it, so a change made
  between a listing and its watch is reported all the same. At most 1,024 paths a set. No
  inotify, no deltas: a client reads a changed path again.
- **F6. Four at once, two reads.** A connection runs at most four scripts, at most two of them
  reads, the rest waiting in the order asked, reads and the others each in their own line, so a
  listing always has a script; past 64 waiting, the connection's next frame waits to be read. A
  listing is cut at 50,000 entries (`truncated`), a read at 20 MiB, in 256 KiB frames, its bytes
  read without waiting (a pipe swapped in mid-read ends it). A workspace holds at most 8 files
  connections and a person 16, every workspace together: past them a ticket is refused `limited`
  (429) and a presented one `rate_limited`, in words that say which.
- **F5. Nothing outlives the connection.** Its end, however it came (a close, a sweep's sever, a
  stop, a handover), closes the loop's input and ends every script's `incus exec`, which ends the process in
  the workspace (incus 7.6: within a second, measured); `WorkspaceFilesIT` finds none of the dev
  user's processes 5 s later.
- **F7/M35. Endings say why.** A stop or delete of the workspace (`WorkspaceDoors.endTerminals`)
  sends the host one `YieldWorkspace`, which ends the workspace's live sessions and tells every
  files connection to it the stop's record (`Err`, then the connection closes within 5 s whether
  or not its peer reads). A script that fails for no reason of its own asks the workspace again
  (`PtyAdmission.files`): stopped (`workspace_stopped`), gone (`not_found`) or no longer the
  person's ends the connection in those words; anything else is `failed`, nothing changed. Every
  sweep asks the same of each connection (`recheckFiles`, off the host's lock), coding a person no
  longer admitted `forbidden`; an outage ends nothing. Files connections do not survive a
  handover or a stop of the host: each is told "The runner's terminal host is restarting, which
  ends this connection to dock's files; connect again." (`terminal_unavailable`), and reconnects.
- **Saves' temporaries.** Listings and the watch leave out names starting `FileScripts.SAVING`
  (`.sail-save-`), which a save writes beside its target. A lock serialising writes to a workspace
  across its connections would sit on the host beside `PtySessionHost.served`, keyed by instance
  and handed to each `FilesConnection`.
- **This Mac's workspaces answer the same frames (`LocalFiles`).** A local workspace's panel speaks
  these frames to SailKit's `LocalFiles`, not to a runner, and nothing in the app tells the two
  apart: lists, stats, reads, the watch, and the writes by the scripts' rules, each refusal in
  `FilesConnection.sentence`'s words with the path as the Mac shows it. Every path is walked from
  the workspace's folder held open (`LocalDisk.Place`), never followed out by a link, and a write
  acts on one name in its folder (`LocalDisk.Spot`): a create (`mkdirat`, `O_EXCL`), a move and a
  new save's rename in one call that never replaces a name (`renameatx_np` with `RENAME_EXCL`;
  a disk that cannot rename without replacing is said and nothing is moved), save for a
  name renamed to itself in another case on a disk that holds the two as one (the same file, in
  the same folder, which does not list the new spelling: a plain `renameat`), a save over a file
  by its temporary of the runner's shape, made beside it, its owner's alone until it takes what
  the file carries just before it is renamed over it (`Spot.keeping`: its group where Sail may
  set it, its mode less the set-id bits and, when the group could not be kept, less the group's
  bits; on a Mac its extended attributes, creation date, Finder's hidden flag and, last, its ACL;
  the mode or the ACL not taken refuses the save), only while the whole file's digest is the base
  and it may still be written; a temporary is removed by its name alone, on a Mac its ACL cleared
  first (`Spot.discard`), so one that took a deny-delete ACL is never left. A delete is for good on
  its own disk and descends at most `LocalDisk.deepest` (128) folders, each holding one open and
  a frame of the writer's stack: what lies deeper stays and is said. The app's local
  writes go one at a time (`LocalFiles.writer`). `FilesChanges` and `FilesDiff` are refused there.
- **F12. What changed since `HEAD` (`FilesChanges`, `FilesDiff`; `WorkspaceChanges`).** The
  workspace's own `git`, as the dev user, run only through one safe invocation (`FileScripts.GIT`:
  `git_in`, then `safe_git`), so looking runs none of the repository's code: every inherited `GIT_*`
  dropped; through `GIT_CONFIG_COUNT`, which wins over every config file and reaches any git it
  starts, no fsmonitor, no transport at all (so a lazy fetch runs no upload-pack, ssh command or
  credential helper), and every filter the folder's configuration defines given an empty clean,
  smudge and process; trace2 off; `--no-ext-diff --no-textconv` on every diff. Nothing else git's
  configuration can name runs for these calls: hooks need an index write, which optional locks
  forbid; a pager needs a terminal; no call edits, signs, fetches or maintains; and a submodule is a
  folder no diff takes. Every files script starts on the image's own `PATH` (`FileScripts.SHELL`:
  `/usr/bin/env PATH=/usr/bin:/bin bash -c`), so no `git`, `stat` or `sha256sum` put earlier on a
  `PATH` runs; a filter only marked `required` is a filter too. Optional locks are off (`GIT_OPTIONAL_LOCKS=0`), so `git status` never refreshes the
  index and an agent's `git` never waits for its lock. A repository git refuses is said for it
  alone (`FilesChangeList.failure`, git's words) and the others answer; a path that passes through
  a defined filter (Git LFS and its like) is still listed but its diff is refused `filtered`, since
  its sides would be the filtered and the unfiltered bytes, and one whose stat changed is listed
  even when its filtered content did not. A copy, where the repository has git find copies, is
  listed as added. A diff has one shape whatever the repository's diff settings (`a/` and `b/` from
  the top, no colour, no renames, three lines of context) and is ended at the changes' 30 s however
  much of it was sent. The repositories are `/home/dev/workspace` and each folder directly
  under it that is its own top. One `git status --porcelain=v2 -z --branch --untracked-files=all
  --ignored=matching` each: an ignored folder is one path git never walks, while an untracked
  folder no rule ignores is walked whole, which is git's own cost. Measured on git 2.43: an
  ignored `node_modules/` of 50,000 files is one line and status takes 24 ms; `--ignored=traditional`
  lists all 50,000 in 73 ms. A workspace runs one changes script at a time across every connection
  to it (`PtySessionHost.changeRuns`, dropped with its last connection once idle): an ask that comes
  while one runs waits, and every ask waiting is answered by the one next run, made whole (each
  list cut at 5,000, the answer at 4 MiB of paths, `truncated`) and then sent by each connection
  on its own thread, so one slow to read holds no other's answer. A run past 30 s is ended and
  said so. Each `FilesChangeList` frame carries `tookMillis`, by which the client backs off. A
  diff is `git diff --no-color --no-ext-diff --no-textconv -U3` with literal pathspecs, against
  git's own empty tree in a repository with no commit, `--no-index` against `/dev/null` for an
  untracked file, answered as `FilesDiffData`, never `FilesData`, so it carries no version or
  digest a save could take; a binary change, a side or a diff over 20 MiB, no git and no
  repository are refused as what they are (exits 60 to 62).
- **Writes in the order asked.** Writes asked on one connection are applied and answered in the
  order asked; writes on different connections are ordered by the workspace's lock. Each write is
  given a turn when it is asked, waits for it before the lock, and passes it on once it holds the
  lock or ends without it, however it ends (refused, cancelled while running or queued, its script
  unstarted, its connection closed), so no turn is lost. A later write on a connection waits for a
  save there still receiving its bytes, at most the save's own idle limit (`FilesConnection.SAVE_IDLE`); while it waits for its
  turn it holds none of the connection's four scripts, so a listing or a stat is never held behind
  it (F6), and when its turn comes it takes the next script free, ahead of any request not yet
  started. Reads take no turn: a client that needs a read to follow a write waits for the write's
  answer.
- **An id is free again the moment its last answer is sent.** Every frame that answers a request
  is a `PtyMessage.Answer`, which says by its own type and flags whether it is the last (a listing
  frame with more to come, a read's frame before its digest and a save's acknowledgement are
  not); the last frees the id before it is sent, and the run's end removes the id only while it is
  still that request's. The app's clients count their ids up and never reuse one at once.

**A drop into a workspace (`Drops`, `DropSlots`, `DropTransfer`, `DropStart`, `Drop`, `DropStage`, `DropLanding`, `FileDrop`).** A drop is a files
connection's whole life from its first frame, `DropBegin` or `DropResume`, admitted by the files
ticket for the person's own running workspace. The control plane carries no byte of it.

- **D1. Frames, in one order.** `DropBegin` (folder or session, items, bytes, the top-level
  items' names; the client asks first whether a name is taken, and one that is lands beside it) →
  `DropReady` (transfer, bytes free); then entries
  depth-first, each `DropEntry`, a file's `DropBytes` (raw, or one whole raw deflate where it pays)
  and its `DropFileEnd` (SHA-256); then `DropEnd` → `DropLanded` (the names each top landed under),
  `DropInPlace` (frame 72: kind `partly`, `unsure` or `unflushed`, how many tops are in place, the
  first 1,000 of their names, the words; D3; both decoders refuse any other kind, more than 1,000
  names and more names than are in place), or `FilesRefused` (nothing was added). The kit tells
  them apart (`FileDrop.Outcome`: `landed`, `unflushed`, which is landed with a warning and never
  offered again, `partly`, which names the items not in place, the only ones a later drop may
  send again, `unsure`, at least some in place and any of the rest may be, so nothing is offered
  again, and `refused`); a drop cancelled while its answer is awaited ends as the runner answered
  (`FileDropTests`: `aDropInPlaceButNotSavedEndsInPlaceEvenWhenCancelledMeanwhile`,
  `aDropPartlyInPlaceNamesWhatLandedAndTheRest`, `aDropUnsureOfWhatIsInPlaceOffersNothingToSendAgain`,
  `aDropCancelledWhileItsRefusalIsAwaitedEndsRefused`). `DropProgress` (whole entries held, bytes held of the next) is for the bar
  alone. No chunk comes before the first answer: the host reads nothing past `DropBegin` until it
  has sent `DropReady` and the stage's run has said whether a save is stuck (D3), so anything sent
  early waits in the socket. Anything else on the
  connection, a frame cut short or of a type the wire does not name (`PtyWire.Corrupt`, which the
  decoder throws for every kind of frame), refuses the drop at once. `DropsTest`
  (`aMalformedFrameEndsTheDropAtOnceAndLeavesNothing`), `PtyWireTest`
  (`everyFrameCutShortOrFilledWithGarbageIsReadOrRefusedAsCorrupt`).
- **D2. Names checked, the tar the host's.** Every name is checked as the files contract checks
  one (NFC, no control character, no `.`/`..`/empty part, 255 and 4,096 bytes, not a Sail
  temporary) before any exec; the host writes the tar itself, types `0` and `5` only, no owner,
  modes 0644/0755, so no link, device or absolute name reaches `tar`. Paths reach scripts on
  standard input alone; argv carries a byte count and a fixed word, and a stage the workspace
  names is used only when it is a stage's shape in the home. `DropsTest`
  (`theDeclaredLimitsHoldAtTheirEdges`), `DropLandingTest`
  (`aStageTheWorkspaceSaysOutsideItsShapeIsNeverRemoved`,
  `aStageSaidOutsideTheHomeIsNeverRemoved`).
- **D3. Whole or nothing.** A begin is one `incus exec` before `DropReady`: the stage's own run
  sweeps what drops left (D6) and makes the stage, while the person's decision is asked beside it;
  the host logs `drop-ready` with `stage_ms` and `ask_ms`, timed on the drops' clock. Once it said
  `ready`, the same run asks for a stuck save (once for the workspace's lock) and says what it
  found, which the host reads before the drop's first frame: a stuck save refuses the drop whole,
  in the save's words, before any byte is taken, and the first answer never waits on the ask. That
  one `incus exec`, as the dev user, unpacks the stream into a hidden stage (a save temporary's
  shape, `.gitignore` `*`) in the folder; tar's first complaint (a full disk, a name twice) kills
  it, so the drop is refused at once with the bytes free, never after the rest streamed. Each
  file's SHA-256 is checked as it ends. Under the workspace's write lock, the lock still the
  host's, no save stuck and the decision asked again, each top is renamed into place (`mv -nT`,
  landed once its stage no longer holds it), never over a name: **slice 1 never replaces.** An
  item whose name is taken lands beside it under the keep-both name ("b 2.txt", "b 3.txt", before
  a file's extension, a folder's name whole, and so a file's whose extension would leave less than
  four bytes of its stem; `FileScripts.BESIDE`, whose stem is shortened on a UTF-8 character's
  boundary so the name fits 255 bytes), and nothing a drop does can remove or move an entry that
  was there before it. The one name it cannot make is past the 10,000th (`FileScripts.KEEP_BOTH`):
  that item is not added, and the answer says so ("x.txt and the 9,999 names beside it are all
  taken"); a rename that fails with its name free ends the landing, never read as a name taken. Replacing arrives with the Files panel drop, in spec
  `sail-a-drop-that-replaces-never-loses-what-was-there`. The landing's run is ended once it said
  nothing for 10 s while it says its names (`Drops.LANDING`, a save's bound after its go;
  `DropLanding`), each name starting that anew, so a landing hung on a frozen disk always lets go
  of the write lock. It reads every name it is given before it says any: nothing reads what a
  script says until all its input is written (`FileScripts.start`), so one that answered each
  name as it read it would, past about 124 KiB of names on two plain pipes, fill its output while
  Sail still wrote, each waiting on the other until the scripts' patience ended it with items in
  place and none known. Every script given a list reads it whole first (`STUCK`, `DROP_STAGE`,
  `DROP_SWEEP`, `DROP_LAND`). It works in its stage's `d/` and holds the stage open while it renames, as a
  save holds its temporary, so a run that outlives that end (a process the disk holds, which may
  still rename) is found as a save's is (`FilesConnection.outlived`, under the lock, within the
  hold bound): every write in the workspace is then held back until it ends, refused in a drop's
  words ("A drop into dock is still finishing; writes there resume once it has ended.";
  `FilesConnection.Held` records which kind of write holds the workspace, and a landing a restart
  orphaned is said by the workspace as a folder, a slash after it), never telling the person to
  remove anything, and its stage is kept for the sweep that finds no process working in it. A
  landing cut before its last name is answered from what its stage still holds, never from what
  it managed to say: a rename within one filesystem is atomic, so each item is either still in
  the stage's `d/` or at its name, and items land in the order begun, so the items in place are
  the first ones begun that the stage no longer holds (`FileScripts.DROP_LEFT` counts them). The
  host counts them under the lock, while the stage's own run still holds the stage, so no sweep
  can take it first. Before each rename the landing says the name it is about to take, and once
  the item is in place it says so, so an item cut between its rename and that word is counted in
  place under the name it really has ("b 2.txt" beside the person's own "b.txt"), never as begun,
  and is never offered to be sent again; an item no name was said for is never named or counted.
  The answer is `DropInPlace` of kind `partly`,
  carrying how many items are in place and the first 1,000 of their names as data, in words
  naming at most 5 in 400 chars, the rest counted ("Only part of the drop was put in place, 3 of
  7: a, b, c; the rest was not added."); `unflushed` when every item is in place ("…, but its
  landing was cut before the workspace's disk saved it."); when its process outlived its end, the
  workspace does not answer the count, or the stage lost more items than the landing said (a
  process that outlived its end unheld and went on renaming), only the items said in place are
  known: kind `unsure`, "Part of the drop is in place, at least 1 of 2: a.txt; the rest may still
  be put in place, as its landing has not ended. Look in <folder> before dropping any of it
  again." ("…; the rest may be in place. …" when its landing has ended; "None of the drop is known
  to be in place yet; …", without "yet" once it has ended, when none was said), and the kit offers
  none of it again (`DropLandingTest`: `aStageThatLostMoreItemsThanItsLandingSaidIsAnsweredUnsure`,
  `aCutLandingWhoseStageCannotBeCountedSaysTheRestMayBeInPlace`). One that put nothing in place is
  refused, nothing added. Once it said every name it lets go of the write lock, so what it landed
  is synced under no lock, and nothing else on the filesystem is waited for: `fsync` (coreutils'
  `sync FILE…`) of every file it landed, which saves its bytes, of every folder it landed, which
  saves the entries in it, and last of the folder they were renamed into, which saves their names
  there, the rename of each top-level item being that folder's entry. A link is never opened, and
  is saved as an entry of its folder. The paths reach `find` and `sync` through `xargs`, a command
  line's worth at a time, so no count of items is too many (`FileScripts.SAVE_LANDED`). It is
  bounded by the bytes it landed: `Drops.flush`, 10 s plus 10 s per GiB, at most 5 minutes; on a
  builder's ZFS the flush took 3 ms for an empty file, half a second for 1 GiB, 0.7 s for 10,000
  files and up to 3 s for 100,000, where `sync -f` of the filesystem took 2 to 10 s for any of
  them, as it waits for everything written to the pool.
  **`DropLanded` promises the items are in place under the names it gives and that each of those
  syncs returned with status 0: they are on disk.** A flush that fails or is cut at its
  bound is answered `DropInPlace` of kind `unflushed` (logged `sync=cut`), the items in place and
  the disk not saying it saved them, never landed and never "nothing was added". A path that
  could not be synced is emitted as an `unsaved` tag followed by the path (unambiguous even for a
  file literally named `synced` or `unsaved`), as it is under the folder, so one that something in
  the workspace removed once it had landed, between the walk and its sync or before the walk, reads
  "The drop is in place (docs), but docs/b.txt could not be saved to the workspace's disk."; a
  flush that named none says the disk did not finish saving it within its bound. The bound covers
  the sync alone: the run says `synced` once it returned, then removes its stage; a removal cut at
  the bound leaves the rest to the sweep and the drop landed. A stage is always removable: the
  host removes a cut or unflushed landing's stage (`FileScripts.REMOVE`) once the write lock is
  let go, so however large the unlanded rest, its `rm -rf` never runs under the lock. No script
  follows a link a workspace process puts in a stage in place of what the script names there
  (`.gitignore`, `d`, an item): staging makes each anew in the stage it entered by its physical
  path, the landing and the count enter `d/` only when it is that folder itself, the landing
  moves an item that is a link as the link, and the removal and the sweep delete a link as
  itself (`DropLinksTest`'s probes). **Bound: the workspace's own user.** The drop's own scripts
  never follow a link out of a stage, but a process running as the workspace's user while a drop
  unpacks can redirect what `tar` writes: GNU `tar --keep-old-files` unpacks into a folder that
  exists, a link to one included, so a link planted anywhere under `d/<top>` after `ready` has the
  drop's files written where it points. Those writes carry only the planting process's own rights:
  they reach nothing that process could not write itself. Even then nothing that was there is lost:
  `--keep-old-files` never overwrites a file, and `tar` removes nothing. The host logs `drop-landed` with `lock_ms` (how long the landing held the write lock)
  and `flush_ms` (its flush after), and a resume `drop-resumed` with `ask_ms`, `claim_ms`,
  `park_wait_ms` (waiting for the connection that served it to let go) and `ready_ms`, counts and
  times only. **Every holder of the write lock is bounded:** a drop's landing by its 10 s quiet
  per name and the hold bound's probes, then its count of what is left by the scripts' patience
  (2 minutes; it says one number when it ends); a save's run 10 s after its go, then its process
  waited for up to 5 s in probes of 250 ms, each probe an exec bounded only by the scripts'
  patience, so at worst 10 s, 5 s and one probe's 2 minutes; a create, move or remove and a stuck
  save's probe by that patience (each says nothing until it ends); and the decision by its
  lookup's 3 s. Refused, nothing of it is left but what it named in place: its stage, its exec and
  its slot are gone however its reading ended, a runtime error among them. `DropLandingTest`
  (`aTakenNameIsKeptBothBeforeAnExtensionAndWhatWasThereStays`, `anOddTakenNameIsKeptBothAsItIs`,
  `aLongTakenNameLandsBesideItShortenedToFitOnACharactersBoundary`,
  `anItemEveryNameOfWhichIsTakenIsRefusedSayingSo`, `everyNameTakenIsSaidOnlyOfAnItemNotInPlace`,
  `aRenameThatFailsWithItsNameFreeEndsTheLanding`, `anItemItsStageDoesNotHoldIsNeverSaidInPlace`,
  `aLandingThatSaysAnItemInPlaceBeforeItsNameNamesNothing`,
  `aLandingLetsGoOfTheWriteLockOnceItSaidEveryNameAndIsAnsweredOnlyOnceTheDiskSynced`,
  `aLandingWhoseSyncOutlastsItsFlushBoundIsAnsweredInPlaceButNotSaved`,
  `aLandingWhoseSyncFailsIsAnsweredInPlaceButNotSaved`,
  `aLandingsFlushBoundGrowsWithItsBytesUpToFiveMinutes`,
  `DropLandingSyncTest.aLandingSyncsEachFileAndFolderItLandedAndTheFolderTheyLandedIn`,
  `DropLandingSyncTest.aLandingOfTenThousandFilesSyncsEachACommandLinesWorthAtATime`,
  `DropLandingSyncTest.aLandingOfMoreNamesThanACommandLineHoldsSyncsEach`,
  `DropLandingSyncTest.aLandingThatCouldNotSyncOrWalkWhatItLandedIsNotLanded`,
  `DropLandingSyncTest.aLandingNamesWhatWasRemovedBeforeItWasSaved`,
  `DropLandingSyncTest.aLandingNeverConfusesAnUnsavedFileNamedSyncedWithASyncedDrop`,
  `aLandingOfMoreNamesThanItsPipesHoldLandsEveryOne`,
  `aLandingHungBeforeItsLastItemIsEndedAtItsBoundAndRefusedNamingWhatIsInPlace`,
  `aLandingCutBeforeTheRenameItSaidNamesOnlyWhatIsInPlace`, `aLandingCutBeforeAnyItemAddsNothing`,
  `aLandingCutBetweenItsLastItemsRenameAndItsNameCountsThatItemInPlace`,
  `aLandingEndedBetweenAnItemsRenameAndItsNameCountsThatItemInPlace`,
  `aLandingThatOutlivesItsBoundHoldsBackWritesUntilItsProcessEnds`,
  `aCutLandingWhoseStageCannotBeCountedSaysTheRestMayBeInPlace`,
  `aHeldLandingThatSaidNoNameNamesNone`,
  `aDropsCheckBeforeItsFirstFrameForgetsOnlyTheStuckSaveItAskedAbout`), `DropsTest`
  (`aSaveStuckInTheWorkspaceRefusesADropBeforeAnyByte`,
  `aDropsReadyLineTimesItsStageAndItsDecisionOnItsClock`,
  `aRuntimeErrorInADropsReadingEndsItAndLeavesNothing`), `DropLinksTest`.
- **D4. Bounds.** At most 8 drops under way on a host (`DropSlots.UNDER_WAY`) and 2 for one
  person (`DropSlots.PER_PERSON`), parked ones among them; a parked drop is cut after 2 minutes
  (`Drops.RESUMABLE`), parked from the moment its lost connection is found, so its expiry cuts
  it in whichever order that expiry's look and the end of its parking come; a drop that moves no
  bytes, from its client or into its workspace, for 2
  minutes (`Drops.IDLE`) is cut and refused saying so, the refusal sent on its own connection,
  whose input alone the host shuts to wake its reading, its slot, platform thread, exec and stage
  released and a resume waiting on it answered the same. The stream's end is taken under that
  watch too: a workspace that stops reading once the last frame came (a paused instance, a stalled
  disk) is cut 2 minutes after it, never holding the drop, while each write into the workspace
  moves it, so one taking the last bytes slowly is never cut. So is one whose workspace stopped
  taking it. A frame is at most 1 MiB, the host holds at most 2 MiB of a drop on its way to the
  workspace (`DropIntake.HELD`), a drop declares at most 100,000 items (32 top-level items and 256 MB into
  a session), and the Mac's cancel closes the drop's connection, so it ends a write waiting on a
  runner that takes nothing, or a wait for the answer, at once. Each drop's frames are read and its
  bytes hashed on a platform thread of its own, at most 8 by the cap, so drops hashing flat out never hold the
  carriers terminals' virtual threads run on. The client's writes on a drop connection have no
  send timeout: a slow disk is backpressure through TCP, and loss is TCP's retransmit bound.
  `DropResumeTest` (`aCancelledDropLeavesNothingAndTheHostTakesEightAtOnceAndAPersonTwoParkedOnesAmongThem`,
  `aDropNotResumedInTimeIsCutAndLeavesNothing`,
  `anExpiryThatLooksBeforeTheParkingEndedStillCutsTheDrop`,
  `aDropThatMovesNoBytesForTheIdleBoundIsEndedAndLeavesNothing`,
  `aWorkspaceThatStopsReadingAfterTheLastFrameIsCutAtTheIdleBound`,
  `aWorkspaceTakingTheLastBytesSlowlyIsNotCutWhileTheyMove`, `aDropThatKeepsMovingIsNeverCut`,
  `aResumedDropStartsItsQuietAnew`), `DropsTest` (`dropsHashingFlatOutLeaveEveryVirtualThreadRunning`),
  `FileDropTests` (`aDropCancelledWhileItsAnswerIsAwaitedEndsAtOnceSayingItLanded`), `FilesHostTest`
  (`aDropItsWorkspaceStopsTakingIsRefusedOnItsOwnConnection`), `WorkspaceDropIT` (a real full
  disk).
- **D5. Resume, and outcomes kept.** A drop whose connection is lost waits for `DropResume` by its
  128-bit transfer from the same person in the same workspace, the decision asked again; the
  answer is the position the host holds, and the client resends the entry under way and its bytes
  from there. A resume for a drop another connection still serves (a roam, a sleep, a path that
  died without a word) closes that connection and goes on once it let go, which waits as long as
  that connection's reading: bounded by the idle watch while it streams or takes the stream's end,
  and by the landing's two bounds once it lands (D3). Once a drop ends only its answer and a small timer
  entry are kept: its answer, landed or refused, for 2 minutes, a person's last 2, the answer to a
  resume, so a drop that landed while its client was away is never dropped again; the slots let go
  of its transfer and the transfer of the drop, its buffers and declared names, at its end, the
  transfer reachable only from its idle watch's pending look, for up to 2 minutes; the inflate
  buffer is made by the first deflated chunk. A host's restart ends every drop under way, as its
  process exits: none is resumable after it (a drop's reading interrupted inside a running host
  would be parked as a lost connection, which the host never does).
  `DropResumeTest` (`aResumeTakesOverADropItsOldConnectionStillServes`,
  `aResumeAfterTheDropEndedIsAnsweredAsItEnded`, `anEndedDropKeepsOnlyItsAnswer`),
  `DropSlotsTest` (`settledDropsLeaveTheirAnswersAndNoTransfer`,
  `settlingADropEvictsNoOtherPersonsAnswerNorADropUnderWay`,
  `aKeptAnswerIsForgottenOnceTheWindowPassed`), `FileDropTests`; the fleet's storage group cuts
  one without a FIN (its packets dropped both ways) and resumes it from a new connection.
- **D6. Nothing left behind.** Terminal and chat drops land under `~/.sail/drops/<session>/`,
  removed as the session or the chat ends. Each stage is recorded before it is made, as a link in
  `~/.sail/drops/.stages/` named also by its staging's process, its run working in the stage's
  folder until it works in the stage; every recorded stage no process works in, however young, is
  swept from
  that one place (never a walk of the home) by each drop's own stage run before it stages, and by
  `FileScripts.DROP_SWEEP` 5 s after the host makes a workspace's lock anew (a restart, a
  workspace stopped mid-drop; `PtySessionHost.SWEEP_AFTER`, at the host's tick, so its exec never
  runs beside the stage of a drop that came with the lock, and it runs with no drop begun all the
  same), which also removes drops folders of sessions not live and of no open chat
  (`PtyAdmission.chats`; a host that cannot read them does not sweep). A record naming no stage of the
  home's shape, or one reached through a link, is dropped and what it names kept; a stage a
  landing still works in is never swept, and a link in a stage is deleted as itself; nothing is
  swept
  while `~/.sail`, its drops folder or the records' folder is a link. A run killed at any step
  leaves nothing unrecorded: a stage not made yet, or made and still empty, is kept while its own
  staging works in its folder (it may be about to make or enter it), never for another process
  there, so a shell sitting in the workspace's root keeps no empty stage, and swept once that
  staging is gone. The sweep reads a stage's state once, then the working folders in one look: a
  staging only moves forward (its folder, then its stage, before the stage holds anything), so
  one read empty is kept while its staging works in its folder, its stage or under it, and one
  read holding anything while any process works in it or under it, whatever the staging did
  between the two reads; a stage read gone whose staging does not work there is read once more
  before its record is dropped, as a staging killed between the reads may have made it and a dead
  one makes nothing more; a record whose stage and staging are both gone (every drop landed and
  removed leaves one) is dropped with no look at all. The record is made with `ln -sT`, so a link
  put at its name refuses the staging rather than having the record written into the folder it
  points to. The staging names its stage with the shell's
  own `RANDOM` and writes its `.gitignore` with no subshell, so before `ready` it runs only
  `realpath`, `readlink` and `rm` (for a record a landed drop left), `df`, `ln` and `mkdir` twice,
  and forks three shells (`aStagingRunsOnlyTheseProgramsAndShellsBeforeItIsReady`): each more is
  felt in the time to the first byte. The record and the stage are not fsynced, as nothing else of
  a stage is.
  `DropSweepTest` (`theSweepRemovesWhatDropsLeftThatNothingEnded`,
  `aSweepRemovesNothingThroughALinkedDropsOrRecordsFolder`,
  `aStagingBeforeItEnteredItsStageIsKeptAndKilledLeavesNothingASweepMisses`,
  `aStageNotYetEnteredIsKeptOnlyWhileItsStagingWorksInItsFolder`,
  `aSweepNeverTakesAStageWhoseStagingMovesOnWhileItLooks`), `DropLinksTest`, `FilesHostTest`
  (`aWorkspacesDropsAreSweptOnceSoonAfterItsLockIsMade`), `WorkspaceDropIT` (a real workspace
  stopped mid-drop); the fleet's storage group lands a parked drop whole after another drop's
  begin swept beside its live stage.
- **D7. Read as found on the Mac.** `FileDrop` finds a placeholder iCloud has not downloaded by
  its walk's own `lstat` and fails the drop naming it, never opening it (opening one downloads
  it), and opens every other file once as it sizes the drop, so a file it cannot read fails the
  drop by name before its first byte; it opens each again as it streams, without following a link or waiting on a FIFO,
  and ends the drop naming a file that turned unreadable or whose size or time changed while it
  was read. A drop into a workspace on this Mac (its own host) is not offered before slice 5: it
  fails at once. Logs carry counts, sizes and times, never a
  name. `FileDropTests`.

**Where a session opens (`PtySessionHost.folderOf`).** One rule. A session in a container or a
workspace starts its `incus exec` in `/` on the box and its shell in the instance's own
`/home/dev/workspace`, as `sail project workspace shell` does; the folder a `Create` names is not
used for it, and the app names none (`Place.sessionCreate`, the one place a tab's `Create` is
built). A session on the box itself opens in the folder named by its absolute path, or in the
host's own home when none is named; one that is no folder here is refused naming the folder
(`PtyAdmission.Folder.onThisBox`). A session whose process does not start says so in a sentence
("Could not start session '<name>' on this box."), and what the process launcher said goes to the
host's log, never to the person. `RealRunnerTests.theAppsOwnCreateForAWorkspaceTabOpensInTheWorkspaceAndEchoes`
opens a workspace on a real host with the app's own `Create`.

**An agent started in a person's workspace (`PtyMessage.Agent`).** A `Create` may name a harness
(`agent: {harness, mode, inside}`) instead of a command, which must then be empty: the host
composes the command from the harness (`Harness.interactive(mode)`) and never runs a client's line
as an agent. A harness's modes are listed once, beside the rest of its description
(`Harness.modes()`), each with its name, its label and what it does in the harness's own words: the
first is the one it starts in until a person chooses. Claude Code's are its own start with no flag
(`default`: the project's `permissions.defaultMode`, else Auto where it is available, else Manual)
and then each of its permission modes once, passed as it names them (`--permission-mode manual`,
`acceptEdits`, `plan`, `auto`, `dontAsk`, `bypassPermissions`; its own `default` is Manual, offered
as `manual`, its alias). Each mode's words are one line of what it does to the person, never of how
the harness works inside (`HarnessContractTest`). Codex's is `full-access` alone (`--dangerously-bypass-approvals-and-sandbox`),
since its sandbox, bubblewrap, cannot start in a workspace's container
(measured with Codex 0.171's `codex sandbox` in a workspace on Ubuntu 24.04, no model turn: `bwrap:
setting up uid map: Permission denied`, and with its network cut `bwrap: loopback: Failed
RTM_NEWADDR: Operation not permitted`, for the read-only and the workspace-write sandbox alike). No mode is named anywhere else, and no client branches on one. The harness's command is
not run without a shell: the session's `bash -lc` wrapper ends in `exec <harness> <mode's args>`,
which is safe because a mode's args are fixed text of its harness, chosen by name from that list,
never a client's. Only in a workspace, and
only as its owner: the host's own refusals (`refusal`: closing, a
live session of the name, either cap, the command's size, the room) and then `PtyAdmission.agent`
(`HostLanes.Pty.admitAgent`) are asked before the workspace is entered or started. The admission
refuses, each with its code on the pty `Err` (`AgentStarts`, the decisions the route below makes
too), an asker who is not the person the workspace is labelled for, an admin who may enter it
included (`not_your_workspace`: "dock is ana's workspace, so an agent starts in it only as ana, with
ana's login."; they open a shell there), a harness the project's `agent.install` does not list
(`harness_not_installed`), and an owner with no
default stored login for it (`RunLogins.stored`, the runs' own lookup and words, with the typed
remedy `agent login <harness>` or `agent login use <harness> <name>`, and the code
`login_not_stored` on the pty `Err`, so an app acts on data). The login is the owner's, looked up by
the FDE id the workspace is labelled for, as its git tokens are; never the box's or another
person's. After the workspace is entered, `PtyAdmission.handOver` takes the workspace's lock
(`Workspaces.underLock`), reads its instance again, and refuses unless its person is still the
asker; then one `incus exec` as the dev user runs `SessionLogin.HAND` with the login's lines
(`LaunchEnv.loginLines`) on its stdin, into `/home/dev/.sail/sessions/<instanceId>/login.env`,
`0600` in a `0700` directory made fresh by `mkdir` without `-p`, which refuses a name already there,
a link included, and first removing any session directory there older than a minute. The session
runs `bash -lc` with `LaunchEnv.read` of that file (exported line by line with tracing off, the
file removed), its directory removed, a check that the workspace holds the harness's binary (else
exit 127 with a sentence), and `exec` of the harness with what `Harness.interactiveLogin` gives so
the harness keeps nothing of the login: Claude Code's API key moved
to `SAIL_ANTHROPIC_API_KEY` and printed by the session's own `apiKeyHelper` (`--settings`), since a
key in `ANTHROPIC_API_KEY` is asked about, shown as `sk-ant-…` and its last 20 characters, and
those 20 kept in `~/.claude.json`; since `CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST` ignores a helper,
that session unsets it and fixes the key's address in the same `--settings` (`env`); Codex's key
read from `CODEX_API_KEY` by a provider of its own config (`-c model_provider=sail_<id> -c
model_providers.sail_<id>={…, env_key="CODEX_API_KEY", …}`), since its built-in provider takes an
interactive key only from `auth.json`, and set empty in the shell Codex starts for its commands
(`shell_environment_policy.set.CODEX_API_KEY`, one key by its dotted path, so a project's own policy
stands), whose snapshot Codex writes, `0644`, with every exported variable. The file is withdrawn
(`PtyAdmission.withdraw`, idempotent) when the hand-over fails, when the session is then refused,
and when an agent session ends whatever happened (`ended`, beside its drops' removal); every give
removes `~/.sail/sessions`. `inside` starts the harness with nothing handed over, for a person who
signs in with the harness's own login there; Sail never holds that one, and what each harness keeps
of it (`Harness.storedLogins`: `~/.claude/.credentials.json`, `~/.claude.json` with the copies of
it Claude Code keeps in `~/.claude/backups`, `~/.codex/auth.json`) stays across the person's own
starts and goes with every strip, so a re-own (which strips before it gives), a disown and a
template build take it. A home holds `~/.claude.json` and its backups both or neither: Claude Code
started with a backup and no `~/.claude.json` says the file is missing before its welcome. The
listing, the sidecar and every event carry the harness's own command
(`["claude", "--permission-mode", "plan"]`) and `agent`, never the line that started it; no argv on
the runner or in the workspace holds a login.
A pty host that dies between the hand-over and the read leaves the file until the next agent start
there (the hand-over's one-minute sweep) or the next give (every start and re-own); removing it at
host start would take an exec into every workspace. An admin who enters a workspace watches an
agent session there until they take its keyboard, and then drives an agent signed in as its owner,
who is told (`WriterChanged`), as an admin's shell there already reaches the owner's login.

**What can start in a workspace** (`GET /v1/projects/{p}/workspaces/{w}/agents`, gated as Enter a
workspace on its owner: its owner or an admin, though an admin is then told no agent starts there;
another member is refused as every workspace door
refuses them, and a workspace the runner does not hold is not found, before any lane's refusal, as
at every workspace door: a credential that may read the project, an agent's lane or a read-only one,
learns only whether a workspace exists, which the workspaces list it may read already says).
`WorkspaceDoors.agents` answers whose the workspace is and
whether it runs (a stopped one is no refusal: a start starts it), then makes the same decisions a
`Create` of an agent makes (`AgentStarts`, first whose the workspace is: its labelled person, or on
a node the node's own person only for one no one is labelled for, never for one labelled for
someone it does not know): a workspace whose person is gone (`owner_gone`) or that is not the
asker's (`not_your_workspace`, which is what an admin sees in another person's, with
nothing offered and nothing of that person's logins) is refused whole; otherwise every harness Sail
knows is offered with its modes (`Harness.modes()`, `mode_default` the first, each with `risky`, true
for a mode that skips the harness's own permission checks entirely: Claude Code's
`bypassPermissions`, Codex's `full-access`), the kinds
of login it takes and how to make one, the person's default key of each harness the project
installs (`login`, `{name, kind}`, never answered with its value; none when they have no default,
which is no refusal: the harness's own sign-in is the other way in), with `inside` true and
`sign_in`, the harness's own sign-in (`Harness.signIn`, a `SignIn`): its `name` ("Your Claude
account", "Your ChatGPT account"), `how` it goes (the one line the New Session panel says), `more`,
what a person must do first that the line cannot hold, said on a plain line under it and only
where there is something (Codex: turning on device code sign-in in ChatGPT), and `signed_in`,
whether the workspace holds it, only where the ask says `?sign_ins=true`: the answer without it,
the one New session opens on, runs nothing in the workspace, since reading the sign-ins costs each
harness's own status (about 300 ms for Claude Code's). Read, it is as the harness's own status
command says by its exit alone (`SignIn.status`: `claude auth status`, `codex login status`), its
output never read (`WorkspaceSignIns`, one `incus exec` of a login shell as the dev user for every
installed harness, each status side by side within three seconds, the whole bounded by five, none
when none is installed), and has four answers: 0 is signed in, the exit the adapter declares for
signed out (`SignIn.signedOut`, 1 to 123) is signed out, 127, its shell's "command not found", is
the harness not in the workspace (one made from a template built before the project installed it),
and anything else (a status that times out, 124; a parser's refusal, 2) is no answer (Claude Code 2.1.332 and
Codex 0.163.0 both declare 1, measured; Claude Code's parser exits 1 for a command it does not know
as well). A harness the read finds not in the workspace is refused there as one the project does
not install is, `harness_not_installed` with `unavailable` "Not in this workspace", in the words a
session's start says there (`SessionLogin.notInstalled`, "Antigravity CLI is not installed in this
workspace: its template was built before the project installed it.", and "Start it in a new
workspace."); Sail records nothing of what a template version installed, so only the read knows,
and the quick answer, which reads nothing, still offers it until the full one lands. A chat whose
process ends 127, its command not found, says the same words in its turn's place, never an exit
code or that the next message starts it again (`ChatEnd.why`). The sheet needs Claude Code 2.1.126 or later: `claude auth` came in 2.1.41, before
which `claude auth status` is a prompt, and `claude auth login` takes a pasted code from 2.1.126. `signed_in` is said only when it was read and answered: a stopped workspace is
not started to read it, and a read that fails, or a status that does not answer, says nothing for
that harness. A client treats no answer as not known signed out: a chat sends, and its turn says
whether it was signed in. A press of + asks both side by side and opens on the quick answer; the full one, once it
lands, replaces the panel's whole model (`NewSessionPanel.read`, `NewSession.reading`), a refusal
it says included, the choices made meanwhile kept where they are still rows, and only while the
panel still shows that press's quick answer (a key stored since is newer); one that fails leaves
the quick answer. Start never waits on it.

Where a harness chats inside its own sign-in, `chat.sign_in` says how a chat signs a person in
(`ChatSignIn`): the `word` typed in a chat that opens the sign-in instead of being sent (`/login`),
`how` (New session's line for a chat: "You sign in when the chat opens."), the
sign-in sheet's `line`, and the `hosts` its sign-in page's link is on (Claude Code: `claude.com`,
and `platform.claude.com` where its settings force a Console account), the only links the app
opens from the sheet's terminal, `https` on one of them exactly. The sheet is a terminal of a
sign-in session: a `Create` whose agent says `sign_in` (the agent's fourth field on the wire and in
the sidecar, `agent_sign_in`), in no mode and with nothing handed over, which runs
`SignIn.command` (`claude auth login`) under `timeout -k 10s --foreground 15m`, saying so when the
15 minutes end, and says not installed, exit 127, where the workspace's template predates the
harness, as an agent's session does, in the same words. The sessions listing says `sign_in` on such a session's `agent`, so no client adopts it as
a terminal. The sheet closes once its session ended and a fresh read says signed in, or gives no
answer after a sign-in that exited 0; then each message that waited is sent. A
harness the project does not install carries `harness_not_installed`, `unavailable` beside it ("Not
installed in harbor", the few words a list row says, declared with the refusal it shortens in
`AgentStarts.OfferRefusal`, which takes no refusal without them) and `inside` false.
`GET /v1/agents` says each harness's `sign_in` (without `signed_in`) and `kinds` from the same mapping
(`HarnessWaysIn`). Every
harness has exactly two ways in, its own sign-in or one stored key (`HarnessContractTest`), so a
later harness is one adapter and no client change. Each refusal is the API's error shape (`code`,
`message`, `action`, `remedy`).

**A chat** (`ChatHost` over `ChatLaunch`, `ChatProcess` and `ChatLog`, kept in `ChatStore`) is a
session the server holds for a person with an agent in their own workspace, with no pty.
`POST /v1/projects/{p}/workspaces/{w}/chats` `{"harness", "mode", "inside"}` answers `201
{"session"}`, an id from `Ids`; it is admitted as a pty `Create` of an agent is, through the same
`HostPty.admitWorkspace` and `admitAgent` (`AgentStarts`, `RunLogins`), so its refusals are theirs
word for word, and only a harness with a chat form (`Harness.chat`), in one of its chat `modes`
(`Harness.Mode.named`). Nothing starts then. `POST /v1/sessions/{id}/chat/messages` `{"text",
"client_id", "attachments"}` (the words, or what is attached, or both: "Files attached to a chat"
above) logs the message and answers `{"seq", "queued"}`: with no process
holding the chat's conversation, it starts one as an agent start is signed in (`admitAgent`,
`enterWorkspace`, `handOver` of the login file the launch reads and removes, `withdraw` when the
process ends), `AgentProcess` over pipes in `~/workspace` with the argv `HarnessChat.argv` gives
(never a shell), resuming the conversation the harness last named in the mode it last said (its
first chat mode when what it said is no mode's name a launch may pass); a message said while a
turn is open, while an earlier one waits or while the process is ending is `queued`, held in the
log past the chat's `handed` mark, and handed when the turn ends (a `delivered` item names it) or by
the next process. A message is handed at least once: marked handed after the harness took it.

**A harness's wire.** The host speaks a chat's harness only through the wire `HarnessChat.wire`
makes for each process, from the launch its argv was made from (`HarnessChat.Wire`): the lines
written before any other (`opening`; none for Claude Code), what each line the harness writes says
(`read`, a `HarnessChat.Heard`: the items a person is shown, how a request among them is answered,
`HarnessChat.Asked`, the conversation and mode it named, whether it began a turn, whether its turn
is to be stopped, and lines written back at once), and the lines that hand it a message (none while
it is not ready for one, as a JSON-RPC harness before its handshake answers; the line that makes
it ready writes them), stop its turn and change its mode. Where a turn begins and ends is the
wire's to say: Claude Code's (`ClaudeCodeWire`, over `LiveStream`, `LiveChat` and `LiveReply`)
begins one at each `init` and ends it at its `result`, and a host opens one as it hands a message.
No class of sail-infra but the room's live members (`LiveMembers`) depends on a class of Claude
Code's, and no chat class of the host (each `Chat*` of the api package) names a harness
(`ArchitectureRulesTest.aChatsHostSpeaksAHarnessOnlyThroughItsWire`),
and `ChatRpcTest` runs a turn of a test-only JSON-RPC harness (a handshake before the first
message, request ids, a turn its prompt's response ends) through the host as it is. Every line is
decided under the process's monitor (an answer is logged and its request taken out before its line
is handed) and written by the process's one writer (`ChatWriter`), on a thread of its own, in the
order handed, never under the chat's lock or the monitor: at most 64 lines and 4 MiB wait, and a
line past either, or after one the harness did not take, is refused at once, as a write the harness
refuses is; a line whose taking Sail cannot record (a store write that throws) is refused too, the
first, so its process ends at once and its turn is cut saying so ("Claude Code was restarted; your
message was sent again."): a message's taking says its turn open, then marks it handed with its
`delivered` item in one transaction, so a message not recorded whole is handed to the next process;
however many lines are refused, the process is ended once; a caller waits for its own
line at most `ProcessEnd.Grace.afterInt`, then goes on; stdin is closed only after the lines handed
before the close; and a line the harness has not taken `ChatTiming.stopBound` after its write began
(never counting the time it waited behind others) ends the process, its turn cut in that line's
words (an answer's "…did not get your answer…").

**Codex's chat.** `CodexChat` runs `codex app-server`, one process a chat, and `CodexWire` speaks
its JSON-RPC lines: `initialize`, then `initialized`, `model/list` and `thread/start` (or
`thread/resume` for the conversation a launch names), always `approvalPolicy: never` with `sandbox:
danger-full-access`, the terminal's one mode, in which 0.163 was recorded asking nothing; a request
it did make is refused at once and said as unreadable. A message said before the thread is named is
held, and asks nothing while the opening is unanswered; a turn is `turn/start` … `turn/completed`,
whose status says completed, interrupted or failed (an HTTP 401 or `unauthorized` is a refused
sign-in, `usageLimitExceeded` a limit, resetting when `account/rateLimits/updated` last said). Its
words stream (`item/agentMessage/delta`). A stop is `turn/interrupt` only once `turn/started` was
heard: before that Codex was recorded refusing it and running on, so the wire writes nothing and
asks as the turn starts (`Wire.interrupt` and `Wire.mode` may write no line; a mode change in its
one mode writes none). A retry (`error` with `willRetry`) and a compaction are the neutral notices;
reasoning, plans, sub-agent calls and every item or notice not named are no row. A search is a row
at its end, since its start names no query. A model has no request of its own: it is checked
against `model/list` and rides the next `turn/start`. A stored key is handed as the terminal's is
(`Codex.providerOptions`, an id drawn for the launch, which a resumed thread is told, since Codex
refuses a thread whose provider is gone); `HarnessChat.Launch.stored` says whether one is. Whether
a chat may run on the workspace's own ChatGPT sign-in or on a stored key only is one line,
`CodexChat.TAKES_WORKSPACE_SIGN_IN`. Recordings: `sail-core/src/test/resources/ai/singlr/sail/harness/codex-chat/`.

**Antigravity's chat.** `AntigravityChat` runs `agy acp`, one process a chat, and `AntigravityWire`
speaks the Agent Client Protocol: `initialize` offering no file system and no terminal (agy reads,
writes and runs in the workspace itself), `authenticate` with `gemini-api-key` when the launch is
handed a stored key (`HarnessChat.Launch.stored`; agy reads it from its environment), then
`session/new` in the workspace or `session/resume`. agy's headless stream (`agy -p`) is never used:
1.5.24 ends its session at an answer to a request, so it cannot ask a person anything. A session
refused with -32000 ("Authentication required") is the workspace's sign-in not made
(`ChatItem.SignedOut`). A message said before the session is named is held; a turn is one
`session/prompt`, ended by its answer (`stopReason`, usage); words, tools and mode changes arrive as
`session/update`s. A request to make a call (`session/request_permission`) is a person's card,
answered with the option of the kind the decision names (`allow_once`, `reject_once`): agy offers
nothing always, and a denial's words have no place in the protocol. A stop is `session/cancel` with
every request still open answered `cancelled`, as the protocol requires, written as one text of
several lines. agy resumes a session in its own default mode (recorded), so the wire sets the mode
the chat was in once the session is named. Models are listed but not offered: no choice of one was
recorded. Any other request of agy's is refused at once and said as unreadable. Whether a chat may
run on the workspace's own Google sign-in or on a stored key only is one line,
`AntigravityChat.TAKES_WORKSPACE_SIGN_IN`; Google's terms permit wrapping the unmodified harness in
another interface over this protocol (2026-12-01). Recordings:
`sail-core/src/test/resources/ai/singlr/sail/harness/antigravity-chat/`.

**One conversation, one process.** Every process of a chat writes its pid to one place, the chat's
own folder (`AgentUnit.chat`, `~/.sail/chats/<session>/`), and the chat is marked `launched` from
just before its start until its exit is known. Only a send, or the delivery of a waiting message,
starts a process, under the chat's lock and through one function (`ChatHost.holder`), which uses
the process of this sail that holds the chat or starts one; every start first halts whatever
process that pid file names (`ProcessEnd.halted`, which a live member left from before a restart
is halted by too: signalled, and gone only on the container's answer), marked `launched` or not,
since a client's exit does not prove its process gone, and nothing starts until it is proved gone
(`409 agent_already_running` meanwhile); a turn left open is cut before the process starts. A pid
is signalled only while it names the process the wrapper started: the wrapper, a plain `sh` that
runs before any login profile, records the process's start (`/proc/<pid>/stat`) beside its pid
(`AgentUnit.startPath`) before it writes the pid, and starts nothing when it cannot (its steps are
chained with `&&`), then `exec`s the login shell that reads the launch file and `exec`s the agent,
which keeps the pid and the start; a handle whose client has exited signals nothing, since the
pid file may by then name the next process. The halt is one script
in the container (`AgentSession.killStarted`) that compares that start with the process at the
pid before TERM and again before KILL, and whose printed word alone is believed. A pid the box has
since given another process, after a restart of the box or the workspace, or a live pid with no
record, is never signalled, and the process the file was written for is gone (its pid file
cleaned); a run of the script that failed or said nothing proves nothing, so nothing is removed
and the chat stays `launched`. However a process's reading stops, an end of output or a failure,
it takes no message from then on (one sent waits for the next process) and is ended (stdin
closed, INT, TERM) unless its exit is known. An end marks its chat ended under the chat's lock, so
a process starting for it is found and ended; it waits for that end outside the lock. At sail's
start, before the API serves anything, `ChatHost.start` halts every process left over and cuts
the turn each held (`told` why, rows closed as unread, every request `withdrawn`, `interrupted`);
once it serves, `ChatHost.deliverWaiting` delivers, on a thread of its own, each chat's waiting
messages with a process started as its opener (admitted as any start; a refusal is said in its
words and the messages keep waiting), leaving alone a chat a process of this sail already holds,
which hands them as each turn ends. Both take up `ChatHost.AT_ONCE` (8) chats at a time, and both
are safe at any time, since a chat's process is looked for and started under its lock. A process left over that its workspace does not answer for is asked
again each sweep and before the chat's next start. When a process ends and messages wait, the next
is started for them if the ended one took any; one that took none says so. A turn's end and a cut
are each one write with the turn closed, so a crash never logs either twice; a turn's end closes
its rows with no result and withdraws its requests still open.

`GET /v1/sessions/{id}/chat?after=<seq>` answers `{"items", "ended"}`, each item `{"seq", "at",
"type", ...its fields}` as `ChatWire` writes a `ChatItem` or Sail's own (`message`, `delivered`,
`told`), at most 500 after `seq`, and past the first at most 1 MiB of them, at once, else as soon
as one is logged in that chat or 25 seconds pass; it never starts a process. `ended` is true only
with an ended chat's last item, once its process is known gone, so a reader that stops there has
everything. An item is at most `ChatStore.MAX_PAYLOAD_CHARS`, which every reader parses within.
`POST /v1/sessions/{id}:end` answers 204 once the chat is marked ended (it takes no message, `409
conflict`) and its process ended (`ProcessEnd`: stdin closed, then INT and TERM, each under
`ProcessEnd.Grace`, which the live member's end uses too); the chat's folder in the workspace goes
with its process. Every route declares Use a workspace and is decided on the chat's workspace for
its opener alone: any other caller, an admin included, and an id of no chat, are `404 not_found`
"There is no chat <id> of yours here.", so an id grants nothing. Every item is logged
(`chat_items`) before it is read; text is gathered over `LiveMembers.DELTA_WINDOW` into one item a
block. A request is held until its person answers it or the harness withdraws it, however long that
takes (below); a turn Sail asked to stop that has not stopped `ChatTiming.stopBound` (five minutes)
later has its process ended, and so does a process that has not taken a line Sail wrote it that
long after. A request the harness's reader could not read whole is refused at
once by its id, or, naming none, the turn is stopped. The sweep (every 60 seconds) erases chats
ended more than 30 days ago, asks again after processes left over, ends a process whose chat was
erased, and ends a process idle past the project's `max_idle` with no turn open, deciding and
closing its stdin in one step under the guard a turn starts under, so no message is handed to it
and a turn it begins itself after is never cut. `chat_sessions` and `chat_items` are box-local and
never synced; a chat goes with its opener (the roster's cascade), its workspace
(`WorkspaceDoors.delete`, and the command line's) and its project (`project destroy`, whether or
not its container was left, and `Erasure`).

**A thread's conversation.** A row of `chat_sessions` whose `thread_id` is non-null holds an
agent's conversation in that messaging thread, with `opener` set to the thread's owner (the unique
partial index `idx_chat_sessions_thread` allows at most one open conversation per thread). A
person's own chat routes, listing and pty door (`ChatHost.yours`, `ChatListing`,
`HostLanes.Pty.chat`) refuse any chat with `thread != null` exactly as for no chat at all;
`HostLanes.Pty.chats` still counts it among a workspace's open chats, so its folder there is kept
as any open chat's is.
`ChatHost.forThreads()` builds `ChatOfThread`, the package-private seam (`open`, `say`, `stop`,
`end`, `sent`, `items`, `openSession`) that shares `ChatHost`'s own `hand`, `stop` and `finish`
paths and `ChatLaunch.asPerson`/`admit`. `ChatLogs` holds the log factory, the readers' long poll
and one `ChatLog.Tap` (`host.logs().setTap`, installed before `ChatHost.start` so restart cuts are
heard): `ChatLog` notifies the tap under its monitor (`said` before gathering, `opened` inside
`opens`'s transaction, `ending` before a turn-ending or cut write begins while no transaction is
held, and `closed` inside `turnEnded`/`cut`'s transaction).

**Answering a chat's agent** (`ChatAnswers`, reached through `ChatHost`'s one seam: the chat's lock
and the process this sail holds for it, `live.get`, never `holder`, so none of its routes starts a
process or waits on one). Each process holds every request a person can answer (a `permission`,
`question` or `plan` item) as its wire answers it (`HarnessChat.Asked`; Claude Code's holds its
whole step, input and the harness's own suggestions included), keyed by its id under the process's
monitor, until it is answered, withdrawn, its turn ends or the
process ends; an `unreadable` request is never held. `POST /v1/sessions/{id}/chat/requests/{request}`
`{"decision", "message", "answers"}` (`allow`, `allow_always`, `deny`, `answer`; no other field)
logs `answered {request, decision, message?, answers?, by}`, takes the held request out and only
then hands its answer to the process's writer (its `HarnessChat.Asked`: for Claude Code one
`control_response`, `LiveReply.reply`), and answers `{"seq"}` (an answer whose log write
fails leaves the step held, so its retry is the one): an allow hands back the
step's own input, `allow_always` its own `permission_suggestions` exactly and only when its item
offers an `always` (`HarnessChat.always`, the one decision for the card and this gate; never for
a Bash request whose command holds `>` or `<`, nor a Bash rule whose text does, inside quotes too,
whatever rule is suggested: Claude Code 2.1.332 asked again for a command writing through `>` with
a kept rule that allowed it, exact (`chat-probe6`) or a prefix with no `>` that it suggested itself
(`chat-probe7`), in its own process and in one that read the rule at start, while a kept prefix
rule did let a command through that does not redirect, so a prefix card says it does not cover a
write through `>`; the refusal, `HarnessChat.noAlways`, says which of these withheld it), a denial
the person's words untrimmed (at most `CONTENT_CODE_POINTS`, else "The person did not allow this."), and an answer
one per question by its exact text, labels of its own choices joined by `", "` as Claude Code reads
them, or the person's own words (`chat-probe5` 02, 03).
A request this sail's process does not hold is refused from what the log says of it
(`ChatLog.about`): never asked here, an `unreadable` one included, `404 not_found`; answered,
`409 request_answered` "You answered this at HH:MM:SS UTC: <decision>."; otherwise, as when its
process is ending, no longer read or its turn being stopped, `409 request_withdrawn`, in the words of
the chat's harness ("<harness> no longer waits for this answer…"). Claude Code drops a
second answer and one to a request it cancelled without a word (`chat-probe5` 04, 05), so this
refusal is the person's only signal. A write the process does not take is said in the cut of the
turn ("…did not get your answer…"), and `ChatLog.open` counts `answered` as closed, so a request is
read pending, then answered or withdrawn, never both: a withdrawal the harness sends for a request
already answered is not logged. `POST /v1/sessions/{id}/chat:interrupt` writes one interrupt while a
turn is open on a process that takes it and answers `{"stopping": true}`, again while that stop is in
flight with nothing written, and `{"stopping": false}` with no turn or no process. `PUT
/v1/sessions/{id}/chat/mode` `{"mode"}` takes only a chat mode (`Harness.Mode.named`, so never
`bypassPermissions`, 422) and only between turns (`409 turn_open`): with a process that takes it, it
logs `mode_set {mode, request, by}` and writes `set_permission_mode` naming that request, which the
harness answers with `mode_changed` or a `refused` naming it (`chat-probe5` 01); with none, or one
ending, it logs `mode_set {mode, by}` and keeps the mode the next start launches in, and a process
that is ending no longer sets the mode in force. Only an answer writes an allow: no time, restart,
error or process end does.

**A chat's model.** A harness that has models to choose lists them through its wire, and no other
does: Claude Code's wire opens every process with `initialize`, whose answer names the models the
sign-in may use, logged as `models {models: [{name, label, about, resolved}]}` (at most
`LiveChat.MODELS`, and only names a launch may pass on, `HarnessChat.Launch.isModel`). `PUT
/v1/sessions/{id}/chat/model` `{"model"}` takes only a name the chat's last `models` item lists
(422 otherwise, so a chat whose harness listed none takes none, and a client's word never reaches a
command line or the harness unchecked) and only between turns (`409 turn_open`): with a process
that takes it, it logs `model_set {model, request, by}` and writes `set_model` naming that request
to the same process, which keeps its conversation; the harness answers it done, logged as
`model_changed {model}`, or with a `refused` naming it, the model before staying (probe of
2026-12-04, recordings 17 and 17a); a process that ends having neither taken nor refused the last
model asked of it logs `model_changed` at its end, so the next starts on what the person was shown;
with no process, or one ending, it logs `model_set {model, by}` and `model_changed`. A `models`
item equal to the chat's last is not logged again, and a refused `initialize` is no item. A chat opened with `"model"` (the person's last choice
for the harness, a model's name by its shape alone since no process has listed any yet) logs
`model_changed` at its open. Each process starts on the chat's last `model_changed` (`--model`),
none while no one chose. Nothing of this is kept beside the log: `chat_sessions` is unchanged.

**A chat in its workspace's listing.** `GET /v1/projects/{p}/workspaces/{w}/sessions` answers the
terminals as above, each `"form": "terminal"`, and the caller's own chats in that workspace
(`ChatListing`, which reads `ChatStore` alone), each `{"name", "form": "chat", "live", "state",
"opener", "agent", "created_at"}`: `name` is the id its chat routes take, `live` is false once it
ended, and it has no `attached`, `writer` or `command`. The two are one list, newest `created_at`
first, then by name (`WorkspaceSessionsResponse.NEWEST`). On a box with no terminal door (no
`terminal-listen`) the listing is the caller's chats alone, since a chat needs no terminal door;
with one, its host is asked first, and its refusals, an unreachable host's too, refuse the whole
answer, never a partial list, because a list that silently left out live terminals would say they
are gone. A chat is listed to its opener alone, an
admin included, and to no credential that acts for no person (`Access.attendee`); open ones, and
ended ones for 10 minutes (`ChatListing.ENDED_KEPT`, as an ended terminal), at most 200, newest
first; an older one's log is still read by its id. `state` is read from the log alone, so no
process is asked or started and no lock taken, and whether a process holds the chat is never a
state (an idle end is not seen): the first that holds of `ended` (`ended_at` set), `needs_you` (a
turn open and `ChatLog.open` holds a request), `working` (a turn open), `error` (of `failed`,
`signed_out`, `interrupted` and `turn_ended`, the last two are `failed` then `turn_ended`),
`needs_you` (the last two are `signed_out` then `turn_ended`: the turn found the harness's own
sign-in missing), `your_turn` (a turn ended otherwise, stopped or cut) and `idle` (no turn yet). A
`signed_out` item (`ChatItem.SignedOut`) is logged in place of a turn's failure where the chat runs
inside its person's own sign-in and the harness refused it (`Failed.inside()`): "Not logged in",
or "Failed to authenticate" with no status, which a sign-in that lapsed while the process lived
answers, are both a refused login (`LiveStream.loginOutcome`). A terminal row carries no `state`. A chat
row's `title` is the first line with words (a letter, number, punctuation or symbol) of the person's
first message, queued or not, each run of whitespace, control characters and bidi embeddings,
overrides and isolates one space, cut on the last whole word within 80 code points
(`ChatListing.TITLE_MOST`), or on the last whole grapheme when one word is longer, and absent while
they have said nothing; it is read from the first 1,024
characters of that message (`ChatListing.TITLE_READ`) in the query that lists the chat, so the
listing makes no query more, and it is only the opener's own words shown back to them.

**Which harness chats, and who starts in Chat.** Each offer of the agents route carries `forms`
(the forms its harness has, `Harness.forms`, less a terminal on a runner with no terminal door:
`["terminal", "chat"]` for Claude Code, `["terminal"]` for Codex, where a terminal door is) and, for a harness that chats, `chat` `{"modes", "mode_default",
"inside"}`: `HarnessChat.modes` in the words a person reads, its first, and `inside`, the offer's
`inside` and `HarnessChat.signsInInside` together, the one switch for whether a chat may use the
sign-in a person made inside their workspace, which Sail never holds, copies or relays (true for
Claude Code, the owner's stated default for internal staff). On a runner with no terminal door (no
`terminal-listen`) each offer holds only the forms it opens (`AgentOffer.forms`), Claude Code
and Codex `["chat"]`, an offer left with none (a harness with no chat) is not offered, and an answer left with no offer says once
why as its `refusal`, in the ticket route's own `terminal_not_offered` words
(`TerminalTickets.notOffered`). The answer says at its top level whether this runner opens a
terminal at all (`"terminal": true|false`, the router's door, refused answers too), for what is no
offer (a Shell, a shell beside a chat); a chat's open of a harness with no chat says "…; start it in
a terminal." only where it does, and "… has no chat form." where it does not, by the same
`AgentOffer.opens`. A chat's open reads the same seam
(`ChatLaunch.form`): a harness with no chat form is refused, and while the switch is off an
`inside` open is `422` "Claude Code's chat takes your stored API key here, not the sign-in made in
the workspace."; a stored key is always offered (`kinds`). `GET /v1/me/preferences` answers
`{"session_form"}`, `chat` for a person who never set it, and `PUT /v1/me/preferences
{"session_form"}` sets it to `chat`, `terminal` or `both`; any other value is `422` "session_form
is chat, terminal or both.", any other field `422` "A preference names only session_form.", and
anything else under `/v1/me/` is answered as no route. Both decide Keep preferences on the caller's
own (`PreferenceOperations`): every person, a viewer too, and no agent or container credential; a
credential that acts for no person holds none (`403 forbidden`). The preference is a box-local row
(`preferences`, `PreferenceStore`), never synced, erased with its person (the roster's cascade): a
person using two boxes sets it on each.

What a command the agent runs can read, measured with fake keys on Claude Code 2.1.327 (its Bash
tool's `env`, against a stand-in API) and Codex 0.170: a run's key, in `ANTHROPIC_API_KEY`, or an
`ANTHROPIC_AUTH_TOKEN`, is in none of Claude Code's commands' environments, but the interactive
API-key session's `SAIL_ANTHROPIC_API_KEY` is in every one (2.1.329 had `ANTHROPIC_API_KEY` there
too, so the scrub is Claude Code's to keep or drop); Codex's shell commands get `CODEX_API_KEY`
empty, and its policy governs only that shell. Every process in a workspace is the dev user, so any
command, any session there and an admin's shell in it can read a running harness's own
`/proc/<pid>/environ`, the login included, as they can the owner's git token. Claude Code's
`CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1` is no remedy in a workspace: it runs every command in its
bubblewrap sandbox and forces the default permission mode, and in an Incus container on an Ubuntu
24.04 host bubblewrap is refused a namespace (`bwrap: Creating new namespace failed: Permission
denied`), so every command fails; without bubblewrap and `socat` Claude Code does not start. On a
host where the sandbox runs, the scrub does remove `SAIL_ANTHROPIC_API_KEY` from a command and hides
Claude Code's `environ`; the session's `apiKeyHelper` still reads the key. A file the helper reads
instead of the variable would keep the key out of what a command inherits but not out of what it
reads (the same user `cat`s it), and would have to live for the session, since the helper runs again
every five minutes and on a 401, so the variable stays. Sail adds no permission rule to an
interactive session: what the agent may do is the project's to set in its own
`.claude/settings.json` or `config.toml` (deny rules, Codex's `shell_environment_policy`), with the
mode the person chooses.

**The terminal host on a person's own machine.** `sail _pty-host --local` (`LocalPtyHost`) is the
same host wired for the account it runs as, with no server: the native app starts it, in a
session of its own, and a client speaks the same frames to it as to a box. `LocalPtyHostTest` holds each rule
below through the real host on a real unix socket and real ptys; `LocalPtyHostProcessTest` holds
them of the process an agent runs.

- **L1. One host, two wirings.** `PtySessionHost`, the frames, the ring, the shim and the spawn
  chain are the server's. The local wiring fills the same seams: `LocalPtyAccess` is its
  `PtyIdentity.Resolver` and `PtyAdmission`, `PtyEvents.NONE` its events, a `Handoff` with no
  descriptor store and the binary's own `_pty-child` its shim, a `Network` with no door its
  listener. Only what a session runs in differs (`PtyAdmission.folder`): the server takes the
  folder as named, with a login `bash`.
- **L2. Only this person.** The socket is `~/.sail/local/pty.sock` in the home the account
  database names, the one source of that home. Before anything is made there, each directory down
  to it is checked, read without following a link, by the rule ssh's StrictModes applies to
  `~/.ssh` and its parents: the home and `~/.sail` must be directories the person owns (the home
  may be root's) that no one else may write, though others may read and search them; `~/.sail/local`,
  created owner-only when absent, must be the person's and open to no one else at all. Otherwise
  the host refuses to start, naming the path, its owner and mode and the fix: `chmod go-w` for a
  home or `~/.sail` others may write, removal for `~/.sail/local`, a link or a file. What the host keeps in
  `~/.sail/local` (`sessions`, `pty.lock`, `pty.sock`, `new.sock`) must then be of its own kind and the
  person's, read without following a link, or the start names it and says to remove it. A `chmod`
  the host cannot make is an error. There is no TCP door. A blank token is the account's person, resolved as a box's own
  person is (`RoleRule.Credential.box`, with no roster to consult), and every other token is
  refused. The directory's mode keeps every other account from both sockets, and a connection
  that reached one all the same is refused in words before its hello, or its request, is read: the host
  asks the system which account made it (`LocalPtyAccess.admit`, the JDK's `SO_PEERCRED` option,
  which is `SO_PEERCRED` on Linux and `getpeereid` on macOS) and serves only the one it runs as,
  by the name the account database gives that user id. Attaching, killing and listing ask `Access`
  as the server's host does, and opening asks whether that person operates this machine, so the
  open decision (`openRefusal`) is the server's, unchanged. The one other credential is the
  dispatch token the host mints beside its socket at each start (`pty-dispatch.token`, mode 0600
  in the owner-only directory, so only the person can read it): its holder may list every session
  and end one (yield), and may neither open nor kill one.
- **L3. No store, no Incus, no network.** The local host opens no database, runs no `incus`,
  binds no port and dials nothing. `LocalWiringSweepTest` follows every call, field, lambda and
  method reference from the local wiring and `PtyHostCommand`'s local branch through Sail's own
  classes, and every method a class it makes overrides of a supertype, so a call through a JDK
  interface is followed too, stopping at the shared host and pty layer; it holds that nothing it
  reaches names such a type, but what `RoleRule` names of the roster it is given as none and of a run's
  credential the local door never presents. A running host leaves its data directory empty and
  holds no internet socket.
- **L4. A session is a process in a folder.** An open naming a project or a room is refused,
  saying the local host opens folders. The folder must be an absolute path to an existing
  directory the person may enter, refused before any process starts, and is run in once
  resolved. With no command, a session runs the account's login shell from the account database
  (`Account`, `getpwuid`, never `$SHELL`) as a login shell, whose own start-up builds `PATH`; a
  login shell that cannot be run is refused at start. Its environment holds `HOME`, `USER`,
  `LOGNAME` and `SHELL` from that entry, `TERM`, and a UTF-8 character type: the host's own when
  the first of `LC_ALL`, `LC_CTYPE` and `LANG` it sets names a UTF-8 locale the C library has
  (`Locales`), else `C.UTF-8` where it has that, else `en_US.UTF-8`, as `LANG` and as each of the others the host
  sets. That is what a terminal emulator's login gives, since a service starts with almost none.
  The shell's own start-up may then set its own, as the person's profile does in any terminal.
- **L5. Sessions outlive their clients, and their host's binary.** A stop (`SIGTERM`) hangs every
  session up, reading each terminal to its end, since on macOS a session leader's exit waits for
  that, and then deletes the sessions' transcripts and sidecars; the next host has a new boot id.
  A host is replaced by another binary without ending a session: `sail session handover <binary>`,
  run through the binary the host is, asks it on a socket of its own beside the terminal's
  (`~/.sail/local/new.sock`; one line each way, spoken only between a binary and its own host, so
  no part of the terminal's wire and nothing a client mirrors). The host refuses in words, changing
  nothing, when a client is attached to any session, and when the binary is not named by its
  absolute path, is not a file the person owns that no one else may write (read without following
  a link), or does not answer `--version` with exit 0 within 10 s, which shows this machine runs
  it. Otherwise it hands its sessions off as the server's host does on a restart
  (`PtySessionHost.handoff`) and runs the binary in place as `_pty-host --local`
  (`InPlace.become`, `execve`): the same process and pid, each session's shim still its child, and
  every descriptor past its standard streams closed but the lock's and each live session's master, which it names to the
  binary in `SAIL_PTY_HANDED` (`<pid>,<lock>,<session>=<descriptor>,…`, read only by the process it
  is addressed to and never passed on to a session). The binary adopts them by the server's own
  path (`adoptInherited`): the same sessions under the same ids and the same boot id, each ring
  replayed to whoever attaches next, a command's exit status read from its shim's file and the
  shim collected. What a session printed meanwhile waits in its terminal. An ended session is not
  carried. If the system will not run the binary, the host says so to whoever asked and runs its
  own binary again the same way, adopting its sessions back. `sail session handover` exits 0 once
  the host has let go of its sessions and the system has started the binary as that process,
  which is serving a moment later, when its socket answers and it has printed its `serving` line;
  it exits 1 with the host's words otherwise. A client that attaches as the host is asked is cut
  with it and attaches again, and a `SIGTERM` that arrives while the host is becoming the binary is
  lost with the image it was sent to. A host that crashes ends its sessions. A host with
  no live session and no connection for five minutes stops as on `SIGTERM` and exits 0
  (`LocalPtyHost.idleAt`, on the process's timer). `LocalPtyHostProcessTest` holds the handover and
  the idle exit of real processes, `LocalPtyHandoverTest` each refusal's words, `InPlaceTest` the
  lock and the `execve`.
- **L6. The server wiring is untouched.** Without `--local`, the host is wired as before, and
  answers as before but for two changes to what both wirings share: a session ends with a hangup
  first (on a close, a kill, a dispatch displacing it and the sweep reaping it), so the background
  jobs of an ended interactive shell end with it; and a host that cannot make its socket's
  directory owner-only refuses to start. What the handover added to what both share changes no
  answer of a server's host: a hand-off names the masters of its live sessions alone (an ended
  one's is closed, and the store never held it), an adopted session's shim is collected if it is
  the host's own child, which a server's never is, and a resolver may refuse a unix connection by
  who made it, which the server's does not.

One host serves one person: it holds `pty.lock` in its directory for as long as it runs, so a
second exits saying where the first serves, and one that finds the lock free, its holder dead,
replaces the socket. The lock is taken before the socket is touched and let go only after the
socket and the sessions' files are gone, so a successor started while its predecessor is still
stopping is refused. The lock is `flock`'s, on a descriptor of the host's own (`InPlace.claim`),
so it is held by that descriptor alone, a second claim in the same process is refused as any
other's is, and it rides across a handover without ever being free. A socket path longer than 102 bytes (macOS's 104-byte `sun_path`, less the two the JDK
keeps) is refused at start, naming the path and the limit. `sail _pty-selftest` starts a local
host, opens a session in a folder, has a line evaluated, detaches, attaches again and stops
(`local-selftest: ok`), then, last, has a host with two sessions become a copy of the binary in
place and goes on as that copy: it adopts both, reads back what each printed, ends one with exit
7 and reads that status, and finds its shim collected and no stopping signal blocked
(`handover-selftest: ok`), which is where the native image and the hardened runtime are held to
the `execve`; and `ci/check local-host`, beside it in the native smoke test and the
release's, runs the binary's own `_pty-host --local` in the runner's home: it says it serves, a
second exits 1 naming it, and `SIGTERM` stops it with exit 143, leaving only its lock.

**Pairing.** Mast reaches a box as an FDE with one string, the connect code, which `sail fde
pair <handle> --host <ip-or-dns>` mints and `sail fde unpair <handle>` revokes (`FdeCommand`).
It is no third identity door: the code carries an ordinary API token bound to the FDE, so
`RoleRule` decides what it may do as for any token. What it adds is a login. Mast needs a
`direct-tcpip` channel to the API on loopback, a `direct-streamlocal` channel to
`~/.sail/pty.sock` and one `exec`, all three of which the `sail` gateway user's
`command="…",restrict` lines forbid, so a paired Mast logs in as the box's operator: the account
`sail-api` runs as, root on a SYSTEM-mode box. The command runs as that account, and the
operator's login and home are the JVM's `user.name` and `user.home`.

- **C1. One string is the whole setup.** The code is `sail1.` followed by unpadded base64url of
  one JSON object: `v` (1), `handle`, `email`, `host`, `port` (22), `user` (the operator's
  login), `host_key` (the box's `/etc/ssh/ssh_host_ed25519_key.pub`, type and blob, which Mast
  pins), `key` (an OpenSSH private key made for this pairing), `token` and `server` (the API's
  loopback address, which Mast forwards to). Mast asks for nothing else. The prefix names the
  format; `v` is for the next shape.
- **C2. The box mints it once and shows it once.** The key pair is made by `ssh-keygen` in a
  temporary directory that is gone before anything else is written, and the token's plaintext
  exists only in the code. What stays is what verifies: the public key line in the operator's
  `authorized_keys`, the token's hash, and the pairing's record (`fde_pairings`: the public key
  and the token's name, box-local, removed with its FDE).
- **C0. A code is minted only for the box's own FDE.** Its login is the operator, who reads
  the whole database, every container and every secret here, so `pair` refuses any handle but
  the box's sync handle before it writes anything, naming the box that FDE pairs on: its own,
  set up with `sudo sail init --main <main>` (`requireOwnFde`; a box with no sync handle names
  `sudo sail host config set sync-handle`). Main and a node both pair their own FDE.
- **C3. A pairing is revocable in one command, and leaves no trust behind.** One seam
  (`PairingRevocation.revoke`) revokes every pairing, for `sail fde unpair <handle>`, `sail fde rm`,
  a re-pair and the upgrade: it removes every key line the pairing made from the operator's
  login, then the pairing's key from the `authorized_keys` of every account whose home is under
  `/home` in every container of the box, running or stopped (`ContainerAuthorizedKeys`, `incus
  file pull` and `push`; virtual machines are left out: sail provisions none, and a stopped one
  serves no file). The accounts come from each container's `/etc/passwd`, never from the
  catalog; a line goes
  only when its key type and blob are the pairing's, so other keys stay, whatever their comments
  or options mention. Then the workstation key file goes when it holds that key (a file that
  cannot be read fails the revocation; only a missing one holds nothing), and last the token
  its record names is revoked and the record deleted; it is idempotent and says what it
  removed. `sail fde rm <handle>` asks the last-admin refusal first (`FdeStore.requireRemovable`,
  which the removal asks again), so a refused removal leaves the pairing whole; then it revokes,
  and only then removes the FDE, so a revocation that stops leaves the FDE to run `rm` on again.
  The revocation holds no write transaction while it reaches into containers: sail-api writes
  on through it. There is one live code per FDE per box: pairing
  again unpairs first. Revoking the token alone (`sail server token revoke mast-<handle>`)
  leaves the login; `unpair` is the revocation.

  A pairing is a key line in a file and a record in the database, and no transaction spans the
  two, so two rules keep **a login from ever outliving the record that revokes it**:
  - *The record is written before its line and forgotten after it.* `pair` mints the token and
    the record, then appends the line; `unpair` and `rm` remove the lines, then the record. A
    command that stops between the two leaves a record without a login, which the next run
    clears; one that cannot reach a container or the workstation key stops there, with the
    login gone and the record kept, so the next run finishes it. A line that cannot be removed
    fails the command before anything is forgotten
    ("Could not remove ada's key line from root's authorized_keys (AccessDeniedException), so
    nothing of ada was removed and its pairing still works. Check that /root/.ssh is writable
    by root, then run the command again."), and a file that cannot be looked at is that failure,
    never "no such line" (`OperatorAuthorizedKeys.present`).
  - *One pairing command runs at a time.* `pair`, `unpair` and `rm` each hold
    `<database>.pairings.lock` (`FileMutex`, beside the database as the sync rounds' lock is, so
    the gateway's account takes it too) from their first read to their last write. Without it a
    command reading between another's two steps forgets the record of a login just written, or
    writes a login for an FDE just removed. `rm` asks its confirmation before it takes the lock,
    so an unanswered prompt holds nobody. A `project apply` that writes (not `--dry-run`) holds
    the same lock (`PairingTrust`) from reading the workstation key to installing it, so a
    revocation either scans the containers after the key is in them or the apply reads the key
    after it is gone; a revocation waits for an apply in flight (`ProjectApplyCommandTest`,
    `FdeCommandTest`).
- **C4. Containers trust the paired key.** The pairing's public key becomes the box's
  workstation key (above), so every project provisioned or applied afterwards lets it into its
  containers, and once the code is printed the pairing writes it into the container of every
  project the box already runs, running or stopped, a stopped one left stopped
  (`ContainerAuthorizedKeys.add`): the `authorized_keys` of the `/home` account at uid 1000, the
  SSH user step 6 makes, kept at 0600 and owned by it, a line already holding the key left alone
  and every other line kept. A container bearing a project's name without the `sail-api-sock`
  device is not written but named, as `project apply --all` names it. A container
  that cannot be written, or has no SSH user or file yet, stops neither the code nor the other
  containers: the command names it after the code with the `project apply` that makes it trust the
  key (`FdeCommandTest`). Containers that cannot be listed are named once, as the box's, with
  `project apply --all`: the catalog holds projects a box never ran, and applying one of those
  would create it. Step 6 writes the workstation key, the one key a container trusts
  (`ProjectProvisioner.trustedKeys`), and its fingerprint is an input of the run's digest (`ProjectProvisioner.inputs`), so
  registering, replacing or revoking it makes the next apply of every project revisit step 6
  (`ProjectProvisionerTest`). A box trusts one workstation key: a pairing replaces the
  key of the same FDE's earlier pairing, and refuses to replace any other, naming its
  fingerprint and comment, unless `--as-workstation-key` is passed, which takes the replaced key
  out of every `/home` account of every container of the box in the same step, as unpair does,
  including those no project names (`ContainerAuthorizedKeys.removeFromEach`). A container it could
  not edit is named with the replaced key's fingerprint and comment and the line to take out by
  hand, never an apply: apply writes only the SSH user's file, and the workstation key file names
  the new key by then. Revoking the pairing takes
  its key back out of the workstation key and the containers (C3); a key set by `sail host
  config set ssh-public-key` is never touched.
- **C5. The code is a secret, handled as one.** It is printed to the terminal and nowhere else:
  no file, no log line, no exception message. Its private key has no passphrase, so Mast can
  use it unattended. Its lifetime is its token's: 365 days unless `--ttl-days` or `--no-expiry`
  says otherwise. Both halves of it end together: the key line carries the token's deadline as
  sshd's own `expiry-time="YYYYMMDDHHMMSSZ"` (UTC, cut to the second, so never later than the
  token), and sshd refuses the key from then on; `--no-expiry` writes no deadline. The UTC form
  is the one Ubuntu 24.04's OpenSSH 9.6 reads. sshd checks the deadline when a session logs in,
  so one already open ends when it closes.
- **C6. The operator's login stays theirs.** `OperatorAuthorizedKeys` is the only writer of the
  operator's own `authorized_keys`. It appends one line per pairing, with the options
  `no-agent-forwarding,no-X11-forwarding,no-user-rc` (port and unix-socket forwarding stay
  allowed: they are what Mast uses), the deadline (C5) and the comment `sail-mast:<handle>`, and
  it removes only lines carrying that comment, replacing the file in one rename (`0600`, its
  directory `0700` when it creates it). Each edit holds `authorized_keys.sail.lock`, beside the file, from its
  read to its rename (`FileMutex`), so two commands editing together, in one process or two,
  never write back a line the other removed. A paired person can therefore open a shell on the
  box as its operator; the box is theirs.

On main, pairing adds the box's own FDE when the roster holds none and applies `--name`,
`--email` and `--role`. On a node it is no roster edit: the FDE must be in the replicated roster
and active, the roster options are refused with the roster sentence, and only box-local state is
written: the login line, the token, the record and the workstation key. A handle, host, email and name are
validated where they enter (`NameValidator`), and nothing reaches a shell but as an argument.

An admin's `fde` commands also arrive through the gateway, where they run as the `sail` user,
whose `authorized_keys` is the forced-command file and must never take a login, and who cannot
reach the operator's. So that account refuses `fde pair` and `fde unpair`, and refuses `fde rm`
of a paired FDE before removing anything: each names the command to run on the host. An FDE with
no pairing is removed through the gateway as before, and no key file is touched.

- **Roles.** The roles are `admin`, `member` and `viewer`; what each may do is the Access table
  above. An unknown or blank role fails safe to viewer.
- **One identity per FDE, whichever door.** One rule, `RoleRule` (`ai.singlr.sail.identity`),
  decides the role a credential that names an FDE acts with: this box's operator on main or a
  standalone box, the FDE its sync handle names, is admin, because they hold root on it; every
  other FDE acts with the role main's roster gives it; the credential's own role caps both; and
  an FDE the roster marks `disabled`, or one it does not know, is refused. An API token, a
  passkey session, the box credential on the socket, a run's credential, the host CLI
  (`CliOperator`), a sync session, the SSH gateway and the terminal all decide through it, so
  demoting or disabling an FDE on main takes effect at every door on every box once the roster
  syncs. A node mirrors main's roster each round: an FDE main no longer lists is disabled there
  too (`FdeStore.disableUnlisted`), and on a node main scopes it is removed with its box-local
  credentials (`FdeStore.removeUnlisted`), the box's own FDE excepted, so a scoped box keeps no
  name or email outside its projects. Main itself never syncs against another box, whatever it is
  asked (`SyncOperations.resolveMain`): a round adopts the other side's versions and roster.
  - **The host CLI is the box's FDE.** Its API token (`HostToken`, named `admin`) names no FDE
    of its own: when it is used, `TokenAuth` resolves it to the FDE the box's sync handle names
    at that moment, so a host CLI write names that FDE and acts with the role `RoleRule` gives
    it, however the handle or the roster changes after minting. Nothing binds it and nothing
    needs migrating.
  - **A machine token** (any other token that names no FDE) acts as no FDE, so it records no
    author, with the role and scope of the box's FDE, its role capped by its minted role
    (`RoleRule.principal`): on a node it never acts beyond the FDE whose box it lives on. On main or a standalone box
    with no sync handle there is no FDE to be, and a machine token acts with its minted role.
  - **Before the roster arrives.** On a node whose roster does not know its own FDE yet, or
    that names no FDE, a token that acts for the box's FDE is answered `409` naming the fix
    (`sudo sail sync`, or setting the sync handle), and the host CLI, the box credential and
    the terminal are refused: nothing acts as an FDE the box cannot place
    (`CliOperator.unplaced`).
  - **A run's credential** acts as the run's principal, with the role `RoleRule` gives the FDE
    the run acts for, capped by its lane (`member` for an agent run, `viewer` for a room run),
    on the work it was launched for (`Actor.Work`); a room run reads its own project alone. A
    run whose FDE is disabled is refused at the socket.
  - **The box credential in a container** acts as the box's person on the
    `CONTAINER` lane, whose column carries no human gate: whatever runs in the container can
    read the file. Every container on the box reads it, so only a node, one person's box,
    holds one; on main or a standalone box it acts for no one.
- **Whose a row is** is `Resources`' (the Access section above), each owner rule once. Owning
  a spec born in a room gives a voice in its conversation, never its settings. A spec left
  without an assignee stays unassigned, and so does its identity room; dispatch refuses it until
  someone claims it. An assignee is an FDE handle, never an agent type or a run's principal
  (`PrincipalHandle.matches`). `created_by` is the acting FDE (`Actor.actingFde`: the handle,
  or the FDE a run acts for), written once at create. A spec's creator travels as `_created_by`
  beside `_actor`: main keeps the one it holds, records the pusher when a node-born create names
  none, and fills a creator it never recorded only from that creator's own push; a node adopts
  main's, the pushing node from the creator main names when it accepts the push.
- **Speaking is not steering.** Every writer who acts for an FDE posts in every conversation of
  the projects its scope admits that this box holds, but only the owners and an active admin of
  main's roster reach the agents at work in a conversation (`RoomStore.steering`), with sail's
  own words (`sail` is no FDE's handle) and a run's, weighed as its FDE's through every principal
  it has had. A running build's inbox (`MessageStore.listUndelivered`, which also carries the
  run's own FDE, who keeps the run after a reassignment), a wake (`RoomWakeReactor`), a live
  member's prompt, the room every build, review, fix and room prompt is shown
  (`MessageStore.steering`), and an agent's own read of the room (`MessageStore.list` on the
  agent and room lanes) carry nothing else. So another member's comment never instructs an agent
  that runs on someone else's box with their credentials, and never answers its question
  (`MessageStore.openQuestions`). Main admits sail's words pushed from a node only from one that
  steers the conversation too (`MessageAuthority`), so a box whose work was reassigned narrates
  there no more.
- **Each write is decided once,** by its type's rule (the Access section above). A rule reads
  the type's synced projection — `held`, what this box holds, and `next`, the revision (null for
  a tombstone, or a tombstone's marks) — may read this box's database for owners, never writes,
  and reads whatever it derives from the row it decides from `held`, so a revision never admits
  itself. `held` is the projection at the journal's head (`RevisionJournal.held`: the last live
  state over a tombstone, nothing over a withdrawal or an erasure), never the row, which the
  write being decided has already reached. Sail itself (`Actor.isSail`: `MAIN` and `SYSTEM`) is
  never asked. A write is decided at exactly one of two points:
  - **The journal** decides every write that is not a push, as its revision is recorded
    (`RevisionJournal.recordRevision`, `recordTombstone`, and the chosen side of a resolved
    conflict; `MessageStore.append` for a post), with the bound `Actor` on the `CLI`, `API`,
    `AGENT` and `ROOM` lanes. A refusal throws `WriteRefused` and dooms the transaction
    (`Sqlite.doomed`): everything the operation wrote rolls back, even if a caller in between
    swallowed the exception. No door decides a row write, so none can forget to
    (`OneDecisionPointTest`); a new store method that journals is decided without asking.
    `stampActivity`, `Erasure.discard`, `ChangeLog.purge` and `compact`, and a box re-stamping
    the runs it made (`RunStore.stamp`, as `SYSTEM`) record no decision of an actor's.
  - **The doors** admit side effects only — HTTP, the host CLI, the socket, the terminal —
    asking `Access` before anything starts. Before a side effect the journal would then refuse
    to record, a door asks the journal's own decision (`SpecStore.decide`, `RoomStore.decide`,
    `ProjectStore.decide` and `decideRename`, one method the journal also runs): a stop that
    would cancel a spec, a catalog edit before a command clones or starts anything, a rename
    before its container is stopped, a file before its bytes are ingested. The socket answers a
    thrown refusal in HTTP's envelope (code, message, fix); the terminal keeps its
    message-and-fix text.
  - **An operation that writes several rows commits them once**, so a refusal of any row
    leaves none: a spec's birth with its room, its update with its wake and the findings a
    move into or out of `done` resolves, its delete and restore with its room, a follow-up
    with its body and its links to the findings it was drafted from, a dispatch or restart
    (the run's reservation, the reset, the claim and the superseded reviews), a rename, an
    approval, the loop's pass and escalate, and a resolve (main's side adopted and the chosen
    side written over it).
  - **A resolve is decided like any edit.** Adopting main's side is main's revision and
    decides no row, yet gives up what this box parked, so a read-only credential is refused it
    and any that can write may; keeping this box's side or merging writes over main's version,
    which the type's rule decides with `held` = main's version.
  - **Main's commit** (`RevisionJournal`, `ProjectStore`, `MessageStore`, each handed the type's
    rule by `StoreReplica.commit`) asks it for every pushed revision with the pusher as the
    actor. On `SYNC` it also decides whom a revision names: its `_actor` is the pusher, `sail` or
    a principal of a run the pusher owns (a principal of a run main does not hold yet is refused,
    not denied, until the run lands); a create's creator is the pusher; a message's author is the
    pusher, its runs' principals, or `sail` where a run of its is in the conversation. A run is its
    executing box's: `node` is the pusher, it acts for the pusher, every principal names the run
    itself, and a deleted run is never brought back; so a review run acts for the box's own FDE.
    A run whose spec or room main holds nothing of yet is its box's, and they follow in the same
    round. Blob presence is checked after the rule, not before: a denied offer's content is
    never uploaded, so a read-only session's push is denied, not refused for a missing blob, and
    an accepted one still lands only with its blob. A spec born in a room main has never held is
    refused, not denied, like a message there: specs sync before rooms, so the next round decides
    it. A restore keeps the creator its tombstone recorded, for rooms as for specs. Main's denial
    never removes
    work still under way on the node (`SyncedStore.live`): a run that has not finished, or a
    review the node is still running; once it finishes, the denial settles it.
  - **A node's writes speak for its FDE.** On a node, `RoleRule` caps a credential naming any FDE
    but the box's own at `viewer`: only the box's FDE and the runs acting for it write there,
    because anything else would reach main as that FDE's on the box's session, and be denied.
- **Every write names who is acting.** One `Actor` (`ai.singlr.sail.identity`: handle,
  `Role`, `Lane`, owner) is the identity of every write, whichever door it came through. Its
  lane names the door:

  | Lane | Who | Handle and role |
  |---|---|---|
  | `CLI` | the box's operator, root on this box | `CliOperator`: the box FDE with the role `RoleRule` gives it — admin on main or a standalone box, the synced roster role on a node; refused while the roster is unsynced or the FDE is disabled |
  | `API` | an HTTP token or passkey session | its FDE (the box's FDE for the host token) with the role `RoleRule` gives it, or no handle and the box FDE's role for a machine token |
  | `AGENT`, `ROOM` | a run's principal on the socket | the principal, owned by the FDE it acts for, with that FDE's role capped by the lane |
  | `SYNC` | an FDE pushing through `_sync` to main | the role `RoleRule` gives the session's FDE |
  | `MAIN` | a node adopting main's revisions | `main`, or the author main recorded for what it adopts; main has already decided them |
  | `SYSTEM` | this box's own machinery | `sail` |

  Each entry point binds the actor it acts as, at its edge and nowhere deeper, and that binding
  is the one channel for who is acting: no operation takes an `Actor` argument
  (`OperationsTakeNoActorTest`), and every door reads `Actor.current()` where it decides and
  hands it to the rule it asks; the admissions for side effects — `LaunchAdmission`,
  `RoomWakePolicy` — read it too. It binds with
  `Actor.run`/`Actor.call` (a `ScopedValue`): `ApiRouter` around routing, `LocalApiRouter`
  per request, a command that writes without the API around its write, the `_sync` session
  around each commit and erase, the node's round as `MAIN`, and each background entry that
  writes (the event bus drain, the reactors, retention, the reconcilers, periodic passes, the
  sync scheduler, the room-wake launch, migrations) as `SYSTEM`. A
  `ScopedValue` does not cross into a plain executor, so work that continues a request is
  submitted through `Actor.carrying(task)` and captures its requester. Resolving a conflict
  adopts main's version as `MAIN`, so it keeps main's author, before the chosen state is
  written as the resolver. `ChangeLog.append` and `erase` read
  `Actor.current()` for every revision, tombstone and erasure: its handle is the author in
  `change_log.actor`, the pushing FDE or `main` is the `peer`, and a write with nothing bound
  throws and rolls its row back, as a pruned id does. A synced revision keeps the author it
  offers in `_actor` (main committing a push, a node adopting main's), falling back to the
  actor. A run, review or file has no author column, so the snapshot it offers carries its
  journal head's author. Every store mutator stamps `updated_by` (and `created_by` on a create) from the same
  actor, so the row and its history always agree. Deliberately unjournaled, and so naming no
  one: `RunStore.stampActivity` (a latest-wins heartbeat), `Erasure.discard`,
  and `ChangeLog.purge` and `ChangeLog.compact` (history rewritten under erasure and
  retention). There is no default actor, in
  production or in tests: a test binds only the writes it makes itself (`@ActingAs`,
  `Acting`), and a binding an entry point makes is proven by a test that drives that entry
  unbound wherever a test can drive it (the interactive files picker needs a console).
- **Agent principals.** Every run — dispatch, ad-hoc, review — mints an agent principal
  inside its reservation transaction: a handle (`claude/a1b2c3`) plus the FDE it acts for,
  stamped on the run row (they replicate with the run), and an opaque run credential hashed
  at rest in the local-only `run_credentials` table. The credential authenticates the
  in-container lane; every run finisher revokes it and the expired-row sweep collects
  stragglers. What an agent principal may do is its lane's column of the Access table, its
  person's role capped by the lane, on its own work. Agent-ness is a relationship, not a type: the owner link is
  attribution and its column, never a separate authorization system.
- **Harness logins.** A run of a spec starts its harness with a login its person stored; a run
  that names no spec (an ad-hoc run, a spec-less room's member) uses whatever login its container
  has and records `login = container`. The one fact that decides it is the run's `spec_id`.
  - *What is stored.* Only a key the harness's own vendor issues for programs, one kind per
    harness (`Harness.loginKinds`), with the address it is sent to (`LoginKind.fixed`): Claude
    Code's `api-key` (`ANTHROPIC_API_KEY`, `https://api.anthropic.com`); Codex's `api-key`
    (`CODEX_API_KEY`, which `codex exec`, every Sail launch of Codex, reads first): a
    `CODEX_ACCESS_TOKEN` is read by Codex as an agent identity, so a run is never started on one,
    but it is in Codex's `Harness.loginVariables`, so a container's own value is set empty; so is
    Claude Code's `ANTHROPIC_AUTH_TOKEN`, which outranks its API key. A subscription's sign-in
    (Claude Code's `/login`, Codex's "Sign in with ChatGPT") is never stored, copied, mounted or
    adopted: Anthropic's terms forbid a developer to "collect, store, or intermediate Claude.ai
    credentials or session tokens", so the person signs in inside the harness's own session
    (`Harness.signIn`) and the sign-in stays in that workspace. A login is (person, harness, name);
    the first stored is the default, and a switch applies to launches after it.
  - *Where it is sent.* A stored key goes to its own service whatever the container's environment
    and the harness's user and project files say; what a container can still do is listed below
    and owned by the draft spec `sail-a-stored-login-never-enters-the-container`. Claude Code: its
    key's lines set `ANTHROPIC_BASE_URL` to its address, `ANTHROPIC_UNIX_SOCKET` empty (not
    documented; set, every request goes through that socket whatever the address, measured) and
    `CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST=1`, after every profile, so Claude Code takes its
    address, provider and credential from that environment and ignores what any settings file's
    `env` names, a managed one included (2.1.327, measured with a fake key: without the flag a
    user's or a project's `env.ANTHROPIC_BASE_URL` overwrites the shell's). They set empty every
    other credential it reads (`Harness.loginVariables`: `ANTHROPIC_AUTH_TOKEN`,
    `CLAUDE_CODE_OAUTH_TOKEN`, the four credentials a host hands it by file descriptor, of which a
    key is sent beside an `ANTHROPIC_AUTH_TOKEN`, and `ANTHROPIC_CUSTOM_HEADERS`, whose `x-api-key`
    replaces the key's) and every cloud switch, Mantle's and Claude on Google Cloud's measured
    sending requests to whatever address the container names. An interactive API-key session, whose
    `apiKeyHelper` the flag would ignore, sets the same list (`Harness.pinned`, the one list both
    use) and its key's variable empty in its own `--settings` `env` as well, which the user's and
    the project's settings cannot outrank and managed settings can (measured): without the flag a
    settings file's `env` outranks the session's environment, and a user's or a repository's cloud
    switch with its skip-auth sent the helper's key to that cloud's address. Codex reads no address
    from its environment (`OPENAI_BASE_URL` is not read, 0.163), but its user config's
    `openai_base_url` or a `model_provider` naming `CODEX_API_KEY` would send the key elsewhere, so
    every launch on a stored key, headless (`Launch.login`) or interactive, declares Sail's provider
    on the command line with the OpenAI API as its address, which outranks every config file but
    `/etc/codex/managed_config.toml` and `/etc/codex/requirements.toml`, under an id each launch
    draws (`sail_` and twelve random hex digits), since a config's table under the id a launch names
    merges into it, and a user's `[model_providers.sail]` `model_catalog_url` received the key under
    the fixed id (0.163, measured); a session resumed by its id under a new provider id resumes with
    its earlier turns (measured), which is how Sail resumes one. A person's own `codex resume
    --last` in that workspace does not find a session Sail started on a stored key, since Codex
    looks up the last session by the current provider id (measured: under a new id it starts a new
    session). What still sends a key elsewhere, each measured with a fake one: in either harness, a
    proxy (`HTTPS_PROXY`) with a CA file (`NODE_EXTRA_CA_CERTS`; `CODEX_CA_CERTIFICATE` or
    `SSL_CERT_FILE`) that the container's profile exports, which a TLS-intercepting proxy reads the
    key through, and which are not set empty since a container behind a corporate proxy needs them;
    in the interactive API-key session, managed settings' `env` (its address) and a settings file's
    `env` naming a proxy and a CA (the user's, measured); in Codex, `/etc/codex/managed_config.toml`
    and `/etc/codex/requirements.toml` (the container's root writes them: the dev user has `sudo`);
    and replacing either binary or reading a running harness's environment. Only a key that never
    enters the container is beyond them.
  - *Where.* `LoginStore`, beside the database (`/var/lib/sail/logins/<fde-id>/<harness>/<name>`
    on a box): `0700` directories, `0600` files, each written whole as a temporary file and renamed,
    the kind on the first line and the value on the second; `<harness>/.default` names the default
    and the stored date is the file's modification time. Never in the database, never synced, never
    hashed (a login must be replayed), keyed by FDE id so a handle given again inherits nothing. A
    value is one line of printable ASCII with no space, quote, backslash, `$` or backtick, at most
    16 KiB, so nothing that reads it quotes or evaluates it.
  - *Who.* Keep logins (the Access table): every person keeps their own, a viewer too, at the
    host CLI (root, as the box's person, through the API with the host token) or the web API (the
    gateway lane, Mast); listing or removing another person's is Manage people. No agent and no
    credential in a container keeps any. No door answers a value: a login is shown by name, kind,
    date and fingerprint (the first eight hex of its SHA-256), and each change is announced
    (`login_stored`, `login_default`, `login_removed`) with the same facts. Removing a login not
    stored removes nothing and says so; `sail agent login --dry-run` says what it would store
    (harness, name, kind, default or not) without reading a value or storing one. A thin client
    runs every storing `sail agent login` over a terminal (`ssh -t`), so a typed value is never
    echoed; piped input is said to be read from stdin.
  - *How it reaches a run.* `RunReservation` resolves the default login of the person the run
    acts for (`run.owner()`; an admin's dispatch of another person's spec spends that person's
    login) before anything is reserved, and refuses a spec run whose person has none
    (`login_not_stored`), naming how to make each kind and the command that stores it; there is no
    fallback to another login, another person's or the container's. A dry-run dispatch is refused
    the same way: its read-only probes (the container's state) run on the shell's observer
    (`ShellExec.observer`), which executes even in a dry run, so it reaches the login check, and
    it writes nothing: the claim is rehearsed in a transaction rolled back (`SpecStore.rehearse`),
    and no event, snapshot, branch or room line follows it. When
    a run Sail launches itself (a room wake, a resumed build, a review, a fix) or a person's
    dispatch is refused so, `RunLogins.forRun` says it once in the spec's room with the same
    remedy, once per spec per cause until a run of that spec starts with a login. The line is
    posted as this box's machinery (`Actor.system`), whoever's request met the refusal, as the
    loop narrates. It is posted only where it would stand: on main, and on a node holding a run of
    its FDE in that conversation, it is posted once; on a node with none, where its own sync would
    withdraw it (`MessageStore.standingOnNode`, the rule that sync settles posts by), it is not
    posted at all, and the person who asked is told on their terminal. No other narration
    quotes the refusal: a refused review, fix or resume leaves the loop owed what it was
    (`RunLogins.wantsALogin`), and storing a login, or making one the default
    (`LoopTrigger.LoginStored`), takes that step on the box that drives the loop: the reviewer of a
    review no run serves, an owed fix, or the answered build's resume. After the reservation,
    `RunLauncher.stage` pushes the run's
    `launch.env` (`/home/dev/.sail/runs/<run>/launch.env`, `0600`, the dev user's) through
    `ContainerFilePush.pushAsDev` into the run's directory, which the run's task file made the dev
    user's alone (`0700`, `AgentSession.writeTaskFile`) before anything was pushed into it, since
    `incus file push` writes a file before it sets its mode; one `NAME=value` line each: `SAIL_RUN_CREDENTIAL` and, for a
    spec run, every other credential variable the harness reads (`Harness.loginVariables`) set
    empty and then the variable the login's kind names, so a credential the container's profile
    exports cannot outrank the stored login (each harness treats an empty variable as unset); it
    sets empty too every switch that sends the harness to a cloud provider's account
    (`Harness.credentialSwitches`: Claude Code's Bedrock, Vertex, Foundry, Mantle, Claude Platform
    on AWS and Claude on Google Cloud switches), since cloud-provider credentials are not supported
    for runs, and then the kind's fixed values (*Where it is sent*, above). With them no settings
    file's credential, `apiKeyHelper` included, no key `/login` kept and no signed-in subscription
    is used in the kind's place (2.1.327, measured), so a report never names another source.
    Every launch shape (the background unit, the foreground task, the live member) starts with the
    same fixed text, `LaunchEnv.read`, which turns tracing off (`set +x`, so a profile's `set -x`
    prints no value), exports each line as it is (`export "$kv"` evaluates nothing), removes the
    file and only then starts the harness, in the innermost shell, after every profile it sources;
    with no file it ends the launch. Nothing of either secret is an argument, an `--env` or a
    `--setenv`, and no in-container helper or hook (the spec, skill and portal helpers, the event
    helper, the session report, the room relay, the stop gate) puts a credential in an argv: each
    sends it through the one function `SocketPreamble.credentialCurl` defines, `sail_curl`, which
    hands curl the `Authorization` header as a config on descriptor 3, written by the shell's
    built-in `printf` into a pipe, so it is in no process's argv, no environment of a process it
    starts and no file, and the caller's stdin stays curl's for a body. Claude Code's
    read-deny rules, which every lane of it runs under, name `launch.env`. On the host the file is staged in the box's own
    staging directory beside its database (`SailPaths.stagingDir`, `/var/lib/sail/staging` on a
    box), under a directory only the server's account may write, made that account's alone
    (`0700`, `PrivateDirectory`, a link refused) before each push, and deleted whether or not the
    push succeeds; a launch released before its
    agent started (`RunReservation.releaseIfAbsent`) removes its `launch.env` at once. The
    missed-stop reconciler's 60-second pass is the net for a crash: it removes the `launch.env` of
    every run of the box that is not live, asking only the containers a run started or finished in
    since two minutes before its last complete pass (`MissedStopReconciler.TIDY_LOOKBACK`, longer
    than the tidy's one-minute age filter, so a file too young to remove on one pass is seen on a
    later one), and asking again on the next pass a container that did not answer or did not run
    the tidy (a stopped one); what a killed push left in the staging directory; and the logins
    of every person the roster no longer holds, under the store's write lock, asking the roster of
    each just before deleting, so a person added meanwhile keeps theirs. `FdeStore.delete` removes
    a person's logins once the removal commits.
  - *What a run records.* `login` (the name, or `container`), `login_kind`, and `dispatched_by`
    (the person whose request launched it: a dispatch's caller, or for a room's run the person whose
    message woke it, `RunLauncher.wokenBy`; none for Sail's own machinery, the loop's reviews,
    fixes and resumed builds), at its launch, synced with the run, with the tokens and dollars its
    harness reported: a key is its harness's own vendor's, whose rates the harness prices a run at.
  - *What came of it.* Each harness reads a finished run's report for what came of the stored login
    it was given (`Harness.loginOutcome`): `Refused`, `Limited` (when it resets, if it says) or
    `Undelivered` (no login reached it), or nothing; anything
    it does not recognise, a newer format's renamed or missing field included, is an ordinary end.
    Claude Code: the last `result`, when it is an error: `api_error_status` 401 is a refusal; "Not
    logged in", which only a harness given no credential (or an empty one) prints, is
    `Undelivered`; "You've hit your … limit · resets <time>" a limit. No other credential stands in
    for the login, so none is looked for (*Where it is sent*, above). Codex: the `task_complete` of
    the rollout's last turn (its `turn_id` the last `turn_context`'s, so an end an earlier run of a
    resumed session wrote never speaks for this one) whose `codex_error_info` is
    `http_connection_failed` with `http_status_code` 401 is a refusal (codex-cli 0.163.0; without
    `--json` it writes no `turn.failed`), and `usage_limit_exceeded` a limit. Nothing a harness
    printed is carried: a reset time is said only as Sail's rendering of a time it parsed
    (`LoginOutcome.resetTime`: `2026-11-16 15:04`, `15:00 UTC`), else the limit is said with no
    time. It is read with the usage, from the same marked lines in the one container read
    (`RunReportReader`, the marker `"type":"task_complete"` added). One place reads, words and says
    it, `RunReports.finish`: every finisher (the tracker of a watcher's stop and the review
    pipeline, through `RunTracker.finish`; a foreground run's end; the reconciler's finish of a dead
    run, of an interrupted stop, and its late read of an unread report) hands it its write, and the
    room is told in that write's own transaction (`RunStore.atomically`), so the tracker and the
    pipeline racing on one stop say it once, a report read late is said by the read that records it,
    and a crash between the write and the room line loses neither. An `agent_login_outcome` event
    carrying the same sentence follows the commit, whether or not the room could be told. A live
    member's turn, whose report is the turn's result, is said once a run (`RunReports.heardLive`),
    and its sentence does not say the run stopped, since the member goes on. `Undelivered` is said
    to the operator on the server's log alone: Sail's delivery failed, and the person is not told to
    replace a login that was never tried. The sentence names the login by its person, name and kind
    and the command that replaces it under the same name and kind (`RunLogins.howToReplace`); a
    build's refusal then names the build's next step, the `--restart` dispatch as the CLI prints it
    for a spec not pending (`RestartResolution.redispatch`); a limit says until when and, for a
    build or a fix, the branch its work stays on. The watcher's own `agent_session_stopped` cannot
    carry it: the watcher is another process and publishes before the one read. A run on its
    container's own login says nothing. Nothing is retried on another login. A refusal of the run's
    own login also marks the run in the write that records its report, a late read's included
    (`stop_source` `login`, `RunStore.STOPPED_FOR_LOGIN`), and a reviewer or fix agent so ended
    holds its review (rows R1b, F1b; `LoopFacts.Rows.heldForLogin`) while that login is still what
    its person's runs start with: no trigger takes the owed step, and the missed-stop reconciler
    never replays its stop. The hold is state, not an event: once its person's default login for the
    harness is another or was stored after the run started (`RunLogins.replaced`), any trigger takes
    the owed step, and the reconciler's next pass rescues it as it rescues any review so owed
    (`StrandedReviewRescue`), once for each refused run, so a `login_stored` event lost to a
    restart, or heard before the refusal was recorded, costs one pass at most, however often the
    review is refused. A limit holds nothing: it resets by itself, so its run takes the ordinary
    errored path (retried, then escalated). Each pass reads the unread reports of at most three
    runs that serve a review first, newest first and starting none after ten seconds
    (`MissedStopReconciler.READ_FIRST`, `READ_FIRST_FOR`), skipping any whose early read went
    unanswered on the pass before, so a late read's mark lands before a replay however one
    container hangs, and every other unread report last. No stored kind has a known end, so no
    login is warned before it ends.
  - *What it cannot hide.* A run's harness holds its person's login in its environment for the
    run's whole life. Whoever can prompt an agent acting for a person (a room's members, a spec's
    author, a repo's files the agent reads) can try to make it reveal that login, and Sail's
    defence is the harness's own permission rules. A read-only room member (Claude Code's; Codex
    has no read-only lane) runs the `spec` subcommands it uses (`show`, `list`, `board`,
    `comments`, `comment`, `whoami`), `cd`, and the read commands Claude Code itself approves inside
    its workspace (`cat`, `head`, `grep`, `ls` and the like); never `spec`'s file-reading flags
    (`--body-file`, `--plan-file`, refused anywhere in a command, so a room reply whose command line
    merely mentions `--body-file` is refused too and the agent rephrases it); never the shell's
    environment readers (`printenv`, `env`, `set`, `export`, `declare`) nor a read under `/proc`,
    which Sail's deny rules refuse as Claude Code's own checks do; reads outside its workspace only
    on approval it cannot get; and is denied `launch.env`. A full-permission run, every Codex run
    among them, has none of these but Sail's read-deny rules, which bind under
    `--dangerously-skip-permissions` too: a full-permission Claude Code run's ordinary reads of
    `launch.env` are refused as the member's are, though not a read it sets out to make another
    way (`chat-probe4`), and a Codex run has no such rule (Sail writes Codex no deny rule, and the
    one Codex has, a permission profile's `deny`, is enforced by the sandbox it cannot start
    here). Neither harness can hide the variable from the commands
    it runs here: Claude Code's `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB` and Codex's sandbox both need
    bubblewrap, which needs unprivileged user namespaces, and an Incus container on an Ubuntu 24.04
    host is refused them (`kernel.apparmor_restrict_unprivileged_userns=1`: `bwrap: setting up uid
    map: Permission denied`). While a run lives, the container's dev user, the agent and everything
    it starts can read the stored login and the run credential from the harness's
    `/proc/<pid>/environ`. Keeping the long-lived login out of the container altogether (a
    host-side proxy that adds the credential to each request) is a separate spec. A full-permission
    agent
    can read its own environment, and so can any process of the dev user in its container, a
    terminal included. Entering a workspace where
    another person's run is live lets you read that run's login: only that workspace's owner and
    admins may. On today's box that holds by placement: one person, and terminals open only for the
    box's person or an admin.
- **Tokens.** Host-local bearer tokens are SHA-256 hashed at rest, returned in plaintext
  once, and stored `0600` under a `0700` `~/.sail`. They carry a 90-day default expiry, where
  a null TTL means never-expires and is kept only for break-glass and bootstrap, and an
  hourly `ExpiredRowSweeper` prunes expired tokens, sessions, challenges, and tickets. The
  token resolution order (`--token`, then `--token-file`, then `SAIL_TOKEN`, then
  `SAIL_TOKEN_FILE`, then config) lets a token stay off the process list.
- **Rate limiting.** A per-credential token-bucket limiter, defaulting to 600 per minute,
  sits after auth in the API router and returns `429` when exceeded.
- **Transport and TLS are out of scope by design.** `sail-api` serves plain HTTP on loopback
  and never terminates TLS or issues certificates. For network or browser access (a GUI client,
  passkeys) the operator fronts it with a TLS-terminating reverse proxy such as Caddy,
  Traefik, or nginx, which owns the public hostname and the cert lifecycle. For passkeys, the
  secure context and the RP id are the browser's view of the proxy's `https://` origin.
  Binding off loopback requires an explicit `sail server start --host 0.0.0.0` and prints a
  plaintext-HTTP warning. The private-network listeners (`api-listen`, `terminal-listen`) are
  plain too, on named private addresses only: use them only on an encrypting overlay, since on a
  LAN every host on the segment reads bearer tokens and tickets in the clear, and every project
  container on the box is a peer of theirs, held off by authentication, not by address.
- **Input hardening.** Repo and git URLs are validated and rejected when they start with `-`,
  so `git clone` cannot read them as options, with `--` guards on git invocations. Paths and
  refs reject `..` traversal. FDE handles are a fail-closed boundary for the `authorized_keys`
  forced command. Webhook URLs are SSRF-checked at config-parse time and re-resolved at send
  time as a DNS-rebinding defense, range-checking every resolved A and AAAA record including
  obfuscated and IPv4-mapped-IPv6 forms.
- **Untrusted by design.** Spec markdown and agent output are untrusted prompt input. The
  reviewer and handoff flows never treat them as authoritative instructions.
- **Releases are signed.** The release workflow builds the GraalVM native images, runs the
  test suite, and publishes `sail-linux-amd64` and `sail-darwin-arm64` (plus a `sail` alias),
  each with a `.sha256` and a keyless-cosign `.cosign.bundle` (Sigstore via GitHub OIDC).
  Every GitHub Action is pinned to a full commit SHA.

**Accepted risks**, each a decision rather than a gap:

- Agent install commands are enum-controlled shell snippets. npm-based installs and vendor
  install scripts are shell-oriented; the strings are sail's, never user input. User-extensible
  installers would need typed installers first.
- Dispatch gives a coding agent broad power inside its container by design. Dispatch is an
  explicit act of an FDE, the container is the isolation boundary, and the agent's output is
  untrusted.
- One flag takes a secret as a process argument (`--token`, the API bearer) as an explicit escape
  hatch; the environment, a token file or a prompt with echo off are the documented ways. A git
  token is never an argument: `sail git login` reads it from stdin (T5).

## Native clients

`clients/SailKit` is the Swift package the native apps share: portable, Foundation only, built and
tested on Linux, macOS and iOS by the `Clients` workflow (`.github/workflows/clients.yml`). Its HTTP
client (`SailAPI`), event stream (`SailEvents`) and frame codec (`SailTerminalWire`) read shapes the
server's own tests write (`ClientGoldensTest`). Its terminal core is two targets: `SailVT`, the
screen of one session, and `SailTerminal`, the session client, with the `sail-term-probe` CLI that
drives them with no window.

It builds for macOS, Linux and iOS 26 (device and simulator, arm64): the `SailKit on iOS` lane
builds every target for a device and runs every portable suite, the exhaustive ones after the
rest (`scripts/suites names` them), on the newest iPhone simulator (the VT fixtures prove the
xcframework's simulator slice); it runs when the kit, the Clients workflow or `ci/changes` change
(`ci/changes`' `kit`).
What only a Mac does is left out of an iOS build whole, behind `#if LOCAL_HOST`, which
`Package.swift` defines for macOS and Linux alone, the same as `os(macOS) || os(Linux)`: Linux
keeps that code for the kit's tests, and a platform is named, never inferred from `!os(iOS)`, so
one added later is left out until it is. Behind it, whole files: this Mac's own terminal host and
starting a process (`LocalHost.swift`, `Spawn.swift`, `HostTakeover.swift`), local workspaces and
their words (`LocalWorkspaces`, `LocalDisk`, `LocalWords`; the `LocalWorkspace` value a workbench
names its tabs by stays shared, and on iOS none is made), local files (`LocalFiles`), and the
tests of each, with the exit tests (an iOS app starts no process); and the probe's `--local` mode,
its process whole (`LocalHostProcess.swift`) and, within files, its `Run.Host` case, its argument,
its usage line and its branch. The libproc and Mach reads of other processes the benches make
(`Mach`) are behind `#if os(macOS)`, libproc being macOS's alone.
An iPhone has no shells of its own to start or folders to list. `Door.local`, `SessionListing` and
`Socket`'s unix connect stay callable on iOS: nothing there can name a local host's address. The
words that name the device ("this Mac", "Touch ID", "macOS", "System Settings", "another Mac")
come from one place, `Device` in `SailAPI`, which the app passes in (`.mac`, `.iPhone(.faceID)`,
`.iPad(.touchID)`), as are key glyphs such as ⌘ (`Shortcut`, beside it). What only a Mac has is
said only on a Mac: its terminals in the Workspaces page's unreachable card and the welcome's Open
Terminals line (`Device.hasLocalShells`), its lid (`keepGoing`), and its other windows
(`elsewhere`, `yourOther`).

The screen is libghostty-vt 1.0.1 (MIT, C ABI stable within 1.x). Apple platforms take its
xcframework through a SwiftPM `binaryTarget` pinned by checksum in `Package.swift`; Linux builds it
from the release's source and deps tarballs with Zig 0.17.1, offline, through
`clients/SailKit/scripts/libghostty-vt`, which holds the three pins and checks every download
against them before it is used. Both expose one module, `GhosttyVt`. The terminal core holds these:

- **T1. One session code for every host.** A session reaches this machine's own host (the unix
  socket under the account's home, a blank `Hello`) or a runner's TCP door (a fresh ticket from
  `POST /v1/terminal/tickets` for every connection) through one `Door`; nothing else differs.
  `SessionListing.sessions(at:)` lists a host's sessions page by page, each answer awaited at most
  its timeout (1 s or more), a cursor that does not move forward or more than 10,000 sessions being
  a protocol violation.
- **T2. The screen is libghostty-vt's.** No escape sequence is parsed and no input encoded in Swift:
  keys, pastes, focus and mouse come from its encoders, each synced from the terminal first.
- **T3. Nothing is lost or reordered.** One thread per connection reads the host's frames and feeds
  the screen in order; a host's resize lands after the bytes before it. The terminal and its render
  state share one lock, so a program's synchronized output (mode 2026) holds the frame: the render
  state is captured as the hold begins, from inside the write, and kept until the hold ends or
  has lasted 1 s, when the session ticks the screen so a renderer drawing only on change draws
  again; a renderer never draws a half-finished update. A change of the default colours or the
  palette redraws every row. Output is fed in 16 KiB slices, each under its own taking of the lock,
  and before each slice the feeder yields to a reader that has announced itself, so a frame waits
  behind at most the one slice already being fed, however many feeds follow back to back
  (`FairnessTests` counts the slices; the bench times the wait on Linux and macOS). `frame()` is
  meant to be called once per display refresh: a reader polling in a tight loop slows output (one
  such reader to about 32 MiB/s, two to about 0.33 MiB/s). The encoders take the lock without the
  hand-off: through a session a key waits at most about 0.25 ms at p95, and with `feed()` called
  back to back with no gap, up to 372 ms at p95.
- **T4. Secrets stay secret.** A ticket is presented once; a reconnect asks for a new one. No ticket,
  token or terminal byte is logged, written to a file or put on a command line (the probe takes its
  token from an environment variable it is named).
- **T5. A replay starts from a clean screen**, and what a replay provokes (a query, a bell, OSC 52)
  is history, answered by nobody.
- **T6. A lost session is said, not hidden.** A new boot id ends it as "the host restarted"; a
  refused attach ends it in the host's words; a frame the protocol does not allow ends it naming
  the frame, as does an applied input number no client could have sent (below -1, or above
  `Int64.max - 2^32`, which leaves every client room to number its input without overflow); no
  integer from a frame is added to, multiplied or used as a size, count or index before it is
  bounded. After 5 failed reconnects in a row (0.5, 1, 2, 4 and 8 s apart) it parks, saying why,
  until the app calls `reconnectNow()`; a runner's door goes on every 8 s until its waits and the
  time its attempts took add up to 60 s or more (`runnerPatience`), so a network gone for well under
  a minute is ridden out, and an attempt whose ticket was never presented uses it again for 20 s
  (`unpresentedReuse`). A connection lost within 5 s of attaching is a failed
  attempt, so a host that attaches and drops parks the session too; the first drop after a stable
  attachment still gets all five waits. A dead TCP peer with anything unacknowledged in flight is
  found within 10 s (`TCP_USER_TIMEOUT` / `TCP_RXT_CONNDROPTIME`); a quiet one within 45 s, by
  keepalive probes after 30 s idle, 5 s apart, 3 of them, so an idle session costs one probe every
  30 s and the radio may sleep between. The client keeps its view's size apart from the pty's: the
  pty's is the size the host announced or this client sent while it held the write token (the
  host ignores a reader's resize), and once a `WriterChanged` says the keyboard became this
  client's (`yours`, never inferred from whom it names) it sends the view's size once, so the new
  writer's pty takes it. A session names itself (`client`) the same on every connection and asks to
  take the keyboard (`takes`) only on the first attach of one the person asked for; a restore and
  every reconnect never take it from the person's other live client. `reconnectNow()` while attached sends the pty's size, so a connection
  that died during sleep is found at once without resizing anything; the protocol has no no-op
  frame, and an empty `Input` would count as typing. A connect attempt a detach or a close overtook stands down
  before it sends anything for the session. Every session, attached or not, on this Mac or a
  runner, is ended by `TerminalSession.end(within:)`, within 10 s in all: a `Kill` written to the
  attached connection and not answered could be lost, leaving the session running with no pane,
  so there is none. A `Create`
  sent and not yet answered (a workspace starting) is waited for first, inside the same limit,
  since the host makes the session before it answers and a closed connection does not undo it;
  a session never made is gone already (`atHost`, which also decides what a quit counts; a `Create`
  whose answer was lost may be at the host, so the door decides).
  Then `Door.end(_:within:)` ends it on a connection of its own (through a runner's door an attach
  ticket, attached as the writer, then `Kill`), the ticket included in the limit, its outcome
  `EndOutcome`: ended, gone already (a ticket to attach refused as not found, by code; on this
  Mac, a refused `Kill` of a session the host's own list no longer holds, since its refusals carry
  no code), or unconfirmed in the words of whoever refused it. What may still run is said in one
  sentence (`EndOutcome.mayStillRun`): no timeout ends a detached session, so on a runner it keeps
  its workspace running until someone ends it or stops the workspace, and on this Mac the next
  launch opens it as a tab of its own. A pane stays until its end is confirmed, the focus moving
  on as the end begins (so a second ⌘W closes the next pane), saying it is ending only past
  `TerminalPane.endingSaidAfter` (200 ms; a healthy host closes it as at once), and, when it is not
  confirmed, saying so with End Again and Close Anyway: shown only while the focus is still where
  the close left it, else in place, its tab marked, the keys staying where the person is. A zoomed
  pane being ended keeps its zoom until it goes (`Workbench.focus(_:keepingZoom:)`). A refusal is kept whole on every path
  (`SessionEnd.refused(HostRefusal)`, `.ticketRefused(Refusal)`), the host's reason apart from its
  typed remedy, and said by `Said.lines`, the one composition: the sentence and, for a command the
  app knows, who acts; a call that fails is said by its kind, never its route
  (`SailError.description`); a ticket asked while signed out, or as another person, is the
  client's own `SailError.signIn`, never a server's code. The terminal door and the workspace
  doors pass a person only words written for one (`Remedied`); anything else, a tool's output, is
  logged, and the person reads `PtyAdmission.Unavailable` or "The runner could not finish that.".
- **T7. No keystroke reaches a screen the person cannot see.** Input while not attached is
  dropped and counted exactly (`droppedInputs`), never queued; input written into a connection
  that then died is estimated lost (`possiblyLostInputs`) when the next attach shows the host's
  applied number below it, an estimate since other writers share the session's number. A
  connection without the write token sends none of the terminal's own answers; the host's refusal
  carries no code, so that is known from its words.
- **T8. Bounded memory.** Frames are checked before allocation, the screen is fed on the reading
  thread with no queue in between, a host's `Paused` never stops the reading, and the app's event
  stream keeps the newest 256.
- **T9. The core is the pinned one.** A library of another major version, or older than 1.0.1, is
  refused when a screen is made.
- **T10. Its own overhead is small**, measured in CI: a key to its bytes written, an output frame to
  the screen updated, a 20 MiB stream's rate, a frame and its wait for the lock while 1 MiB and
  13 KiB outputs are fed back to back, and the loopback echo through both hosts
  (`sail-term-probe --bench` and its `measure` step, on Linux and macOS).

### The terminal view on the Mac

`clients/SailApp` is the macOS package (macOS 15, arm64, SailKit by path, no Xcode project). The
part of the view that needs no Apple framework lives in SailKit's `SailSurface`, tested on Linux:
cell metrics and the font ladder (10 to 32 pt, 15 by default, padding 10 and 8 pt), the instance
layout of a frame (rows rebuilt only when the frame says they changed; selection inverted; the
cursor block, bar, underline, or hollow without focus; composing text at the cursor), the glyph
atlas's slots (cell-sized, packed in shelves, the side doubling to 8192, least recently used given
up only once every frame that used it completed, found in constant time from a list kept in order
of last use; a cached row is laid out again when any of its items moved or found no slot), the
three instance buffers (`FrameLedger`), box
drawing, blocks, underline styles and cursors drawn as pixel sprites, the Mac key-code table and
the typing rules, pointer and wheel gestures, and the latency marks. `SailApp` holds the rest:
`SailLook` (JetBrains Mono 2.304 and Newsreader 500, vendored with their OFLs and pinned by
checksum; it re-exports SailKit's `SailDesign`, the Sail look's tokens, type steps and spacing and
what each control is in each state, pure Swift tested on Linux, with the makers of the title and
label faces from those files where Core Text is, which the iOS app shares), `SailControls` (the controls every
pane is drawn from, each a thin AppKit view over `SailDesign`'s tables; the drive's `kit` run shoots
each in every state and look), `SailTerminalView` (the `NSView` over SailKit's `SailRenderer`: Metal and Core
Text with no AppKit or UIKit, the terminal's four faces, the frame pacer and the display-link clock, built
where Metal is, so both apps draw a screen with the same code and are held to the same goldens), `SailShell` (the app: window, rail, Workspaces with the welcome, Terminals and the account; who is signed in, the welcome's steps and what Workspaces asks of the control plane are SailKit's `AccountFlow`, `WelcomeFlow` and `WorkspacesDesk`, and the platform's passkeys and the Keychain its `SailAccount`, all shared with the iOS app), `SailTestPasskey` (a
software passkey, never shipped), and two executables: `Sail`, shipped, and `SailDrive`, the drive
harness, never shipped. `ci/bundle` assembles a `.app` from `swift build -c release` (the bundled
`sail` in `Contents/Helpers`), `ci/sign` signs with the hardened runtime (Developer ID from a
keychain made for the run and deleted after it, the provisioning profile embedded and
`ci/Sail.entitlements` claimed by the app alone, or ad hoc with neither without the secrets),
`ci/notarize` notarizes and staples, `ci/drive` runs the drive scripts against two control planes it
starts.

The iOS app is `clients/SailPhone`, a SwiftPM package for iOS 26 over `../SailKit` and no Xcode
project: `SailTouch` (the touch kit: `SailDesign`'s tokens as UIKit colours, Dynamic Type fonts by
style name, and the one button, field, link, row, list, bar, tab bar and sheet, each at least 44 pt
under a finger; and the conversation's parts: a person's message, the agent's text in blocks, a
code block, a tool line, a quiet line, the working line and the transcript that follows its newest
line; the state mark of a chat that needs the person, and `Raised`, the phone's one maker of a
shadow; the banner; and `TerminalView`, a `CAMetalLayer` and a `CADisplayLink` over `SailRenderer`, which
draws only in a window of an app in front and scrolls the history by the system's own scroll physics),
`SailPhoneShell` (first run, a tab bar over Workspaces and Sessions, a workspace's page, a
chat, a terminal and the account sheet: views alone, drawing what the kit's flows leave), and two executables:
`SailPhone`, shipped, and `SailPhoneDrive`, the shell run in the simulator against the kit's
recorded control plane and its chat server (`ChatDesk`), each scenario a checked step and each
screen a frame in both looks. What a conversation decides is SailKit's, shared with the Mac app:
which form a row takes and what a quiet line says (`SailChat` `ChatModel.Kind.form`,
`ChatWords.line`), what a composer, its mode control and a card's foot show and do
(`SailChat` `ComposerBox`, `ModeControl`, `CardButton`, `ChatConversation.press`), inline Markdown as runs (`InlineText`), the reading column and the
conversation's measures (`SailDesign` `ChatColumn`, `ConversationMeasure`), and every live session
of a person as one list (`SailChat` `SessionsList`, asked by `SessionsDesk` through the same sweep
the Mac app lands with), and a conversation's rows as heights (`SailChat` `ConversationHeights`,
`ChatModel.Row.estimate`): each row measured once it was in sight and estimated before, where each
stands, and the row the person reads, held in place while the rows above it are measured. Both
apps keep views only for the rows near what is in sight over those heights (the Mac's
`ConversationView`, the phone's `Transcript`, whose `RowViews` hands a view a row left behind to
the next row of its form), so a chat of two thousand messages opens, streams and scrolls at the
cost of a screen of them. A chat on the phone reads on from the last item it took when the app
comes back in front, and rests while its screen is away (`ChatConversation.rest`: what it was
sending still goes, and words not sent then are the conversation's to hand to the chat's draft,
`onLeft`, since no screen is there to take them). Drafts are kept by chat in the device's defaults
for the person signed in (`SailChat` `ChatDrafts`) and go at sign-out. Its chat box rides the keyboard's guide; a request that waits is a card, a
row of the transcript like any other; the modes and the workspace's sessions open in the touch
kit's picker sheet. The harness's own sign-in runs in a terminal, so until the phone has one a
signed-out chat says to sign in from the Mac. `ci/bundle` lays the `.app` out by
hand from what `xcodebuild` builds of the package, with the Mac app's fonts; `ci/drive` runs the
drive on a booted simulator and brings its frames out. The Clients workflow's "SailPhone on iOS"
lane builds for a device, tests the touch kit on the simulator, drives the app and uploads the
frames. Nothing is signed yet: a device build is a later slice.

- **V1. Output shows on the next frame.** Output that finds the view idle (its display link
  paused) is drawn at once and the link resumed, so an echo meets the next display refresh;
  otherwise the next refresh draws it. A key that changes nothing on screen asks for no frame,
  so the view is still idle when its echo comes. Nothing holds output to batch it. A refresh that
  finds nothing changed pauses the link.
- **D1. No call on the main thread waits for a drawable.** A frame asks for the layer's next
  drawable on a background queue at the moment it needs one, and is drawn on the main thread when
  it arrives, reading the screen then (D2: output that came meanwhile is drawn once, none lost); a
  drawable the frame does not use is let go at once. An ask that brings none asks again while the
  window is on screen, and an off-screen window asks when it is seen. Where the display reports no
  presentation time, a frame counts as shown when its command buffer completed.
- **V2. One screen, one source.** The view draws only what `Screen.frame()` says and sends only what
  the screen's encoders make; no source of the app spells an escape sequence (a sweep test).
- **V3. Display-link changes happen on the main thread**, through one pacer that records each one.
- **V4. Composition never leaks.** While text is marked no key is sent; the commit is sent once, as
  itself. Dead keys and input methods go through `NSTextInputClient`, as Ghostty's view does.
- **V5. A frame in flight is never written.** Frame `n` writes instance buffer `n % 3` only once the
  frame that last read it completed, else it is not drawn this refresh; an atlas slot is reused only
  once every frame that used it completed, and growing the atlas makes a new texture.
- **V6. The artifact is the real thing**: signed with Developer ID and the hardened runtime,
  notarized and stapled, the bundled `sail` signed the same way and running `_pty-selftest` from
  inside the bundle; the drive build is never uploaded.
- **V7. Secrets stay in CI's keychain**, made for the signing step and deleted when it ends.

Input goes to the session on a serial queue of the view's, in order, never on the main thread,
since a send waits for a slow host. Programs may not write the clipboard; it changes only on the
person's ⌘C, and a paste that could run commands in a program that did not ask for pastes is asked
about first, naming its line count. The renderer draws one render pass a frame: backgrounds, then
glyphs and decorations from two atlases (one-channel coverage tinted per cell, and BGRA for emoji),
each an instanced draw of pixel rectangles that read their atlas texels exactly; a frame on the
display rasterizes at most 32 new glyphs and the next refreshes draw the rest, the cursor and
composing text placed first; a frame with anything left undrawn is drawn again, unless the atlas
cannot hold its items at once, when it shows what fits until the screen changes. Grapheme clustering
(mode 2027) is on in every SailVT screen from its creation and survives every reset, so an emoji
sequence, a flag or a skin-toned emoji is one two-cell cluster, as Ghostty draws it. A view draws
one session for the session's life (its streams have one reader); a ⌘ chord no menu takes sends
nothing; motion with no button held is sent once per cell, and only while a program tracks the
mouse; a Shift-click or a drag after a double or triple click extends by whole words or lines.

The `SailApp on macOS` check in `clients.yml` (which passes only when its parts have: the unit suites in
three shards, the drive in two parts, and the shipped app, each a job on its own runner) proves it on GitHub's standard `macos-15` runner, whose
paravirtual Metal device renders offscreen and reads back exactly: the renderer's golden frames
(every SailKit fixture at scale 2, dark and light; a pixel differs past 8 of 255 on a channel, a
frame fails past 0.1% of its pixels; emoji cells are left out of that and must hold colour), the
view's input tests with synthesized events (every suite `swift test list` names, each in its own
bounded run by `ci/test-suites`, which fails when a listed suite passes no test of its own or a
test stands outside any suite), the app driven against the local host of this commit's darwin
`sail` (the workflow's `host` job leaves it, built once per set of its inputs, and both macOS lanes wait for that job) with its latency budgets and against two control planes that `sail` starts on the runner (the drive waits, at every step, until the view has drawn the
screen's text in full; the renderer bench takes 300 full redraws, drawn offscreen with nothing read
back, on the drawing thread's CPU clock with the wall clock beside it), and the bundle checked on
every build. With all seven signing secrets (`ci/signing`
decides, and fails on some but not all) it is signed with Developer ID, its profile embedded and
its entitlements claimed, notarized, stapled and assessed by Gatekeeper; without them it is uploaded as an unsigned build and the signed-only check
is skipped. Goldens are recorded only by the workflow's `record-goldens`
input, never by a pull request's run. This job and the SailKit jobs run only when `clients/`, the
workflow, or what the darwin `sail` is built from (the build files and the Java modules' main
sources) changed (`ci/changes`; a job skipped by `if:` reports success, so no required check waits
on it). A pull request waits for no Mac on the server's account: its macOS jobs (the darwin `sail`'s, SailKit on
macOS, the suites, the drive, the shipped app) run only when it touches `clients/`, the workflow
or `ci/changes` (`ci/changes`' `mac`), so one that changes the server alone runs SailKit on
Linux, which holds the wire to the recorded goldens, and `SailApp on macOS` passes saying that
the app is driven against that server on main; it passes so only when every part was skipped and
`mac` is false. A push to main runs the macOS jobs on a server change too, so every server change
is driven against the app once, after the merge: main's Clients run is the verdict to read.
A pull request the owner's VM already proved waits for fewer Macs still. The clients lane runs the
whole client proof (the kit, the app's suites, the drive) in a throwaway VM on the owner's Mac,
which is no GitHub runner, and posts it on the head commit as the commit status
`clients/vm-proof`. `What the change touches` lists that commit's statuses (the head's, never the
merge's; `statuses: read`, on that job alone) and `ci/vm-proof` judges them: the pull request is
proved only when it comes from this repository, never a fork; it leaves alone what the darwin
`sail` is built from (`ci/changes`' `sail`: the VM proves against a `sail` built from main, so a
server change in the same pull request voids the proof); and the newest status of that context is
a `success` (a later `failure` overrides an earlier `success`) whose creator is the owner's own
account (the workflow's `VM_PROOF_LOGIN`; anyone who can write to the repository can post a
status of any context, so the context proves nothing) and whose description starts
`kit ok; app suites ok; drive ` and holds ` 0 failed`. A proved pull request skips SailKit on
macOS, the suites and the drive, and, once the description also holds `; ios ok`, SailKit on iOS
and SailPhone on iOS. It still runs `host` and the shipped app, which bundles that `sail` and is
signed and notarized on GitHub's runner alone, SailKit on Linux, the rules and all of CI.
`SailApp on macOS` then passes only when the suites and the drive were skipped and the other two
succeeded, and names the proof on each skipped part's line. No status, a status that fails any of
those tests, a new head commit (the status is on one sha) and any failure to read the statuses
all mean unproved, said in the job's log, and the hosted jobs run as before. A push to main, a
dispatch and a release are never proved: every hosted Mac job runs there.
A release calls the workflow for this job alone (`release.yml`'s `app`): its app bundles the
`sail-darwin-arm64` the release built and signed in the same run, used only once its sha256 is the
published one and its cosign signature is `release.yml`'s at that tag, so the app and the release
ship one binary, built and attested once; the app's zip is that run's artifact, which the release
job waits for and publishes as `Sail-<version>.zip` with its `.sha256`, once the bytes it downloads
by the artifact's id are the upload's digest. A release without the signing secrets fails at the
app's first step rather than publish an unsigned app, and so publishes nothing. The check also
asserts the binary's version is the tag's and its minimum macOS no newer than the app's
`LSMinimumSystemVersion` (`ci/check min-macos`, which `host-build` runs too on every darwin `sail` it builds). The jobs that
leave this commit's darwin `sail` (`host-lookup`, `host-build`, `host`), the SailKit jobs and the drive do not run in a release:
the same commit's Clients run on main drives it (a release does not wait for that run), and the drive's timing judgements must not cost a release its
app; the bundled `sail`'s own check under the hardened runtime still runs. Every macOS job runs on
macOS 15, never `macos-latest`: a binary takes its build image's macOS as its minimum, and 15 is
the oldest the app supports. `host-build` runs on Blacksmith's `blacksmith-6vcpu-macos-15` (an M4 whose
macOS 15 image follows GitHub's), where the native image builds in about 70 s instead of 5 to 6.5
minutes; it does not run in a release. It is the workflow's one paid runner ($0.08 a minute), so
the darwin `sail` is built once per set of its inputs, not once per run, as CI's Linux image is.
`host-lookup`, on Linux, names the key, everything the binary is built from: the runner's label
and the build command (both named in that job's `env` alone, the one place to change either), the
GraalVM build (what `java -version` prints, hashed), the poms, every module's `src/main` and the
app's `Info.plist`, whose minimum macOS the build is checked against; it then asks whether the
cache holds a binary under that key. `host-build` runs only when it holds none (the change
touches one of those inputs, or main has not built them yet): it builds, smoke-tests and uploads
the binary with its sha256 beside it. `host`, on Linux, is the job the macOS lanes need, and it
ends with the artifact `sail-darwin-arm64` in place either way: on a hit it restores the binary
and uploads it, so no Mac is used to obtain it; on a miss the build uploaded it. It fails unless
the build was skipped exactly when the lookup found the binary and succeeded otherwise, and
unless the file is not empty, a Mach-O for arm64 by its first eight bytes, and of the sha256 the
Mac that built and smoke-tested it recorded (no smoke test of a darwin binary runs on Linux).
Only a push to main saves, from `host`, and only when the Mac's GraalVM is the one the key names:
GitHub scopes a cache a pull request saves to that pull request's own merge ref and lets every
pull request restore its base branch's, so no pull request can replace the binary another run
takes, and the cache grows by one binary of about 28 MB per change of an input on main. Both
cache steps run on GitHub's own Linux runner: a Blacksmith runner sends `actions/cache` to
Blacksmith's store, which GitHub's runners do not read. Every other macOS job (SailKit on macOS, SailKit on iOS,
SailPhone on iOS, and `SailApp on macOS`, which holds the signing and notarization secrets) runs on
GitHub's `macos-15` runner. A release dispatched from a branch, not a tag, ships no app: the check
refuses a version that is no tag's, and says so. The app's zip, and its artifact, is named for its
attempt after the first (`Sail-<sha>-attemptN.zip`): a run's artifacts outlive their attempt, and
`download-artifact` keeps one per name, the one with the highest id, which need not be the newest,
so a re-run's zip named as an earlier one was dropped before its own id was looked for.

### A release of the Mac app follows its control plane's release

An app and its server speak one terminal wire only within a release, so an app built from a
release (`SailRelease` in its Info.plist, which `ci/bundle` sets only in a release run) follows the
`version` its control plane's `whoami` says, newer or older, never GitHub's newest. `AppUpdate`
(SailKit's `SailFiles`, Linux-tested) fetches `Sail-<version>.zip` and its `.sha256` from the GitHub
release `v<version>` over HTTPS, off the main thread, and stages the bundle only when the zip is
that digest, the bundle's `SailRelease` is that version, and its signature meets the requirement
built from the running app's own team and identifier (Apple's anchor, a Developer ID leaf; strict,
every architecture and nested code). A toast over the tabs says it is ready, with Restart; any quit
swaps it into the installed bundle's place (`replaceItemAt`), and a quit Restart asked for opens the
app again. Any other build, or an app signed with no team, never fetches. A failure is logged with
sizes only and tried again at the next `whoami`.

### The Sail app signs in with a passkey

One control plane, its address in user defaults. SailKit's `Account` (in `SailAPI`, Linux-tested)
holds the flow over two protocols: `PasskeyAuthenticator` (the platform's `PlatformPasskeys` in the
app, `SoftwarePasskey` in the drive) and `TokenVault` (`KeychainVault`). Enrolling is two calls
around one ceremony (`register/start` and `register/finish` with `X-Enrollment-Ticket`; the ticket
is taken as pasted, nothing else, and the field is cleared as it is read); it mints no
session, so a first use is two sheets. Signing in is `login/start`, the ceremony, `login/finish`,
the session into the vault, then `GET /v1/whoami`, asked again at launch and on activation.

- **S1. The token lives in one place:** one generic-password item per control plane in the
  data-protection keychain (service `sh.standardapplied.sail.session`, account the control plane's
  address, `WhenUnlockedThisDeviceOnly`, not synchronizable, the app's default access group), and
  memory for a request. The transport is ephemeral, so nothing an answer carries is written to disk.
  An ad hoc build has no App ID, so the Keychain refuses it (`errSecMissingEntitlement`), said so.
- **S2. Sign Out forgets** the item on this Mac; the session lives on at the server until it ends.
- **S3. An ended session signs out,** decided by `invalid_bearer_token` or `missing_bearer_token`
  from `whoami`, never by the status: a `403 forbidden` signs no one out.
- **S4. The address rule holds before any byte is sent:** plain `http` only to an IP literal in
  127.0.0.0/8, 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, `::1` or `fc00::/7`, parsed
  from the text with no name looked up; `https` with the system's trust otherwise. App Transport
  Security blocks plain HTTP to an IP address from macOS 14, so `Info.plist` excepts exactly these
  ranges and nothing else. No redirect is followed (the transport refuses every one, and says so),
  so no request, ticket or token reaches any server but the one the person named.
- **S5. The ceremony is the server's:** challenge, relying party, user and excluded credentials go
  to the authenticator unchanged, and a relying party other than `sail.standardapplied.com` is
  refused before any sheet.
- **S6. No software passkey ships:** `SailTestPasskey` is a dependency of `SailDrive` and the tests
  only; every build checks the shipped binary holds neither its symbols nor its marker.

The app claims `com.apple.developer.associated-domains` (`webcredentials:sail.standardapplied.com`)
with `com.apple.application-identifier` and `com.apple.developer.team-identifier`, authorized by a
Developer ID provisioning profile at `Contents/embedded.provisionprofile`; the domain's
`apple-app-site-association` names the app. Cancelling and finding no passkey are one answer on
Apple platforms, so a cancelled sign-in says what to do if this Mac holds none. The window is the
Sail look: terracotta for every accent, drawn by the app so the system accent never reaches it, its
label dark ink in the dark appearance and white in the light (3.43:1, so a label on the accent is
always bold, large text by the HIG's measure), content corners at 6 pt, a 60 pt icon rail with
Workspaces, Terminals and the account. The title bar is transparent over a full-size content view:
the rail's tint and the pane's surface run to the top edge under the platform's own window buttons.
Focus rings, selection and the caret are the accent's, through the window's own field editor; the look follows a
dark/light change while the app runs, every open terminal's palette with it: the screen is recoloured
in place (`Screen.setPalette`), its content, scrollback, selection and cursor kept and colours a
program set itself (OSC 4/10/11) kept; colour queries (OSC 10/11/4, `CSI ? 996 n`) are answered in
the new look; a program subscribed to scheme reports (mode 2031) is told by the writer only, at the
change and once more at every attach as the writer or take of the write, so an observer's look never
reaches it and a change made while the client was away is not left unsaid. The artifact is the
zip `ditto` made, uploaded unarchived, so one unzip gives `Sail.app`; CI checks the download as
Finder unpacks it.

### The Sail app's terminals: tabs and splits

"This Mac" is a `Workbench` value (SailKit's `SailWorkbench`, Foundation only, Linux-tested): tabs in
order, the selected one, and each tab's layout, a pane or a split (axis, ratio, two layouts), its name,
focused pane, focus history and zoomed pane. Every command is an operation on the value; the app
(`WorkbenchView`) opens or ends the sessions it names and draws the value, setting frames and
`isHidden` only. Frames are rounded to the display's pixels; a divider is 1 pt in a 7 pt area; no pane
goes under 10 columns by 3 rows and the padding.

- **W1. The value is whole after every operation:** each split's ratio strictly inside (0, 1), no tab
  empty, each tab's focused and zoomed panes in its tree, the selected tab one of the tabs, pane ids
  and session names unique.
- **W2. One view per session for life:** a pane's view is made once, attaches one session once, and
  stays in its tab's view until the pane closes.
- **W6. Persistence stores arrangement, never existence:** `workbench.arrangement` keeps tabs, trees,
  ratios, names, focused sessions and the selected tab; at launch only panes whose sessions the host
  lists live come back, and nothing stored opens a session.
- **W7. A close that may end a running program asks,** unless the session is over, or it is attached
  and its cursor is on a primary prompt row (OSC 133) of a shell that marks its commands (C), with no
  command it started still running (no D since its C), all forgotten at a full reset. A pane not
  attached asks, then is ended at the host on a connection of its own; if the host cannot be reached
  the session lives on and the next launch opens it as a last tab.
- **The minimum is the tree's:** no drag, key, equalize or split leaves any pane under 10 columns by
  3 rows at its tab's largest font, nor a pane already under it smaller; a move toward fitting is
  always taken. A window made smaller keeps the ratios and the panes clip; a restored layout that
  cannot fit is clamped so every pane keeps a divider's grip (7 pt), and focus leaves a pane with no
  area.

The strip lies in the title bar's row after the zoom button, on `chrome`; a tab takes every click on
it and never moves the window, and the strip's empty part is a plain view, so there the title bar's
dragging and double-click action stay the system's. A hidden view draws nothing and draws its screen
as it is at the next refresh when shown. Shader library and pipelines are made once per Metal device
and shared; each view keeps its own command queue, atlases and display link.

## Channels, threads and messages

The server side of the model Sail is becoming (channels, threads, a board, an inbox), built beside
rooms and specs and sharing nothing with them: no `ChangeLog`, no `EventBus`, no sync. Built so
far: the tables, the stores, the access rule, the HTTP calls, the change stream (`GET /v1/stream`),
agents in a thread, their turns, asks, tasks and the board for people, and each person's inbox. No
screen uses it yet.

### Tables (migrations 1010 to 1019)

| Table | Holds | Key and indexes, and what each is for |
|---|---|---|
| `channels` | a channel: its unique `name`, who created it and the `client_id` they named it by | `id`; unique `(created_by, client_id)`, which makes a retried create answer the same channel |
| `channel_members` | everyone who is or was a member: `kind` (`person`; offered agents are never stored here), the `name` they were last known by, `left_at`, and the read marks `read_through` and `unread_above` (below) | `(channel_id, member_id)`, no rowid; `(member_id, channel_id)`, which lists a person's channels |
| `threads` | a thread: title, `visibility` (`channel` or `restricted`), owner, `client_id`, its newest message's `last_seq`, author, preview (280 code points) and time, `activity`, `agent` (nullable harness name of the one agent taking part), `direct` (`owner` or `participants`; a new thread's is `owner`, `ThreadAgents.Direct.OF_A_NEW_THREAD`, which the one insert names: the column's own default is still `participants`, as 1011 made it, and no row is written by it), `direct_since` (the thread's `last_seq` when its owner last changed `direct`, default `0`: no one but the owner is handed a message at or below it), `agent_handed` (last message seq handed to the agent or present when it joined, default `0`), and `computer_project` and `computer_workspace` (the thread's computer, nullable: the owner's workspace its agent's turns run in) | `id`; unique `(channel_id, activity)`, which a channel's page, the unread check and the read mark walk; unique `(channel_id, owner_id, client_id)` for a retried create: a client id is its own person's, so another's is no clash and tells nothing; `idx_threads_agent` on `(agent) WHERE agent IS NOT NULL`, which `TurnStore.waitingThreads` walks at start |
| `thread_participants` | who takes part in a thread, and `since` which position | `(thread_id, member_id)`, no rowid; `(member_id, thread_id)`, by which one who leaves a channel or the roster is taken out of its threads |
| `thread_reads` | how far a person has read a thread | `(thread_id, person_id)`, no rowid |
| `messages` | a message: author, `kind`, text, `client_id`, `reply_when`, `event` (the position of its own row in the log), `mentions` (comma-joined ids in the order sent, nullable), `turn` (nullable turn number for messages written by a turn), `steps`/`seconds` (set only on `steps` messages), and `detail` (nullable JSON object holding `ask`, `answer`, or `clipped: true`) | `(thread_id, seq)`, no rowid: the table is stored in that order, so a page of a thread is one short range read; unique `(thread_id, author_id, client_id)` where there is one, for a retried post: a client id is its own author's. No id column and no other index |
| `thread_turns` | each agent turn of a thread: `agent`, `session` (`chat_sessions.id`, no foreign key because a chat is erased with its workspace), `handed_from`, `handed_to`, `first_item`, `last_item`, `since`, `ended_at`, `steps`, `tokens_in`, `tokens_out`, `cost_usd`, `duration_ms` | `(thread_id, turn)`, no rowid; unique partial `idx_thread_turns_open` on `(thread_id) WHERE ended_at IS NULL`, enforcing at most one open turn per thread and serving thread reads and settlement sweeps; partial `idx_thread_turns_session` on `(session) WHERE ended_at IS NULL`, serving `TurnStore.closed` by chat session |
| `thread_tasks` | one task per thread on a channel's board: `channel_id`, `stage` (`ready`, `in_progress`, `in_review`, `done`, `dropped`), `stage_at` (epoch milliseconds when it entered its stage), `board_order` (generated, virtual: 3 `ready`, 2 `in_progress`, 1 `in_review`, 0 `done`, NULL `dropped`), `accountable`, `needs` (nullable; `"nobody"` on the wire), `limit_cents`/`limit_seconds` (nullable), and the live claim (`claimant`, `claim_token`, `claim_client_id`, `claimed_at`, all non-null iff `stage = 'in_progress'`, and `claim_lapses_at`, set only for an agent's claim) | `thread_id`, no rowid, cascade-deleted with `threads`; partial `idx_thread_tasks_board` on `(channel_id, board_order, stage_at, thread_id) WHERE board_order IS NOT NULL` driving board reads; partial `idx_thread_tasks_lapse` on `(claim_lapses_at) WHERE claim_lapses_at IS NOT NULL AND needs IS NULL` serving `TaskStore.lapse()` |
| `task_waits` | directed acyclic dependency edges between channel-visible tasks of the same channel | `(thread_id, waits_for)`, no rowid, cascade-deleted with `thread_tasks`; `idx_task_waits_target` on `(waits_for)`, by which a task's waiters are found when it is dropped or taken off the board |
| `inbox_items` | one thing in a person's inbox: `person_id` (cascade-deleted with `fdes`), `thread_id` (cascade-deleted with `threads`), `channel_id`, `cause` (`ask`, `needs`, `review`, `mention`: what made it, which decides what ends it), `ask_seq` (the ask's message seq for an `ask`, 0 otherwise), `kind` (the wire's `ask`, `approval`, `review`, `waits`, `mention`), `message_seq` (the ask's, or the newest mention's; NULL for a task's), `text`, `options` (comma-joined decisions, an approval's only), `at`, and its snooze: `snoozed_until` (epoch milliseconds) or `snoozed_to_reply` (1), never both; `open` (generated, virtual) is 1 while neither is set | `id`; unique `idx_inbox_items_cause` on `(person_id, thread_id, cause, ask_seq)`: one item a person a thread a cause, and one an ask, by which every write that ends one finds it; `idx_inbox_items_person` on `(person_id, open, at, id)`, driving the page and the open count; partial `idx_inbox_items_wake` on `(snoozed_until, id) WHERE snoozed_until IS NOT NULL`, serving the wake pass; partial `idx_inbox_items_reply` on `(thread_id) WHERE snoozed_to_reply = 1`, by which a message opens what waits for it |
| `thread_computers` | a thread's own computer (V5): `project`, `workspace` (`t-` and the last 8 hex of the thread id, `ComputerRules.nameOf`), `state` (`starting`, `running`, `stopped`, `failed`, `gone`; `gone` is told as `none`), `template_version` (nullable), `reason` (why the last make or start failed, its owner's alone), `shared` (1 for a thread bound before V5 to its owner's workspace, which it shares until it is gone), `since`, `attempt` (which make or start may end the `starting` it began) | `thread_id`, no rowid, cascade-deleted with `threads`; unique partial `idx_thread_computers_name` on `(project, workspace) WHERE shared = 0 AND state <> 'gone'`: no two threads' own computers share a name |
| `channel_environments` | the project a channel's Environment is (V5, rule 4): `project` (unique: one channel a project), `shown` (the fingerprint, a SHA-256 of the environment object last told to the channel, null until told), `shown_seq` (the event that told it) and `template_current` (its template's current version as last told, migration 1020; null while none is known; each move of it tells every own computer of the channel's threads a `computer.changed`, `TemplateCurrent`) | `channel_id`, no rowid, cascade-deleted with `channels`; the unique `project` index serves `channelOf(project)` |
| `stream_events` | the log the stream reads: one row for every stored change | `seq`, `AUTOINCREMENT`: one sequence for the whole server. Catch-up pages range-read this key (`STREAM_PAGE` seqs at a time) and check each row against current membership and thread visibility |

Migration 1012 also adds `chat_sessions.thread_id` and its unique partial index
`idx_chat_sessions_thread` on `(thread_id) WHERE thread_id IS NOT NULL AND ended_at IS NULL`,
enforcing at most one open conversation per thread and serving `ChatStore.openForThread` and
`UnsettledTurns.unowned`. Migration 1013 adds `messages.detail` (`TEXT`), parsed on read by
`MessagingObjects.messageObject` (bounded by `MessagingLimits.DETAIL_MAX`) and merged into the wire
message object after `steps`. Migration 1014 adds `threads.computer_project` and `threads.computer_workspace`, which
`TurnStore.claim` sets from the conversation a turn runs in, in the statement that hands the turn its messages, so the turn's
own `thread.changed` says the thread's computer; `TurnStore.waiting` reads the workspace back, in the channel's project only, and
`ThreadWorkspaces.finder` kept a thread in it while its owner had it. Migration 1018 adds `thread_computers` and fills it
from those two columns, each bound thread a `shared` computer said `running`, told to no one; nothing reads or writes the two
columns after it, and a claim no longer sets the computer (`SchemaManagerTest.aV1017DatabaseIsWalkedToThisOneItsBoundThreadsSharingTheirOwnersWorkspace`). Migration 1015 sets every
thread's `direct` to `owner`: until it a thread was made with `participants`, a default the store could not tell from an owner's
choice, and an agent works in its owner's workspace on the owner's sign-in, so each owner lets the others in again; it adds
`threads.direct_since`; a database stamped 1015 while that entry was one statement (a development box of 15 Dec, never a
release's or main's) lacks the column and is made again, not walked. It writes no event: a turn open across the upgrade stays open and runs to its end, stopped by its owner
alone, and an app reads everything it holds again when its stream ends, as it does when Sail restarts
(`SchemaManagerTest.aV1014DatabaseIsWalkedToThisOneItsThreadsDirectedByTheirOwnersAlone`).

An agent is never a row of `channel_members`, `thread_participants` or `thread_reads`, so it never
counts in read state, unread or any participants list.

A message's id is `<thread id>.<seq>` (`MessageId`, the one place that writes and reads it). `seq`
is dense in a thread: 1, 2, 3, with no holes, the same for everyone who sees the thread. A thread's
`activity` is the `stream_events.seq` of the event that last moved it — its newest `message.added`,
or the `thread.changed` that added someone to a restricted thread — so it rises with every such
event and never ties; it is the order of a channel's page, what the page's token holds
(`PageToken`), and is carried on the wire in every thread object (HTTP answers and shared and
personal events alike).

No table points at `fdes` with a foreign key: one without a cascade would refuse `sail fde remove`,
and one with it would delete the member row that names the author of an old message. A trigger
marks a removed person's memberships left, keeps the name they had and takes them out of every
thread's participants; their messages, threads and read rows stay.

### Access

`MessagingAccess` is the one rule, and it reads only membership and participant rows: a person
reads and writes a channel as a member who has not left, and a thread as such a member of its
channel who, when the thread is restricted, also takes part in it. No role is read anywhere, so an
admin has no way into a restricted thread, or into a channel they are not in. Every store method
checks inside the snapshot or the write transaction it guards (the rule refuses to be asked
outside one), so a removal that races a post cannot lose. What the caller may not see answers as
absent: one exception (`MessagingNotFoundException`), one `404` body, whether the id is unknown,
the caller was never a member, has left, or is not a participant.

Every route declares a gate (`RouteGateSweepTest`): `Gate.MEMBERSHIP` for a read and for marking
read, which is the caller's own state; `Gate.MEMBERSHIP_WRITES` for everything else, which first
refuses a credential whose role writes nothing (`403 read_only_credential`), as every other door
does. One read declares the writes' gate: `GET /v1/channels/{c}/candidates` lists whom the caller
can add, so who reads it is exactly who may add a member, by the add's own gate and the add's own
membership check, and by nothing else. It is also the one call that reads a scope: the roster it
lists from is the roster as the caller may read it (`FdeStore.visibleTo` in `Access.audience`'s
scope, the rule `GET /v1/fdes` lists by), so it names no one the caller could not already list.
Membership itself is still decided by `MessagingAccess` alone. The router finds the person the credential acts for as the preferences do
(`Access.attendee`); a credential that acts for no person is refused with `403`.

### The calls

`MessagingRouter` is mounted on `SailApiServer` at `/v1/me`, `/v1/channels` and `/v1/threads`.
The JDK's server picks the context with the longest matching prefix, so `ApiRouter` is mounted at
`/v1/me/` as well and keeps `/v1/me/preferences`. Both routers answer through `ApiExchange` (the
refusal ladder and the response writer). The shapes are WIRE.md's, and each call has a recorded
example (`WireGoldensTest`), all from one run of one scenario, so their cursors are in one order
(the agent-turn examples are a second scenario's, run over the chat engine with a scripted harness,
and in an order of their own: `TurnWireGoldens`):
in `clients/SailKit/Tests/Goldens/wire/` when the apps' kit makes or decodes it, which the kit's
own test holds that folder to, and in `wire-next/` until then. An answer's `Seq` header is recorded
as `response.headers.seq`. The test lists no example: it reads the two folders
(`WireGoldensTest.place`). An example only `wire/` holds is checked there; every other one is
checked in `wire-next/`, a new one included, so an example in neither folder fails, and so does a
file in either that the scenario does not produce. A name in both is an example the server now
sends otherwise than the kit reads it: `wire-next/` holds it as sent and the `wire/` copy is the
kit's, left as it is and no longer compared with the server's answer. The pull request that teaches
the kit an example moves its file over, and touches no Java. Eleven are in both today: the five
whose thread carries `activity` (`channel-threads`, `thread-created`, `thread-participant-added`,
`thread-participant-removed`, `thread-read`) and the six commands whose only difference is their
`Seq` (`channel-created`, `channel-member-added`, `channel-member-removed`, `channel-read`,
`message-posted`, `message-posted-again`).

| Call | Answers |
|---|---|
| `GET /v1/me` | the person, the server's id (the database's catalog id), their channels each with `unread`, `inbox_open` (their open inbox items, read in the same snapshot) |
| `POST /v1/channels` `{client_id, name}` | `201` the channel; the creator is its first member |
| `POST /v1/channels/{c}:read` `{up_to}` | the channel, with `read_up_to`; everything the caller sees in it that was told at or before the stream position `up_to` is read, and nothing told after, stored as one mark (`read_through`) that only rises: what the person had seen when they read it, so a read sent late or after one that named a later position reads no more. `up_to` is required (`422` when missing, not an integer, below 1, or past where the stream stands). A read at or below the mark, or of a channel that holds nothing unread, writes nothing and answers the channel as it is. `unread` is true when something told after `up_to` is unread |
| `GET` · `POST {id}` · `DELETE …/{id}` `/v1/channels/{c}/members` | the members, those who left included (`left`), followed by one `kind: "agent"` member (`harness: <id>`, `left: false`) for each agent the channel offers; `201` the member; `204`. Any member adds a person; a person removes themself and only the channel's creator removes someone else (`403`), until channels have admins. A removal marks, never deletes; the last member cannot leave (`409`) |
| `GET /v1/channels/{c}/candidates` | `{candidates: [{id, name, handle}]}`: the people the caller can add, by `id`, at most `MessagingLimits.CANDIDATES_MAX` (1,000), the first by id (no page; a query is refused `422`). Active people of the roster as the caller may read it (`FdeStore.visibleTo`, in the scope `Access.audience` gives the caller: everyone for a person whose projects are not restricted, else those who can touch a project they hold, as `GET /v1/fdes`) who are not members now: one who left is listed again; a disabled person and the caller are not; an agent never. One snapshot: the caller's membership, the position, the channel's active member ids by its key, the caller's roster row, the roster (`ChannelCandidates.of`) |
| `GET /v1/channels/{c}/threads?before=&limit=` | a page, newest activity first, and `next` when there is more |
| `POST /v1/channels/{c}/threads` `{client_id, title?, text, visibility?, mentions?}` | `201` the thread, with `channel: {id, unread}` as a post answers it; it, its first message and any agent joined by a mention are one transaction |
| `GET /v1/channels/{c}/board?before=&limit=` | a page of cards (`{thread, blocked_by}`) of every task but those `dropped`, in the board's order (below), driving from `idx_thread_tasks_board` under `MessagingAccess.VISIBLE`, with `next` (`PageToken.encodePosition`) when there is more |
| `GET /v1/channels/{c}/environment` | the channel's Environment (`WIRE.md` 4j) to any member who has not left, a scoped one too (rule 5); the channel's `404` to anyone else |
| `PUT /v1/channels/{c}/environment` `{repositories?, computer?}` with `If-Match` | `200` the Environment (a no-op writes nothing), `201` when it set the channel up; `403` to a member who may not configure the project, `409` a set-up over a project of the channel's name, `412` a stale tag, `422` the body's own fields in the definition's words; `task_limit` and the agents are not taken |
| `POST {id}` · `DELETE …/{id}` `/v1/threads/{t}/participants` | the thread; its owner cannot be removed (`409`) |
| `POST {id}` · `DELETE …/{id}` `/v1/threads/{t}/agents` | the thread; only someone who would direct the agent adds it, the owner, or anyone who posts there once `direct` is `participants` and the agent asks before it acts (`403` in words for anyone else; `409` if another is already taking part), and only the thread's owner removes its agent (`403`); neither moves `activity` |
| `PUT /v1/threads/{t}/direct` `{direct}` | the thread; only the thread's owner sets `direct` (`owner` or `participants`, `403` otherwise); does not move `activity` |
| `PUT /v1/threads/{t}/task` `{stage?, accountable?, needs?, waits_for?, limit?, claim_token?}` | `201` when putting the thread on the board (default `ready`, caller accountable), `200` on a change or no-op; the thread object with its `task` |
| `DELETE /v1/threads/{t}/task` | `200` the thread with its task removed (idempotent when none); accountable person only (or anyone who can post once accountable no longer acts), refused `409` while another task waits for it |
| `POST /v1/threads/{t}/task:claim` `{client_id, take_over?}` | `201` (or `200` on a retried `client_id`) the thread with top-level `claim_token` (no route says when a claim lapses: every caller is a person, whose claim has none); `take_over: true` is accountable-only on a claimed task and mints a new token |
| `POST /v1/threads/{t}/task:renew` `{claim_token?}` | `200` the thread; a person's claim has no bound, so nothing is written; writes no stream event; `409` on a wrong or dead token, or, with none, "Nobody holds this task." or "<name> holds this task." |
| `POST /v1/threads/{t}/task:release` `{claim_token?}` | `200` the thread back in `ready` with its claim cleared and `needs` kept; refused as `task:renew` is |
| `GET /v1/inbox?before=&limit=` | `{items, next?, inbox_open}`: a page of the caller's items, open first then snoozed, each the latest first (below), with `next` (`PageToken.encodePosition`) when there is more |
| `POST /v1/inbox/{i}:snooze` `{until}` | `200` the item with `inbox_open`; `until` is an instant to come (`422` "until must be in the future.") or `next_reply`; the item's snooze as it stands writes nothing |
| `POST /v1/inbox/{i}:done` | `200` `{id, inbox_open}`: the item is gone from the inbox and nothing else changes; `409` "Answer this in the thread, or snooze it." for an agent's `ask` or `approval` (`InboxItem.Kind.asks`), checked after the item is found; `404` once it is gone |
| `POST /v1/threads/{t}:read` `{seq}` | the thread, with `channel: {id, unread}`: whether the caller's channel still holds something unread once this read is stored; the mark never moves back |
| `POST /v1/threads/{t}:interrupt` | the thread; stops the open turn asynchronously when the caller may direct (`403` otherwise while an agent is taking part; no-op with no agent or no open turn); no body or query |
| `GET /v1/threads/{t}` | one thread as the caller sees it, with their `last_read_seq`, its open `turn` (with `words` and `next_index` while this server holds them) and `Seq` header |
| `POST /v1/threads/{t}/computer:start` | the owner's: `202 {thread_id, computer}` when the thread's computer is begun (made or started off the request, as the owner), `200` writing nothing when it is starting or running; refusals in `ComputerStarts` and `ComputerRefusal`'s words; no body or query |
| `POST /v1/threads/{t}/computer:stop` | the owner's (V8 rule 16): `202 {thread_id, computer}` when a running computer no agent's turn is in is stopped off the request (`ComputerEnds`), then `computer.changed`; `200` writing nothing when it is stopped already; no body or query |
| `GET /v1/threads/{t}/computer/holdings` | the owner's, of a stopped computer: `{thread_id, computer, shared, repositories, unread?, confirm}`, what a delete would lose as a look made now reads it (`WorkspaceGit`), and the word that confirms losing it |
| `POST /v1/threads/{t}/computer:delete` | the owner's, of a stopped computer: `202` when a look made now finds nothing, or what `{confirm}` names; deleted off the request only if a look made again under the workspace's lock the delete holds is still what was confirmed, then `computer.changed` `none`; else `409 workspace_holds_work` naming what it holds |
| `GET /v1/threads/{t}/computer` | the owner's: `{kind, state, template_version?, template_current?, since?, project, workspace, reason?}`, `reason` only while `failed`; `409` while it has none or one running or stopped is no longer theirs |
| `POST /v1/threads/{t}/files:ticket` | the owner's (`ThreadComputers.files`, gate `TERMINAL`): `201 {ticket, address, expires_at, place: {project, workspace}}` with `Seq`, the terminal door's files ticket for the thread's computer while it runs; refused, never starting it: `404` unseen, `403` anyone else (an admin too), `409` none or gone, `404 terminal_not_offered`, `403 read_only_credential`, `409` starting or failed, `409 workspace_stopped` stopped; no body or query |
| `GET /v1/threads/{t}/messages?before_seq=&limit=` | a page, newest first, and the caller's `last_read_seq` of the thread: the value `GET /v1/threads/{t}` answers, the channel's read counted in, read in the page's snapshot with its `Seq` |
| `POST /v1/threads/{t}/messages` `{client_id, text, when, mentions?}` | `201` the message, with `channel: {id, unread}`: the caller's channel once the post has read the thread for them; an agent mentioned by someone who may add it joins in the same transaction (anyone else's mention of an agent is stored and joins nothing); a newly created message with `when: "now"` from someone who may direct stops an open turn (from anyone else it stores normally and interrupts nothing); only a message of someone who directs the agent is ever handed to it |
| `POST /v1/threads/{t}/messages/{m}:answer` `{client_id, decision, message?, answers?}` | `201` the `answer` message, with `channel: {id, unread}` as a post's answer (or `200` for a retried `client_id` with the same body); only the thread's owner may answer (`403`), and the reply goes through the chat engine's own parser and delivery path (`422` for bad shape or unsupported decision, `409` once answered, withdrawn or no longer waited for) |
| `GET /v1/threads/{t}/steps/{message}?after=` | `{"items", "next"?}` with `Seq` header read in the same snapshot as `TurnStore.stepsOf`: one page of the turn's chat items as `ChatLog.wire` formats them; `404` when the thread is invisible, the message is not a `steps` message of this thread, or its chat log is no longer kept |

Every answer but a refusal carries the header `Seq`, the newest `stream_events.seq`
(`StreamLog.position`), read from `sqlite_sequence` rather than the table, so a log trimmed to
nothing does not go back to 0. A `GET` reads it in the same snapshot as its data. A command reads
it in its own write transaction after its last write (`Positioned`, `Created.seq`): the position
its own events left, or the one it found when it wrote nothing, as a create sent again does. It is
never read after the commit, where another writer's event could already be counted
(`CommandPositionTest` commits one there; `MessagingRouterTest` holds every route of the table to
the header). A create sent again with the same `client_id` and the same body answers
`200` with the same object and writes nothing; with another body, `409`; and once its creator no longer sees what it made, it is
never handed back. A body field no call reads is refused (`422`).
The bounds are named once, in `MessagingLimits`: pages of 50, at most 100; a title of 200
characters; a text of 16,000; 20 mentions a message; 1,000 members a channel; 1,000 candidates an
answer.

### Agents in a thread

At most one agent takes part in a thread (`threads.agent`, a harness name, or `NULL` for none). It
always acts for the thread's owner (`for_person` on the wire, derived from `threads.owner_id`,
never stored). `MessagingObjects.threadObject` adds `"agent": {"id", "for_person", "direct",
"direct_effective"}` after `"participants"` only when `threads.agent` is non-null.

`ChannelAgents.offered` decides which agents a channel offers by reading the catalog project its
Environment is (`channel_environments`, below), taking its definition's `agent().installs()`
in order and keeping only harnesses Sail knows that have a chat form (`Harness.chat().isPresent()`).
A missing project, missing agent section or unreadable project definition offers none, so a
channel's people and posts never fail on a broken definition. `ChannelStore.members` appends those
offered agents after the people (`kind: "agent"`, `name` from `Harnesses.displayName`,
`harness: <id>`, `left: false`); nothing is stored and no event is sent for them.

`Mentions` holds the mention rule for both `createThread` and `postMessage`: at most
`MENTIONS_MAX` (20) ids, each matching `MessagingLimits.PERSON_ID` with no duplicates; inside the
write transaction, after the access and retried-`client_id` checks, one `json_each` query checks
which ids are active channel members, and only when any remain does it read
`ChannelAgents.offered`. A remaining id that is offered is an agent mention (at most one agent a
message, else `too_many`); any other remaining id is refused with `not_in_channel` when it is an
active person on the roster or a known harness name (`Harnesses.names()`), else `unknown`. Refusals
throw `MessagingMentionException`, answered as `422 invalid_request` with
`field_errors: [{"field": "mentions", "message": <why>}]`, and write nothing. Mentioning a person
only stores the id and never adds anyone to a restricted thread. An offered agent mentioned by
someone who may add it (`MessagingAccess.mayAdd`, below) joins in the same transaction when the
thread has none (`message.added` then a shared `thread.changed` that does not move `activity`),
and is refused with `409` when a different agent is taking part; mentioning the agent already
taking part does nothing more, and anyone else's mention of an agent is stored with the message
and joins nothing, the message posted as any other. Retried `client_id`
creates and posts compare `mentions` alongside the rest of the body and write nothing (never
re-adding an agent the owner removed since). `MessagingObjects.messageObject` adds `"mentions"` after
`"text"` only when non-empty.

Only someone who would direct an agent puts it in a thread (`POST /v1/threads/{t}/agents`,
`Gate.MEMBERSHIP_WRITES`, and a mention; `MessagingAccess.mayAdd`, which asks
`DirectAccess.wouldDirect` of the one direction rule): the thread's owner, or, once `direct` is
`participants`, anyone who posts there, and then only an agent that asks before it acts, so Codex
is its owner's alone to add. Anyone else's `POST` is refused `403` `"Only this thread's owner adds
an agent to it. Ask them to, or start a thread of your own."`: an agent is never armed for the
owner's next message by someone it would not listen to
(`ThreadTurnsTest.onlyWhoWouldDirectAnAgentPutsItInAThread`). Only the thread's owner may remove its agent
(`DELETE /v1/threads/{t}/agents/{id}`) or change `direct` (`PUT /v1/threads/{t}/direct`), with
`403` for another person who sees the thread and `404` for anyone who does not. Each mutation
appends a shared `thread.changed` without moving `activity`. `ThreadAgents.Direct.effective(agent)`
returns `owner` whenever `!HarnessChat.asks()` (`ChannelAgents.ownerDirectsAlone`: `true` for
Codex, `false` for Claude Code and Antigravity) and otherwise returns the stored `direct`.
`ThreadAgents.mayDirect(personId, threadId)` answers in one read snapshot
(`MessagingAccess.THREAD_DIRECT_SQL`) whether a person may direct the thread's agent: they must be
able to post in the thread, the thread must have an agent, the thread's owner must still act in it
(active on the roster, a member of the channel who has not left, and still seeing the thread: the
agent runs on the owner's sign-in, and an owner who left the channel and came back is no
participant of a restricted thread), and either the caller is the owner or
`direct.effective(agent)` is `participants`. A new thread's `direct` is `owner`: the agent works in
the owner's workspace on the owner's sign-in, so no one else directs it, an admin neither, until
the owner sets `participants` (`PUT /v1/threads/{t}/direct`, the one way; creating a thread takes
no `direct`). Everyone who sees the thread still posts in it: a reply of someone who may not direct
is a comment for people, stored and shown, and never handed to the agent, with the owner's next
message or later (`DirectAccess.hands`). Setting `direct` records the thread's `last_seq` as
`direct_since`, and no one but the owner is handed a message at or below it: what a member posted
as a comment stays one when the owner lets them in, and starts nothing
(`ThreadAgentsTest.aNewThreadsAgentTakesDirectionFromItsOwnerAloneUntilTheOwnerLetsTheOthers`,
`ThreadTurnsTest.aNewThreadsAgentIsDirectedByItsOwnerAloneAtEveryDoorUntilTheOwnerLetsTheOthersIn`).
`direct_effective` does not say that an owner no longer acts: no event tells a thread's readers
that its owner left, so an app goes on offering Queue and Stop in a thread set to `participants`
whose owner is gone until it reads the thread again; the server hands and stops nothing there, and
refuses the stop in words that say so.

### An agent's turns

`ThreadTurns` (`sail-infra`) drives agent turns in threads over `TurnStore` (`sail-core`) and the
shared chat engine (`ChatOfThread` and `ThreadTurnTap`). HTTP requests never wait for an agent:
posts, interrupts and settlements hand work to `ThreadTurns`'s executor (a virtual thread per task
in production), serialized per thread by a lock object in `TurnRunner.threadLocks`.

**Owner, workspace and sign-in.** An agent in a thread always acts as the thread's owner, in the
thread's computer, a workspace of the owner's, never another person's.
A thread's terminal ticket (`ThreadComputers.terminal`) attaches only to a live shell its owner
opened in the computer, chosen or named; an agent's pty session is never handed out; a stopped
computer is started first, as the owner's `computer:start` starts it. A thread's files ticket (`ThreadComputers.files`) is the
door's FILES ticket for the same computer, decided at the host as every files ticket is (the workspace's sole owner), and
starts nothing: a computer not running is refused in words. In the Mac app a thread's tickets are `ThreadTickets` (SailKit
`SailTerminal`), asked by the thread alone and, after the first, only once `ComputerWatch` holds the computer running; the
thread's Files (`ThreadFiles`) hold the same `FilesStage` a workspace tab holds, the thread's pane its host. A thread's file with
unsaved text outlives the store's replacement and its thread's absence (`ThreadPane.letGoFiles`, `KeptFiles`): kept for the
sign-in handle that opened it, shown only while that person is signed in, closed unseen when another signs in, and followed
again only for that person and only from the same computer (its `since`). Quitting and signing out ask about every unsaved
file pane through `ShellApp.askAboutUnsaved`. `TurnRunner.ensureSession`
asks `TurnRunner.computerOf` for the computer the turn runs in: a thread bound before V5 shares its
owner's workspace while `ThreadWorkspaces.holder` says it is still theirs (whole or being made, not a
spec's; one that fails leaves an open conversation as it is and notes why); once it is gone it is
marked `gone` and the thread asks for its own. A computer of its own is the turn's while it is
`running`; `starting` and `failed` leave the turn waiting with no note (the owner's Start Computer
tries a failed one again); otherwise `ComputerStarts.forTurn` asks for one as the owner, and a rule
that refuses it is one `note` in the agent's words (`ComputerRefusal.inThread`). An open
conversation in another workspace or project is ended. Then `ChatOfThread.open` runs as the owner
(`ChatLaunch.asPerson`), admitted through `ChatLaunch.admit` in `ChatLaunch.firstMode(harness)` with
model null, using the owner's default stored login when present (`ThreadWorkspaces.hasStoredLogin`),
else the workspace's own sign-in when `ChatLaunch.signsInInside(harness)` is true, else refusing as
any chat with no stored login. Any admission or start refusal (`ApiException` or
`IllegalArgumentException`) becomes a `note` message in the refusal's own words.

**A thread's own computer (V5b).** `ComputerStore` (`sail-core`) holds `thread_computers`; every
change of state is one transaction, a compare-and-set on the state it changes (the end of a make on
its `attempt` too), appending one shared `computer.changed` to the thread's audience that moves
neither `last` nor `activity`; a failure first posts Sail's one `note` (`ComputerRules.FAILED_NOTE`)
and keeps why in `reason` for the owner's `GET …/computer` alone. `POST /v1/threads/{t}/computer:start`
(`ComputerStarts.start`) refuses in order: not found, not the owner, no Environment (no project
linked to the channel, or one the catalog no longer holds: `ComputerMaker.hasProject`),
`Access.decide(ENTER_WORKSPACE)` as the owner on the workspace reached through the channel (rule 5:
their scope does not hide the channel's project), a name Incus cannot take,
a box with no Incus or ZFS pool (`500 container_error`), no template version, then, inside
`ComputerStore.begin`'s transaction, the owner's cap (`ComputerRules.RUNNING_CAP`, their own computers
`starting` or `running`; `ThreadMachines.runningCap`, host.yaml's `computers.per_person` when set, the refusal naming their threads whose computers run and pointing to Workspaces) and a name another thread's computer holds; it answers `202` and runs the
make on the executor, or `200` writing nothing when one is up. The make (`ComputerStarts`, one at a
time a thread under the thread's own lock) runs as the owner (`RoleRule.principal` of their handle)
through their own workspace doors (`IncusComputers`: `WorkspaceDoors.create` with the label
`user.sail.thread=<thread id>` and `user.sail.title=<thread title>`, which the workspace listing's row answers as `title` in its owner's list alone (`Workspaces.list` with the reader's person id, `SailOperations.workspaces`; another member or an admin reads the row with no title, for a restricted thread's computer or an open one, and no other route carries a workspace's labels; a box admin with a shell on the box can read the raw Incus labels, which is outside what the API promises), a clone of the template's current version with the owner's
credentials and labels, or `WorkspaceDoors.start` of one whole already), never the caller's or an
admin's; whatever it ends in wakes the thread's turn. A restart makes again every computer left
`starting` (`ThreadTurns.recover`). `ComputerLifecycle`, a pass each `ComputerRules.PASS`, reads every
workspace once (`ComputerMaker.seen`) and tells a stop, start or delete made outside the server; stops
an owner's computers once they no longer act in the thread (at once on a removal, through
`ThreadTurns.settleNow`), one idle `ComputerRules.IDLE` (no open turn, no exec in it), and retires one
`ComputerRules.DONE_KEPT` after its task was done or dropped: deleted when every repository under
its dev user's home (the Environment's under `workspace/`, any cloned by hand, one inside another,
the home itself; `WorkspaceGit.reposIn`, a find run as root within `WorkspaceGit.FIND_SECONDS`,
`WorkspaceGit.REPO_DEPTH` levels deep, hidden folders and `node_modules` left out, NUL-ended so any
name reads; each with its worktrees and submodules, `WorkspaceGit.LEFT`) has no uncommitted change,
untracked file (ignored ones not counted), stash or commit no remote has. Every script runs in the
workspace under `timeout -k`, ending its whole process group before the exec's own 3 minutes, so
none outlives a read cut short. Work kept (`ComputerMaker.Why.UNSAVED`), a repository the
Environment names missing (`MISSING`), or a look that cannot be made (`UNREAD`: the listing, git,
Incus, or the start for the look failed) keeps it: marked `user.sail.kept` and stopped, and Sail says
so once in the thread in the words for why (`ComputerRules.keptNote`, never naming a file,
repository or address), posted in the transaction that records it told
(`ComputerStore.keptTold`, `thread_computers.kept_told` holding the task's stage time it was told
for), so neither a look again nor a restart says it twice, and a start (any write into `starting`
or `running`) or the thread done again lets the next keep be said; its start clears the mark
(`IncusComputers.bringUp`). A kept computer is still stopped when idle. One something runs in is
left for the next pass, neither deleted nor kept. A shared computer is only told. The pass lists the
rows before it reads Incus and decides each under the thread's lock (`ComputerStarts.exclusive`),
read again there and left to the next pass when it changed meanwhile; a turn finds its computer
and claims under the same lock (`TurnComputers.exclusive`), so no pass stops a computer a turn is
opening in, and an open conversation in the computer the thread still has (stopped, starting, or a
shared workspace not listed once) is kept and resumed, not ended; a workspace Incus does not list, or
lists for another thread, is `gone` only when two passes running say so, which wakes the thread. A
shared computer is started only while Incus labels it its owner's, and a turn never says one gone.
The pass takes each thread's lock only when free (`ComputerStarts.tryExclusive`; 256 locks shared by
hash, so they never grow), looks at a kept computer again each `ComputerRules.KEPT_RECHECK`, and wakes
the owner's waiting threads (`ComputerStarts.freed`) when one of their computers stops counting to
the cap; a refusal is noted once a cause (`TurnComputers`), a failure again for the same reason with
no second note. A clash of names takes the last 12, then 16, hex of the thread's id
(`ComputerRules.namesOf`); a computer that went between its read and its begin is read again
(`ComputerStore.Changed`) before a new one is made. Proved on a real box by
`ThreadComputerIncusIT`.

**A channel's Environment (V5a1).** A channel's project is stored (`channel_environments`,
migration 1019, linked at the upgrade to the catalogued project of the channel's name, the one
place name equality decides, only where the channel's creator could configure that project then
(an active admin, or an active member who sees every project or holds its grant: the CONFIGURE row
over the roster's scope), else left for someone who may to link (a set up over an existing project
links it, and the server's log names such channels as it starts); a project renamed here keeps its channel, `ProjectStore.rename`), and
read from there wherever a channel's project is resolved: the agents it offers
(`ChannelAgents.offered`), a thread's computer (`ComputerStore.owned`), and nothing by name.
`EnvironmentStore` (`sail-core`) reads it for a member who has not left (rule 28; a scoped member
by `Resources.throughChannel`, rule 5) and changes it for a member `Access.decide(CONFIGURE)` allows
on the project (rule 1, decided before the tag; the journal decides the write again), under the tag of its repositories
and size (`EnvironmentStore.tagOf`): another tag is `412`, a change that changes nothing writes and
tells nothing, a repository asked keeps the branch and forge of the one of its address, and a
channel with none is set up by making the project of its name (all chat-capable agents installed)
and linking it (`201`, rule 3). It renders the wire object itself (`WIRE.md` 4j), its people by id
in one statement, from the definition and what the box knows beside it (`EnvironmentStore.Facts`,
read from memory): the template as `EnvironmentTemplates` last read it (`TemplateBuildService.status`,
off the request; unavailable when Incus does not answer), judged against the definition now, and a
size on its way (`EnvironmentSizes`, rule 23: `ProjectResourceReconciler` on a virtual thread after
the change answered, `computer.pending` meanwhile, the workspaces that refused it in
`computer.failed` until the next change, in memory). Each render that differs from the channel's
stored fingerprint is told by one shared `environment.changed` in the same transaction
(`EnvironmentStore.retell`, or the change's own), so each real change is told once, a restart
included: `Environments` tells after each change, after each build step and end and each template
verb this server runs (`TemplateMoves`, from `SailOperations` and `TemplateBuildService`), folded
while one waits, under a project's lock so what it reads of Incus only moves forward, and by a pass
every 30 s (`Environments.EVERY`) that finds what the command line or a sync changed. No request reads Incus: a template not read yet is answered absent, read off the request, and told
then, even when it is what the channel was told before (`EnvironmentTemplates.answeredUnread`); a
pass reads every template with Incus listed once (`TemplateBuildService.statuses`), keeps a read
only over one begun earlier, and writes nothing for a channel that did not move. An answer adds
what its reader alone is told (`may`, decided by `Access`, and their own workspaces that kept
their old size by name; events carry only how many). A repository address is shown without its
user part, a build's words too, and none is written with one (`ProjectDefinition
.requireNoUserInAddresses`, on every write of repositories, never on a read). The first pass
runs as the server starts, once the builds a restart cut are ended, so their template is not told
building; a request that meets a template not read since the start (before that pass, or a channel
just set up) reads it once. A thread's own computer is its owner's whatever their scope (rule 5): the
workspace door (`WorkspaceDoors.decide`, its create and `HostLanes.decide` for a terminal, files
and an agent's turn) and the pty host's project check for a session in it
(`PtyAdmission.project(project, workspace, who)`) decide on `Resources.throughChannel` when
`ChannelComputers.owns` says so, and on the project's scope otherwise; the owner who leaves the
channel or the roster is refused the next ticket, and the computer is stopped (rule 11), which ends
an open terminal in it, where an ordinary workspace's attached terminal is not cut. A resize of a project runs under its lock, one at a time, applying the
definition as it is then; a project deleted takes its channel's link with it (in the one place a
project row is erased, local or synced), and a rename here moves it. Statements: a read 7
(`EnvironmentStoreTest.READ_STATEMENTS`), a re-tell 5 when nothing moved and 7 when it tells.
SailKit holds a channel's Environment only while it shows (`SessionStore.open(environment:)`),
keeps it true by `environment.changed` under the board's cursor rules, reads it again after a break,
and sends a change with `If-Match`; on a `412` it reads the Environment again and hands it to the
Change sheet, which offers Save Changes over theirs or Start Over.

**Starting a turn, what is handed, and the atomic claim.** `TurnStore.waiting` reads in one
snapshot (present only when the thread has an agent and no open turn) the unhanded human text
messages (`seq > agent_handed AND kind = 'text' AND turn IS NULL`) that are handed, by one rule
in two places: `DirectAccess.hands` decides, read through `MessagingAccess.threadDirect` once per
distinct author, and `MessagingAccess.MAY_BE_HANDED` is the part of it a query decides (the author
owns the thread, or `direct` is `participants` and the message is past `direct_since`), so the
newest `TURN_WAITING_MAX` read count only messages that may be handed and no number of comments,
before or after it, buries what someone who directs said
(`TurnStoreTest.aFloodOfCommentsAfterTheOwnersMessageNeverBuriesIt`,
`aFloodOfCommentsIsNeverHandedAndNeverKeepsALaterDirectorsMessageFromItsTurn`;
`theQueryThatBoundsATurnDropsNothingTheRuleHands` holds the two equal). Of those, the newest whose
text fits `TURN_TEXT_MAX` characters (always at least one) are handed, oldest first. No one else's
message is ever handed, as context or otherwise. The rule reads who directs now, not when a
message was posted: a reply made while the owner was out of the channel is handed once the owner
is back, where the owner had let the others direct. A batch is each handed message as
`@<handle> (<name>): <text>`, joined by `"\n\n"` (`ThreadWorkspaces.batch`), the handle and name
as the roster has them now: the handle comes first because no one else has it, whereas two people
may carry one name and a name may hold `": "`. Every line of a text after its first is indented
four spaces, whatever ends it (`\R`), and a line end in a name is a space, so a line at the margin
begins a message and no text passes for another author's
(`ThreadTurnsTest.aMessageHandedToTheAgentCannotSpeakInAnotherAuthorsName`,
`aBatchNamesEachAuthorByTheirHandleAndKeepsEveryLineOfAMessageUnderIt`). With nothing to hand
there is nothing waiting and no turn starts. `threads.agent_handed`
is set alongside `threads.agent` (`addAgent`: `last_seq`, so earlier messages are never handed;
mention-join in `postMessage`: `seq - 1`, so the joining message is handed; `createThread` with a
mention: `0`). `TurnStore.claim` is the one atomic decision in a write transaction: it re-checks
that the thread still has that agent, `agent_handed` has not moved, no open turn exists, the
session is the thread's open conversation with that very agent (a conversation left open for an
agent since taken out is never spoken to: `TurnRunner.ensureSession` ends it and opens the new
agent's) and at least one message in `(handedFrom, handedTo]` is still handed now, reads those that are (`Claimed.handed`,
which alone is said to the agent: a member's message that waited while the turn was prepared is left out once the owner has
shut them out, `ThreadTurnsLifecycleTest.aTurnSaysOnlyWhatIsStillHandedWhenItIsClaimed`), then inserts the `thread_turns` row
(`first_item NULL`), moves `agent_handed` to `handedTo`, and appends one shared `thread.changed`
without moving `activity`. `ChatOfThread.say` then hands the batch under the deterministic client
id `Ids.named("<thread>.<turn>")`; if `say` throws and `ChatOfThread.sent` confirms the chat log
never recorded that client id, `TurnStore.unclaim` deletes the unopened row, puts `agent_handed`
back to `handed_from` only when the thread still has the turn's agent and has handed it nothing
since (an agent taken out and put back reads only what follows its return), emits
`thread.changed`, and, when the messages wait again, posts the refusal as a `note`.

**The tap and one-transaction close.** `ThreadTurnTap` implements `ChatLog.Tap` and tracks thread
chat sessions in `sessionAgents` (loaded once at start via `AskStore.threadSessionAgents` and extended on
open) so per-person chats return immediately without touching the database. It never takes a
`ThreadTurns` lock and never calls back into `ChatHost`. `ChatLog.opens` calls `tap.opened` inside
`store.together` (`TurnStore.opened` sets `first_item` on the claimed row or inserts a self-started
turn with `handed_from = handed_to = agent_handed`, ignoring `item <= 0` or an ended conversation
speaking past its successor's open turn), and the tap creates `TurnWords` for the turn. Before
`ChatLog.turnEnded` or `ChatLog.cut` starts its write transaction, it calls `tap.ending`, which
flushes `TurnWords` while no database transaction is held (flushing inside `closed` would deadlock
against the words window thread waiting for SQLite). Inside `store.together`, `tap.closed` calls
`TurnStore.closed`, so the chat's turn end and the thread's messages commit or roll back together:
`TurnItems.fold` reads the turn's chat items `[first_item, item]` via `ChatStore.Items` (bounded by
`TURN_ITEMS_MAX`), joins non-subagent `text` fragments with `TurnText.piece` up to
`AGENT_TEXT_MAX` (never splitting a surrogate pair), counts all `tool` items, and gathers `told`,
`failed` and `signed_out` notices in logged order; `TurnStore.closed` writes through
`MessageWrite.into` (the one message writer shared with `ThreadMessages.postMessage`) at most one
`text`, at most one `steps` (`seconds` from `usage.durationMs / 1000`, or whole seconds from
`since` to `at` when cut), and one `note` per notice, each authored by the agent with `turn_id` and
a fresh server-minted `client_id` (`Ids.newId()`, distinct from `turn_id`) and writing no
`thread_reads` row, then closes `thread_turns` (keeping `steps`, `tokens_in`, `tokens_out`,
`cost_usd`, `duration_ms`) and appends one shared `thread.changed`. An `afterCommit` callback drops
the turn's `TurnWords` and calls `wake(thread)` so messages posted mid-turn start the next turn
only after the commit succeeds. `ThreadMessages.note` writes a `note` outside any turn (`client_id` set,
`turn_id` omitted).

**Words mid-turn, stop and `when: "now"`.** `ChatLog.log` forwards non-subagent `ChatItem.Text`
fragments to `tap.said`, which feeds `TurnWords.say(text, newParagraph)` using the same
`TurnText.piece` rule (a paragraph mark carried by an empty fragment is kept for the words that
follow, in the stream and in the stored text alike). `TurnWords.soFar()` returns the words emitted so far (capped at
`AGENT_TEXT_MAX`) and `nextIndex` under the same monitor `emit` uses, and `GET /v1/threads/{t}`
merges them into `turn` via `ThreadTurns.turnOf` so a client that reads mid-turn applies frames
with `index >= next_index`. A newly created post with `when: "now"` runs `onPost` under
`threadLock`: if the author may direct (`ThreadAgents.mayDirect`), it calls `ChatOfThread.stop` on
the open conversation before calling `startLocked`; a retried `client_id` or a non-director's
`when: "now"` never stops a turn. `POST /v1/threads/{t}:interrupt` checks visibility and direction
(`TurnRunner.authorizeInterrupt`, `403` with `"Only this thread's owner directs its agent. Ask
them to stop it, or start a thread of your own."` for a non-director, or `"This thread's owner is
no longer in it, so nobody directs its agent. Start a thread of your own."` once the owner no
longer acts) and stops the open conversation asynchronously under `threadLock`.

**Lifecycle and recovery.** `TurnSettling.settle` (`ThreadTurns.settleNow`) ends every `UnsettledTurns.unowned()` conversation
(thread deleted, agent removed or switched, or owner no longer acts under `MessagingAccess.OWNER_ACTS`)
via `ChatOfThread.end` — ending its process and cutting any open turn through the tap — and closes
every `UnsettledTurns.orphans()` open turn whose chat row was erased (via `unclaim` if `first_item IS
NULL`, else `abandon` with `steps = 0` and `thread.changed`). A conversation that has ended opens
no turn of its own (`TurnStore.opened`), so a process on its way out begins none. A claimed turn
the chat holds the message of but will never hand on (`TurnSettling.settleNeverTaken`: the process
it was said to ended before it took it and none was started for it, so the conversation is at rest,
`ChatOfThread.idle`) has its conversation ended and is undone with a `note`; the messages wait for
the next one, which starts a conversation anew. It runs asynchronously on
`removeAgent`, on `removeMember`, on `StreamHub.onPersonEnded` (roster removal or disable), and on
a `PeriodicPass` (`LIVE_MEMBER_SWEEP`) catching out-of-band CLI changes. At server start,
`ThreadTurns.open` installs the tap before `ChatHost.start` (which cuts leftover turns and closes
them in their threads through the tap); `ThreadTurns.recover` then runs `settleNow`, checks
`UnsettledTurns.unsent()` under `threadLock` (unclaiming any turn whose message never reached the chat
log), and wakes every `UnsettledTurns.waitingThreads()`; only then does `ChatHost.deliverWaiting` run,
so no message left waiting in a conversation that should have ended (its agent taken out, its
owner gone) is delivered. Once `ThreadTurns.close` has run, no turn is started: the turns the chat
host cuts as Sail stops leave their waiting messages for the next start.
`ThreadTurnsModelTest` holds the stores, hub, chat engine and `ThreadTurns` to their invariants
across 1,000 pinned seeds and 100 random seeds.

**Bounds.** Named in `MessagingLimits`: `TURN_TEXT_MAX` (200,000 characters handed a turn),
`AGENT_TEXT_MAX` (200,000 characters of stored agent text and live `soFar`), `TURN_WAITING_MAX`
(500 waiting messages read per batch), `TURN_ITEMS_MAX` (20,000 chat items read per kind on
close) and `DETAIL_MAX` (`2 * ChatStore.MAX_PAYLOAD_CHARS`). At most one agent process runs per thread,
and each conversation is subject to the chat engine's own bounds. `TurnRunner.threadLocks` and
`ThreadTurnTap.sessionAgents` grow by one entry per thread or thread conversation over the server's
lifetime and are never trimmed (as `ChatHost.locks` is not).

### An agent asks

When a thread's agent asks for permission, asks a question or asks to approve a plan, the ask
appears in the thread as a regular `ask` message and the thread's owner answers it through the
chat engine's own answer path.

**The tap at `ChatLog.append`.** `ChatLog.Tap` carries `hears(session, entry)` and `told(session,
entry, item)`. `ThreadTurnTap` hears a `ChatItem.Request`, a `ChatItem.Withdrawn` and a
`ChatWire.Answered` of a thread's conversation: `ChatLog.append` logs such an entry and tells the
tap of it inside ONE `store.together`, so what the chat's log says of a request and what the thread
shows of its ask are kept, or undone, together. Every other entry, and every entry of a person's
own chat, is appended exactly as before. Hooking at `append` catches
live requests and withdrawals from the harness and every withdrawal `ChatLog.closeOpen()` appends
when a turn ends, is cut or is reclaimed on restart. A harness that asks again under a request id
it still has open leaves the chat holding the later request alone, so `AskStore.asked` withdraws
the earlier ask before it writes the new one, and `AskStore.withdrawn` withdraws every open ask of
that id.
`ThreadTurnTap` keeps a map `sessionAgents` (`session -> harness`, loaded once from
`AskStore.threadSessionAgents()` before `ChatHost.start` and extended on `track`) so per-person
chats return immediately with zero database statements. On `asked`, the tap maps the request via
`ChatWire.prompt` (plain-words question and allowed decision options: `["allow", "deny"]` or
`["allow", "allow_always", "deny"]` for permissions, `["answer"]` for questions, `["allow",
"deny"]` for plans) and `ChatWire.requestObject` (the exact `type` + `ChatWire.fields` a chat
reader sees) and calls `AskStore.asked`. On `withdrawn`, it calls `AskStore.withdrawn` with
`AskStore.withdrawnSentence(agent)` (`"<Agent display name> no longer waits for this answer."`).

**`AskStore` and `messages.detail`.** `AskStore` (`sail-core`, with package-private `AskDetail`)
writes each `ask` message through `MessageWrite.into` with `kind = 'ask'`, `author_id = agent`,
`turn = open.turn`, a server-minted `client_id`, and `detail = {"ask": {"to", "request_id",
"question", "options", "request"}}`, emitting one shared `message.added` to the thread's audience
while leaving the turn open and read marks untouched. Updating an ask (`withdrawn` or `answered`)
updates `messages.detail` and appends one shared `message.changed` carrying the whole message
object; `message.changed` moves neither `threads.last` nor `threads.activity`. Range reads over a
turn's asks (`FIND_OPEN_ASK_BY_REQUEST_SQL` and `OPEN_ASKS_OF_TURN_SQL`) bind `seq >
thread_turns.handed_to`, so SQLite walks `messages`'s primary key strictly after the turn began
and never scans earlier thread history.

**Who answers, the chat's own path, and every refusal.** `POST
/v1/threads/{t}/messages/{m}:answer` (`Gate.MEMBERSHIP_WRITES`) rejects unknown query parameters
and unknown body fields (`MessagingRequest.answerAsk`), strips `client_id` and delegates reply
validation directly to `ChatAnswers.reply`, so every malformed-body refusal is in the chat's own
words (`422`). `ThreadAsks.answer` runs on the HTTP request thread (never on `ThreadTurns`'s
executor and never under a thread lock): it checks thread visibility and ask lookup (`404`
`"Thread not found."` for an invisible thread, `404` `"That message is not an agent's ask in this
thread."` for a non-ask, wrong-thread or malformed id), verifies `ask.to().equals(personId)`
(`403` `"Only <owner's name> answers this."` for any other person, including a director or admin,
writing nothing to the harness or stores), checks `AskStore.priorAnswer` for a retried `client_id`
(`200` the same `answer` message without touching the harness when the target ask and reply match,
`409` when reused for another body), refuses an already answered ask (`409` `"<owner's name>
answered this already."`) or a withdrawn ask (`409` with the ask's own `withdrawn` sentence), and
then delivers the reply through `ChatOfThread.answer` → `ChatAnswers.answerThread`. `ChatAnswers`
shares one `deliver` body between per-person `answer` (`ownOnly = true`, running `ChatHost.yours`)
and `answerThread` (`ownOnly = false`), executed as the thread's owner under `ChatLaunch.asPerson`
and `ChatHost`'s session lock: invalid decisions for that request propagate `IllegalArgumentException`
as `422` in the harness's own words without writing anything, while an `ApiException` (harness no
longer waits, process stopped taking input, chat ended or gone) becomes `409` in the chat's own
words. `ChatProcess.answer` logs `answered` before it hands the harness its line, and in that
write the tap calls `ThreadAsks.record`, which finds the answer this request is giving (a
`ScopedValue` bound around `ChatOfThread.answer`) and calls `AskStore.answered`: the `answer`
message through `MessageWrite.into` with the owner's `client_id`, the owner's read mark
(`MessageWrite.markReadByAuthor`), `detail.ask.answered`, then `message.added`, `message.changed`
and, when the answer read more of the thread than itself, the owner's personal `thread.read`
(`MessageWrite.tellAuthorsDevicesTheyRead`, as a post). So no turn's end and no stop of sail finds
an answer the harness was given on an ask still open; a refusal by `AskStore.answered` undoes the
chat's `answered` with it and leaves the request held. An answer the chat logged and its process
then did not take (its stdin broke) is refused `409` in the chat's words while the thread, as the
chat's log, keeps it as given, and the turn's cut says why in a `note`. Two sendings of one answer
at once: the first is recorded, the second is refused `409` in the chat's words.

**Withdrawal, the backstop, and restart.** Mid-turn harness cancellations, turn ends, `:interrupt`,
a director's `when: "now"` post, agent removal, owner departure, process death and server restarts
all close open requests through `ChatLog.append` (`tap.withdrawn`). As a backstop — including when
stdin breaks mid-answer after `ChatProcess` already logged `answered` in `chat_items` or when an
erased workspace's turn is abandoned — `TurnStore.closed` and `TurnStore.abandon` call
`AskStore.withdrawOpen` inside their transaction so no open ask can outlive its turn. On restart,
`ThreadTurns.open` installs the tap (with `sessionAgents` already loaded from SQLite) before
`ChatHost.start` reclaims open conversations, so every ask left open across the restart is
withdrawn in place with one `message.changed`.

**`clipped`.** When `TurnItems.joinText` cuts an agent's `text` message at `AGENT_TEXT_MAX`
(200,000 characters), or the turn holds more text rows than `TurnItems.fold` reads of one
(`TURN_ITEMS_MAX`), `TurnStore.closed` stores `detail = {"clipped": true}` (`TurnItems.CLIPPED_DETAIL`),
so the stored message, its `message.added` stream event and `GET /v1/threads/{t}/messages` carry
`"clipped": true`; messages at or below `AGENT_TEXT_MAX` store `detail = NULL` and omit `clipped`.

### Tasks and the board

Any thread may be placed on its channel's board (`TaskStore`, migration 1016). Every task read
joins `thread_tasks` into `MessagingAccess.threadsSeen` and `THREAD_SHARED_SQL` (`Task.map`) so
`GET /v1/threads/{t}`, `GET /v1/channels/{c}/threads`, `GET /v1/channels/{c}/board` and
`thread.changed` events all carry `"task"` (between `last`/`activity`/`last_read_seq` and
`computer`) whenever a thread is on the board: `{stage, stage_at, needs, accountable, claimant?,
claimed_at?, waits_for, limit?}`. `TaskStore` reads time exclusively from its injected
`InstantSource` truncated to milliseconds.

**Storage and the claim.** `thread_tasks` holds one row per task, and its `CHECK`
constraints hold that a claimant and a `claim_token` exist if and only if `stage = 'in_progress'`
(`TaskStore` writes `claim_client_id` and `claimed_at` with them). `claim_token` is a UUID fencing
token, never a credential: the caller is always authenticated and must also be the claimant.
Neither `claim_token` nor `claim_lapses_at` ever appears in `Task`, thread objects or
`stream_events`; only `task:claim` returns the token, at top level, and `TaskStore.Claimed` carries
an agent's claim's deadline to the store's callers, which no route has yet. Retrying `task:claim`
with the same `(claimant, client_id)` answers `200` with the same token without writing anything; `take_over: true` (accountable person only, on an `in_progress` task) moves the claim with
a fresh token and kills the old one. `Task.Limit(cents, seconds)` stores optional budget bounds
(`usd` > 0 up to 100,000 with at most 2 decimals, `seconds` 1..2,592,000) and nothing enforces it yet.

**Whose claim, and how it is written to.** `TaskStore.claim` takes a `TaskStore.Claimer`: every
HTTP caller is a `PERSON` (`TaskEndpoints`), whose claim has no bound (`claim_lapses_at` NULL): it
ends only when they move or release it, or the accountable person takes the task over or back. An
`AGENT`'s claim (no route makes one yet; the store's tests and the model test take it through this
seam) has a bound and lapses. A write to a claim (`PUT /task` as its claimant, `task:renew`,
`task:release`) may carry its `claim_token`: a token that is not the live claim's, or a caller who is
not its claimant, is refused `409 "The claim was lost."`. Without one, the caller holds the claim by
being its claimant, decided in the write's own transaction, and only for a claim with no bound: on
a task nobody holds, `409 "Nobody holds this task."`; held by someone else, `409 "<their member
name> holds this task."`; a claim with a bound is written to with its token alone (`422`).

**Lapse (agents' claims).** A claim lapses once it has a bound, `clock >= claim_lapses_at` and
`needs IS NULL` (`TASK_CLAIM_LAPSE` = 24 hours). Every `TaskStore` write settles that task's own lapse
inside its single write transaction before checking the command, so expiry is decided by the clock
rather than by whether the periodic pass has run; reads never write, so between the bound and the
next pass or write a read may still show `in_progress`. `StreamHandler` runs a third `PeriodicPass`
(`task-claims`, every `TASK_LAPSE_PASS` = 1 minute) calling `TaskStore.lapse()` in batches of
`TASK_LAPSE_BATCH` (100) through `idx_thread_tasks_lapse` until a batch comes back short. Lapsing a
task sets `stage = 'ready'` and `stage_at`, clears the claim, posts one `note` message through
`MessageWrite.into` authored by Sail (`MessageStore.SAIL_AUTHOR`, `"sail"`: `"The claim on this task
lapsed: it is ready again."`), and appends one shared `task.changed`. Clearing `needs` on a claimed
task restarts a bound it has: `claim_lapses_at = now + TASK_CLAIM_LAPSE`. Nothing is written to
tasks when a person leaves a channel or a restricted thread: a departed claimant holds the claim
until the accountable person takes the task over or back, and a departed accountable person may be
replaced or have the task removed by anyone who can post.

**Stage moves and who may do what.** Access is `MessagingAccess.requireThread` (every invisible
thread answers `404`, an admin's no differently), and "still acts in the thread" is
`MessagingAccess.acts(person)`. A wrong or dead `claim_token` on `PUT /task`, `task:renew` or
`task:release` is always refused `409 "The claim was lost."` before anything else. No-op fields
require no authority. Leaving `in_progress` clears the claim; moving to `done` or `dropped` clears
`needs`; entering a stage, by any route, sets `stage_at`, and nothing else moves it (a take-over
keeps it). The rules are `TaskChange.moved`. No task that is neither `done` nor `dropped` waits for a
dropped one: a dropped task is no target of `waits_for`, a task is dropped only while no such task
waits for it, and a move to `ready` or `in_review` is refused `409 "This task waits for a dropped
task: stop waiting for it first."` while what the task waits for after the same `PUT` names one
(`TaskWaits.requireNoneDropped`, in the write's transaction); the model test asserts it after every
step.

| Move / field | Who may do it | Notes |
|---|---|---|
| put on board | anyone who can post | `stage` absent or `ready`, no `claim_token`; `accountable` defaults to caller |
| `in_progress -> in_review`, `in_progress -> done` | claimant (with its live `claim_token`, or a person without it) or accountable | ends the claim; anyone else `409 "<name> holds this task."` |
| `ready -> done`, `in_progress -> ready`, `in_review -> done`, `in_review -> ready`, `done -> ready`, `dropped -> ready`, `any -> dropped` | accountable person | `in_progress -> ready` takes the claim back (the token dies, `needs` kept); a claimant who is not accountable is told `409` to release it; `-> dropped` is refused `409 "Other tasks wait for this one."` while a task that is neither `done` nor `dropped` waits for it |
| `-> in_progress`, `ready -> in_review`, `done -> in_review`, `dropped -> in_review`, `dropped -> done` | never via `PUT` | `409` (`task:claim` enters `in_progress`) |
| `accountable` | accountable person, or anyone who can post once accountable no longer acts | new accountable must act in the thread (`422`) |
| `waits_for`, `limit` | accountable person | `waits_for` cap `TASK_WAITS_MAX` (20), channel-visible tasks of same channel only and none dropped (`422 "Thread '<id>' is dropped, so no task waits for it."`), restricted tasks wait for nothing, cycles refused `409` via one recursive CTE |
| `needs` | claimant or accountable | person must act in the thread (`422`); refused `409` on `done`/`dropped`; `"nobody"` clears |
| `DELETE /task` | accountable person, or anyone who can post once accountable no longer acts | refused `409 "Other tasks wait for this one."` while a task that is neither `done` nor `dropped` waits for it; a `done` or `dropped` one that does waits for it no more, and gets a `task.changed` of its own after the `task.removed` |

**The board read and events.** `TaskBoard.page` (`GET /v1/channels/{c}/board`) checks
`requireChannelMember` and runs one query (`MessagingAccess.boardSeen`) driving from
`idx_thread_tasks_board`, applying `MessagingAccess.VISIBLE` and computing `blocked_by` (waited-for
tasks whose stage is not `done`) in the same snapshot. Dropped tasks are not on it. Its order is one
a client reproduces from the task fields it holds: a card `a` comes before a card `b` when, in this
order, (1) `a`'s stage comes first in `ready`, `in_progress`, `in_review`, `done`; (2) at the same
stage, `a.stage_at` is later; (3) at the same `stage_at` (the same millisecond), `a`'s thread id is
greater, comparing the ids' bytes (`ORDER BY board_order DESC, stage_at DESC, thread_id DESC`). The
`next` cursor (`PageToken.encodePosition`) is the last card's position, unpadded URL base64 of the
ASCII text `<board_order>.<stage_at epoch milliseconds>.<thread id>` (for example
`3.1794387600656.<id>`), and the next page is the cards strictly after it,
`(board_order, stage_at, thread_id) < (?, ?, ?)`, a range of the index; a cursor that does not
decode to exactly that form is `422`. Every task mutation appends one shared `task.changed` (or
`task.removed` on delete) to the thread's own `Audience.thread` without moving `threads.activity` or
`last`; `task:renew` appends nothing. `TaskBoardModelTest` holds `TaskStore`, `StreamHub` and
`StreamConnection` to their invariants against an independent rule oracle across 500 pinned seeds
and 50 random seeds, people's and agents' claims both, and each simulated device orders its board
from the events it heard by the rule above and finds the store's pages in that order.

A restricted thread nobody takes part in any more (its last participant left the channel) is told to
nobody: every query that reads whom a thread's events are for (`TaskLapse`, `ThreadMessages.note`,
`TurnStore`, `AskStore`, `MessagingAccess`) answers the empty list for it, never the NULL that means
the whole channel.

### The inbox

Each person's inbox is stored (`inbox_items`, migration 1017) and written by the server alone, as
threads change: a person snoozes an item and marks it done (`InboxStore`), and nothing else; an
agent's ask is not marked done (`409`), as it ends only with its answer in the thread. Every
write that makes or ends an item does it in its own transaction (`InboxItems`, called from the
store whose change causes it) and tells the item's person alone, by a personal `inbox.added`,
`inbox.changed` or `inbox.removed` carrying `inbox_open`, their count of open items as that event leaves it: a change that tells a person several things (a channel read that reads three mentions, a channel left, a batch of snoozes ending) counts their open items once (`InboxItems.OPEN_COUNT_SQL`) and steps the count back through what each later event opened or took away, so the three mentions are told 2, 1 and 0. An item is
made only for a person who acts in its thread (`MessagingAccess.acts`, so never for an agent), and
every read of an inbox (the page, the count, a snooze, a done) joins the item's thread under
`MessagingAccess.visible` beside its own person, so an item of a thread its person no longer sees
is never answered, whatever is stored.

| Cause | Made when | Kind, text, options | Ends when |
|---|---|---|---|
| an agent's ask | `AskStore.asked`, for `ask.to` (the thread's owner) | `approval` for a permission or a plan, with the ask's decisions as `options`; `ask` for a question, with none; `text` the ask's question clipped as a thread's preview (280 code points) | the ask is answered (`AskStore.answered`) or withdrawn by any path (`AskStore.withdrawOne`: asked again, the harness's withdrawal, the turn's end, a stop, a cut, an undone turn, an orphan closed after a restart) |
| a mention | a post or a new thread's first message names a person (not its author, not an agent) | `mention`, `text` the message clipped as a preview, `message` the message | the person reads the thread to the message (`POST …:read`, a post of theirs or an answer there, which read the thread for its author) or reads the channel past it; a later mention in the thread replaces it in place (`inbox.changed`, open again) |
| a review | a task enters `in_review`, for its accountable person unless they made the move | `review`, "Ready for your review: <title>" | the task leaves `in_review`, goes off the board, or another becomes accountable (who gets it unless they made the change) |
| a wait | a task's `needs` names a person, unless they named themselves | `waits`, "Waits on you: <title>" ("A task waits on you." and "A task is ready for your review." for a thread with no title: `InboxItems.taskText`, one SQL rule from the thread's title) | `needs` changes (to another, who gets it, or to nobody, as `done` and `dropped` make it) or the task goes off the board |

Every item goes, with an `inbox.removed`, in the transaction that takes its thread from its person:
leaving or being removed from the channel (`ChannelStore.removeMember`, every item of the channel)
or from a restricted thread (`ThreadStore.removeParticipant`); a person taken off the roster loses
theirs by the foreign key, with their streams. The `inbox.removed` is appended after the
`channel.removed` or `thread.removed` that takes the scope, so a stream that drops what it holds of
that scope on the removal still sends it (a queued `inbox.removed` survives that drop too,
`StreamConnection.purgeChannel`), and a replay sends a person's `inbox.removed` whatever
they see now (`StreamLog.PAGE_SQL`), as it does `channel.removed` and `thread.removed`: it says
only that an id is gone.

**At the upgrade.** Migration 1017 makes, in SQL and told to no one, what the inbox would hold by
then (`InboxItems.BACKFILL`): each ask still open in its thread's open turn, for the person it asks
(an approval unless its decisions include `answer`, `InboxItems.approvesSql`, the rule
`InboxItems.approves` decides a live ask by; its question cut at 280 code points as
`MessagingLimits.preview` cuts it), each task in review for its accountable person and each task
that waits on a person for them (`InboxItems.taskText`), each only for a person who acts in the
thread then. Who made a task's change is not stored, so the person who made it gets the item too.
No mention is made: a mention read since is not told apart from one not read, short of the read
marks every read already settles. Its ids are random version-4 UUIDs made in SQL, where no
Java runs.

**Snoozes.** `snoozed_until` ends by the clock: `StreamHandler` runs a fourth `PeriodicPass`
(`inbox-snoozes`, every `INBOX_WAKE_PASS` = 1 minute) calling `InboxStore.wake()` in batches of
`INBOX_WAKE_BATCH` (100) through `idx_inbox_items_wake` until a batch comes back short; a read never
writes, so a read may show an item snoozed up to a minute past its instant, and the instant is
stored, so a restart only delays it to the first pass. `next_reply` ends at the next reply in the
item's thread, a person's or an agent's message by anyone but its person (`MessageWrite.into`, one
statement on every message but a `note`, by `idx_inbox_items_reply`): a `note` is Sail's or the
harness's words (a lapsed claim, a turn cut or unable to start) and wakes nothing. A snooze until
an instant that is not to come is `422`.

**The page.** Items are read in descending order of `(open, at, id)`: open ones first, then
snoozed, each the latest `at` first (when the item was made, or its newest mention), two of the
same millisecond by id, greater first. `next` is `PageToken.encodePosition` of the last item in
`PageToken.Scope.INBOX`, `inbox.<open>.<at epoch milliseconds>.<id>`: the tag keeps a board's
cursor (untagged, as it was first issued) and an inbox's apart, each refused by the other (`422`).
The page after holds the items strictly after it, a range
of `idx_inbox_items_person`.

### The log

Every write appends its rows to `stream_events` in its own transaction: the type, the channel, the
thread, and the whole object after the change as the JSON the stream will send. A row with no
`person_id` is for whoever may see its channel, and its thread when it names one, at the moment it
is sent: the stream decides that from the rows as they are then, never from the log. A row with a
`person_id` is for that person's devices alone: the ones that carry what only they see (a
channel's `unread`, a thread's `last_read_seq`) or that tell them they gained or lost a channel or
a restricted thread. `MessagingObjects` holds the one encoding of each object, which the HTTP answers use
too.

### Read state

Four stored things, each meaning one thing:

- **`channel_members.read_through`** is a position: every message at or below it, in a thread of
  the channel the member sees, is read. Only joining the channel and reading the channel set it, to
  the position then. So joining counts what is already there as read, and reading a channel is one
  `UPDATE` and one event row, whatever the number of unread threads.
- **`thread_participants.since`** is the position at which a person began to take part in a
  thread. Of a restricted thread, `read_through` covers nothing while it is below `since`: a
  thread a person was added to after their mark is theirs to read. Adding a participant to a
  restricted thread also moves the thread's `activity` to that position, which puts it above every
  bound; for those already in it nothing becomes unread, since its newest message is still at or
  below their marks.
- **A `thread_reads` row** says the person has read that thread up to its `seq`. Reading the
  thread and posting in it write it; so does the end of a restricted participation (being taken
  out, or leaving the channel), for what the mark covered through its `since`. A row only rises
  and is never deleted.
- **`channel_members.unread_above`** is a bound for searching and says nothing about what is read:
  no thread the member sees with `activity` at or below it is unread. It moves up, to just below
  the oldest unread thread, when the member reads or posts, walking only what it has not passed
  before; so a channel's `unread` in `GET /v1/me` starts its look where nothing below can be
  unread. (One number cannot be both this and `read_through`: moved as a bound, it would mark
  messages read that nobody read.)

`last_read_seq` of a thread is the greater of the person's row and what `read_through` covers of
it: the whole thread when it has not been active since, and otherwise its messages up to the mark,
found by walking back from the newest by `messages.event`, so past no more than the unread ones.

Three things are always true:

1. A person's `last_read_seq` of a thread never decreases.
2. It never exceeds what they read, posted, or had covered by reading the channel or joining it:
   no message is read that none of those reached.
3. A channel's `unread` is true exactly when a thread the person sees in it has `last.seq` greater
   than their `last_read_seq`.

`ReadStateModelTest` holds the stores to them: a model of one bit a person and a message, random
sequences of every call that touches the state (a thousand pinned seeds and a hundred from a seed
it logs), and after every call the store's answers for every person and thread against the
model's, a page of the thread's messages among them. Every channel read in it is made between two
page reads of each thread, and a device that keeps the answer of the newest `Seq` holds the thread
read in whichever of the six orders the three answers arrive. The `channel.unread` a call
carried, in the answer to a thread's read and in every `thread.read` and `thread.removed` it sent,
is held to a fresh read of that person's channels, and so is the flag a post and a new thread
answer. A channel is read up to a position one of the person's two devices had seen, at once, late,
again, or after the other device read further: the model reads what was told by then and nothing
after, a read that reads nothing sends no event, and one that does sends one whose `read_up_to` is
the mark. A post sends its author a `thread.read` exactly when they had more of the thread to read
than the post itself. `StreamModelTest` holds every device of every person to the same: each keeps
its channels' flags only from what the stream tells it (it never works one out from its threads),
and at the end of every seed they are what a fresh read gives. A failure prints its seed and the
calls made.

### The stream

`StreamHandler` serves `GET /v1/stream?after=<cursor>` on `SailApiServer` beside `MessagingRouter`,
declaring `Gate.MEMBERSHIP` (`RouteGateSweepTest`), charging the same credential `RateLimitGate`
and resolving the calling person through the same `MessagingEndpoints.personId`. The client names
where to resume with the `Last-Event-ID` header when present, otherwise the `after` query
parameter; with neither, the stream starts at the current position with no reset. Every accepted
connection sends `event: hello` first
(`{"schema_version": 1, "server_id", "cursor", "heartbeat_seconds": 15}`, with the same
`server_id` `GET /v1/me` answers). The replay of a connection ends in one frame with no `id:`
(`StreamReplay`): `event: live` (`{"schema_version": 1, "cursor": <position>}`, the position
`StreamLog.open` read as it registered the connection), or `event: reset` and then no `live`. It is
in the batch of the last replay page, after that page's changes and before anything offered live;
a connection with nothing to replay is sent it right after `hello`; and a replay whose positions
are all another channel's sends nothing but it. Only `scope: "all"` resets are sent: nothing
produces one for a channel or a thread. A cursor that is not a plain non-negative decimal integer, is greater than
the current position, or is below the log's floor is answered with `event: reset`
(`{"schema_version": 1, "scope": "all", "cursor": <position>}`) and continues from the position;
malformed cursor text never answers `400` or throws. Each durable change is `event: change`,
`id: <seq>`, `data: <payload>` (carrying `"schema_version": 1` first, from `WireSchema.VERSION`). Each batch of deliveries is written and flushed once on the request's virtual
thread, and a periodic pass sends a `: keepalive` comment line every `STREAM_HEARTBEAT` (15 s).

#### The hub

`StreamHub` implements `StreamLog.Listener` and indexes open `StreamConnection`s in three
concurrent maps: `byChannel` (channel id to its active members' connections), `byPerson` (person id
to their connections) and `byCredential` (the hash of the credential a stream was opened with, as
its store keys it, to the connections it opened), removing an entry when its last connection leaves
so empty sets never accumulate. Every store write appends its row inside its transaction with a `StreamLog.Audience`
(a channel, a thread with optional restricted participants, or one person) and registers
publication with `Sqlite.afterCommit`: rolled-back writes publish nothing, and committed writes run
`StreamHub.appended` in commit order while `Sqlite`'s connection lock is still held, without
touching the database or blocking. A change's SSE frame is encoded only when at least one
connection will be offered it, and that one encoded frame is shared across every connection it is
offered to: a person-targeted row goes to `byPerson.get(person)`, a restricted thread's row to
`byPerson.get(participant)` for each participant, and any other channel row to
`byChannel.get(channel)`. `StreamLog.open` reads the position, floor and active channel ids inside
one `db.read` snapshot and calls `StreamHub.register` before releasing the connection lock, so no
commit or publication can fall between reading the position and subscribing: catch-up reads
`<= position` and live offers arrive strictly `> position`, with no gap and no duplicate
(`StreamHubTest.aReplayEndsInOneLiveFrameAfterEverySeqItReplayedAndBeforeEveryLiveOne`, and
`StreamModelTest` on every delivery of every seed: one `live` a connection, every change before it
at or below that position and every one after it above). That position is the `live` frame's
`cursor`.

#### The delivery rule

On catch-up, `StreamLog.page` delivers a row only when the caller is currently an active member of
its channel and, when it names a thread, may currently see that thread (`MessagingAccess.visible`);
a row of a restricted thread only from the position the caller began to take part at
(`thread_participants.since`, `MessagingAccess.visibleSince`), which is what the open stream sent:
a replay read after the caller joined would otherwise send the thread's first messages and none
written between them and the joining, a hole in the middle
(`StreamHubTest.aReplayReadAfterItsReaderJoinedARestrictedThreadSendsWhatTheOpenStreamDid`); a
row with a `person_id` reaches only that person's devices. Each call to `StreamConnection.next()`
reads at most one catch-up page (`StreamLog.PAGE_SQL`, spanning at most `STREAM_PAGE` = 500 seqs,
reading `stream_events` by its integer primary key range and checking `channel_members`, `threads`
and `thread_participants` by their keys) and returns even when nothing in that span is the caller's
(an empty batch), so `StreamRecheck` runs between pages and a replay over other channels' rows is
never one uninterruptible loop. `StreamHandler` writes an empty batch as it writes any other, a
zero-length write and a flush: the JDK's chunked response stream sends no chunk for one, where a
zero-length chunk would be the terminating one
(`StreamHandlerTest.aReplayPageThatHoldsNothingForItsReaderPutsNoChunkOnTheWire` reads the wire). On live fan-out, who is
offered a row is `StreamHub`'s `byChannel` index — which the targeted `channel.added` and
`channel.removed` rows keep in step, in commit order — and, for a restricted thread, the
participants read in the write transaction itself; a person-targeted row reaches only that person's
connections in `byPerson`.

As the stores write `stream_events`, shared rows (no `person_id`, carrying neither `last_read_seq`
nor `unread`) are `message.added`, `message.changed` (whole updated message object; moves neither
`last` nor `activity`), `thread.added` for a new thread, `thread.changed`,
`member.added`, `member.changed`, `task.changed` (whole task object; moves neither `last` nor
`activity`) and `task.removed`; personal rows (carrying `person_id` and sent only to that
person's devices) are `inbox.added`, `inbox.changed` and `inbox.removed` (the inbox, above),
`thread.read`, the channel-read's `channel.changed` (the channel with the
`unread` it left and `read_up_to`, the position the mark now stands at: a thread last active by
then is read to its end, and one active since only as far as it had come by then),
`channel.added`, `channel.removed`, the `thread.added` sent to a person added to a restricted
thread (carrying their `last_read_seq`), and the `thread.removed` sent to a person removed from
one. Every message object carries `event`, the position of its own `message.added` (stored as
`messages.event`): in the stream, where it equals the frame's `id`, in a page, and in the answer
to a post, where a post sent again answers the first post's while its `Seq` is the position as it
stands. A post reads its thread for its author: the device that posted is told by the answer, and
when the post read more than itself the author's other devices are told by a personal
`thread.read` in the same transaction (`MessageWrite.tellAuthorsDevicesTheyRead`); when the author
had read to the end none is sent, since the shared `message.added` they wrote says all there is
and their channel's flag did not move. A `thread.read` and a `thread.removed` carry `channel: {id, unread}` in their thread
(`MessagingObjects.withChannel`), as the answer to a thread's read does: the channel's flag of the one
person they are told to, as `GET /v1/me` would answer it, read in the transaction after the read
is stored or the participation deleted (`MessagingAccess.channelUnread`). A person does not hold
every thread of a channel, so they cannot work out that the last unread one was read or taken
from them. A thread's `activity` is the `stream_events.seq` (event id) of the event that last moved it —
its newest `message.added`, or the shared `thread.changed` that added someone to a restricted
thread (`ThreadStoreTest.activityEqualsEventIdThatLastMovedTheThread`); `addParticipant` on a
channel-visible thread and `removeParticipant` never move it. Every thread object carries `activity`
on the wire in both HTTP answers and stream events (`MessagingObjects.threadObject`), and an event that
itself moves the thread carries its own event id (`StreamLog.appendMoving`: `thread.added` for a new
thread, and the shared `thread.changed` for adding someone to a restricted thread).

On live connections, `ChannelStore.addMember` and
`removeMember` append `channel.added` or `channel.removed` before the shared `member.*` row:
`channel.added` adds the person's connections to `byChannel`, `channel.removed` removes them from
`byChannel` and purges every queued event for that channel, and `thread.removed` purges every
queued event for that thread, so losing access takes effect immediately without waiting for a
credential re-check. A removed member or participant is told by the targeted `channel.removed` or
`thread.removed` row (which reaches them even though the scope is gone), not by the shared
`member.changed` or `thread.changed` row, which they are no longer sent. Leaving a channel ends a
person's participations there and writes no `thread.changed` per thread (`member.changed` says so).

A person who leaves the roster, or whose credential is deleted, loses their open streams in the
commit that did it. `StreamLog.Listener` carries two more calls beside `appended`, `personEnded`
and `credentialEnded`, and the stores make them through the listener the connection names
(`Sqlite.streamListener`, set to the hub in `MessagingRouter.Stores.open`; every other process
names none), each registered with `Sqlite.afterCommit`: nothing is told on a rollback, and what is
told is told under the connection's lock, before any later commit's events are offered. The hub
closes the connections in `byPerson` or `byCredential`, dropping what they had queued, and takes
them out of every index; each handler's loop then ends cleanly (no `event: error` frame) and
releases its slot. `FdeStore` tells `personEnded` wherever it deletes a person (`remove`,
`removeUndescribed`) or disables one (`withdraw`, `moveAside`, `disableUnlisted`, and `replicate`
of a person main lists as disabled). `TokenStore` and `AuthSessionStore` delete every credential
through `StreamLog.credentialsEnded`, which tells the hash of each row deleted: `revoke`,
`revokeForFde`, `revokeMintedBy`, and a `validate` that finds the credential expired. The hourly
`ExpiredRowSweeper` works on a connection of its own and tells no one: a stream opened with an
expired credential has been ended by its recheck long before.

A delete from the roster also appends, in its transaction, a shared `member.changed` (`left: true`)
for each channel the person was an active member of (`ChannelStore.announceLeavingEveryChannel`):
the `fdes_left_channels` trigger marks the rows and can write no event. The person is told ended
before those events are published, so the others receive them and the person does not. A disabled
person keeps their memberships, so nothing is appended for them.

`StreamHandler` authenticates once more after the stream is registered and before its first byte
(`requireStill`): a removal that committed between the request's authentication and the
registration found no connection to close, and is answered as the refused request it is.
`StreamRecheck` stays as the backstop for what the server's own connection did not commit, which
the hub is never told: `sail fde rm` and `sail fde token revoke` run in the CLI's process. Before
each write (and between catch-up pages) it asks the credential and `MessagingEndpoints.personId`
again whenever at least 1 s has passed since they were last asked, refusing when authentication
fails, the person is gone from the roster, or the credential no longer resolves to the person the
stream opened for; such a stream ends cleanly within 1 s of events on a busy stream, or at the
next heartbeat (15 s) on a quiet one with nothing sent in between. The `member.changed` rows such a
removal appended are in the log for every catch-up, and no open stream is offered them.

#### Slow and many clients

All stream bounds live in `MessagingLimits`: `STREAM_PAGE` (500 seqs a catch-up page),
`STREAM_QUEUE_MAX` (1,024 live change events buffered per connection), `STREAMS_PER_PERSON_MAX` (32
open streams per person), `STREAMS_MAX` (10,000 open streams on the server), `STREAM_HEARTBEAT`
(15 s), `STREAM_WINDOW` (7 days) and `STREAM_TRIM_BATCH` (1,000 rows a trim batch). Exceeding the
per-person or server limit refuses the request with `429 rate_limited` naming the limit before
sending stream headers. A connection's slot is released in `StreamHandler`'s `finally` block when
the stream loop exits, before the response closes (`StreamHub.unregister` closes the connection
first, detaches it and releases its slot). Each `StreamConnection` guards its bounded `ArrayDeque`
with a `ReentrantLock` and `Condition`; `offer` never blocks. When the deque already holds
`STREAM_QUEUE_MAX` events, the connection is marked overflowed, cleared, detached from `byChannel`
and `byPerson` at once and signaled so the writer ends the response cleanly and the client
reconnects from its last cursor; other connections and the publisher never wait. An overflowed
connection whose writer is blocked in a socket write holds its thread and its slot until the socket
errors, which is why the slot stays counted until the writer has left; one person can hold at most
`STREAMS_PER_PERSON_MAX` such threads. Heartbeats use a separate flag, never count toward overflow
and are skipped when the queue is full. Any `RuntimeException` thrown after the `200` headers are
sent is logged with `ApiLog.unexpected` and closes the stream cleanly without reaching
`ApiExchange`'s error writer. `SailApiServer.close` stops the periodic passes and closes the hub
before stopping the server and executor so open streams exit cleanly.

#### The window

An hourly `PeriodicPass` on `StreamHandler` trims rows older than `STREAM_WINDOW` (7 days) by
calling `StreamLog.trim` in bounded transactions of `STREAM_TRIM_BATCH` (1,000) rows while a batch
comes back full. `StreamLog.TRIM_SQL` always deletes a strict prefix of `stream_events` up to the
highest `seq` among the oldest batch whose timestamp is earlier than the cutoff — never leaving a
lower-seq row above a deleted gap, because `StreamLog.floor()` is
`COALESCE((SELECT MIN(seq) FROM stream_events) - 1, position, 0)` (equal to `position` when the log
is trimmed empty) and a hole above the floor would hide rows a cursor was never told it missed. A
row stamped later than one after it (if the wall clock stepped back) is trimmed with the older rows
above it. Trimming never moves `StreamLog.position()`, which reads `sqlite_sequence`. Any client
resuming below the floor receives `event: reset` (`scope: "all"`) and continues from `position`;
after the last catch-up page, `StreamReplay` asks `StreamLog.floor()` once more so a replay
that a concurrent trim passed ends in `event: reset` instead of continuing past deleted rows.

#### Words

An agent's words as they come are `event: words` frames on the same stream, with no `id:` line:
`{"schema_version": 1, "thread_id", "agent", "turn_id", "index", "text"}`. They are never written
to `stream_events`, have no cursor and are never replayed: a stream that connects in the middle of
a turn is sent the words from then on, and the whole text arrives with the turn's message.

`TurnWords` is what `ThreadTurnTap` calls, one for an open turn (`say(text, newParagraph)` for
each non-subagent fragment, `soFar()` for `GET /v1/threads/{t}`, and `flush()` in `ending` before
the turn closes). It gathers fragments for `LiveMembers.DELTA_WINDOW` (50 ms) through
`Gathering`, the window the chat host's `ChatLog` gathers a block's text with, lifted out of it and
used by both. No gathered text passes `WORDS_TEXT_MAX` (16,000 characters): a fragment that would
take it past begins another, and a longer fragment is cut into pieces of that length, never inside
a surrogate pair, so a turn holds at most that much and no frame is longer. Each gathered
text is one frame, numbered by `index` from 0 in the order sent, so an app that was shed some sees
the hole.

Who is sent a frame is asked when it is sent, of the rows as they stand, by the rule every thread
event follows: `StreamLog.whoReads` reads the thread's channel and, when it is restricted, its
participants (`MessagingAccess.THREAD_AUDIENCE_SQL`, one keyed query in one read snapshot) and
hands that audience to `StreamHub.words` before the snapshot ends, while `Sqlite`'s connection lock
is held. A commit that takes a person out of the thread or the channel therefore falls wholly
before the offer or wholly after it: after it, their connections are no longer in the indexes
`words` offers through (the same `byChannel` and `byPerson` a shared thread event uses), and what
they had queued of the thread went with the `thread.removed` or `channel.removed` that told them.
A restricted thread left with no participant is offered to no one, never to its channel. A thread
that is gone sends nothing.

Each `StreamConnection` holds words in a second deque of at most `STREAM_WORDS_MAX` (64) frames,
under the same lock and condition as its changes. A frame offered to a full deque is dropped, and
nothing else happens: the connection is not marked overflowed, its changes are untouched and the
offer never blocks. `next()` returns every queued change first, then the queued words, then the
heartbeat; during a replay words wait in the deque. An encoded frame is shared by every connection
it is offered to, so what a slow reader costs is 64 references.

#### The window

An hourly `PeriodicPass` on `StreamHandler` trims rows older than `STREAM_WINDOW` (7 days) by
calling `StreamLog.trim` in bounded transactions of `STREAM_TRIM_BATCH` (1,000) rows while a batch
comes back full. `StreamLog.TRIM_SQL` always deletes a strict prefix of `stream_events` up to the
highest `seq` among the oldest batch whose timestamp is earlier than the cutoff — never leaving a
lower-seq row above a deleted gap, because `StreamLog.floor()` is
`COALESCE((SELECT MIN(seq) FROM stream_events) - 1, position, 0)` (equal to `position` when the log
is trimmed empty) and a hole above the floor would hide rows a cursor was never told it missed. A
row stamped later than one after it (if the wall clock stepped back) is trimmed with the older rows
above it. Trimming never moves `StreamLog.position()`, which reads `sqlite_sequence`. Any client
resuming below the floor receives `event: reset` (`scope: "all"`) and continues from `position`;
after the last catch-up page, `StreamReplay` asks `StreamLog.floor()` once more so a replay
that a concurrent trim passed ends in `event: reset` instead of continuing past deleted rows.

#### Words

Uncursored live token deltas flow on the same stream as `event: words` frames with no `id:` line
(`{"schema_version": 1, "thread_id", "turn_id", "agent", "text"}`). They are never written to
`stream_events` and never replayed on catch-up.

`TurnWords` is the entry point (`emit`, `end`, `close`): it holds one `Gathering<String>` per
active `(threadId, turnId)` (the same coalescing gatherer `ChatLog` uses), validates ids and text
(`MessagingLimits.requireTurnId`, `WORDS_TEXT_MAX` = 16,000), joins burst deltas on `ChatTiming`
and flushes on a virtual thread. Each flush calls `StreamLog.whoReads(threadId, audience ->
hub.words(audience, frame))`, which reads the thread's channel, visibility and restricted
participants in one `db.read` snapshot and invokes `hub.words` while `Sqlite`'s connection lock is
still held so a concurrent `channel.removed` or `thread.removed` cannot pass it. `StreamHub.words`
encodes the frame once, offers it to the same target connections as `appended` (`byPerson` for a
restricted thread's participants, `byChannel` for a channel-visible thread) and counts each offer
in `wordsOffered()`.

Each `StreamConnection` holds a second bounded deque of at most `STREAM_WORDS_MAX` (64) words
frames under the same `ReentrantLock` and `Condition` as its `changes` deque. When full,
`offerWords` drops the oldest words frame so the newest wins and a slow client is never
disconnected or cost a durable `change` event. `next()` drains durable `changes` before `words`,
`purgeChannel` and `purgeThread` clear queued `words` for that scope alongside `changes`, and
`close()` clears both.

#### Not built

An inbox item of kind `limit` is not made: limits are not enforced yet. Also still open for later: a write to the roster or to `stream_events` made by another process (the CLI) is
not announced to the server's hub, so it reaches open streams only through `StreamRecheck` and
catch-up; and the unread check of
`GET /v1/me` walks restricted threads a member is not in that are newer than their mark until they
next read or post (with direct messages that walk will need its own bound).

### Counted ceilings

Counted in statements on the connection (`Sqlite.statements()`, `BEGIN` and `COMMIT` included) and
read from the plans of the very SQL the stores run (`MessagingCeilingsTest`, `StreamLogTest`,
`StreamHubTest`). Every command's count includes the one read of the position its answer carries as
`Seq` (`StreamLog.POSITION_SQL`, one row of `sqlite_sequence`):

| Call | Statements | Held to |
|---|---|---|
| post a message | 13 (one opens what was snoozed to its thread's next reply, one takes from its author's inbox the mention it reads), and 14 with the caller's channel flag the route adds (`ChannelStore.flagged`, one keyed read that finds the thread's channel and its flag); 3 more when its author had not read the thread to its end (the thread as they now see it, their channel's flag, the `thread.read` for their other devices) | one of them reads the position the message carries as `event` (`StreamLog.appendMoving`); one write transaction; the same on a thread of 2 and of 5,001 messages, for channel-visible and restricted threads, with a hub listening and connections open; no scan; `messages` read only through the `client_id` index; the event row and publication gone with a rolled-back post |
| post a message mentioning 2 active members | 19 | one extra `json_each` membership query, one upsert of both mentions, and each person's count and `inbox.added`; the same on a thread of 2 and of 5,001 messages; no scan |
| post a message mentioning an agent that joins | 20 | adds the offered-agent lookup, whether its author may add it, `threads` update and `thread.changed` event in the same transaction; the same on 2 and 5,001 messages; no scan |
| post a message mentioning the agent already taking part | 16 | the same on 2 and 5,001 messages; no scan |
| start a thread | 14, and 15 with the caller's channel flag the route adds | two of them read the positions its `thread.added` carries as `activity` and its first message as `event` (`StreamLog.appendMoving`); the same after 0 and 40 earlier threads |
| add someone to a restricted thread | 11 | one of them reads the position its `thread.changed` carries; a channel-visible thread's takes 7 |
| `addAgent` | 10 | the same on 2 and 5,001 messages; no scan |
| `removeAgent` | 7 | the same on 2 and 5,001 messages; no scan |
| `setDirect` | 7 | the same on 2 and 5,001 messages; no scan |
| `mayDirect` | 3 | one read snapshot, one query (`MessagingAccess.THREAD_DIRECT_SQL`); the same on 2 and 5,001 messages; no scan |
| `StreamLog.whoReads` | 3 | one read snapshot, one query (`MessagingAccess.THREAD_AUDIENCE_SQL`); the same for channel-visible and restricted threads on 2 and 5,001 messages; no scan |
| a page of threads | 5 | the same for 1 row and 100; one query for the page, by `idx_threads_channel_activity` and `idx_thread_turns_open`, joining each thread's computer by its key (`thread_computers`), with no scan and no sort |
| begin a thread's computer (`ComputerStore.begin`) | 10, and 5 when it is starting or running already | the thread as its owner reads it (with its computer), its channel's Environment's project, the owner's computers up, the name, the row, the audience, the event, the position (`ComputerStoreTest.beginTakesAFixedNumberOfStatements`); the route's Incus reads (one pool list, one template read) come before, never the make |
| `GET /v1/threads/{t}` | 4 | the same on a thread of 2 and of 5,001 messages; one query (`MessagingAccess.THREAD_DETAIL_SQL`, joining `idx_thread_turns_open`) plus position in one read snapshot; no scan, no sort |
| a page of messages | 5 | the same for 1 row and 100; one range read of the table's key, and the thread as its reader sees it (`MessagingAccess.THREAD_DETAIL_SQL`, which admits the reader and gives the page its `last_read_seq`) |
| `GET /v1/me` | 6 | one of them counts the open inbox items (`InboxItems.OPEN_COUNT_SQL`, by `idx_inbox_items_person`); the same for 1 channel and 200; over HTTP, where the credential and the person are read first, the same count for 1 and 200 too (`MessagingRouterTest`) |
| read a thread | 9, and 5 when it is already read (one takes the mention it reads from the inbox) | one of them asks whether the reader's channel is still unread (`ChannelStore.CHANNEL_UNREAD_SQL`, from their bound, by `(channel_id, activity)`); the same on a thread of 2 messages and of 5,001; no scan, no sort |
| read a channel | 10 (one takes the mentions it reads from the inbox, and one reads where the stream stands after them, the answer's `Seq`), and 2 rows written (the mark, the event); 5 and none when it reads nothing | one reads where the stream stands, which `up_to` may not pass, and the channel's flag is asked before the mark moves and after; the same for 1 unread thread and 100,000 |
| `last_read_seq` of a thread active above the mark | inside the page's one query | on a thread of 5,000 messages with 3 unread: a walk of the thread's own key from its newest message; no scan, no sort |
| `StreamLog.open` | 5 | the same on a log of 10 and of 5,000 rows; reads position, floor and active channels in one read snapshot; no scan (`StreamLogTest`) |
| `StreamLog.page` | 1 | the same on a log of 10 and of 5,000 rows; searches `stream_events` by integer primary key range (`STREAM_PAGE` span) and checks `channel_members`, `threads` and `thread_participants` by key; no scan, no sort (`StreamLogTest`) |
| reconnect with a recent cursor (`after = position - 3`) | 7 (`open`, 1 page, the floor asked again) | sends exactly 3 events on a log of thousands (`StreamHubTest`) |
| remove a person from the roster | 12 + 1 for each channel they are an active member of | 12 in no channel, 15 in 3, 52 in 40; the same 15 with 2,000 members and 2,000 messages in each of the 3; the memberships read by key with no scan (`MessagingCeilingsTest`) |
| stream fan-out of one post | 13 statements (`postMessage`), `hub.offered()` +3 | with 500 connections in other channels and 3 in this one, for both channel-visible and restricted threads; rolled-back write publishes nothing (`StreamHubTest`) |
| `TurnStore.waiting` | 5 | the same on 2 and 5,001 messages and 2,000 chat items; reads messages by primary key range, no scan, no sort |
| `TurnStore.claim` | 9 | one write transaction; the same on 2 and 5,001 messages; no scan |
| `TurnStore.opened` | 4 | one write transaction; the same regardless of history or chat log size |
| `TurnStore.closed` (text and steps) | 22 | two of them read the position each of its two messages carries as `event`, one looks for asks still open (`OPEN_ASKS_OF_TURN_SQL`, `seq > handed_to`) and withdraws them; one write transaction; folds `chat_items` through `idx_chat_items_kind` with no scan and no sort; the same on 2 and 5,001 messages and 2,000 earlier chat items |
| `UnsettledTurns.unowned` | 4 | one read snapshot; walks only `idx_thread_turns_open` and `idx_chat_sessions_thread`; no table scan, no sort |
| `TurnStore.stepsOf` | 5 | one read snapshot (access check, keyed `STEPS_OF_SQL` lookup and `position()` for the `Seq` header); no scan, no sort |
| `AskStore.asked` | 14 | three of them make the owner's item (its insert, their count, their `inbox.added`); one write transaction; looks up open turn via `idx_thread_turns_session` and writes through `MessageWrite.into`; the same on 2 and 5,001 messages; no scan, no sort |
| `AskStore.withdrawn` | 11 | three of them take the owner's item out; one write transaction; walks `messages` by primary key `(thread_id=? AND seq>?)` strictly above `handed_to`; the same on 2 and 5,001 messages; no scan, no sort |
| `AskStore.withdrawOpen` | 9 | three of them take the owner's item out; one write transaction (for 1 open ask); walks `messages` by primary key `(thread_id=? AND seq>?)` strictly above `handed_to`; the same on 2 and 5,001 messages; no scan, no sort |
| `AskStore.ask` | 4 | one read snapshot (visibility check and primary-key lookup of the ask); the same on 2 and 5,001 messages; no scan, no sort |
| `AskStore.answered` | 24 | three of them take the owner's item out, and two more are every message's and every post's inbox statements; three of them tell the owner's other devices (`thread.read`) when the answer read more than itself; one write transaction (visibility, `client_id` idempotency check, ask lookup, `MessageWrite.into`, `MessageWrite.markReadByAuthor`, detail update, `message.changed` and `position()`); the same on 2 and 5,001 messages; no scan, no sort |
| `TaskStore.put` (put on board) | 6 | one write transaction (`requireThread`, `INSERT INTO thread_tasks`, `task.changed` and `position()`); no scan |
| `TaskStore.put` (change) | 7, and 3 more for each inbox item it makes or ends (a review, a wait: its insert or delete, the person's count, their event) | one write transaction (`requireThread`, `acts` check, `UPDATE thread_tasks`, `task.changed` and `position()`); no scan |
| `TaskStore.claim` | 6 | one write transaction (`requireThread`, conditional `UPDATE ... WHERE stage = 'ready'`, `task.changed` and `position()`); no scan |
| `TaskStore.renew` (an agent's claim) | 6 | one write transaction (`requireThread`, claim lookup, `UPDATE thread_tasks`, `position()`); writes no stream event, and a person's claim no row; no scan |
| `TaskStore.release` | 7 | one write transaction (`requireThread`, claim lookup, `UPDATE thread_tasks`, `task.changed` and `position()`); no scan |
| `TaskStore.remove` | 8 | one write transaction (`requireThread`, active-waiter check and waiter list via `idx_task_waits_target`, `DELETE FROM thread_tasks`, `task.removed` and `position()`), and two more for each `done` or `dropped` task that waited for it (its thread read and its `task.changed`); no scan |
| `TaskStore.lapse` (1 due claim) | 9 | one write transaction (due claims via `idx_thread_tasks_lapse`, clear claim, `MessageWrite.into` note, `task.changed`); no scan, no sort |
| `TaskBoard.page` | 5 | one read snapshot (`requireChannelMember`, `position()`, one `MessagingAccess.boardSeen` query, a range of `idx_thread_tasks_board`); the same at 2 and 2,000 tasks in four stages; no scan, no sort |
| `InboxStore.page` | 5 | one read snapshot (`position()`, one page query driving from `idx_inbox_items_person` under `MessagingAccess.visible`, the open count); the same at 2 items and 2,000; no scan, no sort |
| `InboxStore.snooze` | 7, and 5 for the snooze it already has | one write transaction (the item under `MessagingAccess.visible`, `UPDATE`, the count, `inbox.changed`, `position()`); the same at 2 items and 2,000 |
| `InboxStore.done` | 7 | one write transaction (the item, `DELETE`, the count, `inbox.removed`, `position()`); the same at 2 items and 2,000 |
| `InboxStore.wake` (1 due snooze) | 5 | one write transaction (due snoozes via `idx_inbox_items_wake`, the count, `inbox.changed`); no scan, no sort |

`MessagingLoadIT` fills a database (1,000,000 messages in 20,000 threads in CI; 10,000,000 in
200,000 by hand, the command in its Javadoc) and holds the same counts and plans on it, reporting
what each call took in `sail-core/target/messaging-load.txt`. Times are reported, never asserted.

## Continuous integration

`.github/workflows/ci.yml` runs Linux-only CI on pushes to `main` and `work/**`, pull requests, and
`workflow_dispatch`. Every job starts at once except the two native suites and terminal end to end
(which wait only for `Native binaries`) and `Coverage (sail-infra)` (which waits for the unit
shards). The macOS Java unit suite runs in `.github/workflows/macos-units.yml` (called by
`release.yml` and `nightly.yml`), never on every push to `main`.

| Check | What it runs | What it needs |
|---|---|---|
| `What the change touches` | `ci/check base` (PR) or `git merge-base origin/main HEAD` (`work/**`), then `ci/check rules` and `ci/changes` | nothing else; every other job needs it |
| `Unit tests (<module>, ubuntu-24.04)` | `ci/check unit <module>`: unit tests, JaCoCo gates, PMD and spotless on Linux (`sail-infra` in three shards plus `ci/exclusions`, `architecture` rules and CPD) | its upstream modules, installed first |
| `Coverage (sail-infra)` | `ci/check coverage sail-infra` over the three shards' execution data | every shard's `coverage-sail-infra-shard-i` |
| `Dependency scan` | OWASP dependency-check offline against cached NVD data (pushes to `main` and `workflow_dispatch`) | the NVD cache |
| `Native binaries` | `-Ob` candidate and pinned release binary, smoke-tested | nothing else |
| `Native fleet sync tests (part i of 3)` | `NativeFleetIT` on native binaries in Podman boxes | `native-binaries` |
| `Multi-node control-plane integration tests` | non-Incus `*IT` suites | systemd user manager |
| `Native upgrade tests` | `UpgradeE2EIT` on Incus | incus and `native-binaries` |
| `Terminal end to end` | SailKit terminal tests and probe scripts against real local and runner hosts | `native-binaries` and incus |
| `Incus-backed integration tests (shard i of 16)` | balanced Incus `*IT` shards | incus |
| `CI passed` | fails unless every expected job succeeded | every job |

`.github/workflows/clients.yml` keeps hosted Mac runners off feature branches and PRs (running
`ci/rules` and `SailKit on Linux` only there). On pushes to `main` (batched), it runs cached
`darwin-sail` on `macos-15`, `SailKit on macOS` (latency probes reported, not gating), `SailApp`
unit suites, and a fast smoke drive (`first second third fourth fifth shots sessions channels`). Full drive
(`workspaces` with `f-budgets`/`p-figures`, `kit`/`kit-rtl`) and `shipped` notarization run in
`.github/workflows/nightly.yml` and at release; iOS lanes (`sailkit-ios`, `sailphone-ios`) are
parked behind `include-ios: true`.

- **One entry point.** `ci/check` is what CI runs and what a contributor runs, so the two cannot
  drift; see CONTRIBUTING.
- **Every job waits for the first, so it is seconds.** `What the change touches` takes about 16 s.
  `ci/rules` reads the sources with mawk where there is one: the runner's `awk` is gawk, which
  took 14 s over the tree where mawk takes 2.
- **The unit verdict is one job per module.** The reactor's modules ran in series; as a matrix,
  the slowest module bounds the verdict, not their sum. Surefire runs one fork per core
  (`sail.test.forks`, `1C` in the root pom; `SAIL_TEST_FORKS` hands `ci/check` another for a
  box with less memory), so a test that cannot share a runner with another class
  belongs to a fork of its own, not to a slower suite. Every failsafe job passes
  `-Dtest=NoUnitTests -Dsurefire.failIfNoSpecifiedTests=false -Djacoco.skip=true
  -Dspotless.check.skip=true -Dpmd.skip=true -Dcpd.skip=true`, and every other build that is not
  a unit job (the native builds, which build `-pl sail-infra -am` and so never the `architecture`
  module, the dependency scan, a unit job's install of its upstream modules) skips the gates too:
  the unit suite, the coverage and quality gates and the format check are the unit jobs'. The one
  install that analyses is `sail-infra`'s on Linux, whose `ExclusionsShrinkTest` reads sail-core's
  and sail-harness's PMD reports: it writes them with `-Dpmd.failOnViolation=false`, and each
  module's own job judges them.
- **`sail-infra`'s Linux unit job is three shards and one coverage gate.** `ci/check unit
  sail-infra --shard i 3` runs a third of the test classes of `sail-infra` and `architecture`, the
  heaviest first onto the lightest shard by `ci/test-seconds`. The classes are the files
  surefire's own patterns pick (`Test*`, `*Test`, `*Tests`, `*TestCase`), so the shards leave none
  out. Each shard runs every other gate and records its coverage in `target/jacoco-shard-i.exec`,
  which its own report and check do not read: a third of the tests cannot meet the gate.
  `Coverage (sail-infra)` takes every shard's file and the classes they are of, appends them as
  the JaCoCo agent appends each fork's, and judges the module's gates once (`ci/check coverage`).
- **macOS runs the unit suite on a push to main, never on a pull request.** A release ships a
  macOS binary, and only its own tests see Apple's libraries; a test of Linux-only behaviour says
  so with `@EnabledOnOs(OS.LINUX)`. The account runs five macOS jobs at once, which the app's lanes
  share, so on a pull request these jobs queued for longer than every other job ran. A release
  waits for main's run, macOS included, so nothing ships that macOS has not tested; a failure only
  macOS shows is seen on main, after the merge.
- **One native build per commit.** The `Native binaries` job builds the candidate once and every
  native suite downloads it. The build is cached under its inputs (the poms, every module's
  `src/main`, the `native-binaries` action, the optimization level and the GraalVM build), so a
  commit that changes only tests or CI takes the image its inputs already built, smoke-tested
  again. CI tests the quick build (`-Ob`, about half the build time);
  `release.yml` builds the optimized one (`-O2`), which only its smoke test (`-V`,
  `_pty-selftest`, `ci/check local-host`) runs. The two compile the same program; what only `-O2` could expose — a race
  faster code opens, a miscompile — is the accepted gap.
- **The incus suites run in balanced shards.** `ci/check shard` places every concrete `*IT`
  class, one with no recorded time included, in exactly one shard, longest first onto the
  lightest, from the seconds in `ci/test-seconds`. A class over 120 s is placed by its tests, each
  `Class#test` with its own seconds, so no class bounds a shard; one whose tests share what it
  sets up once (`@BeforeAll`) or run in an order stays whole. A shard takes 70 to 115 s before its
  first test, so 16 shards of about 115 s of tests each end inside five minutes of the push.
  `ci/check shard-time` ends each shard: it prints every test's seconds from the failsafe reports
  and, for a shard whose tests ran over 210 s, a warning on the run that names the class that
  weighs most in it. It fails nothing: a runner's speed decides no verdict. `ci/check seconds
  <run>` rewrites `ci/test-seconds` from that run's logs (the unit shards' classes, the incus
  shards' classes and tests), which balances the shards again and splits a class that outgrew
  120 s; a shard is added in the workflow's list when every one is full.
- **What CI installs is prepared once a week and kept in caches.** `ci/images` holds the
  recipes, and nothing else, so a cache key that hashes it changes only with a recipe: the incus
  suites' prepared image (the base plus every package the suites and a project's provisioning
  install), the native fleet's Podman image, and the runner's own incus and ZFS tools as `.deb`
  files. `.github/actions/incus` (which also installs Incus from those files, opens its
  containers' egress and fetches the base image) and `.github/actions/fleet-image` restore them,
  or on a miss bake them before any test from the runner's own Ubuntu mirror, each stage tried 3
  times for at most 300 s; no test installs a package. They are kept per ISO week, the runner's
  packages also per runner image, and `warm.yml` refills them on main early each week.
- **Dependencies come from a cache.** Every job restores `~/.m2` through the `maven-cache`
  action, one cache per kind of job keyed on the poms, so each kind keeps what it alone resolves;
  this repository's own modules are never cached. On a push to main the terminal end to end keeps
  SailKit's `.build` under the hash of `clients/SailKit` and the runner image whose Swift built
  it, and every run restores the one of its sources: a change that leaves SailKit alone compiles
  none of it and runs the kept build's probe. A pull request that changes SailKit finds no build,
  makes its own and keeps none, since each is 305 MB of the repository's 10 GB of caches. Maven
  asks Central for nothing a cache holds: its prefix filter is off (`.mvn/maven.config`), since it
  fetched Central's list of prefixes afresh in every job from the day after a cache was saved, and
  Central at times answered 429, which the retries beside it turned into 75 s of waiting.
- **One check proves a commit.** `CI passed` fails unless every other job succeeded: a job that
  needs a failed one reads as skipped, and a skipped check reads as passing, so a branch rule
  requires this check, not the jobs one by one. `release.yml` waits for the whole run.
- **Every fleet runs one build.** The fleet suites run boxes of the candidate only: a box of
  another release is refused at the sync hello, so there is no hop to rehearse.
- **A job leaves its evidence.** Each job that runs tests tees its maven log and ends with the
  `test-evidence` action. The job summary holds how many test classes finished, the `Tests run:`
  totals of each module and every `<<< FAILURE!` and `<<< ERROR!` line, also for a maven that was
  killed before it printed a summary; the same lines are the last of the job's log, since a job
  summary has no API. A job that did not pass, cancelled at its time limit included, uploads its
  surefire and failsafe reports as the artifact `<job>[-<label>]-test-reports`, the label naming a
  matrix leg (`unit-sail-infra-macos-15-test-reports`, `incus-integration-shard-2-test-reports`):
  `gh run download <runId> -n <name>`.
- **`gh run view --log` truncates.** It shows about the last 5,000 lines of a job, which for
  these jobs can leave out the failure. The complete log is `gh api
  repos/<owner>/<repo>/actions/jobs/<jobId>/logs`, with the job ids from `gh run view <runId>
  --json jobs`.

## Open edges

Deliberate limits of the current design, each with its consequence:

1. **Project lifecycle is host-privileged, not API-backed.** `project apply`, `destroy` and
   `rename` drive `incus` directly, so they cannot ride the FDE gateway and need admin SSH to
   the box. A member-role FDE cannot create containers without host privileges; the control
   plane, already root on the box, would have to own provisioning for the CLI to become a pure
   client.
2. **Two remote-config models.** `ClientConfig` (SSH-forward through `host` and `user`) and
   `ServerConnectionConfig` (HTTP API through `server` and `token`) both read
   `~/.sail/config.yaml` with different keys. SSH forwarding covers every command today; a
   direct-API CLI would need them reconciled. `sail login` and `sail enroll` run their passkey
   ceremonies from a forwarding client over a supervised SSH tunnel at the canonical origin
   `http://localhost:7070`, and the stored session token has no forwarded-command consumer.
3. **FDE removal propagates as `disabled`, not a tombstone.** Revoking an FDE on main locks
   them out everywhere, since every door refuses a disabled FDE and a node disables an FDE
   main no longer lists, but the row lingers on nodes as disabled. Delete propagation is a
   roster protocol change.
4. **One platform per OS.** Linux amd64 hosts; macOS arm64 as a thin client. The terminal host's
   pty layer runs on macOS through the same spawn chain (the `macos-15` unit lanes and the
   darwin release's `_pty-selftest` prove it), and `_pty-host --local` serves a Mac's own person
   there. The app's launchd agent that runs it is the app's to package, and with no descriptor
   store its sessions do not survive a restart.
5. **Sail never talks to the forge.** A passed review parks in `awaiting_merge`; a person
   merges the pull request and marks the spec done. A merge or release stage behind a forge
   adapter is the next step of the loop (`sail-check-stage` on the board).

## The operations seam

Three doors, three interfaces, each a strict superset of the one below it:

| Door | Interface | Who holds it |
|---|---|---|
| in-container socket | `LocalLaneOperations` | `LocalApiRouter`, for agents |
| HTTP | `Operations` | `ApiRouter`, for Mast and the remote CLI |
| host, in-process | `HostOperations` | `OperationsFactory.open()`, for commands on the box |

`HostOperations` adds nothing flat; it hands out five facets, each a small role interface a
command depends on by name: `dispatching()` (run and stop agents, the runs that gate them),
`catalog()` (projects and spec rows, rename and purge), `identity()` (tokens, FDEs, SSH keys,
the gateway decision), `pty()` (what the pty host asks: who a session is, which project it may
open in and which room it may join), and `schema()` (version, migration, readiness to sync). The routers never see a facet,
so a host-privileged verb cannot leak onto a door, and a new host verb goes into the facet
it belongs to rather than widening a facade. Sync rounds, conflict resolution and shared
files are web-lane verbs and stay on `Operations`. Incus provisioning and the container half
of rename/destroy remain host operations (gap 1).
Opening the factory does not migrate a database: bootstrap and sync explicitly prepare it,
which preserves the failure behavior of ordinary reads and event writes.

`SyncedEntities` is the ordered registry for spec, room, file, project, run, review, and
message stores. It owns replica construction, push policies, resolver lookup, and transition
detection. The node and main server use the same registry and reports reduce in that order.
`SailOperations.sync` records each round in the local `sync_health` table. CLI (`sail sync
status`), HTTP (`GET /v1/sync`), and Mast read the same persisted attempt, success, failure,
and report. `last_attempt_at` is stamped when a round starts and again when it finishes, so
retry delays start after a failed connection finishes timing out. `state` makes in-flight rounds visible; `stale_since` preserves the first failure
when a node has never reached main. Health is local and is not another replicated entity. The
kinds a failure is recorded as (`unreachable`, `refused`, `removed`, `protocol`, `store`) are one
list, `SyncTransportException.KINDS`, from which the table's check is built, so a kind the code
gives is one the store accepts. A failure that cannot be recorded is said once for its cause and
rides on the round's error, never dropped. A round refused because main no longer knows the box's
person is `removed`: `sail sync status` and `sail host status` both say so with the line that
brings them back. It is `removed` only when this box has had a round with that main (a
`sync_health` success for it); a main the box never synced with, one it was just pointed at, is
told to authorise the box, never that it removed anyone. Every door that acts for the box's
person refuses one main took off every project the box holds with the one sentence
`CliOperator.refusal` gives, the API's login doors included.

`SyncScheduler` combines debounced writes with periodic/read freshness and the pure `Backoff`
policy: 15/30/60/120 seconds with ±20% jitter, then an open circuit at five failures. Reads
never probe an open circuit; a write, manual sync, or five-minute timer does. The scheduler
reads stored outcomes, including manual rounds, so a successful manual sync resets its circuit.
Failure and recovery emit one record event per transition. Slack is main-only: a disconnected
node's events reach main only through sync.

Conflict resolution uses the registry for all seven entity types. Web and local credential
lanes require the node's own FDE (`SyncConfig.handle`) with write access, or an admin. Agents
act for their run's owner; a read-only room principal cannot resolve conflicts.

Review every control-plane change with `CommandsUseTheSeamTest` and these searches:

- `Sqlite.open` and `new *Store(` in `commands/`: only `MigrateCommand`, `JoinCommand`,
  `ServerStartCommand`, `SyncServerCommand`, and `FdeCommand` may construct stores.
- Entity-type switches outside `SyncedEntities`, duplicate replica maps, and nested
  `combine(combine(` calls.
- Additional `DispatchOperations` or `StopOperations` construction outside `SailOperations`.
- A method added to `Operations` or `HostOperations` directly instead of to the facet it
  belongs to; a facet that grows past one role.

## Design invariants to preserve

- One binary, zero runtime dependencies, fully declarative. A project's definition is the
  source of truth, and the container is derived state that can be destroyed and recreated.
- The database is the replicated source of truth for specs, projects, and shared files, and a
  project's catalog row is its definition's only copy: the loop, the API lanes, notifications
  and the agent commands read it through `ProjectReader`, and every write goes to it a section
  at a time (`ProjectStore.writeSection`), over the tag of the section its writer read, so an
  edit never lands unseen over another's and is never lost on the next sync.
- Every write names who is acting: one bound `Actor`, read by the journal and by every policy,
  never a string or an argument a caller threads through. A write with nothing bound fails.
- One owner rule (`Ownership.ownerOf`) and one role rule (`RoleRule`), each implemented once
  and read by every door: a second derivation of either is a bug.
- One write rule per synced type (`ai.singlr.sail.authority`), implemented once in sail-core,
  and each write decided once: at main's commit when pushed, at the journal otherwise. A door
  admits side effects only; a door that decides a row write, or a write that reaches a row
  around the journal, is a bug.
- Sync is CAS-safe, idempotent, order-independent, and conflict-parking, so local work is
  never lost. The `SyncEngine` is entity-agnostic, and a new synced entity adds a replica,
  not engine logic.
- Per-developer identity (git identity and SSH keys) never rides the synced definition. It is
  placeholdered in the catalog and resolved locally, per box, at provision time.
- Every state-mutating command is idempotent and supports `--dry-run` and `--json`.
- No magic: every command maps to a small number of `incus`, `podman`, `systemd`, and `ssh`
  calls the operator could run by hand.
- No tmux. Infrastructure services use Podman `--restart=always` with linger, and interactive
  dev happens over SSH remote editing.
- Single-box users need zero new commands, and sync stays opt-in.
- Sail orchestrates. It never reimplements virtualization or container runtimes.
