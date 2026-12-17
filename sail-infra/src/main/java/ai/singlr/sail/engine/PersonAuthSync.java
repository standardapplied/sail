/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.IOException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.TimeoutException;
import java.util.regex.Pattern;

/**
 * Privilege-separated POSIX {@code sh} sync scripts and container exec helpers for {@link
 * PersonAuthMount}. Container {@code root} operates exclusively inside root-owned {@value
 * PersonAuthMount#CONTAINER_PATH}; every path check, directory creation, read, and atomic write
 * under {@code /home/dev} runs unprivileged as {@code dev} via {@code runuser -u dev}.
 */
final class PersonAuthSync {

  static final String SEED_TAG = "sail-person-auth-seed";
  static final String CAPTURE_TAG = "sail-person-auth-capture";

  /** Per-file byte cap (512 KiB) enforced on both seed and capture. */
  static final int MAX_FILE_BYTES = 512 * 1024;

  /** Total byte cap (4 MiB) per sync run. */
  static final int MAX_TOTAL_BYTES = 4 * 1024 * 1024;

  /** Maximum number of files synced per run. */
  static final int MAX_FILES = 64;

  private static final Duration SYNC_TIMEOUT = Duration.ofSeconds(15);
  private static final Pattern SAFE_RELATIVE = Pattern.compile("[A-Za-z0-9._][A-Za-z0-9._/-]*");

  private static final String SYNC_LIMITS =
      "MAX_FILE_BYTES="
          + MAX_FILE_BYTES
          + "\nMAX_TOTAL_BYTES="
          + MAX_TOTAL_BYTES
          + "\nMAX_FILES="
          + MAX_FILES
          + "\n";

  /**
   * POSIX {@code sh} script seeding logins from root-owned {@value PersonAuthMount#CONTAINER_PATH}
   * into {@code /home/dev}. Container {@code root} reads only inside {@code $1} and streams bounded
   * bytes to {@code runuser -u dev}, which validates path components, enforces freshness, creates
   * private dirs, writes a {@code 0600} temp file, and atomically renames it.
   */
  static final String SEED_SCRIPT =
      SYNC_LIMITS
          + """
      set -eu
      umask 077
      PATH=/usr/sbin:/usr/bin:/sbin:/bin
      mount_dir=$1
      dev_home=$2
      shift 2

      [ -n "$mount_dir" ] && [ -n "$dev_home" ]
      [ ! -L "$mount_dir" ] && [ -d "$mount_dir" ] || exit 0
      mountpoint -q "$mount_dir" || exit 0
      id -u dev >/dev/null 2>&1 || exit 0

      as_dev() {
        runuser -u dev -- env HOME="$dev_home" "$@"
      }

      DEV_WRITE_FILE='
      set -eu
      umask 077
      PATH=/usr/sbin:/usr/bin:/sbin:/bin
      dev_home=$1
      rel=$2
      src_ts=$3
      max_bytes=$4
      [ ! -L "$dev_home" ] && [ -d "$dev_home" ] || exit 0

      cur=$dev_home
      rest=$rel
      while [ -n "$rest" ]; do
        case $rest in
          */*) part=${rest%%/*}; rest=${rest#*/} ;;
          *) part=$rest; rest="" ;;
        esac
        [ -z "$part" ] && continue
        cur="$cur/$part"
        [ ! -L "$cur" ] || exit 0
      done

      dst="$dev_home/$rel"
      if [ -e "$dst" ] || [ -L "$dst" ]; then
        [ -f "$dst" ] && [ ! -L "$dst" ] || exit 0
        dst_ts=$(LC_ALL=C stat -c "%.9Y" -- "$dst" 2>/dev/null) || exit 0
        s1=${src_ts%%.*}; n1=${src_ts#*.}
        s2=${dst_ts%%.*}; n2=${dst_ts#*.}
        if [ "$s1" -lt "$s2" ] || { [ "$s1" -eq "$s2" ] && [ "1$n1" -le "1$n2" ]; }; then
          exit 0
        fi
      fi

      case $rel in
        */*)
          cur=$dev_home
          rest=${rel%/*}
          while [ -n "$rest" ]; do
            case $rest in
              */*) part=${rest%%/*}; rest=${rest#*/} ;;
              *) part=$rest; rest="" ;;
            esac
            [ -z "$part" ] && continue
            cur="$cur/$part"
            [ ! -L "$cur" ] || exit 0
            mkdir -m 0700 -- "$cur" 2>/dev/null || { [ -d "$cur" ] && [ ! -L "$cur" ]; } || exit 0
          done
          ;;
      esac

      parent=$(dirname -- "$dst")
      tmp=""
      cleanup() { [ -n "$tmp" ] && rm -f -- "$tmp"; }
      trap cleanup EXIT INT TERM
      tmp=$(mktemp "$parent/.sail-auth.XXXXXX")
      chmod 0600 -- "$tmp"
      head -c $((max_bytes + 1)) > "$tmp"
      written=$(wc -c < "$tmp")
      if [ "$written" -gt "$max_bytes" ]; then
        rm -f -- "$tmp"
        tmp=""
        exit 0
      fi
      touch -d "@$src_ts" -- "$tmp" 2>/dev/null || true
      mv -f -- "$tmp" "$dst"
      tmp=""
      '

      DEV_ENSURE_DIR='
      set -eu
      umask 077
      PATH=/usr/sbin:/usr/bin:/sbin:/bin
      dev_home=$1
      rel=$2
      [ ! -L "$dev_home" ] && [ -d "$dev_home" ] || exit 0
      cur=$dev_home
      rest=$rel
      while [ -n "$rest" ]; do
        case $rest in
          */*) part=${rest%%/*}; rest=${rest#*/} ;;
          *) part=$rest; rest="" ;;
        esac
        [ -z "$part" ] && continue
        cur="$cur/$part"
        [ ! -L "$cur" ] || exit 0
        mkdir -m 0700 -- "$cur" 2>/dev/null || { [ -d "$cur" ] && [ ! -L "$cur" ]; } || exit 0
      done
      chmod 0700 -- "$dev_home/$rel" 2>/dev/null || true
      '

      no_symlinks() {
        local cur="$1" rest="$2" part=""
        while [ -n "$rest" ]; do
          case $rest in
            */*) part=${rest%%/*}; rest=${rest#*/} ;;
            *) part=$rest; rest="" ;;
          esac
          [ -z "$part" ] && continue
          cur="$cur/$part"
          [ ! -L "$cur" ] || return 1
        done
        return 0
      }

      file_count=0
      total_bytes=0

      seed_file() {
        local rel="$1" src="$mount_dir/$1" size=0 src_ts=""
        [ "$file_count" -lt "$MAX_FILES" ] || return 0
        [ -f "$src" ] && [ ! -L "$src" ] || return 0
        size=$(LC_ALL=C stat -c '%s' -- "$src" 2>/dev/null) || return 0
        [ "$size" -le "$MAX_FILE_BYTES" ] || return 0
        [ $((total_bytes + size)) -le "$MAX_TOTAL_BYTES" ] || return 0
        src_ts=$(LC_ALL=C stat -c '%.9Y' -- "$src" 2>/dev/null) || return 0
        as_dev sh -c "$DEV_WRITE_FILE" sail-dev-write "$dev_home" "$rel" "$src_ts" "$MAX_FILE_BYTES" \
          < "$src" || return 0
        file_count=$((file_count + 1))
        total_bytes=$((total_bytes + size))
      }

      seed_dir() {
        local rel="$1" depth="$2" sdir="$mount_dir/$1" entry="" name=""
        [ "$depth" -le 16 ] || return 0
        [ -d "$sdir" ] && [ ! -L "$sdir" ] || return 0
        as_dev sh -c "$DEV_ENSURE_DIR" sail-dev-dir "$dev_home" "$rel" || return 0
        for entry in "$sdir"/* "$sdir"/.[!.]* "$sdir"/..?*; do
          [ -e "$entry" ] || [ -L "$entry" ] || continue
          [ ! -L "$entry" ] || continue
          name=${entry##*/}
          case $name in
            .sail-auth.*) continue ;;
          esac
          if [ -d "$entry" ]; then
            seed_dir "$rel/$name" $((depth + 1)) || true
          elif [ -f "$entry" ]; then
            seed_file "$rel/$name" || true
          fi
        done
      }

      for rel in "$@"; do
        src="$mount_dir/$rel"
        [ -e "$src" ] || continue
        no_symlinks "$mount_dir" "$rel" || continue
        if [ -f "$src" ]; then
          seed_file "$rel" || true
        elif [ -d "$src" ]; then
          seed_dir "$rel" 0 || true
        fi
      done
      """;

  /**
   * POSIX {@code sh} script capturing logins from {@code /home/dev} into root-owned {@value
   * PersonAuthMount#CONTAINER_PATH}. All listing and reading under {@code /home/dev} runs
   * unprivileged as {@code dev}; container {@code root} validates every reported path against the
   * allowed harness login prefixes, enforces byte/count caps, writes atomically inside {@value
   * PersonAuthMount#CONTAINER_PATH}, and preserves the mount root's UID:GID ownership.
   */
  static final String CAPTURE_SCRIPT =
      SYNC_LIMITS
          + """
      set -eu
      umask 077
      PATH=/usr/sbin:/usr/bin:/sbin:/bin
      mount_dir=$1
      dev_home=$2
      shift 2

      [ -n "$mount_dir" ] && [ -n "$dev_home" ]
      [ ! -L "$mount_dir" ] && [ -d "$mount_dir" ] || exit 0
      mountpoint -q "$mount_dir" || exit 0
      id -u dev >/dev/null 2>&1 || exit 0

      is_root=0
      if [ "$(id -u)" -eq 0 ]; then
        is_root=1
      fi
      mount_owner=$(LC_ALL=C stat -c '%u:%g' -- "$mount_dir" 2>/dev/null || echo '0:0')

      fix_mount_owner() {
        if [ "$is_root" = 1 ]; then
          chown -h "$mount_owner" -- "$1"
        fi
      }

      as_dev() {
        runuser -u dev -- env HOME="$dev_home" "$@"
      }

      find "$mount_dir" -maxdepth 18 -type f -name '.sail-auth.*' -mmin +5 -delete 2>/dev/null || true

      active_tmp=""
      manifest_file=""
      trap '[ -n "$active_tmp" ] && rm -f -- "$active_tmp"; [ -n "$manifest_file" ] && rm -f -- "$manifest_file"' EXIT INT TERM

      DEV_LIST='
      set -eu
      PATH=/usr/sbin:/usr/bin:/sbin:/bin
      dev_home=$1
      max_files=$2
      shift 2
      [ ! -L "$dev_home" ] && [ -d "$dev_home" ] || exit 0

      count=0
      nl=$(printf "\\n_")
      nl=${nl%_}
      cr=$(printf "\\r")

      no_symlinks() {
        local cur="$1" rest="$2" part=""
        while [ -n "$rest" ]; do
          case $rest in
            */*) part=${rest%%/*}; rest=${rest#*/} ;;
            *) part=$rest; rest="" ;;
          esac
          [ -z "$part" ] && continue
          cur="$cur/$part"
          [ ! -L "$cur" ] || return 1
        done
        return 0
      }

      emit_file() {
        local rel="$1" p="$dev_home/$1" ts=""
        [ "$count" -lt "$max_files" ] || return 0
        case $rel in
          *"$nl"*|*"$cr"*|..|../*|*/../*|*/..) return 0 ;;
        esac
        [ -f "$p" ] && [ ! -L "$p" ] || return 0
        ts=$(LC_ALL=C stat -c "%.9Y" -- "$p" 2>/dev/null) || return 0
        printf "%s %s\\n" "$ts" "$rel"
        count=$((count + 1))
      }

      walk() {
        local rel="$1" depth="$2" d="$dev_home/$1" entry="" name=""
        [ "$depth" -le 16 ] || return 0
        [ "$count" -lt "$max_files" ] || return 0
        [ -d "$d" ] && [ ! -L "$d" ] || return 0
        for entry in "$d"/* "$d"/.[!.]* "$d"/..?*; do
          [ -e "$entry" ] || [ -L "$entry" ] || continue
          [ ! -L "$entry" ] || continue
          name=${entry##*/}
          case $name in
            .sail-auth.*|*"$nl"*|*"$cr"*|..|.) continue ;;
          esac
          if [ -d "$entry" ]; then
            walk "$rel/$name" $((depth + 1)) || true
          elif [ -f "$entry" ]; then
            emit_file "$rel/$name" || true
          fi
        done
      }

      for rel in "$@"; do
        [ "$count" -lt "$max_files" ] || break
        p="$dev_home/$rel"
        [ -e "$p" ] || continue
        no_symlinks "$dev_home" "$rel" || continue
        if [ -f "$p" ]; then
          emit_file "$rel" || true
        elif [ -d "$p" ]; then
          walk "$rel" 0 || true
        fi
      done
      '

      DEV_READ_FILE='
      set -eu
      PATH=/usr/sbin:/usr/bin:/sbin:/bin
      dev_home=$1
      rel=$2
      max_bytes=$3
      [ ! -L "$dev_home" ] && [ -d "$dev_home" ] || exit 1
      cur=$dev_home
      rest=$rel
      while [ -n "$rest" ]; do
        case $rest in
          */*) part=${rest%%/*}; rest=${rest#*/} ;;
          *) part=$rest; rest="" ;;
        esac
        [ -z "$part" ] && continue
        cur="$cur/$part"
        [ ! -L "$cur" ] || exit 1
      done
      p="$dev_home/$rel"
      [ -f "$p" ] && [ ! -L "$p" ] || exit 1
      exec head -c $((max_bytes + 1)) -- "$p"
      '

      no_symlinks() {
        local cur="$1" rest="$2" part=""
        while [ -n "$rest" ]; do
          case $rest in
            */*) part=${rest%%/*}; rest=${rest#*/} ;;
            *) part=$rest; rest="" ;;
          esac
          [ -z "$part" ] && continue
          cur="$cur/$part"
          [ ! -L "$cur" ] || return 1
        done
        return 0
      }

      ensure_mount_parents() {
        local cur="$mount_dir" rel="$1" rest="" part=""
        case $rel in
          */*) rest=${rel%/*} ;;
          *) return 0 ;;
        esac
        while [ -n "$rest" ]; do
          case $rest in
            */*) part=${rest%%/*}; rest=${rest#*/} ;;
            *) part=$rest; rest="" ;;
          esac
          [ -z "$part" ] && continue
          cur="$cur/$part"
          [ ! -L "$cur" ] || return 1
          if [ ! -e "$cur" ]; then
            mkdir -m 0700 -- "$cur" 2>/dev/null || { [ -d "$cur" ] && [ ! -L "$cur" ]; } || return 1
            fix_mount_owner "$cur"
          elif [ ! -d "$cur" ]; then
            return 1
          fi
        done
        return 0
      }

      allowed_rel() {
        local frel="$1" root_rel=""
        shift
        case $frel in
          ""|/*|..|../*|*/../*|*/..) return 1 ;;
        esac
        for root_rel in "$@"; do
          if [ "$frel" = "$root_rel" ]; then
            return 0
          fi
          case $frel in
            "$root_rel"/*) return 0 ;;
          esac
        done
        return 1
      }

      ts_gt() {
        local s1="${1%%.*}" n1="${1#*.}" s2="${2%%.*}" n2="${2#*.}"
        if [ "$s1" -ne "$s2" ]; then
          [ "$s1" -gt "$s2" ]
          return $?
        fi
        [ "1$n1" -gt "1$n2" ]
      }

      manifest_file=$(mktemp "$mount_dir/.sail-auth.XXXXXX")
      chmod 0600 -- "$manifest_file"
      if ! as_dev sh -c "$DEV_LIST" sail-dev-list "$dev_home" "$MAX_FILES" "$@" > "$manifest_file"; then
        exit 0
      fi
      [ -s "$manifest_file" ] || exit 0

      file_count=0
      total_bytes=0

      capture_one() {
        local src_ts="$1" frel="$2" dst="" dst_ts="" parent="" tmp="" written=0
        [ "$file_count" -lt "$MAX_FILES" ] || return 0
        case $src_ts in
          ""|*[!0-9.]*) return 0 ;;
          [0-9]*.[0-9]*) ;;
          *) return 0 ;;
        esac
        no_symlinks "$mount_dir" "$frel" || return 0
        dst="$mount_dir/$frel"
        if [ -e "$dst" ] || [ -L "$dst" ]; then
          [ -f "$dst" ] && [ ! -L "$dst" ] || return 0
          dst_ts=$(LC_ALL=C stat -c '%.9Y' -- "$dst" 2>/dev/null) || return 0
          if ts_gt "$dst_ts" "$src_ts"; then
            return 0
          fi
        fi
        ensure_mount_parents "$frel" || return 0
        parent=$(dirname -- "$dst")
        tmp=$(mktemp "$parent/.sail-auth.XXXXXX") || return 0
        active_tmp=$tmp
        chmod 0600 -- "$tmp"
        if ! as_dev sh -c "$DEV_READ_FILE" sail-dev-read "$dev_home" "$frel" "$MAX_FILE_BYTES" < /dev/null > "$tmp"; then
          rm -f -- "$tmp"
          active_tmp=""
          return 0
        fi
        written=$(wc -c < "$tmp")
        if [ "$written" -gt "$MAX_FILE_BYTES" ] || [ $((total_bytes + written)) -gt "$MAX_TOTAL_BYTES" ]; then
          rm -f -- "$tmp"
          active_tmp=""
          return 0
        fi
        if [ -f "$dst" ] && [ ! -L "$dst" ] && cmp -s -- "$tmp" "$dst"; then
          rm -f -- "$tmp"
          active_tmp=""
          file_count=$((file_count + 1))
          total_bytes=$((total_bytes + written))
          return 0
        fi
        touch -d "@$src_ts" -- "$tmp" 2>/dev/null || true
        fix_mount_owner "$tmp"
        mv -f -- "$tmp" "$dst"
        active_tmp=""
        file_count=$((file_count + 1))
        total_bytes=$((total_bytes + written))
      }

      while IFS=' ' read -r src_ts frel; do
        [ -n "$src_ts" ] && [ -n "$frel" ] || continue
        allowed_rel "$frel" "$@" || continue
        capture_one "$src_ts" "$frel" || true
      done < "$manifest_file"
      """;

  private PersonAuthSync() {}

  static void seed(ShellExec shell, String container)
      throws IOException, InterruptedException, TimeoutException {
    var paths = validatedPaths();
    if (paths.isEmpty()) {
      return;
    }
    var ran =
        shell.exec(
            ContainerExec.asRoot(container, syncCommand(SEED_SCRIPT, SEED_TAG, paths)),
            null,
            SYNC_TIMEOUT);
    if (!ran.ok()) {
      throw new IOException(
          "Could not seed person auth into " + container + ": " + ran.reason().strip());
    }
  }

  static boolean capture(ShellExec shell, String container) {
    var paths = validatedPaths();
    if (paths.isEmpty()) {
      return true;
    }
    try {
      var ran =
          shell.exec(
              ContainerExec.asRoot(container, syncCommand(CAPTURE_SCRIPT, CAPTURE_TAG, paths)),
              null,
              SYNC_TIMEOUT);
      return ran.ok();
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return false;
    } catch (IOException | TimeoutException unavailable) {
      return false;
    }
  }

  private static List<String> validatedPaths() {
    var paths = PersonAuthStore.persistedPaths();
    for (var path : paths) {
      if (path == null
          || path.startsWith("/")
          || path.endsWith("/")
          || path.contains("..")
          || !SAFE_RELATIVE.matcher(path).matches()) {
        throw new IllegalStateException("Unsafe harness stored login path: " + path);
      }
    }
    return paths;
  }

  private static List<String> syncCommand(String script, String tag, List<String> paths) {
    var command = new ArrayList<String>(6 + paths.size());
    command.add("sh");
    command.add("-c");
    command.add(script);
    command.add(tag);
    command.add(PersonAuthMount.CONTAINER_PATH);
    command.add(ContainerExec.DEV_HOME);
    command.addAll(paths);
    return command;
  }
}
