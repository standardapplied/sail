/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.Child;
import ai.singlr.sail.engine.ShellExec;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

/**
 * {@link WorkspaceGit#LEFT} run by bash against real repositories cloned from a bare remote, at the
 * paths a project configures, a nested one among them: each thing a repo can hold that no remote
 * has is said, and nothing else is. Linux only, as the script runs only in a workspace.
 */
@EnabledOnOs(OS.LINUX)
class WorkspaceGitTest {

  private static final String BRANCH = "agent/a";
  private static final List<String> REPOS = List.of("app", "org/team/svc");

  @TempDir Path tempDir;
  private Path remote;
  private Path workspace;
  private Path app;
  private Path svc;

  @BeforeEach
  void twoReposClonedFromOneRemoteOneOfThemNested() throws Exception {
    remote = tempDir.resolve("remote.git");
    run(List.of("git", "init", "--quiet", "--bare", "-b", "main", remote.toString()));
    var seed = tempDir.resolve("seed");
    run(List.of("git", "init", "--quiet", "-b", "main", seed.toString()));
    git(seed, "commit", "--quiet", "--allow-empty", "-m", "seed");
    git(seed, "push", "--quiet", remote.toString(), "main");
    workspace = tempDir.resolve("workspace");
    app = workspace.resolve("app");
    svc = workspace.resolve("org/team/svc");
    run(List.of("git", "clone", "--quiet", remote.toString(), app.toString()));
    run(List.of("git", "clone", "--quiet", remote.toString(), svc.toString()));
  }

  @Test
  void cleanReposHoldNothing() throws Exception {
    assertEquals("", left(BRANCH, REPOS));
  }

  /** Blocker 1: a repo three directories deep is read like any other. */
  @Test
  void aCommitOnABranchNotCheckedOutInANestedRepoIsSaid() throws Exception {
    git(svc, "branch", "other");
    git(svc, "switch", "--quiet", "other");
    git(svc, "commit", "--quiet", "--allow-empty", "-m", "by hand");
    git(svc, "switch", "--quiet", "main");

    assertEquals("commits org/team/svc\n", left(BRANCH, REPOS));
  }

  /** Blocker 2: a stash, an untracked file and a commit only a tag holds are each said. */
  @Test
  void aStashAnUntrackedFileAndATagOnlyCommitAreEachSaid() throws Exception {
    Files.writeString(app.resolve("f"), "x\n");
    git(app, "add", "f");
    git(app, "stash", "--quiet");
    Files.writeString(svc.resolve("untracked"), "y\n");
    assertEquals("stash app\nuntracked org/team/svc\n", left(BRANCH, REPOS));
    Files.writeString(app.resolve("tracked"), "y\n");
    git(app, "add", "tracked");
    assertEquals("changes app\nstash app\nuntracked org/team/svc\n", left(BRANCH, REPOS));
    git(app, "rm", "--quiet", "--cached", "tracked");
    Files.delete(app.resolve("tracked"));

    Files.delete(svc.resolve("untracked"));
    git(svc, "switch", "--quiet", "--detach");
    git(svc, "commit", "--quiet", "--allow-empty", "-m", "tagged");
    git(svc, "tag", "keep");
    git(svc, "switch", "--quiet", "main");
    assertEquals("stash app\ncommits org/team/svc\n", left(BRANCH, REPOS));
  }

  /**
   * V8 rule 16: what a place holds is named, each file as git's status gives it (quoted as git
   * quotes it) and each commit as its short id and subject, newest first, {@link
   * WorkspaceGit#LISTED} at most of each kind, and counted whole; a stash by its entry.
   */
  @Test
  void whatAPlaceHoldsIsNamedAndCounted() throws Exception {
    Files.writeString(app.resolve("a file.txt"), "x\n");
    git(app, "add", "a file.txt");
    for (var i = 0; i < WorkspaceGit.LISTED + 2; i++) {
      Files.writeString(svc.resolve("u" + (100 + i)), "y\n");
    }
    git(app, "commit", "--quiet", "-m", "First change");
    git(app, "commit", "--quiet", "--allow-empty", "-m", "Second change");
    var newest = git(app, "rev-parse", "--short", "HEAD").strip();
    var older = git(app, "rev-parse", "--short", "HEAD~1").strip();
    Files.writeString(app.resolve("stashed"), "s\n");
    git(app, "add", "stashed");
    git(app, "stash", "--quiet");
    Files.writeString(app.resolve("a file.txt"), "changed\n");

    var named = named(BRANCH, REPOS);

    var expected = new ArrayList<String>();
    expected.add("+changes app = \"a file.txt\"");
    expected.add("#changes app = 1");
    expected.add("+stash app = stash@{0}: WIP on main: " + newest + " Second change");
    expected.add("#stash app = 1");
    expected.add("+commits app = " + newest + " Second change");
    expected.add("+commits app = " + older + " First change");
    expected.add("#commits app = 2");
    for (var i = 0; i < WorkspaceGit.LISTED; i++) {
      expected.add("+untracked org/team/svc = u" + (100 + i));
    }
    expected.add("#untracked org/team/svc = " + (WorkspaceGit.LISTED + 2));
    assertEquals(expected, named);
  }

  /**
   * V8 rule 16: a place that holds anything says a digest of what it holds, which moves when a file
   * already changed is edited again, or an untracked one, though no name and no count moves.
   */
  @Test
  void aPlacesChangesAreDigestedSoAnEditThatNamesNothingNewReadsOtherwise() throws Exception {
    Files.writeString(app.resolve("tracked"), "one\n");
    git(app, "add", "tracked");
    git(app, "commit", "--quiet", "-m", "tracked");
    Files.writeString(app.resolve("tracked"), "two\n");
    Files.writeString(svc.resolve("draft"), "a\n");
    var first = digests();
    Files.writeString(app.resolve("tracked"), "three\n");
    var second = digests();
    Files.writeString(svc.resolve("draft"), "b\n");
    var third = digests();

    assertEquals(List.of("=digest app", "=digest org/team/svc"), first.keySet().stream().toList());
    assertEquals(first.keySet(), second.keySet());
    assertNotEquals(first.get("=digest app"), second.get("=digest app"), "an edit moves it");
    assertEquals(first.get("=digest org/team/svc"), second.get("=digest org/team/svc"));
    assertNotEquals(second.get("=digest org/team/svc"), third.get("=digest org/team/svc"));
    assertEquals(left(BRANCH, REPOS), "changes app\ncommits app\nuntracked org/team/svc\n");
  }

  /**
   * The digest moves too when a stash is replaced by another whose entry reads the same, or a
   * branch is made, though nothing it names moves; a place holding only a commit says one.
   */
  @Test
  void aStashReplacedOrARefMadeMovesTheDigestThoughItsNamesDoNot() throws Exception {
    Files.writeString(app.resolve("f"), "one\n");
    git(app, "add", "f");
    git(app, "stash", "--quiet");
    var named = named(BRANCH, REPOS);
    var first = digests();
    git(app, "stash", "drop", "--quiet");
    Files.writeString(app.resolve("f"), "two\n");
    git(app, "add", "f");
    git(app, "stash", "--quiet");
    var second = digests();
    git(app, "branch", "kept");
    var third = digests();
    var namedAfter = named(BRANCH, REPOS);
    git(svc, "commit", "--quiet", "--allow-empty", "-m", "only a commit");

    assertEquals(named, namedAfter);
    assertEquals(List.of("=digest app"), first.keySet().stream().toList());
    assertNotEquals(first.get("=digest app"), second.get("=digest app"), "a stash replaced");
    assertNotEquals(second.get("=digest app"), third.get("=digest app"), "a branch made");
    assertEquals(
        List.of("=digest app", "=digest org/team/svc"), digests().keySet().stream().toList());
  }

  /**
   * A file the digest cannot read (an untracked link to nothing, which git's status names) fails
   * the whole read: no digest is said over less than the place holds.
   */
  @Test
  void aDigestGitCannotTakeFailsTheRead() throws Exception {
    Files.createSymbolicLink(app.resolve("dangling"), tempDir.resolve("nowhere"));

    var read = exec(command(List.of(BRANCH, "app")), true);

    assertTrue(read.exit() != 0, read.output());
    assertTrue(read.output().strip().endsWith("git could not read app"), read.output());
  }

  private Map<String, String> digests() throws Exception {
    var digests = new LinkedHashMap<String, String>();
    var entries = entries(BRANCH, REPOS);
    for (var i = 0; i < entries.size(); i++) {
      if (entries.get(i).startsWith("=")) {
        digests.put(entries.get(i), entries.get(++i));
      } else if (entries.get(i).startsWith("+") || entries.get(i).startsWith("#")) {
        i++;
      }
    }
    return digests;
  }

  /** A commit only the checked-out, detached HEAD holds is said. */
  @Test
  void aDetachedCommitIsSaid() throws Exception {
    git(app, "switch", "--quiet", "--detach");
    git(app, "commit", "--quiet", "--allow-empty", "-m", "detached");

    assertEquals("commits app\n", left(BRANCH, REPOS));
  }

  /** A configured repo that is not there is said, never taken for one that holds nothing. */
  @Test
  void aConfiguredRepoThatIsNotThereIsSaid() throws Exception {
    assertEquals("missing web/site\n", left(BRANCH, List.of("app", "web/site")));
  }

  /**
   * The runs' branch is pushed once when it alone holds what the remote lacks, after which nothing
   * is said; a branch the forge deleted after its merge still counts as pushed (nothing is
   * fetched), and is not pushed again, which would bring it back.
   */
  @Test
  void theRunsBranchIsPushedAndAMergedAndDeletedOneCountsAsPushedAndIsNotPushedAgain()
      throws Exception {
    git(app, "switch", "--quiet", "-c", BRANCH);
    git(app, "commit", "--quiet", "--allow-empty", "-m", "built");

    assertEquals("", left(BRANCH, REPOS));
    assertEquals(
        git(app, "rev-parse", BRANCH),
        run(List.of("git", "-C", remote.toString(), "rev-parse", BRANCH)));

    git(remote, "branch", "--quiet", "-D", BRANCH);
    assertEquals("", left(BRANCH, REPOS));
    assertEquals(
        "",
        run(List.of("git", "-C", remote.toString(), "branch", "--list", BRANCH)),
        "the merged branch is not brought back");
  }

  /**
   * Ruling 6 of round 2: pushed means on {@code origin}, the remote the project clones from; a
   * commit only another remote has, one inside the workspace say, is said.
   */
  @Test
  void aCommitOnlyAnotherRemoteHasIsSaid() throws Exception {
    var backup = tempDir.resolve("backup.git");
    run(List.of("git", "init", "--quiet", "--bare", "-b", "main", backup.toString()));
    git(app, "remote", "add", "backup", backup.toString());
    git(app, "switch", "--quiet", "-c", "kept");
    git(app, "commit", "--quiet", "--allow-empty", "-m", "backed up");
    git(app, "push", "--quiet", "backup", "kept");

    assertEquals("commits app\n", left(BRANCH, REPOS));
  }

  /**
   * The proof's {@code kh2}: a branch pushed to a second remote inside the workspace, the local
   * branch then deleted, leaves the commit under {@code refs/remotes/backup/} alone, which the one
   * read over every ref still finds.
   */
  @Test
  void aCommitOnlyAnotherRemotesRefHoldsIsSaidOnceItsLocalBranchIsGone() throws Exception {
    var backup = tempDir.resolve("backup.git");
    run(List.of("git", "init", "--quiet", "--bare", "-b", "main", backup.toString()));
    git(app, "remote", "add", "backup", backup.toString());
    git(app, "switch", "--quiet", "-c", "side");
    git(app, "commit", "--quiet", "--allow-empty", "-m", "backed up work");
    git(app, "push", "--quiet", "backup", "side");
    git(app, "switch", "--quiet", "-");
    git(app, "branch", "--quiet", "-D", "side");

    assertEquals("commits app\n", left(BRANCH, REPOS));
  }

  /**
   * Rule B of round 4: a push that cannot reach its remote fails the read, saying why, since it
   * says nothing of what the repo holds.
   */
  @Test
  void aPushThatCannotReachTheRemoteFailsTheReadSayingWhy() throws Exception {
    git(app, "switch", "--quiet", "-c", BRANCH);
    git(app, "commit", "--quiet", "--allow-empty", "-m", "built");
    git(app, "remote", "set-url", "origin", tempDir.resolve("gone.git").toString());

    var read = exec(command(List.of(BRANCH, "app")), true);

    assertTrue(read.exit() != 0, read.output());
    assertTrue(
        read.output().contains("fatal:")
            && read.output().strip().endsWith("could not reach origin to push agent/a from app"),
        read.output());
  }

  /** A push origin answers and refuses is what the repo holds: said, with the commits it lacks. */
  @Test
  void aPushOriginRefusesIsSaidWithTheCommitsItLacks() throws Exception {
    git(app, "switch", "--quiet", "-c", BRANCH);
    git(app, "commit", "--quiet", "--allow-empty", "-m", "built");
    git(app, "push", "--quiet", "origin", BRANCH);
    git(svc, "fetch", "--quiet", "origin");
    git(svc, "switch", "--quiet", "-c", BRANCH, "origin/" + BRANCH);
    git(svc, "commit", "--quiet", "--allow-empty", "-m", "theirs");
    git(svc, "push", "--quiet", "origin", BRANCH);
    git(app, "commit", "--quiet", "--allow-empty", "--amend", "-m", "rewritten");

    assertEquals("refused app\ncommits app\n", left(BRANCH, List.of("app")));
  }

  /**
   * S-B1: a linked worktree's edits are read where it lives, under a directory the repo ignores
   * ({@code .claude/worktrees/}, where a harness puts one) or outside the configured path; one
   * whose directory is gone holds nothing left to read.
   */
  @Test
  void aLinkedWorktreesEditsAreSaidWhereverItLives() throws Exception {
    Files.writeString(app.resolve(".git/info/exclude"), ".claude/\n");
    git(app, "worktree", "add", "--quiet", "-b", "wt", ".claude/worktrees/w");
    var inside = app.resolve(".claude/worktrees/w");
    Files.writeString(inside.resolve("f"), "x\n");
    git(inside, "add", "f");
    Files.writeString(inside.resolve("new.java"), "y\n");
    var outside = tempDir.resolve("outside");
    git(svc, "worktree", "add", "--quiet", "-b", "out", outside.toString());
    Files.writeString(outside.resolve("draft"), "z\n");

    assertEquals(
        "changes app/.claude/worktrees/w\n"
            + "untracked app/.claude/worktrees/w\n"
            + "untracked "
            + outside.toRealPath()
            + "\n",
        left(BRANCH, REPOS));

    run(List.of("rm", "-rf", inside.toString(), outside.toString()));
    assertEquals("", left(BRANCH, REPOS));
  }

  /**
   * S-M3: a submodule's commits its own origin lacks are said once the superproject's bump of it is
   * pushed, as are its edits, a submodule's submodule included.
   */
  @Test
  void aSubmodulesUnpushedCommitsAreSaidOnceTheSuperprojectsBumpIsPushed() throws Exception {
    var lib = tempDir.resolve("lib.git");
    run(List.of("git", "init", "--quiet", "--bare", "-b", "main", lib.toString()));
    var seed = tempDir.resolve("lib-seed");
    run(List.of("git", "clone", "--quiet", lib.toString(), seed.toString()));
    git(seed, "commit", "--quiet", "--allow-empty", "-m", "lib");
    git(seed, "push", "--quiet", "origin", "main");
    git(
        seed,
        "-c",
        "protocol.file.allow=always",
        "submodule",
        "add",
        "--quiet",
        lib.toString(),
        "inner");
    git(seed, "commit", "--quiet", "-m", "inner");
    git(seed, "push", "--quiet", "origin", "main");
    git(
        app,
        "-c",
        "protocol.file.allow=always",
        "submodule",
        "add",
        "--quiet",
        lib.toString(),
        "lib");
    git(
        app,
        "-c",
        "protocol.file.allow=always",
        "submodule",
        "update",
        "--quiet",
        "--init",
        "--recursive");
    git(app, "commit", "--quiet", "-m", "lib");
    git(app, "push", "--quiet", "origin", "main");
    assertEquals("", left(BRANCH, REPOS));

    var sub = app.resolve("lib");
    git(sub, "switch", "--quiet", "-c", "work");
    git(sub, "commit", "--quiet", "--allow-empty", "-m", "unpushed");
    git(app, "add", "lib");
    git(app, "commit", "--quiet", "-m", "bump");
    git(app, "push", "--quiet", "origin", "main");
    Files.writeString(sub.resolve("inner/draft"), "x\n");

    assertEquals(
        "changes app\nchanges app/lib\ncommits app/lib\nuntracked app/lib/inner\n",
        left(BRANCH, REPOS));
  }

  /** A worktree, or a submodule, git cannot read fails the whole read, which decides nothing. */
  @Test
  void aWorktreeGitCannotReadFailsTheRead() throws Exception {
    git(app, "worktree", "add", "--quiet", "-b", "wt", tempDir.resolve("tree").toString());
    Files.writeString(tempDir.resolve("tree/.git"), "gitdir: " + tempDir.resolve("nowhere") + "\n");

    var read = exec(command(List.of(BRANCH, "app")), true);

    assertTrue(read.exit() != 0, read.output());
    assertTrue(
        read.output()
            .strip()
            .endsWith("git could not read " + tempDir.resolve("tree").toRealPath()),
        read.output());
  }

  /**
   * Minor F-m3: inside a submodule, pushed means on any of its own remotes, whatever its name; the
   * repo's own commits still count only on {@code origin}.
   */
  @Test
  void aSubmoduleWhoseRemoteIsNotOriginIsPushedOnIt() throws Exception {
    var lib = tempDir.resolve("lib.git");
    run(List.of("git", "init", "--quiet", "--bare", "-b", "main", lib.toString()));
    var seed = tempDir.resolve("lib-seed");
    run(List.of("git", "clone", "--quiet", lib.toString(), seed.toString()));
    git(seed, "commit", "--quiet", "--allow-empty", "-m", "lib");
    git(seed, "push", "--quiet", "origin", "main");
    git(
        app,
        "-c",
        "protocol.file.allow=always",
        "submodule",
        "add",
        "--quiet",
        lib.toString(),
        "lib");
    git(app, "commit", "--quiet", "-m", "lib");
    git(app, "push", "--quiet", "origin", "main");
    var sub = app.resolve("lib");
    git(sub, "remote", "rename", "origin", "upstream");
    git(sub, "commit", "--quiet", "--allow-empty", "-m", "pushed upstream");
    git(sub, "push", "--quiet", "upstream", "HEAD:main");
    git(app, "add", "lib");
    git(app, "commit", "--quiet", "-m", "bump");
    git(app, "push", "--quiet", "origin", "main");
    assertEquals("", left(BRANCH, REPOS));

    git(sub, "commit", "--quiet", "--allow-empty", "-m", "nowhere");
    git(app, "add", "lib");
    git(app, "commit", "--quiet", "-m", "bump again");
    git(app, "push", "--quiet", "origin", "main");
    assertEquals("commits app/lib\n", left(BRANCH, REPOS));
  }

  /**
   * A repo git cannot read fails the whole read, which keeps the workspace; one with no commit yet
   * reads as holding what its tree holds.
   */
  @Test
  void aRepoGitCannotReadFailsTheReadAndOneWithNoCommitReadsItsTree() throws Exception {
    var empty = workspace.resolve("empty");
    run(List.of("git", "init", "--quiet", empty.toString()));
    Files.writeString(empty.resolve("draft"), "x\n");
    assertEquals("untracked empty\n", left(BRANCH, List.of("app", "empty")));

    var broken = workspace.resolve("broken");
    Files.createDirectories(broken);
    Files.writeString(broken.resolve(".git"), "not a repository\n");
    var read = bash(List.of(BRANCH, "app", "broken"));

    assertTrue(read.exit() != 0, read.output());
  }

  /** What the read says each place holds, a line each, without what it names of each. */
  private String left(String branch, List<String> repos) throws Exception {
    var said = new StringBuilder();
    var entries = entries(branch, repos);
    for (var i = 0; i < entries.size(); i++) {
      if (entries.get(i).startsWith("+")
          || entries.get(i).startsWith("#")
          || entries.get(i).startsWith("=")) {
        i++;
      } else {
        said.append(entries.get(i)).append('\n');
      }
    }
    return said.toString();
  }

  /** What the read names and counts of each kind a place holds: each entry and its value. */
  private List<String> named(String branch, List<String> repos) throws Exception {
    var named = new ArrayList<String>();
    var entries = entries(branch, repos);
    for (var i = 0; i < entries.size(); i++) {
      if (entries.get(i).startsWith("+") || entries.get(i).startsWith("#")) {
        named.add(entries.get(i) + " = " + entries.get(++i));
      } else if (entries.get(i).startsWith("=")) {
        i++;
      }
    }
    return named;
  }

  private List<String> entries(String branch, List<String> repos) throws Exception {
    var args = new ArrayList<String>();
    args.add(branch);
    args.addAll(repos);
    var read = bash(args);
    assertEquals(0, read.exit(), read.output());
    return Arrays.stream(read.output().split("\0")).filter(e -> !e.isEmpty()).toList();
  }

  /**
   * {@link WorkspaceGit#REPOS} finds every repository under a folder, the folder itself, one cloned
   * inside another and one whose name holds a newline among them, each ended by a NUL; never one in
   * a hidden folder, in {@code node_modules}, or deeper than {@link WorkspaceGit#REPO_DEPTH}. A
   * repository at the folder itself reads as {@code .}.
   */
  @Test
  void theRepositoriesUnderAFolderAreFoundAndTheFolderItselfReadsAsDot() throws Exception {
    var vendored = app.resolve("vendor/lib");
    run(List.of("git", "clone", "--quiet", remote.toString(), vendored.toString()));
    var odd = workspace.resolve("odd\nname");
    run(List.of("git", "clone", "--quiet", remote.toString(), odd.toString()));
    for (var hidden : List.of(".cache/x", "app/node_modules/y", "a/b/c/d/e/f/g/h/deep")) {
      run(List.of("git", "init", "--quiet", workspace.resolve(hidden).toString()));
    }
    run(List.of("git", "init", "--quiet", "-b", "main", workspace.toString()));

    var found =
        exec(List.of("bash", "-c", WorkspaceGit.REPOS, "sail-repos", workspace.toString()), false);

    assertEquals(0, found.exit(), found.output());
    assertEquals(
        List.of(
            "./.git",
            "./app/.git",
            "./app/vendor/lib/.git",
            "./odd\nname/.git",
            "./org/team/svc/.git"),
        java.util.Arrays.stream(found.output().split("\0")).sorted().toList());
    Files.writeString(workspace.resolve("draft"), "x\n");
    assertEquals("untracked .\n", left(BRANCH, List.of(".")));
  }

  @Test
  void heldReportsUnpushedIoFailureAndUnrecognizedLines() {
    ShellExec unpushed =
        new ShellExec() {
          @Override
          public Result exec(List<String> command) {
            return new Result(3, "", "push failed");
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout) {
            return exec(command);
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };
    assertThrows(
        WorkspaceGit.Unpushed.class,
        () -> new WorkspaceGit(unpushed).held("inst", "/home/dev", List.of("app"), "main"));

    ShellExec broken =
        new ShellExec() {
          @Override
          public Result exec(List<String> command) throws IOException {
            throw new IOException("socket closed");
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout)
              throws IOException {
            return exec(command);
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };
    var io =
        assertThrows(
            IOException.class,
            () -> new WorkspaceGit(broken).held("inst", "/home/dev", List.of("app"), "main"));
    assertTrue(io.getMessage().contains("Incus did not answer"));

    ShellExec weird =
        new ShellExec() {
          @Override
          public Result exec(List<String> command) {
            return new Result(0, "unknown-kind app\n", "");
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout) {
            return exec(command);
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };
    var bad =
        assertThrows(
            IOException.class,
            () -> new WorkspaceGit(weird).held("inst", "/home/dev", List.of("app"), "main"));
    assertTrue(bad.getMessage().contains("git said what Sail cannot read"));
  }

  private record Ran(int exit, String output) {}

  private Ran bash(List<String> args) throws Exception {
    return exec(command(args), false);
  }

  private List<String> command(List<String> args) {
    var command =
        new ArrayList<>(
            List.of("bash", "-c", WorkspaceGit.LEFT, "sail-left", workspace.toString()));
    command.addAll(args);
    return command;
  }

  private static String git(Path repo, String... args) throws Exception {
    var command = new ArrayList<>(List.of("git", "-C", repo.toString()));
    command.addAll(List.of(args));
    return run(command);
  }

  private static String run(List<String> command) throws Exception {
    var ran = exec(command, true);
    assertEquals(0, ran.exit(), String.join(" ", command) + ": " + ran.output());
    return ran.output();
  }

  /** {@code command} run here, git told who commits and none of this account's configuration. */
  private static Ran exec(List<String> command, boolean withErrors) throws Exception {
    var builder = new ProcessBuilder(command).redirectErrorStream(withErrors);
    if (!withErrors) {
      builder.redirectError(ProcessBuilder.Redirect.DISCARD);
    }
    builder
        .environment()
        .putAll(
            Map.of(
                "GIT_AUTHOR_NAME", "it",
                "GIT_AUTHOR_EMAIL", "it@sail.invalid",
                "GIT_COMMITTER_NAME", "it",
                "GIT_COMMITTER_EMAIL", "it@sail.invalid",
                "GIT_CONFIG_GLOBAL", "/dev/null",
                "GIT_CONFIG_NOSYSTEM", "1",
                "LC_ALL", "C"));
    var ran = Child.run(builder, "", Duration.ofSeconds(90));
    return new Ran(ran.exit(), ran.stdout());
  }
}
