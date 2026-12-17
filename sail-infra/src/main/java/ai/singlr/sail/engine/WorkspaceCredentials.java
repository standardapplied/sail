/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.Harnesses;
import java.io.IOException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Collection;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeoutException;

/** A template holds no one's credentials (T1); a workspace holds its owner's alone (T2, T3). */
final class WorkspaceCredentials {

  private static final String DEV = ContainerExec.DEV_HOME + "/";
  static final String STORE = ContainerExec.DEV_GIT_CREDENTIALS;
  static final String GH_HOSTS = ContainerExec.DEV_HOME + "/.config/gh/hosts.yml";
  static final String KEYS = ContainerExec.DEV_HOME + "/.ssh/authorized_keys";

  /**
   * Every file a give writes, and every leftover of one cut short: the strip takes exactly these,
   * so the two cannot drift.
   */
  static final List<String> FILES =
      List.of(
          STORE,
          ContainerExec.DEV_GIT_CREDENTIALS_NEW,
          GH_HOSTS,
          DEV + ContainerExec.GH_TOKEN_FILE);

  /**
   * Where agent sessions' logins are handed over ({@link SessionLogin#DIR}): no session lives
   * across a give, so every give and every strip removes the directory whole.
   */
  static final String SESSIONS = SessionLogin.DIR;

  /**
   * Every file or folder a harness keeps a person's login in, or a part of one, signed in by hand
   * in a session ({@link Harness#storedLogins}): a workspace keeps them across its own person's
   * starts and loses them when it leaves that person, by a strip, which every re-own, disown and
   * template build runs.
   */
  static final List<String> HARNESS_LOGINS =
      Harnesses.all().stream()
          .flatMap(harness -> harness.storedLogins().stream())
          .map(path -> DEV + path)
          .distinct()
          .toList();

  /**
   * Every give runs it whole, so nothing of a previous owner survives a re-own or a restart, and so
   * does a disown, and a template's build that failed or was cut short, before its dev user was
   * even made (which then holds no git identity of anyone's to remove). Each removal is idempotent
   * and checked by what is left, never by what a failed command said.
   */
  static final String STRIP =
      """
      set -eu
      PATH=/usr/sbin:/usr/bin:/sbin:/bin
      as_dev() { runuser -u dev -- env HOME=/home/dev "$@"; }
      rm -f %1$s
      rm -rf %3$s
      if [ "$#" -ne 2 ]; then
        if mountpoint -q %5$s 2>/dev/null; then echo "%5$s is still mounted" >&2; exit 1; fi
        rm -rf %4$s %5$s
      fi
      dev=$(id -u dev 2>/dev/null) || dev=""
      if [ -n "$dev" ]; then
        for key in user.name user.email; do
          as_dev git config --global --unset-all "$key" || [ "$?" -eq 5 ]
        done
      fi
      if [ -e %2$s ]; then : > %2$s; fi
      for file in %1$s %3$s; do
        if [ -e "$file" ] || [ -L "$file" ]; then echo "$file is still there" >&2; exit 1; fi
      done
      if [ "$#" -ne 2 ]; then
        for file in %4$s %5$s; do
          if [ -e "$file" ] || [ -L "$file" ]; then echo "$file is still there" >&2; exit 1; fi
        done
      fi
      if [ -n "$dev" ]; then
        for key in user.name user.email; do
          if as_dev git config --global --get "$key" >/dev/null; then
            echo "the git $key is still set" >&2; exit 1
          fi
        done
      fi
      if [ -s %2$s ]; then echo "%2$s still has a key" >&2; exit 1; fi
      if [ "$#" -eq 2 ]; then
        install -d -m 0700 -o dev -g dev /home/dev/.ssh
        as_dev git config --global user.name "$1"
        as_dev git config --global user.email "$2"
      fi
      """
          .formatted(
              String.join(" ", FILES),
              KEYS,
              SESSIONS,
              String.join(" ", HARNESS_LOGINS),
              PersonAuthMount.CONTAINER_PATH);

  /**
   * Searches by content, not by a list of paths, because a token can hide where no list names it;
   * exits 2, never 0, when a search cannot tell. The tokens arrive on stdin so no argv holds one.
   * It searches the template's own file system and nothing mounted in it, at any depth, since a
   * mount is not in the snapshot and may hold what the template's root cannot read (the host's
   * directory every container is given, with the API's marker of its open door): a directory with a
   * mount below it is opened and searched child by child, each mount among them left out. The
   * kernel's own table says what is a mount, never the device, which a directory of the host's on
   * the pool's own file system shares with the template. The template runs while it is searched, so
   * a file its boot removes can be listed and then gone when grep opens it: that one error alone is
   * no failure, since a file gone holds nothing. grep's errors are kept apart in a {@code 0600}
   * file of their own on {@code /dev/shm}, which the search never walks ({@code /dev} is a mount),
   * and read in the C locale.
   */
  static final String HELD =
      """
      set -u
      PATH=/usr/sbin:/usr/bin:/sbin:/bin
      held=""
      add() { held="${held:+$held, }$1"; }
      as_dev() { runuser -u dev -- env HOME=/home/dev "$@"; }
      tokens=$(cat) || exit 2
      if [ -n "$tokens" ]; then
        if printf '%s\n' "$tokens" | grep -q -x ''; then echo "an empty token matches every file" >&2; exit 2; fi
        mounts=$(findmnt -n -l -o TARGET) || {
          echo "the search for the build's tokens did not run: findmnt could not list the mounts" >&2
          exit 2
        }
        roots=()
        own() {
          local d
          [ -r "$1/" ] && [ -x "$1/" ] || {
            echo "the search for the build's tokens did not run: it could not list $1/" >&2
            exit 2
          }
          for d in "$1"/* "$1"/.[!.]* "$1"/..?*; do
            if [ ! -e "$d" ] || [ -L "$d" ] || mountpoint -q "$d"; then continue; fi
            case $'\\n'$mounts in
              *$'\\n'"$d/"*) own "$d" ;;
              *) roots+=("$d") ;;
            esac
          done
        }
        own ""
        errors=$(mktemp -p /dev/shm sail-held.XXXXXX) || {
          echo "the search for the build's tokens did not run: it could not make a file on /dev/shm for its errors" >&2
          exit 2
        }
        trap 'rm -f "$errors"' EXIT
        found=$(printf '%s\n' "$tokens" | LC_ALL=C grep -r -l -F --devices=skip -f - -- "${roots[@]}" 2> "$errors")
        searched=$?
        if [ "$searched" = 2 ] && [ -s "$errors" ] \
          && ! grep -q -v ': No such file or directory$' "$errors"; then
          if [ -n "$found" ]; then searched=0; else searched=1; fi
        fi
        case $searched in
          0) count=$(printf '%s\n' "$found" | wc -l)
             shown=$(printf '%s\n' "$found" | head -n 3 | paste -s -d ' ' -)
             [ "$count" -le 3 ] || shown="$shown and $((count - 3)) more"
             add "a token this build was given in $shown" ;;
          1) ;;
          *) said=$(head -n 3 "$errors" | paste -s -d ' ' -)
             echo "the search for the build's tokens failed: ${said:-grep said nothing}" >&2; exit 2 ;;
        esac
      fi
      for key in user.name user.email; do
        for scope in system global; do
          if [ "$scope" = system ]; then git config --system --get "$key" >/dev/null
          else as_dev git config --global --get "$key" >/dev/null; fi
          case $? in
            0) add "a $scope git $key" ;;
            1) ;;
            *) echo "git could not read the $scope $key" >&2; exit 2 ;;
          esac
        done
      done
      for keys in /root/.ssh/authorized_keys /home/*/.ssh/authorized_keys; do
        [ -e "$keys" ] || continue
        grep -q '[^[:space:]]' "$keys"
        case $? in
          0) add "a key in $keys" ;;
          1) ;;
          *) echo "could not read $keys" >&2; exit 2 ;;
        esac
      done
      if [ -e /home/dev/.config/gh/hosts.yml ]; then add "a gh login"; fi
      if [ -n "$held" ]; then echo "$held"; exit 1; fi
      """;

  private static final Duration HELD_TIMEOUT = Duration.ofMinutes(10);

  /** How long a template's boot may take to settle before it is stripped and searched. */
  static final int SETTLE_SECONDS = 120;

  /**
   * Waits for the template's boot to finish, {@code running} or {@code degraded} (a unit that
   * failed changes nothing it holds): its boot cleans {@code /tmp} and makes directories there, so
   * a search during it walks a tree that changes under it. Just after its start systemd's bus is
   * not up and systemctl answers nothing, and before systemd has made {@code /run/systemd/system}
   * it answers {@code offline}: both are asked again until the bound, as is every state a wait can
   * turn into running. Only {@code maintenance} and {@code stopping}, which no wait mends, end it
   * at once, and so does {@code offline} from a PID 1 that is not systemd, which has no boot to
   * wait for. Says systemd's state when it does not settle in time.
   */
  static final String SETTLED =
      """
      PATH=/usr/sbin:/usr/bin:/sbin:/bin
      command -v systemctl > /dev/null || { echo "it has no systemctl"; exit 1; }
      end=$(( $(date +%%s) + %d ))
      while left=$(( end - $(date +%%s) )); [ "$left" -gt 0 ]; do
        state=$(timeout "$left" systemctl is-system-running --wait 2>/dev/null)
        case $state in
          running|degraded) exit 0 ;;
          maintenance|stopping) echo "systemd says it is $state"; exit 1 ;;
          offline)
            pid1=$(cat /proc/1/comm 2>/dev/null)
            if [ "$pid1" != systemd ]; then
              echo "its PID 1 is ${pid1:-unreadable}, not systemd, so it has no boot to wait for"
              exit 1
            fi ;;
        esac
        sleep 0.5
      done
      state=$(systemctl is-system-running 2>/dev/null)
      if [ -n "$state" ]; then echo "systemd says it is $state after %d s"
      else echo "systemd did not answer within %d s"; fi
      exit 1
      """
          .formatted(SETTLE_SECONDS, SETTLE_SECONDS, SETTLE_SECONDS);

  private WorkspaceCredentials() {}

  /**
   * Makes {@code template} hold no one's credentials and proves it holds none of {@code tokens},
   * once its boot has settled, so what is searched is what is snapshotted.
   */
  static void clean(ShellExec shell, String template, Collection<String> tokens)
      throws IOException, InterruptedException, TimeoutException {
    var settled =
        shell.exec(
            ContainerExec.asRoot(template, List.of("bash", "-c", SETTLED, "sail-settled")),
            null,
            Duration.ofSeconds(SETTLE_SECONDS + 30));
    if (!settled.ok()) {
      throw new Unsettled(
          template
              + " was not searched for its builder's tokens, since its boot did not settle: "
              + (settled.stdout().isBlank() ? settled.reason() : settled.stdout().strip())
              + ".");
    }
    strip(shell, template);
    requireNone(shell, template, tokens);
  }

  /**
   * A template whose boot did not settle, so it was neither stripped nor searched: waiting for it
   * again cannot prove it holds nothing, and it is marked unproven.
   */
  static final class Unsettled extends IOException {
    Unsettled(String message) {
      super(message);
    }
  }

  static void strip(ShellExec shell, String instance)
      throws IOException, InterruptedException, TimeoutException {
    try (var held = PersonAuthMount.hold(shell, SailPaths.locksDir(), instance)) {
      PersonAuthMount.detach(shell, instance);
      CompanySocketMount.detach(shell, SailPaths.locksDir(), instance);
      run(
          shell,
          instance,
          List.of(),
          "Could not remove its builder's credentials from " + instance);
    }
  }

  static void requireNone(ShellExec shell, String template, Collection<String> tokens)
      throws IOException, InterruptedException, TimeoutException {
    var held =
        shell.execWithInput(
            ContainerExec.asRoot(template, List.of("bash", "-c", HELD, "sail-held")),
            tokens.stream()
                .filter(token -> !token.isBlank())
                .map(token -> token + "\n")
                .reduce("", String::concat),
            HELD_TIMEOUT);
    if (held.exitCode() == 1) {
      var project =
          template.substring(0, template.length() - BoxInstances.TEMPLATE_SUFFIX.length());
      throw Remedied.io(
          template + " was not snapshotted: it still holds " + held.stdout().strip() + ".",
          Remedy.of(
              "Remove what wrote it, a step of "
                  + project
                  + "'s definition or a change made by hand in "
                  + template
                  + ", then build again: ",
              Remedy.sail("project template build", project),
              "."));
    }
    if (!held.ok()) {
      throw new IOException(
          template
              + " was not snapshotted, since Sail could not tell what it holds: "
              + held.reason().strip());
    }
  }

  /** gh is logged in separately ({@link #logForgeIn}): its login needs the network up. */
  static void give(ShellExec shell, String instance, ProjectDefinition config, WorkspaceOwner owner)
      throws IOException, InterruptedException, TimeoutException {
    run(
        shell,
        instance,
        List.of(owner.name(), owner.emailIn(config.name())),
        "Could not give " + instance + " to " + owner.handle());
    ContainerFilePush.push(
        shell,
        instance,
        KEYS,
        owner.keys().stream().map(key -> key + "\n").reduce("", String::concat),
        List.of("--uid", ContainerExec.DEV_UID, "--gid", ContainerExec.DEV_GID, "--mode", "0600"));
    var store =
        GitCredentials.buildCredentialStore(owner.tokensFor(config.repos()), config.repos());
    if (!store.isEmpty()) {
      ContainerFilePush.pushAsDev(shell, instance, STORE, store, "0600");
      asDev(shell, instance, "git", "config", "--global", "credential.helper", "store");
    }
    PersonAuthMount.give(shell, instance, owner.id());
  }

  /** A container just started has no resolver yet, and gh's login asks its forge. */
  static final String RESOLVES =
      """
      for host in "$@"; do
        for _ in $(seq 1 300); do getent hosts "$host" >/dev/null && break; sleep 0.1; done
      done
      """;

  static void logForgeIn(
      ShellExec shell, String instance, ProjectDefinition config, WorkspaceOwner owner)
      throws IOException, InterruptedException, TimeoutException {
    logForgeIn(shell, instance, config.repos(), owner.tokensFor(config.repos()));
  }

  private static void logForgeIn(
      ShellExec shell,
      String instance,
      List<ProjectDefinition.Repo> repos,
      Map<String, String> tokens)
      throws IOException, InterruptedException, TimeoutException {
    var hosts = forgeHosts(repos, tokens);
    if (hosts.isEmpty()) {
      return;
    }
    var resolve = new ArrayList<>(List.of("bash", "-c", RESOLVES, "sail-resolve"));
    resolve.addAll(hosts);
    shell.exec(ContainerExec.asRoot(instance, resolve));
    ForgeCliLogin.loginGitHub(shell, instance, ProjectDefinition.USER, tokens, repos);
  }

  /** The hosts gh's login file names: its top-level keys. None when there is no file. */
  private static final String GH_LOGGED_IN =
      "[ -f \"$1\" ] || exit 0; sed -n 's/^\\([^ #][^:]*\\):.*$/\\1/p' \"$1\"";

  /**
   * gh, already logged in to some hosts, left logged in to exactly {@code keep} in place: each
   * other host it names logged out by its own name, and each kept host logged in again only when
   * its token is not the one gh holds, which gh replaces in that host's entry alone. No host that
   * keeps its token is ever without its login, so a live run's {@code gh} never fails for this.
   */
  private static void relogForge(
      ShellExec shell,
      String instance,
      List<ProjectDefinition.Repo> repos,
      Map<String, String> tokens,
      List<String> keep)
      throws IOException, InterruptedException, TimeoutException {
    var named =
        shell.exec(
            ContainerExec.asDevUser(instance, List.of("sh", "-c", GH_LOGGED_IN, "sh", GH_HOSTS)));
    if (!named.ok()) {
      throw new IOException(
          "Could not read gh's logins in " + instance + ": " + named.reason().strip());
    }
    for (var host : named.stdout().lines().map(String::strip).toList()) {
      if (!host.isEmpty() && !keep.contains(host)) {
        asDev(shell, instance, "gh", "auth", "logout", "--hostname", host);
      }
    }
    var changed = new LinkedHashMap<String, String>();
    for (var host : keep) {
      var held =
          shell.exec(
              ContainerExec.asDevUser(
                  instance, List.of("gh", "auth", "token", "--hostname", host)));
      if (!held.ok() || !held.stdout().strip().equals(tokens.get(host))) {
        changed.put(host, tokens.get(host));
      }
    }
    if (!changed.isEmpty()) {
      logForgeIn(shell, instance, repos, changed);
    }
  }

  /** The GitHub hosts of {@code repos} that {@code tokens} holds a token for: gh's logins. */
  private static List<String> forgeHosts(
      List<ProjectDefinition.Repo> repos, Map<String, String> tokens) {
    return GitCredentials.githubHosts(repos).stream().filter(tokens::containsKey).toList();
  }

  /**
   * A token change for the owner a workspace already has ({@link #renew(ShellExec, String, List,
   * Map)}).
   */
  static String renew(
      ShellExec shell, String instance, ProjectDefinition config, WorkspaceOwner owner)
      throws IOException, InterruptedException, TimeoutException {
    return renew(shell, instance, config.repos(), owner.tokensFor(config.repos()));
  }

  /**
   * Gives {@code instance} exactly {@code tokens} for {@code repos}: the store replaced whole by a
   * rename, never stripped first, so a live run's fetch or push never finds the container without
   * one, or removed when there is nothing to write; and gh left logged in to exactly the GitHub
   * hosts with a token, each host kept never logged out on the way. The one step a workspace's
   * token change and a project container's apply both take, so a token removed or no longer needed
   * leaves either. Answers what it removed with nothing written in its place, which may have been
   * made by hand and is said, or null.
   */
  static String renew(
      ShellExec shell,
      String instance,
      List<ProjectDefinition.Repo> repos,
      Map<String, String> tokens)
      throws IOException, InterruptedException, TimeoutException {
    var removed = new ArrayList<String>();
    var store = GitCredentials.buildCredentialStore(tokens, repos);
    if (store.isEmpty()) {
      if (remove(shell, instance, STORE)) {
        removed.add("git credentials");
      }
    } else {
      writeStore(shell, instance, store);
    }
    var keep = forgeHosts(repos, tokens);
    if (keep.isEmpty()) {
      if (remove(shell, instance, GH_HOSTS)) {
        removed.add("gh login");
      }
    } else {
      relogForge(shell, instance, repos, tokens, keep);
    }
    return removed.isEmpty()
        ? null
        : instance
            + "'s "
            + String.join(" and ", removed)
            + " removed: no token is stored for its repos' hosts, and Sail keeps only the tokens its"
            + " git login stores.";
  }

  /** Exits 3 when there is no {@code $1}, so the step knows whether it removed one. */
  private static final String REMOVE = "[ -e \"$1\" ] || exit 3; rm -f \"$1\"";

  private static boolean remove(ShellExec shell, String instance, String file)
      throws IOException, InterruptedException, TimeoutException {
    var ran =
        shell.exec(ContainerExec.asDevUser(instance, List.of("sh", "-c", REMOVE, "sh", file)));
    if (ran.exitCode() == 3) {
      return false;
    }
    if (!ran.ok()) {
      throw new IOException(
          "Could not remove " + file + " in " + instance + ": " + ran.reason().strip());
    }
    return true;
  }

  /** The store written beside the old one and renamed over it, with git told to read it. */
  private static void writeStore(ShellExec shell, String instance, String store)
      throws IOException, InterruptedException, TimeoutException {
    ContainerFilePush.pushAsDev(
        shell, instance, ContainerExec.DEV_GIT_CREDENTIALS_NEW, store, "0600");
    asDev(shell, instance, "mv", "-f", ContainerExec.DEV_GIT_CREDENTIALS_NEW, STORE);
    asDev(shell, instance, "git", "config", "--global", "credential.helper", "store");
  }

  private static void asDev(ShellExec shell, String instance, String... command)
      throws IOException, InterruptedException, TimeoutException {
    var ran = shell.exec(ContainerExec.asDevUser(instance, List.of(command)));
    if (!ran.ok()) {
      throw new IOException(
          String.join(" ", command) + " failed in " + instance + ": " + ran.reason().strip());
    }
  }

  private static void run(ShellExec shell, String instance, List<String> args, String failure)
      throws IOException, InterruptedException, TimeoutException {
    var argv = new ArrayList<>(List.of("bash", "-c", STRIP, "sail-strip"));
    argv.addAll(args);
    var stripped = shell.exec(ContainerExec.asRoot(instance, argv));
    if (!stripped.ok()) {
      throw new IOException(failure + ": " + stripped.reason().strip());
    }
  }
}
