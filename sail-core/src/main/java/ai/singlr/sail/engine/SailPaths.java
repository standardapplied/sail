/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.Strings;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.InvalidPathException;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.TimeoutException;
import java.util.function.Function;

/**
 * Centralized path constants for CLI state files. All state lives under {@code ~/.sail/}: project
 * shared files, provisioning state, host config, and client config. Every command works from any
 * directory by project name alone.
 */
public final class SailPaths {

  private SailPaths() {}

  private static final Path SAIL_DIR = Path.of(System.getProperty("user.home"), ".sail");
  private static final Path PROJECTS_DIR = SAIL_DIR.resolve("projects");

  /** Returns the base sail directory: {@code ~/.sail}. */
  public static Path sailDir() {
    return SAIL_DIR;
  }

  private static final Path SYSTEM_DATA_DIR = Path.of("/var/lib/sail");

  /**
   * The system {@code sail-api} unit, present on a box whose control plane is root's. Its presence
   * is what tells another account's CLI that the box's state is not its own.
   */
  public static final Path SYSTEM_UNIT = Path.of("/etc/systemd/system/sail-api.service");

  /**
   * Set ({@code -Dsail.never-the-system-sail=true}) by a JVM that must never take the box's own
   * provisioned Sail for its own, a test run: {@link #dataDir()} and {@link #hostConfigPath()} then
   * resolve as on a box with no provisioned Sail, to {@link #sailDir()}, which the run sets through
   * {@code user.home}. Unlike {@code $SAIL_DATA_DIR}, it names no directory, so nothing reads it as
   * a provisioned one.
   */
  public static final String NEVER_THE_SYSTEM_SAIL = "sail.never-the-system-sail";

  /** The provisioned system data directory, where a host's control-plane database lives. */
  public static Path systemDataDir() {
    return SYSTEM_DATA_DIR;
  }

  /**
   * Returns the control-plane data directory. Resolution: {@code $SAIL_DATA_DIR} when set;
   * otherwise the shared system directory {@code /var/lib/sail} when it already holds the database
   * (a host provisioned for SSH-key FDE login); otherwise {@link #sailDir()}. Auto-detecting the
   * provisioned location matters because every context must agree on the database without relying
   * on an env var being exported everywhere — the operator's interactive shell, the {@code sail}
   * user's SSH gateway (a non-login {@code bash -c}), and the {@code sail-api} service all reach
   * it. Solo/dev installs with no system database keep everything under {@code ~/.sail} unchanged.
   */
  public static Path dataDir() {
    return dataDir(
        System.getenv("SAIL_DATA_DIR"),
        takesTheSystemSail() && Files.isReadable(SYSTEM_DATA_DIR.resolve("sail.db")));
  }

  /** Whether this JVM may take the box's provisioned Sail ({@link #NEVER_THE_SYSTEM_SAIL}). */
  static boolean takesTheSystemSail() {
    return !Boolean.getBoolean(NEVER_THE_SYSTEM_SAIL);
  }

  /**
   * Where content waits on its way into a container ({@code ContainerFilePush}), beside the
   * database: under a directory only the server's account may write, so no other account can make
   * it first.
   */
  public static Path stagingDir() {
    return dataDir().resolve("staging");
  }

  /** The box's lock files, beside its database, where the API server and a root CLI meet. */
  public static Path locksDir() {
    return dataDir().resolve("locks");
  }

  /** Pure resolver; visible for tests so resolution can be exercised without the environment. */
  static Path dataDir(String configured, boolean provisionedSystemDb) {
    if (Strings.isNotBlank(configured)) {
      return Path.of(configured);
    }
    if (provisionedSystemDb) {
      return SYSTEM_DATA_DIR;
    }
    return SAIL_DIR;
  }

  /** Returns the control-plane database path: {@code <dataDir>/sail.db}. */
  public static Path controlPlaneDb() {
    return dataDir().resolve("sail.db");
  }

  /**
   * Creates the control-plane data directory, restricting the per-user home location ({@code
   * ~/.sail}) to owner-only ({@code 0700}) so no other local user can reach the token/session
   * database inside it. The shared system directory ({@code /var/lib/sail}) and any explicit {@code
   * $SAIL_DATA_DIR} are left untouched — provisioning owns their group-shared permissions
   * deliberately (the {@code sail} gateway user needs access). Best-effort on non-POSIX systems.
   */
  public static void ensureDataDir(Path dir) throws IOException {
    Files.createDirectories(dir);
    if (dir.startsWith(SAIL_DIR)
        && dir.getFileSystem().supportedFileAttributeViews().contains("posix")) {
      Files.setPosixFilePermissions(dir, PosixFilePermissions.fromString("rwx------"));
    }
  }

  /** Returns the projects base directory: {@code ~/.sail/projects}. */
  public static Path projectsDir() {
    return PROJECTS_DIR;
  }

  /** Returns the project-specific directory: {@code ~/.sail/projects/<name>}. */
  public static Path projectDir(String name) {
    return PROJECTS_DIR.resolve(name);
  }

  /**
   * The folder a project's shared files are written to from the catalog's file store ({@code
   * ~/.sail/projects/<name>/files}), which {@code project apply} pushes into its container's
   * workspace.
   */
  public static Path projectFilesDir(String name) {
    return projectDir(name).resolve("files");
  }

  /** Returns the provision state file: {@code ~/.sail/projects/<name>/provision-state.yaml}. */
  public static Path provisionState(String name) {
    return projectDir(name).resolve("provision-state.yaml");
  }

  /**
   * The progress of the run that builds project {@code name}'s template, beside the project's own,
   * so a template build and an apply never resume each other's run.
   */
  public static Path templateProvisionState(String name) {
    return projectDir(name).resolve("template-provision-state.yaml");
  }

  /** Returns the update check cache file: {@code ~/.sail/update-check.yaml}. */
  public static Path updateCheckFile() {
    return SAIL_DIR.resolve("update-check.yaml");
  }

  /**
   * Returns the host config file path. Resolution mirrors {@link #dataDir()}: the shared system
   * copy {@code /var/lib/sail/host.yaml} when it exists (a host provisioned for SSH-key FDE login),
   * otherwise {@code ~/.sail/host.yaml}. The shared location matters for the same reason the
   * database moved: commands arriving through the {@code sail} user's SSH gateway must read host
   * configuration, and the operator's home is unreadable to them. Solo/dev installs stay under
   * {@code ~/.sail} unchanged.
   */
  public static Path hostConfigPath() {
    return hostConfigPath(
        takesTheSystemSail() && Files.exists(SYSTEM_DATA_DIR.resolve("host.yaml")));
  }

  /** Pure resolver; visible for tests so resolution can be exercised without the environment. */
  static Path hostConfigPath(boolean provisionedSystemConfig) {
    return provisionedSystemConfig
        ? SYSTEM_DATA_DIR.resolve("host.yaml")
        : SAIL_DIR.resolve("host.yaml");
  }

  /** Returns the client config file path: {@code ~/.sail/config.yaml}. */
  public static Path clientConfigPath() {
    return SAIL_DIR.resolve("config.yaml");
  }

  /**
   * Private SSH key this box presents when syncing to main: {@code ~/.sail/sync_ed25519}. A
   * sail-managed identity distinct from the engineer's personal keys, used only for the {@code ssh
   * sail@main sail _sync} lane so its public half is deterministic at join time and {@code sail
   * sync --watch} authenticates without a forwarded agent.
   */
  public static Path syncKeyPath() {
    return SAIL_DIR.resolve("sync_ed25519");
  }

  /** Public half of {@link #syncKeyPath()}: {@code ~/.sail/sync_ed25519.pub}. */
  public static Path syncPublicKeyPath() {
    return SAIL_DIR.resolve("sync_ed25519.pub");
  }

  /**
   * The box owner's workstation (laptop) SSH public key: {@code .sail/workstation_key.pub} in the
   * home of the account that owns the box ({@link #identityHome()}). This is the human key an
   * engineer connects to project containers with — distinct from the machine {@link #syncKeyPath()
   * sync key}. Each box has a single owner, so one workstation key authorizes that owner into the
   * box's containers. It is resolved here alone: {@code ${SSH_PUBLIC_KEY}}, the key a container
   * trusts, a pairing's write and {@code host config set ssh-public-key} all name this one file.
   */
  public static Path workstationPublicKeyPath() {
    return workstationPublicKeyPath(identityHome());
  }

  /** The workstation public key of the account whose home is {@code home}. */
  public static Path workstationPublicKeyPath(Path home) {
    return home.resolve(".sail").resolve("workstation_key.pub");
  }

  /**
   * The home this box's identity is read from, its git identity among it: the {@code sudo} user's
   * when root acts for an account that owns a box in its own home, and this account's otherwise,
   * root's included for an operator who owns no box of their own.
   */
  public static Path identityHome() {
    return identityHome(
        isRoot(),
        System.getenv("SUDO_USER"),
        SailPaths::accountHome,
        Path.of(System.getProperty("user.home")));
  }

  /** Pure of the process, so every account's resolution is exercised directly. */
  static Path identityHome(
      boolean root, String sudoUser, Function<String, Path> homeOf, Path ownHome) {
    if (!root || Strings.isBlank(sudoUser) || "root".equals(sudoUser)) {
      return ownHome;
    }
    var sudoHome = homeOf.apply(sudoUser);
    return Files.exists(sudoHome.resolve(".sail").resolve("host.yaml")) ? sudoHome : ownHome;
  }

  /**
   * The home of the person behind this process: the {@code sudo} caller's, as the account database
   * records it ({@code /root} for a root shell's {@code sudo}), else this account's own.
   */
  public static Path invokingHome() {
    return invokingHome(
        System.getenv("SUDO_USER"),
        SailPaths::accountHome,
        Path.of(System.getProperty("user.home")));
  }

  /** Pure of the process, so every caller's resolution is exercised directly. */
  static Path invokingHome(String sudoUser, Function<String, Path> homeOf, Path ownHome) {
    return Strings.isBlank(sudoUser) ? ownHome : homeOf.apply(sudoUser);
  }

  /**
   * An account's home as the system's account database records it, which need not be {@code
   * /home/<user>}.
   */
  public static Path accountHome(String user) {
    return accountHome(new ShellExecutor(false), user);
  }

  public static Path accountHome(ShellExec shell, String user) {
    try {
      var result = shell.exec(List.of("getent", "passwd", "--", user));
      var fields = result.stdout().strip().split(":", -1);
      if (!result.ok() || fields.length != 7 || !fields[0].equals(user) || !isAbsolute(fields[5])) {
        throw new IllegalStateException(
            "Couldn't find " + user + "'s home: 'getent passwd " + user + "' has no usable entry.");
      }
      return Path.of(fields[5]);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new IllegalStateException("Interrupted while looking up " + user + "'s home.", e);
    } catch (IOException | TimeoutException e) {
      throw new IllegalStateException(
          "Couldn't find " + user + "'s home: 'getent passwd " + user + "' failed: " + e, e);
    }
  }

  private static boolean isAbsolute(String path) {
    return !path.isEmpty() && Path.of(path).isAbsolute();
  }

  /**
   * Path of the event-ingress Unix domain socket: {@code <dataDir>/run/api.sock}, under the
   * control-plane {@link #dataDir()}. A persistent location ({@code /var/lib/sail/run} on a
   * provisioned host, {@code ~/.sail/run} otherwise) chosen deliberately <em>not</em> under {@code
   * /run}: that tmpfs is wiped on reboot, which would change the directory's inode and strand the
   * bind-mount every project container holds. A persistent directory's inode is stable, so the
   * mount never strands.
   */
  public static Path apiSocketPath() {
    return apiSocketHostDir().resolve("api.sock");
  }

  /** The pty session host's unix socket — in-container, owned by the dev user. */
  public static Path ptySocketPath() {
    return sailDir().resolve("pty.sock");
  }

  /** Where session ring journals live: {@code ~/.sail/sessions/<name>.ring}. */
  public static Path sessionsDir() {
    return sailDir().resolve("sessions");
  }

  /** Where cold RL-ready traces and {@code traces.db} live: {@code ~/.sail/traces}. */
  public static Path tracesDir() {
    return sailDir().resolve("traces");
  }

  /**
   * Where per-person persisted harness subscription logins live on the host: {@code
   * <dataDir>/person-auth} ({@code /var/lib/sail/person-auth} on a provisioned host, {@code
   * ~/.sail/person-auth} otherwise), each person isolated in their own {@code 0700} subdirectory.
   */
  public static Path personAuthDir() {
    return dataDir().resolve("person-auth");
  }

  /** Returns true when the current process runs as root — the single privilege check. */
  public static boolean isRoot() {
    return "root".equals(ProcessHandle.current().info().user().orElse(""));
  }

  /**
   * Container-side mount point for {@link #apiSocketPath()}. Same on every project, and off {@code
   * /run} so the guest's own {@code /run} tmpfs can neither shadow nor race the incus bind-mount at
   * container boot.
   */
  public static Path apiSocketContainerPath() {
    return SYSTEM_DATA_DIR.resolve("run").resolve("api.sock");
  }

  /**
   * Parent directory of {@link #apiSocketPath()} on the host. This is what gets bind-mounted into
   * project containers. Mounting the directory (not the socket file) is the only way to survive
   * {@code sail-api} restarts: the listener unlinks and recreates the socket on every start, which
   * strands any file-level bind mount on the old inode.
   */
  public static Path apiSocketHostDir() {
    return apiSocketHostDir(dataDir());
  }

  /** {@link #apiSocketHostDir()} of the control plane whose data directory is {@code dataDir}. */
  public static Path apiSocketHostDir(Path dataDir) {
    return dataDir.resolve("run");
  }

  /** Container-side directory corresponding to {@link #apiSocketHostDir()}. */
  public static Path apiSocketContainerDir() {
    return apiSocketContainerPath().getParent();
  }

  /**
   * Host directory holding per-container subdirectories for scoped {@code SailCompanySocket}
   * listeners ({@code <dataDir>/co}). Owned {@code 0700} by the host user so no other host user can
   * traverse into container sockets, and intentionally short to stay well under the 104-byte POSIX
   * {@code sun_path} limit.
   */
  public static Path companySocketsHostDir() {
    return companySocketsHostDir(dataDir());
  }

  /** {@link #companySocketsHostDir()} of the server whose data directory is {@code dataDir}. */
  public static Path companySocketsHostDir(Path dataDir) {
    return dataDir.resolve("co");
  }

  /**
   * Container-side mount point for the container's scoped company socket directory. Off {@code
   * /run} so the guest's tmpfs can neither shadow nor race the Incus bind-mount on reboot.
   */
  public static Path companySocketContainerDir() {
    return SYSTEM_DATA_DIR.resolve("co");
  }

  /**
   * Whether {@code $SAIL_DATA_DIR} names a directory other than the provisioned system data
   * directory — a rehearsal against a copy of the database, which must converge that copy and leave
   * the box's host state alone.
   */
  public static boolean dataDirOverridden() {
    return dataDirOverridden(System.getenv("SAIL_DATA_DIR"));
  }

  /**
   * Whether {@code configured}, a {@code $SAIL_DATA_DIR} value, names another directory than the
   * provisioned one. A path that reaches it through a symlink or a bind mount is the same
   * directory; one that cannot be compared is not.
   */
  public static boolean dataDirOverridden(String configured) {
    if (Strings.isBlank(configured)) {
      return false;
    }
    var named = Path.of(configured).toAbsolutePath().normalize();
    if (named.equals(SYSTEM_DATA_DIR)) {
      return false;
    }
    try {
      return !Files.isSameFile(named, SYSTEM_DATA_DIR);
    } catch (IOException incomparable) {
      return true;
    }
  }

  /**
   * Returns the path to the running binary, links resolved: the executable the system says this
   * process runs, else {@link #INSTALLED_BINARY}. A binary replaced under the running process
   * answers the installed path, since Linux names the replaced file "{@code ... (deleted)}".
   */
  public static Path binaryPath() {
    return ProcessHandle.current()
        .info()
        .command()
        .flatMap(SailPaths::realPath)
        .orElse(INSTALLED_BINARY);
  }

  /** {@code command} resolved against the working directory and through links, if it exists. */
  static Optional<Path> realPath(String command) {
    try {
      return Optional.of(Path.of(command).toRealPath());
    } catch (IOException | InvalidPathException gone) {
      return Optional.empty();
    }
  }

  /** Where {@code install.sh} puts sail and {@code sail upgrade} replaces it. */
  public static final Path INSTALLED_BINARY = Path.of("/usr/local/bin/sail");

  /** Where the static {@code sail-office} CLI binary lives on hosts and inside containers. */
  public static final Path INSTALLED_OFFICE_BINARY = Path.of("/usr/local/bin/sail-office");

  /** The installed {@code sail-office} binary, or empty when not present on this host. */
  public static Optional<Path> findInstalledOfficeBinary() {
    return findInstalledBinary(INSTALLED_OFFICE_BINARY);
  }

  /**
   * The installed sail binary, resolved as {@link #binaryPath()} is: the one path host state — the
   * {@code sail} user's forced commands, the systemd units — may name, whichever binary writes it.
   * A staged build naming itself there would re-point the box at a file that is not meant to stay.
   * Fails when nothing runnable is installed, since host state naming a missing binary locks every
   * key out.
   */
  public static Path installedBinary() {
    return installedBinary(INSTALLED_BINARY);
  }

  /** Pure resolver; visible for tests so the refusal can be exercised on any path. */
  static Path installedBinary(Path location) {
    return findInstalledBinary(location)
        .orElseThrow(
            () ->
                new IllegalStateException(
                    (Files.exists(location, LinkOption.NOFOLLOW_LINKS)
                            ? location + " is not an executable file"
                            : "No sail binary is installed at " + location)
                        + ". Install it there with install.sh"
                        + " (https://github.com/standardapplied/sail), then rerun."));
  }

  /** The installed sail binary, or empty when nothing runnable is installed. */
  public static Optional<Path> findInstalledBinary() {
    return findInstalledBinary(INSTALLED_BINARY);
  }

  /** Pure resolver; visible for tests so resolution can be exercised on any path. */
  static Optional<Path> findInstalledBinary(Path location) {
    try {
      var real = location.toRealPath();
      return Files.isRegularFile(real) && Files.isExecutable(real)
          ? Optional.of(real)
          : Optional.empty();
    } catch (IOException missing) {
      return Optional.empty();
    }
  }
}
