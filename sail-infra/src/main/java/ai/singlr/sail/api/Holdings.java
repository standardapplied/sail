/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * What deleting a thread's computer would lose, as Sail can see it (V8 rule 16): each repository
 * under its dev user's home that holds work no remote has, with that work named ({@link
 * WorkspaceGit}), or why it could not be looked at ({@code unread}). Files outside a repository and
 * ignored files are not seen. Its owner confirms a delete by {@link #confirm}, which a look made
 * again answers alike only while the computer stayed stopped and held the same.
 */
public record Holdings(List<Repository> repositories, Optional<String> unread) {

  public Holdings {
    repositories = List.copyOf(repositories);
    Objects.requireNonNull(unread, "unread");
  }

  /**
   * One repository by its path under the home ({@code .} the home itself), a worktree or a
   * submodule as its own: missing when its Environment names it and it is not there, else its
   * uncommitted changes and untracked files by the paths git's status gives, its stashes, and the
   * commits no remote has, each as its short id and subject; and {@code digest}, a hash of what it
   * holds (the content of its changes and untracked files, its stashes' commits and its refs; empty
   * when it is missing), which only {@link #confirm} reads.
   */
  public record Repository(
      String path,
      boolean missing,
      Listed uncommitted,
      Listed untracked,
      Listed stashes,
      Listed unpushed,
      String digest) {}

  /**
   * The first of what there is, by name ({@code shown}), and how many there are ({@code count}).
   */
  public record Listed(List<String> shown, long count) {
    public Listed {
      shown = List.copyOf(shown);
    }
  }

  /** A look that could not be made, for {@code why}: what it holds is not known. */
  public static Holdings unreadFor(String why) {
    var said = Strings.oneLine(Objects.requireNonNullElse(why, "")).strip();
    return new Holdings(
        List.of(), Optional.of(said.endsWith(".") ? said.substring(0, said.length() - 1) : said));
  }

  /** Whether the look found nothing a delete would lose. */
  boolean nothing() {
    return repositories.isEmpty() && unread.isEmpty();
  }

  /**
   * What it holds in a sentence's clauses, each repository's own: "workspace/app holds 2
   * uncommitted changes and 1 unpushed commit", "workspace/docs is not in it"; or why it could not
   * be seen: "Sail could not look at what it holds (Incus did not answer)".
   */
  String said() {
    if (unread.isPresent()) {
      return "Sail could not look at what it holds (" + unread.get() + ")";
    }
    return String.join(
        "; ",
        repositories.stream()
            .map(
                repository ->
                    repository.missing()
                        ? repository.path() + " is not in it"
                        : repository.path() + " holds " + held(repository))
            .toList());
  }

  /**
   * The word a delete is confirmed by: the look's whole answer, its content's digests among it, and
   * when the computer entered its state ({@code since}), so a start between the look and the
   * delete, which may have changed what it holds, asks for a look again. A look that could not be
   * made is confirmed as that, whatever its words.
   */
  String confirm(Instant since) {
    var text = new StringBuilder().append(since.toEpochMilli()).append('\0');
    if (unread.isPresent()) {
      text.append("unread\0");
    }
    for (var repository : repositories) {
      text.append(repository.path()).append('\0').append(repository.missing()).append('\0');
      text.append(repository.digest()).append('\0');
      for (var listed :
          List.of(
              repository.uncommitted(),
              repository.untracked(),
              repository.stashes(),
              repository.unpushed())) {
        text.append(listed.count()).append('\0');
        listed.shown().forEach(item -> text.append(item).append('\0'));
      }
    }
    return Secrets.hash(text.toString());
  }

  private static String held(Repository repository) {
    var parts = new ArrayList<String>();
    counted(parts, repository.uncommitted().count(), "uncommitted change", "uncommitted changes");
    counted(parts, repository.untracked().count(), "untracked file", "untracked files");
    counted(parts, repository.stashes().count(), "stash", "stashes");
    counted(parts, repository.unpushed().count(), "unpushed commit", "unpushed commits");
    if (parts.isEmpty()) {
      return "work no remote has";
    }
    return parts.size() == 1
        ? parts.getFirst()
        : String.join(", ", parts.subList(0, parts.size() - 1)) + " and " + parts.getLast();
  }

  private static void counted(List<String> parts, long count, String one, String many) {
    if (count > 0) {
      parts.add(count + " " + (count == 1 ? one : many));
    }
  }
}
