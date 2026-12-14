/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.util.regex.Pattern;

/**
 * Validates project names, snapshot labels, service names, and other user-provided identifiers to
 * prevent path traversal and shell injection. Shared across all commands and config parsers.
 */
public final class NameValidator {

  private static final int MAX_LENGTH = 63;
  private static final String RESERVED_HANDLE = "sail";
  public static final int MAX_SPEC_ID_LENGTH = 80;
  public static final int MAX_SESSION_NAME_LENGTH = 80;
  private static final Pattern SESSION_NAME = Pattern.compile("^[A-Za-z0-9][A-Za-z0-9._-]*$");
  private static final Pattern PROJECT_NAME = Pattern.compile("^[a-z0-9][a-z0-9-]*$");
  private static final Pattern SPEC_ID = Pattern.compile("^[a-z0-9][a-z0-9-]*$");
  private static final Pattern SNAPSHOT_LABEL = Pattern.compile("^[a-zA-Z0-9][a-zA-Z0-9._-]*$");
  private static final Pattern SERVICE_NAME = Pattern.compile("^[a-zA-Z0-9][a-zA-Z0-9._-]*$");
  private static final Pattern POSIX_USERNAME = Pattern.compile("^[a-z_][a-z0-9_-]*$");
  private static final Pattern FDE_HANDLE = Pattern.compile("^[A-Za-z0-9][A-Za-z0-9._-]*$");
  private static final Pattern HOST =
      Pattern.compile(
          "^(?:[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?|[0-9A-Fa-f]*:[0-9A-Fa-f:]*:[0-9A-Fa-f:.]*)$");
  private static final Pattern EMAIL = Pattern.compile("^[^@\\s\\p{Cntrl}]+@[^@\\s\\p{Cntrl}]+$");
  private static final Pattern COMMIT_EMAIL =
      Pattern.compile(
          "^[A-Za-z0-9][A-Za-z0-9._%+-]*@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?"
              + "(?:\\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+$");
  private static final Pattern CONTROL = Pattern.compile("\\p{Cntrl}");
  private static final int MAX_HOST_LENGTH = 253;
  private static final int MAX_EMAIL_LENGTH = 254;
  private static final int MAX_DISPLAY_NAME_LENGTH = 128;
  private static final int MAX_USERNAME_LENGTH = 32;
  public static final int MAX_RUNTIME_NAME_LENGTH = 40;
  public static final int MAX_APT_PACKAGE_LENGTH = 128;
  private static final Pattern RUNTIME_NAME = Pattern.compile("^[a-z0-9][a-z0-9-]*$");
  private static final Pattern APT_PACKAGE = Pattern.compile("^[a-z0-9][a-z0-9+.-]+$");
  private static final Pattern VERSION = Pattern.compile("^\\d+(\\.\\d+)*$");
  private static final Pattern SAFE_PATH = Pattern.compile("^[a-zA-Z0-9][a-zA-Z0-9._/-]*$");
  private static final Pattern GIT_REF = Pattern.compile("^[a-zA-Z0-9][a-zA-Z0-9._/-]*$");
  private static final Pattern SCHEME_GIT_URL = Pattern.compile("^(https?|ssh|git)://[^\\s]+$");
  private static final Pattern SCP_GIT_URL =
      Pattern.compile("^[a-zA-Z0-9._-]+@[a-zA-Z0-9._-]+:[^\\s]+$");

  private static final String TEMPLATE_SUFFIX = "--tmpl";

  /** Reserved project name for Sail's pre-warmed default company template. */
  public static final String DEFAULT_TEMPLATE_PROJECT = "sail-default";

  private NameValidator() {}

  /** Returns whether the given name is a valid project name. */
  public static boolean isValidProjectName(String name) {
    return name != null && name.length() <= MAX_LENGTH && PROJECT_NAME.matcher(name).matches();
  }

  /** Validates a project name. Throws if invalid. */
  public static void requireValidProjectName(String name) {
    if (!isValidProjectName(name)) {
      throw new IllegalArgumentException(
          "Invalid project name: '"
              + name
              + "'. Must match [a-z0-9][a-z0-9-]*, max "
              + MAX_LENGTH
              + " characters.");
    }
  }

  /**
   * Whether {@code name} may be used for a new user project: valid project name, not ending {@code
   * --tmpl}, and not reserved for Sail's default company template.
   */
  public static boolean isNewProjectName(String name) {
    return isValidProjectName(name)
        && !name.endsWith(TEMPLATE_SUFFIX)
        && !DEFAULT_TEMPLATE_PROJECT.equals(name);
  }

  /**
   * {@code name}, refused when no new project may take it: one that breaks the project-name rule,
   * one ending {@code --tmpl} (which names a project's template instance), or the reserved default
   * company template name.
   */
  public static String requireNewProjectName(String name) {
    requireValidProjectName(name);
    if (name.endsWith(TEMPLATE_SUFFIX)) {
      throw new IllegalArgumentException(
          "Invalid project name: '"
              + name
              + "'. A name ending '"
              + TEMPLATE_SUFFIX
              + "' is kept for a project's template; give the project another name.");
    }
    if (DEFAULT_TEMPLATE_PROJECT.equals(name)) {
      throw new IllegalArgumentException(
          "Invalid project name: '"
              + name
              + "'. '"
              + DEFAULT_TEMPLATE_PROJECT
              + "' is reserved for Sail's default company template; give the project another name.");
    }
    return name;
  }

  /**
   * Validates a pty session name. The name becomes a file name ({@code <name>.ring}) the host
   * resolves under its sessions directory and deletes on remove, so the charset (no slash, no
   * {@code ..}, bounded length) is a path-traversal boundary, not just hygiene — a name like {@code
   * ../foo} could otherwise escape the directory or delete another session's history. Dots are
   * allowed (room sessions are named {@code room-<id>.2} upward); {@code ..} is not.
   */
  /** A workspace's name is spelled as a project's is. */
  public static void requireValidWorkspaceName(String name) {
    if (!isValidProjectName(name)) {
      throw new IllegalArgumentException(
          "Invalid workspace name: '"
              + name
              + "'. Must match [a-z0-9][a-z0-9-]*, as a project name does.");
    }
  }

  public static void requireValidSessionName(String name) {
    if (name == null
        || name.isEmpty()
        || name.length() > MAX_SESSION_NAME_LENGTH
        || !SESSION_NAME.matcher(name).matches()
        || containsDotDot(name)) {
      throw new IllegalArgumentException(
          "Invalid session name: '"
              + name
              + "'. Must match [A-Za-z0-9][A-Za-z0-9._-]* with no '..' segments, max "
              + MAX_SESSION_NAME_LENGTH
              + " characters.");
    }
  }

  /** Returns whether the given id is a valid spec id, the namespace room ids share. */
  public static boolean isValidSpecId(String specId) {
    return specId != null
        && specId.length() <= MAX_SPEC_ID_LENGTH
        && SPEC_ID.matcher(specId).matches();
  }

  /** Validates a spec id. Throws if invalid. */
  public static void requireValidSpecId(String specId) {
    if (!isValidSpecId(specId)) {
      throw new IllegalArgumentException(
          "Invalid spec id: '"
              + specId
              + "'. Must match [a-z0-9][a-z0-9-]*, max "
              + MAX_SPEC_ID_LENGTH
              + " characters.");
    }
  }

  /**
   * Validates an FDE handle. The handle is interpolated into the {@code sail} user's {@code
   * authorized_keys} forced command, so the conservative charset (no whitespace, quotes, or
   * newlines) is a security boundary, not just hygiene — it is enforced at creation so a malformed
   * handle can never reach the renderer, where it would otherwise fail the whole-file regeneration
   * and lock out key sync for every FDE.
   */
  public static void requireValidFdeHandle(String handle) {
    if (handle == null || handle.length() > MAX_LENGTH || !FDE_HANDLE.matcher(handle).matches()) {
      throw new IllegalArgumentException(
          "Invalid FDE handle: '"
              + handle
              + "'. Must match [A-Za-z0-9][A-Za-z0-9._-]*, max "
              + MAX_LENGTH
              + " characters.");
    }
    if (RESERVED_HANDLE.equals(handle)) {
      throw new IllegalArgumentException(
          "Invalid FDE handle: '" + handle + "' is sail's own name. Choose another handle.");
    }
  }

  /** Validates the address a client reaches a box at: a DNS name or an IP literal, no port. */
  public static void requireValidHost(String host) {
    if (host == null || host.length() > MAX_HOST_LENGTH || !HOST.matcher(host).matches()) {
      throw new IllegalArgumentException(
          "Invalid host: '" + host + "'. Must be a DNS name or an IP address, with no port.");
    }
  }

  /** Validates an email address: one {@code @} with something on each side, and no whitespace. */
  public static void requireValidEmail(String email) {
    if (email == null || email.length() > MAX_EMAIL_LENGTH || !EMAIL.matcher(email).matches()) {
      throw new IllegalArgumentException(
          "Invalid email: '" + email + "'. Must be one address, like ada@example.com.");
    }
  }

  /**
   * Validates an email a person sets for their own commits, which git is handed as an argument and
   * a forge's push rule compares: letters, digits and {@code . _ % + -} before the {@code @},
   * starting with a letter or digit so git never reads it as an option, and a dotted host name
   * after it.
   */
  public static void requireValidCommitEmail(String email) {
    if (email == null
        || email.length() > MAX_EMAIL_LENGTH
        || !COMMIT_EMAIL.matcher(email).matches()) {
      throw new IllegalArgumentException(
          "Invalid commit email. Must be one plain address, like ada@example.com.");
    }
  }

  /** Validates a person's display name: something printable on one line. */
  public static void requireValidDisplayName(String name) {
    if (name == null
        || name.isBlank()
        || name.length() > MAX_DISPLAY_NAME_LENGTH
        || CONTROL.matcher(name).find()) {
      throw new IllegalArgumentException(
          "Invalid name: must be 1 to "
              + MAX_DISPLAY_NAME_LENGTH
              + " characters on one line, with no control characters.");
    }
  }

  /** Validates a snapshot label. Throws if invalid. */
  public static void requireValidSnapshotLabel(String label) {
    if (label == null || label.length() > MAX_LENGTH || !SNAPSHOT_LABEL.matcher(label).matches()) {
      throw new IllegalArgumentException(
          "Invalid snapshot label: '"
              + label
              + "'. Must match [a-zA-Z0-9][a-zA-Z0-9._-]*, max "
              + MAX_LENGTH
              + " characters.");
    }
  }

  /** Validates a service name. Throws if invalid. */
  public static void requireValidServiceName(String service) {
    if (service == null
        || service.length() > MAX_LENGTH
        || !SERVICE_NAME.matcher(service).matches()) {
      throw new IllegalArgumentException(
          "Invalid service name: '"
              + service
              + "'. Must match [a-zA-Z0-9][a-zA-Z0-9._-]*, max "
              + MAX_LENGTH
              + " characters.");
    }
  }

  /**
   * Validates a process name ({@code processes.<name>}), which names its {@code systemd --user}
   * unit and log file in the container. Throws if invalid.
   */
  public static void requireValidProcessName(String process) {
    if (process == null
        || process.length() > MAX_LENGTH
        || !SERVICE_NAME.matcher(process).matches()) {
      throw new IllegalArgumentException(
          "Invalid process name: '"
              + process
              + "'. Must match [a-zA-Z0-9][a-zA-Z0-9._-]*, max "
              + MAX_LENGTH
              + " characters.");
    }
  }

  /** Validates a POSIX username (an account name). Throws if invalid. */
  public static void requireValidSshUser(String user) {
    if (user == null
        || user.length() > MAX_USERNAME_LENGTH
        || !POSIX_USERNAME.matcher(user).matches()) {
      throw new IllegalArgumentException(
          "Invalid ssh.user: '"
              + user
              + "'. Must be a valid POSIX username ([a-z_][a-z0-9_-]*), max "
              + MAX_USERNAME_LENGTH
              + " characters.");
    }
  }

  /** Validates a runtime version string (e.g. "22", "3.9.9", "24.13.1"). Throws if invalid. */
  public static void requireValidVersion(String version, String field) {
    if (version == null || !VERSION.matcher(version).matches()) {
      throw new IllegalArgumentException(
          "Invalid "
              + field
              + ": '"
              + version
              + "'. Must be a dotted numeric version (e.g. 3.9.9).");
    }
  }

  /** Validates a runtime key ({@code runtimes.<name>}). Throws if invalid. */
  public static void requireValidRuntimeName(String runtime) {
    if (runtime == null
        || runtime.length() > MAX_RUNTIME_NAME_LENGTH
        || !RUNTIME_NAME.matcher(runtime).matches()) {
      throw new IllegalArgumentException(
          "Invalid runtime name: '"
              + runtime
              + "'. Must match [a-z0-9][a-z0-9-]*, max "
              + MAX_RUNTIME_NAME_LENGTH
              + " characters.");
    }
  }

  /**
   * Validates a Debian/Ubuntu apt package name per Debian policy: at least two characters, starting
   * with a lowercase letter or digit, containing only {@code [a-z0-9+.-]}, at most 128 characters.
   */
  public static void requireValidAptPackage(String pkg, String field) {
    if (pkg == null
        || pkg.length() > MAX_APT_PACKAGE_LENGTH
        || !APT_PACKAGE.matcher(pkg).matches()) {
      throw new IllegalArgumentException(
          "Invalid "
              + field
              + ": '"
              + pkg
              + "'. Must match [a-z0-9][a-z0-9+.-]+, max "
              + MAX_APT_PACKAGE_LENGTH
              + " characters.");
    }
  }

  /**
   * Validates a filesystem path segment (repos[].path). Rejects path traversal ({@code ..}),
   * absolute paths, and shell metacharacters. Throws if invalid.
   */
  public static void requireSafePath(String path, String field) {
    if (path == null || !SAFE_PATH.matcher(path).matches() || containsDotDot(path)) {
      throw new IllegalArgumentException(
          "Invalid "
              + field
              + ": '"
              + path
              + "'. Must match [a-zA-Z0-9][a-zA-Z0-9._/-]* with no '..' segments.");
    }
  }

  /** Validates a git branch or tag name. Throws if invalid. */
  public static void requireValidGitRef(String ref, String field) {
    if (ref == null || !GIT_REF.matcher(ref).matches() || containsDotDot(ref)) {
      throw new IllegalArgumentException(
          "Invalid " + field + ": '" + ref + "'. Must match [a-zA-Z0-9][a-zA-Z0-9._/-]*.");
    }
  }

  /**
   * Validates a git remote URL. Accepts {@code https://}, {@code http://}, {@code ssh://}, {@code
   * git://} URLs and scp-style {@code user@host:path} remotes. Rejects anything else — in
   * particular anything starting with {@code -}, which {@code git clone} would otherwise interpret
   * as an option (e.g. {@code --upload-pack=...}) rather than a URL.
   */
  public static void requireValidGitUrl(String url, String field) {
    var ok =
        url != null
            && !url.startsWith("-")
            && (SCHEME_GIT_URL.matcher(url).matches() || SCP_GIT_URL.matcher(url).matches());
    if (!ok) {
      throw new IllegalArgumentException(
          "Invalid "
              + field
              + ": '"
              + url
              + "'. Must be an https://, ssh://, git:// or user@host:path git URL.");
    }
  }

  private static boolean containsDotDot(String value) {
    return value.contains("..");
  }
}
