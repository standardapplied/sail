# Contributing to sail

Conventions for code and tests are in [AGENTS.md](AGENTS.md); the design and its contracts in
[ARCHITECTURE.md](ARCHITECTURE.md).

## Build and verify

JDK 25 or newer and Maven 3.9 or newer.

```bash
ci/check                                    # format, then the tests of the classes changed against origin/main
ci/check quick                              # format, then every unit test, incrementally and without coverage
ci/check full                               # every unit test and gate, as CI's unit jobs run them together
ci/check unit sail-infra                    # one module, exactly as its CI job runs it
ci/check rules "$(git merge-base origin/main HEAD)"   # the rules a script decides, and this change's entry (AGENTS.md, Quality gate)
mvn -o -Pintegration -Dsail.it.requireIncus=false clean verify     # plus the multi-node ITs; run before pushing
JAVA_HOME=/path/to/graalvm-jdk-25 mvn clean package -Pnative -DskipTests   # the native binary
```

`ci/check` is the loop while working: it names the tests it picked (`Foo*Test` for a changed
`Foo`, a changed test itself) and runs offline. It misses a test of a class that uses what you
changed; `ci/check quick` runs them all, without `clean` and without the coverage gates.
`ci/check full` before a pull request.

Surefire runs one test fork per core. On a box whose memory cannot hold that many (16 GB loses
forks to the OOM killer), name fewer: `SAIL_TEST_FORKS=4 ci/check quick`, or
`-Dsail.test.forks=4` to `mvn` itself.

The incus-backed integration tests need a real incus daemon and run in CI only.

## Continuous integration

`.github/workflows/ci.yml` runs on Linux only: unit tests per module (with coverage, PMD, ArchUnit
and CPD; `sail-infra` in three shards), one native build, native fleet sync tests, multi-node
integration tests, terminal end to end, and the sixteen Incus-backed integration shards. It runs on
pushes to `main` and `work/**` branches (no PR needed), pull requests, and `workflow_dispatch`.
`dependency-scan` runs on pushes to `main` and `workflow_dispatch`.

Mac CI never blocks a feature branch or PR:
- **On `work/**` branches and PRs:** `clients.yml` runs `ci/rules` and `SailKit on Linux` only.
  Local Mac tests (or the dedicated Mac mini) provide pre-land client proof.
- **On pushes to `main` (batched):** `clients.yml` runs `darwin-sail` (cached on `macos-15`),
  `SailKit on macOS` (latency probes reported, not gating), `SailApp` unit suites, and a fast
  **smoke drive** (`first second third fourth fifth shots sessions channels`).
- **Nightly (`.github/workflows/nightly.yml`) and `workflow_dispatch`:** runs `macos-units.yml`
  (macOS Java unit tests) and full `clients.yml` (`workspaces` with `f-budgets`/`p-figures`,
  `kit`/`kit-rtl`, and `shipped` notarization).
- **Releases (`.github/workflows/release.yml`):** wait for `ci.yml` on `main`, run `macos-units.yml`,
  build/cosign both native binaries, and call `clients.yml` with `release: true` (SailApp suites +
  Developer ID signing, Apple notarization, and Gatekeeper checks).

`ci/check seconds <run>` rewrites `ci/test-seconds` from a passing CI run when a shard warns it ran
long. Details in ARCHITECTURE's "Continuous integration".

## The GCP fleet

`ci/fleet` proves a release on real boxes in GCP, each fleet a main and three FDE nodes on
Ubuntu 24.04 (eng, a member of every project; client, a member scoped to `acme`; observer, a
viewer scoped to `acme` and `beta`), driven only by the README's commands and the ones sail prints.

```bash
FLEET_SERIAL=1 ci/fleet run 0.59.0   # the gate of record for a version being cut: one fleet, every scenario in order
ci/fleet run 0.59.0                  # the fast check while working: three fleets (12 VMs) at once, one report
ci/fleet run 0.59.0 --group storage  # only the groups named (access, storage, rebuilt), each on a fresh fleet
ci/fleet run 0.59.0 --upgrade-to ./sail   # seed projects and a conflict on 0.59.0, upgrade to a candidate binary, check the rest on it
ci/fleet rooms <run>                 # run one scenario again on a standing fleet
ci/fleet ssh <run> client 'sudo sail sync status --json'
ci/fleet list                        # every fleet VM and detached fleet disk in the project, with its age
ci/fleet down <run>                  # delete a run's VMs and detached disks (a parallel run's id takes all its fleets)
```

A version is cut only on a `FLEET_SERIAL=1` run whose report has 0 FAIL: there every scenario
meets everything the ones before it wrote, which the parallel groups only re-create in part.

A fleet whose checks all pass is deleted; a fleet with a failed check is kept. It ends its output
with `KEPT <run>`: when its VMs delete themselves, that a detached disk never does, and the
`ci/fleet down <run>` that tears it down. Before that it names the scenario that failed and
the commands that go on from it on that fleet. A scenario run again gives what it creates a
suffix of its attempt; storage and the setup steps need a fresh fleet (`--group`). A rerun is for
diagnosis and for proving a fix: it never clears the run's FAIL. `FLEET_KEEP=always` keeps every
fleet, `FLEET_KEEP=0` deletes even a failed one. A teardown that leaves anything fails the run
and names what still bills.

It needs `gcloud` signed in to a project (`FLEET_PROJECT`, default `sail-mast-511621`). Every
VM is labelled `purpose=sail-fleet` and deletes itself after six hours whatever happens to the
run, and has Ubuntu's daily apt timers turned off before Sail is installed (an upgrade already
running finishes first), so no apt package changes on it but by a fleet step. The script reads no
input of its caller's (only `ci/fleet ssh` passes it on), and a check still running at its limit
(`FLEET_CHECK_LIMIT`, 1200 s by default; a check that waits longer by design names its own) has
every local process it started ended and FAILs, naming the limit; its remote command loses its ssh
but may run on. A run stopped at the terminal (Ctrl-C, a closed terminal) ends its running check
the same way and leaves its VMs up until they delete themselves: `ci/fleet list` shows them and
`ci/fleet down <run>` takes them down. Each check is a line in `~/.sail-fleet/<run>/report.txt`, beside the log of what it ran;
a parallel run's `~/.sail-fleet/<run>/report.txt` merges its fleets' reports, and each fleet's
output is in `~/.sail-fleet/<run>/<group>.log`.

The scenarios: the roster and each node's projects, each role's spec writes at the node CLI, the
in-container `spec` CLI and the HTTP API Mast calls, a conflict parked and resolved the same
everywhere, a room's conversation and who may post in it, shared files reaching exactly the nodes
granted their project, a project's app served and reached at every door, never by a viewer,
sail-api, the pty host and incus restarted under a live session, the agent loop (on eng, a
spec in acme on `standardapplied/nocaptcha` built and reviewed to `awaiting_merge`, its pull
request closed after), ZFS pools, a mirror and workspaces made from a template on client, and
main lost and rebuilt from the README's backup line. The report also says how long each box's
init took to install Incus, so a slow run explains itself.

The agent loop reads `fleet-anthropic-key`, `fleet-openai-key` and `fleet-github-token` from
Secret Manager at run time, places them only through each harness's own login (a `~/.profile`
export for Claude Code, `codex login --with-api-key` for Codex) over the container's ssh door, and
fails the run, deleting its logs, if any secret appears in them. `FLEET_LOOP=0` skips it;
`FLEET_LOOP_AGENTS` names the agents to install, builder first.

## Coverage policy

Gates are ratchets: each protects the current baseline and only moves up.

- `ai.singlr.sail.api.*` requires 100% line and method coverage, minus a documented exclude
  list of streaming and socket I/O classes.
- Every module has bundle-level line, method, branch and class gates at its verified baseline.
- New pure logic (domain services, validators, mappers, renderers, command metadata) targets
  100% line and method coverage in the pull request that adds it. Process boundaries are
  covered through fakes before their gates are raised.
- A gate is never lowered without the reason in the pull request.

## Database migration policy

The live database survives every upgrade. The SQLite schema is one baseline,
`SchemaManager.BASELINE` in `sail-core` (version 1008, frozen), and the migrations after it,
`SchemaManager.MIGRATIONS`. A fresh database gets both in one transaction, stamped
`SchemaManager.CURRENT_VERSION`; a database a release since the baseline made is walked forward
in one transaction, keeping what it holds; an older or a newer one is refused naming what to do.

A change to the schema appends one entry to `MIGRATIONS`, one version on, and moves
`CURRENT_VERSION` to it. Never edit, insert before, reorder or remove the baseline or an entry a
release shipped: live databases have already run them. The same pull request adds the entry's
digest to `SchemaManagerTest` (which pins the baseline and every entry, and holds a walked
database to exactly a fresh one's schema), adds the table to its list, and has a test that seeds
the database the release before made, with rows in it, and walks it.

## Cutting a release

1. Main is green, including the integration checks.
2. Bump the version in the four poms (`pom.xml`, `sail-core`, `sail-harness`, `sail-infra`)
   and run `ci/changelog X.Y.Z` on a full clone, which folds `changes/` into `CHANGELOG.md`
   under `## X.Y.Z` and removes the files, in one commit, `chore: bump version to X.Y.Z`, and
   tag it `vX.Y.Z`. `release.yml` refuses a tag whose commit did not fold
   (`ci/changelog released X.Y.Z`).
3. Push main and the tag. The tag triggers `release.yml`, which tests nothing again: it waits
   for the commit's own CI and Clients runs on main and refuses to publish unless both passed
   (`ci/release-gate`, which names the run and the red jobs). A version bump commit, whose own
   push skips the suites, also needs its parent's CI and Clients runs green. It builds the
   optimized native images for Linux and macOS and the signed app, then publishes a GitHub
   Release with checksums and keyless cosign bundles.
Upgrade main first, then nodes. Sync refuses a peer on another protocol before any data moves
and names the remedy.
