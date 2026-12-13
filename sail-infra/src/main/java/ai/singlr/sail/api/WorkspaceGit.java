/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.ShellExec;
import java.io.IOException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeoutException;

/**
 * What a workspace holds that no remote does, as git reads its repos (R4): a spec's, and a thread's
 * computer, whose every repository is read ({@link #reposIn}).
 */
final class WorkspaceGit {

  /**
   * For each repo path after the root ({@code $1}; {@code .} the root itself): the runs' branch
   * ({@code $2}) pushed once when {@code origin} lacks its commits ({@code refused} when origin
   * refuses); then, in every worktree git lists and every submodule {@code foreach --recursive}
   * reaches, an entry per thing a delete would lose, followed by the place, each ended by a NUL so
   * a place may hold any character: {@code changes}, {@code untracked}, a {@code stash}, and {@code
   * commits} origin lacks over every ref. A missing repo is {@code missing}. A git command that
   * fails, or a push that does not reach origin, fails the script. Not read: reflog-only commits,
   * ignored files, files outside the repos (W13).
   */
  static final String LEFT =
      """
      set -eEuo pipefail
      trap 'printf "git could not read %s\\n" "${at:-the workspace}" >&2' ERR
      root=$(cd "$1" && pwd -P)
      branch=$2
      shift 2
      read_place() {
        local label=${1#"$root"/} status stash commits changes untracked
        [ "$1" != "$root" ] || label=.
        at=$label
        status=$(git -C "$1" status --porcelain --untracked-files=all)
        stash=$(git -C "$1" stash list)
        commits=$(git -C "$1" rev-list --max-count=1 --exclude=refs/stash --all --not "$2")
        changes=$(printf '%s\\n' "$status" | grep -v '^??' || true)
        untracked=$(printf '%s\\n' "$status" | grep '^??' || true)
        [ -z "$changes" ] || printf 'changes %s\\0' "$label"
        [ -z "$untracked" ] || printf 'untracked %s\\0' "$label"
        [ -z "$stash" ] || printf 'stash %s\\0' "$label"
        [ -z "$commits" ] || printf 'commits %s\\0' "$label"
      }
      for repo in "$@"; do
        dir=$root/$repo
        if [ ! -e "$dir/.git" ]; then
          printf 'missing %s\\0' "$repo"
          continue
        fi
        at=$repo
        if [ -n "$branch" ] && git -C "$dir" show-ref --verify --quiet "refs/heads/$branch"; then
          ahead=$(git -C "$dir" log --max-count=1 --format=%H "refs/heads/$branch" --not --remotes=origin)
          pushed=0
          [ -z "$ahead" ] || said=$(timeout 60 git -C "$dir" push --quiet origin "$branch" 2>&1) || pushed=$?
          if [ "$pushed" -eq 1 ]; then
            printf 'refused %s\\0' "$repo"
          elif [ "$pushed" -ne 0 ]; then
            printf '%s\\ncould not reach origin to push %s from %s\\n' "$said" "$branch" "$repo" >&2
            exit 3
          fi
        fi
        trees=$(git -C "$dir" worktree list --porcelain | sed -n 's/^worktree //p')
        while IFS= read -r tree <&3; do
          [ -d "$tree" ] || continue
          read_place "$tree" --remotes=origin
          subs=$(git -C "$tree" submodule --quiet foreach --recursive 'printf "%s/%s\\n" "$toplevel" "$sm_path"')
          while IFS= read -r sub <&4; do
            [ -z "$sub" ] || read_place "$sub" --remotes
          done 4<<< "$subs"
        done 3<<< "$trees"
      done
      """;

  /**
   * Every git repository under the folder {@code $1}, its own included: each one's {@code .git}
   * from {@code .}, not entered, ended by a NUL ({@link #reposIn} takes the repository's path).
   * Read as root, so no folder the dev user cannot read hides one. {@value #REPO_DEPTH} levels deep
   * at most, with every hidden folder ({@code .cache}, {@code .npm}, {@code .local}, a {@code
   * .venv}) and every {@code node_modules} left out, and {@value #FIND_SECONDS} seconds at most: a
   * find that fails or runs out of time fails the script.
   */
  static final String REPOS =
      """
      set -euo pipefail
      cd "$1"
      timeout %d find . -maxdepth %d \\( -name .git -prune -print0 \\) \\
        -o \\( -type d \\( -name '.?*' -o -name node_modules \\) -prune \\)
      """
          .formatted(WorkspaceGit.FIND_SECONDS, WorkspaceGit.REPO_DEPTH);

  /** How deep below the folder read a repository's {@code .git} is found. */
  static final int REPO_DEPTH = 8;

  /** How long the find of a folder's repositories runs at most. */
  static final int FIND_SECONDS = 60;

  /** A push of the runs' branch that did not reach {@code origin}. */
  static final class Unpushed extends IOException {
    Unpushed(String said) {
      super(said);
    }
  }

  /** How long one read waits on its workspace, a push's minute included. */
  static final Duration TIMEOUT = Duration.ofMinutes(3);

  /**
   * The script's own bound inside the workspace, ended there before {@link #TIMEOUT} ends the exec
   * on this side, so a read cut short leaves no process behind in the workspace: {@code timeout}
   * leads a process group of its own and sends the whole group, git and find included, TERM, then
   * KILL {@value #GRACE_SECONDS} seconds on.
   */
  private static final List<String> BOUNDED =
      List.of(
          "timeout",
          "-k",
          String.valueOf(WorkspaceGit.GRACE_SECONDS),
          String.valueOf(TIMEOUT.toSeconds() - 3L * WorkspaceGit.GRACE_SECONDS));

  private static final int GRACE_SECONDS = 5;

  /** What ends each entry a script prints. */
  private static final char NUL = 0;

  /**
   * What a read found: each place and what it holds ({@code said}), and whether any of it is work a
   * delete would lose ({@code unsaved}) rather than a repository missing alone.
   */
  record Held(String said, boolean unsaved) {}

  private static final Map<String, String> SAID =
      Map.of(
          "refused", "a push origin refused",
          "changes", "uncommitted changes",
          "untracked", "untracked files",
          "stash", "a stash",
          "commits", "commits origin lacks");

  private final ShellExec shell;

  WorkspaceGit(ShellExec shell) {
    this.shell = Objects.requireNonNull(shell, "shell");
  }

  /**
   * What deleting running workspace {@code instance} would lose in {@code repos}, under its
   * workspace folder, after {@code branch} is pushed: nothing, or each place and what it holds; a
   * read that fails throws.
   */
  Optional<String> left(String instance, List<String> repos, String branch)
      throws IOException, TimeoutException, InterruptedException {
    return held(instance, ContainerExec.DEV_WORKSPACE, repos, branch).map(Held::said);
  }

  /**
   * What deleting running workspace {@code instance} would lose in {@code repos}, their paths under
   * folder {@code root}, after {@code branch} is pushed: nothing, or what each place holds; a read
   * that fails throws.
   */
  Optional<Held> held(String instance, String root, List<String> repos, String branch)
      throws IOException, TimeoutException, InterruptedException {
    var command = new ArrayList<>(BOUNDED);
    command.addAll(List.of("bash", "-c", LEFT, "sail-left", root, branch));
    command.addAll(repos);
    ShellExec.Result read;
    try {
      read =
          shell.exec(
              ContainerExec.asDevUser(instance, null, Map.of("LC_ALL", "C"), command),
              null,
              TIMEOUT);
    } catch (IOException | TimeoutException unanswered) {
      throw new IOException("Incus did not answer: " + unanswered.getMessage(), unanswered);
    }
    if (read.exitCode() == 3) {
      throw new Unpushed(unread(read.reason()).getMessage());
    }
    if (!read.ok()) {
      throw unread(read.reason());
    }
    var held = new LinkedHashMap<String, Set<String>>();
    for (var entry : entries(read.stdout())) {
      var at = entry.indexOf(' ');
      var kind = at < 0 ? "" : entry.substring(0, at);
      if (!kind.equals("missing") && !SAID.containsKey(kind)) {
        throw unread("git said what Sail cannot read: " + Strings.oneLine(entry));
      }
      held.computeIfAbsent(entry.substring(at + 1), place -> new LinkedHashSet<>()).add(kind);
    }
    if (held.isEmpty()) {
      return Optional.empty();
    }
    var clauses = new ArrayList<String>();
    held.forEach(
        (place, kinds) ->
            clauses.add(
                kinds.contains("missing")
                    ? place + " is not in the workspace"
                    : place
                        + " holds "
                        + String.join(" and ", kinds.stream().map(SAID::get).toList())));
    return Optional.of(
        new Held(
            String.join("; ", clauses),
            held.values().stream().anyMatch(kinds -> !kinds.contains("missing"))));
  }

  /**
   * The repositories of running workspace {@code instance} under folder {@code root}, by their path
   * below it ({@code .} for {@code root} itself): every one there, a definition's or one made by
   * hand, a repository inside another (a submodule, a worktree, one cloned into a folder of
   * another) as well as the outer, each read on its own ({@link #held}). A look that fails throws.
   */
  List<String> reposIn(String instance, String root)
      throws IOException, TimeoutException, InterruptedException {
    var command = new ArrayList<>(BOUNDED);
    command.addAll(List.of("bash", "-c", REPOS, "sail-repos", root));
    ShellExec.Result read;
    try {
      read = shell.exec(ContainerExec.asRoot(instance, command), null, TIMEOUT);
    } catch (IOException | TimeoutException unanswered) {
      throw new IOException("Incus did not answer: " + unanswered.getMessage(), unanswered);
    }
    if (!read.ok()) {
      throw new IOException("The workspace's repositories could not be listed: " + read.reason());
    }
    return entries(read.stdout()).stream()
        .map(git -> git.substring(0, git.length() - "/.git".length()))
        .map(path -> path.equals(".") ? path : path.substring("./".length()))
        .sorted()
        .toList();
  }

  /** The NUL-ended entries of {@code out}, none empty. */
  private static List<String> entries(String out) {
    return Arrays.stream(out.split(String.valueOf(NUL))).filter(entry -> !entry.isEmpty()).toList();
  }

  /** {@code said}'s last line, the cause in Sail's words, then what came before it, git's. */
  private static IOException unread(String said) {
    var lines = said.strip().lines().toList();
    var before = Strings.oneLine(String.join(" ", lines.subList(0, lines.size() - 1))).strip();
    return new IOException(lines.getLast() + (before.isEmpty() ? "" : ": " + before));
  }
}
