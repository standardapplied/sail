/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Resource;
import ai.singlr.sail.api.Refusals;
import ai.singlr.sail.api.SailApiServer;
import ai.singlr.sail.auth.EnrollmentService;
import ai.singlr.sail.auth.EnrollmentTickets;
import ai.singlr.sail.auth.Passkeys;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.config.ListenConfig;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.AuthorizedKeysSync;
import ai.singlr.sail.engine.Banner;
import ai.singlr.sail.engine.BoxIdentity;
import ai.singlr.sail.engine.ContainerAuthorizedKeys;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.ssh.SshPublicKey;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.EnrollmentTicketStore;
import ai.singlr.sail.store.FdeSshKeyStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.SqliteException;
import ai.singlr.sail.store.WebauthnCredentialStore;
import java.io.IOException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.TimeoutException;
import java.util.function.Function;
import java.util.function.Supplier;
import java.util.stream.Collectors;
import picocli.CommandLine;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;
import picocli.CommandLine.Option;
import picocli.CommandLine.Parameters;
import picocli.CommandLine.ParentCommand;

/**
 * Manages Forward Deployed Engineers — the human principals that own API tokens and passkeys. Runs
 * against the control-plane database on the host.
 */
@Command(
    name = "fde",
    description = "Manage Forward Deployed Engineers (FDEs).",
    mixinStandardHelpOptions = true,
    subcommands = {
      FdeCommand.Add.class,
      FdeCommand.ListFdes.class,
      FdeCommand.Update.class,
      FdeCommand.Grant.class,
      FdeCommand.Revoke.class,
      FdeCommand.Remove.class,
      FdeCommand.Enroll.class,
      FdeCommand.Key.class,
      FdeCommand.Passkey.class
    })
public final class FdeCommand implements Runnable {

  /** What FDE commands touch on this box. A test puts all of it under a temporary directory. */
  record Box(Path database, String handle, Path apiListening, ShellExec shell) {

    static Box here() {
      return new Box(
          SailPaths.controlPlaneDb(),
          BoxIdentity.handle(),
          SailApiServer.listeningOf(SailPaths.apiSocketPath()),
          new ShellExecutor(false));
    }
  }

  private final Supplier<Box> box;

  public FdeCommand() {
    this(Box::here);
  }

  FdeCommand(Supplier<Box> box) {
    this.box = box;
  }

  private Path database() {
    return box.get().database();
  }

  @Override
  public void run() {
    CommandLine.usage(this, System.out);
  }

  private static OperatorCommand operator() {
    return OperatorCommand.here();
  }

  static String alreadyExists(String handle, OperatorCommand operator) {
    return "FDE '"
        + handle
        + "' already exists. Change it with '"
        + operator.sail("fde update " + handle)
        + "'.";
  }

  static String added(FdeStore.Fde fde, boolean scoped, OperatorCommand operator) {
    return "  @|green ✓|@ FDE added: "
        + fde.handle()
        + " ("
        + fde.role()
        + (scoped ? ", scoped: grant projects with '" + operator.sail("fde grant") + "'" : "")
        + ")";
  }

  /**
   * Puts this box's own FDE {@code handle} on the roster in {@code db}: added as admin when absent,
   * as the operator who set up the box administers it, and an FDE already there is left as it is,
   * told how to make it admin when it is not. Returns the line that says which.
   */
  static String enrol(Path db, String handle, String name, String email, OperatorCommand operator) {
    try (var sqlite = Sqlite.open(db)) {
      new SchemaManager(sqlite).migrate();
      var fdes = new FdeStore(sqlite);
      return sqlite.transaction(
          () ->
              fdes.byHandle(handle)
                  .map(fde -> onRoster(fde, operator))
                  .orElseGet(() -> added(fdes.add(handle, name, email, "admin"), false, operator)));
    }
  }

  private static String onRoster(FdeStore.Fde fde, OperatorCommand operator) {
    var standing = fde.active() ? fde.role() : fde.role() + ", " + fde.status();
    var line = "  @|faint FDE " + fde.handle() + " is already on the roster (" + standing + ").|@";
    if ("admin".equals(fde.role())) {
      return line;
    }
    return line
        + " Make it admin: @|bold "
        + operator.sail("fde update " + fde.handle() + " --role admin")
        + "|@";
  }

  static String noFdes(OperatorCommand operator) {
    return "  No FDEs. Add one with '" + operator.sail("fde add <handle>") + "'.";
  }

  static String unknownFde(String handle, OperatorCommand operator) {
    return "Unknown FDE '"
        + handle
        + "'. Add it with '"
        + operator.sail("fde add " + handle)
        + "'.";
  }

  static String noKeys(OperatorCommand operator) {
    return "  No SSH keys. Register one with '" + operator.sail("fde key add") + "'.";
  }

  static String neitherHandleNorFingerprint(String target, OperatorCommand operator) {
    return "'"
        + target
        + "' is neither a known FDE handle nor a SHA256: fingerprint. See '"
        + operator.sail("fde key list")
        + "'.";
  }

  static String keyRemoval(String fingerprint, OperatorCommand operator) {
    return "    " + operator.sail("fde key rm " + fingerprint);
  }

  static String noPasskeys(String handle, OperatorCommand operator) {
    return "  No passkeys for '"
        + handle
        + "'. Enroll one with '"
        + operator.sail("fde enroll " + handle)
        + "'.";
  }

  static String noPasskeysLeft(String handle, OperatorCommand operator) {
    return "  @|faint '"
        + handle
        + "' has no passkeys left. Re-enroll with '"
        + operator.sail("fde enroll " + handle)
        + "'.|@";
  }

  /**
   * This box's own FDE acts as an admin here whatever its roster row says ({@code
   * RoleRule.scopeOf}), so a scope on it would hold no one: refused, as an admin's is.
   */
  private static void requireNotThisBoxsOwn(Box box, String handle) {
    if (handle.equals(box.handle())) {
      throw new IllegalArgumentException(
          "FDE '"
              + handle
              + "' is this box's own and acts as an admin here, so it cannot be scoped. Scope a"
              + " member or a viewer.");
    }
  }

  private static void requireRosterEdit() {
    Refusals.enforce(Access.atAll(Actor.reader(), Action.MANAGE_PEOPLE, Resource.Kind.PEOPLE));
  }

  private static void registerKey(
      Sqlite db, FdeStore.Fde fde, String publicKey, OperatorCommand operator) throws Exception {
    var key = SshPublicKey.parse(publicKey);
    try {
      new FdeSshKeyStore(db).add(fde.id(), key);
    } catch (SqliteException e) {
      throw new IllegalArgumentException(
          "That key (" + key.fingerprint() + ") is already registered.");
    }
    System.out.println(
        Ansi.AUTO.string(
            "  @|green ✓|@ Registered key for " + fde.handle() + ": " + key.fingerprint()));
    applyKeys(db, operator);
  }

  private static void applyKeys(Sqlite db, OperatorCommand operator) throws Exception {
    System.out.println(Ansi.AUTO.string(keysOutcome(new AuthorizedKeysSync().sync(db), operator)));
  }

  @FunctionalInterface
  interface KeyChange {
    List<ContainerAuthorizedKeys.Unreached> apply()
        throws IOException, InterruptedException, TimeoutException;
  }

  /** Says only what a key change did not reach, so a clean change prints nothing. */
  static void say(KeyChange change, String still) throws InterruptedException {
    try {
      for (var unreached : change.apply()) {
        System.out.println(
            Ansi.AUTO.string(
                "  @|yellow ⚠|@ "
                    + unreached.container()
                    + " "
                    + still
                    + ": "
                    + unreached.reason()
                    + "."));
      }
    } catch (IOException | TimeoutException failure) {
      System.out.println(
          Ansi.AUTO.string(
              "  @|yellow ⚠|@ This box's containers could not be read, so the key change reached"
                  + " none of them: "
                  + Remedied.reasonOf(failure).strip()
                  + "."));
    }
  }

  /**
   * The line {@code outcome} prints. Only a non-root caller is told to sync, so its remedy carries
   * {@code sudo} whatever this box's plain {@code sail} would do.
   */
  static String keysOutcome(AuthorizedKeysSync.Outcome outcome, OperatorCommand operator) {
    return switch (outcome) {
      case AuthorizedKeysSync.Synced synced -> "  @|green ✓|@ " + synced.describe();
      case AuthorizedKeysSync.NeedsRoot _ ->
          "  @|faint Run '" + OperatorCommand.SUDO.sail("host keys sync") + "' to apply.|@";
      case AuthorizedKeysSync.NotProvisioned _ ->
          "  @|faint SSH-key login is not provisioned on this host. Run '"
              + operator.sail("host ssh-identity")
              + "' to enable it.|@";
    };
  }

  @Command(name = "add", description = "Add an FDE.", mixinStandardHelpOptions = true)
  static final class Add implements Runnable {

    @Parameters(index = "0", description = "Unique handle (e.g. uday).")
    private String handle;

    @Option(names = "--name", description = "Display name.")
    private String displayName;

    @Option(names = "--email", description = "Email address.")
    private String email;

    @Option(
        names = "--role",
        description = "Authorization role: admin, member, or viewer.",
        defaultValue = FdeStore.DEFAULT_ROLE)
    private String role;

    @Option(
        names = "--key",
        description =
            "SSH public key line to register for terminal login, e.g."
                + " \"ssh-ed25519 AAAA... me@host\".")
    private String publicKey;

    @Option(
        names = "--scoped",
        description =
            "Scope the FDE to the projects it is granted (fde grant); it sees nothing until one"
                + " is.")
    private boolean scoped;

    @ParentCommand private FdeCommand command;

    @Override
    public void run() {
      CliCommand.run(
          () -> {
            var operator = operator();
            var box = command.box.get();
            requireRosterEdit();
            if (scoped) {
              requireNotThisBoxsOwn(box, handle);
            }
            var key = publicKey == null ? null : SshPublicKey.parse(publicKey);
            try (var db = Sqlite.open(box.database())) {
              var fdeStore = new FdeStore(db);
              if (fdeStore.byHandle(handle).isPresent()) {
                throw new IllegalArgumentException(alreadyExists(handle, operator));
              }
              var fde = db.transaction(() -> add(fdeStore, key));
              System.out.println(Ansi.AUTO.string(added(fde, scoped, operator)));
              if (key != null) {
                System.out.println(
                    Ansi.AUTO.string(
                        "  @|green ✓|@ Registered key for "
                            + fde.handle()
                            + ": "
                            + key.fingerprint()));
                applyKeys(db, operator);
              }
            }
          });
    }

    /** Adds the FDE scoped from its first moment when asked, never unscoped and then narrowed. */
    private FdeStore.Fde add(FdeStore fdeStore, SshPublicKey key) {
      var fde =
          key == null ? fdeStore.add(handle, displayName, email, role) : addWithKey(fdeStore, key);
      if (scoped) {
        fdeStore.restrict(fde.handle());
      }
      return fde;
    }

    private FdeStore.Fde addWithKey(FdeStore fdeStore, SshPublicKey key) {
      try {
        return fdeStore.addWithKey(handle, displayName, email, role, key);
      } catch (SqliteException e) {
        throw new IllegalArgumentException(
            "That key (" + key.fingerprint() + ") is already registered.");
      }
    }
  }

  @Command(
      name = "update",
      description =
          "Update an FDE's display name, email or role, or change its scope: --scoped narrows it"
              + " to the projects it is granted, --unscoped lets it see every project again.",
      mixinStandardHelpOptions = true)
  static final class Update implements Runnable {

    @Parameters(index = "0", description = "FDE handle.")
    private String handle;

    @Option(names = "--name", description = "New display name.")
    private String displayName;

    @Option(names = "--email", description = "New email address.")
    private String email;

    @Option(names = "--role", description = "New role: admin, member, or viewer.")
    private String role;

    @Option(names = "--scoped", description = "Scope the FDE to the projects it is granted.")
    private boolean scoped;

    @Option(
        names = "--grant",
        split = ",",
        paramLabel = "PROJECT",
        description = "With --scoped: a project the FDE keeps. Repeatable.")
    private List<String> grants = List.of();

    @Option(
        names = "--unscoped",
        description = "Let the FDE see every project again; its grants are forgotten.")
    private boolean unscoped;

    @Option(names = "--dry-run", description = "Say what would change without changing it.")
    private boolean dryRun;

    @Option(names = "--json", description = "Output in JSON format.")
    private boolean json;

    @ParentCommand private FdeCommand command;

    @Override
    public void run() {
      CliCommand.run(
          () -> {
            var operator = operator();
            requireOneScopeChange(operator);
            var box = command.box.get();
            requireRosterEdit();
            if (displayName == null && email == null && role == null && !scoped && !unscoped) {
              throw new IllegalArgumentException(
                  "Nothing to update. Pass --name, --email, --role, --scoped (with --grant) or"
                      + " --unscoped.");
            }
            NameValidator.requireValidFdeHandle(handle);
            if (scoped) {
              requireNotThisBoxsOwn(box, handle);
              grants.forEach(NameValidator::requireValidProjectName);
            }
            try (var db = Sqlite.open(box.database())) {
              Supplier<Updated> work = () -> update(db, operator);
              var updated = dryRun ? db.rehearse(work) : db.transaction(work);
              System.out.println(updated.describe(handle, dryRun, json, operator));
            }
          });
    }

    private void requireOneScopeChange(OperatorCommand operator) {
      if (scoped && unscoped) {
        throw new IllegalArgumentException(
            "--scoped narrows an FDE and --unscoped widens it; pass one of them.");
      }
      if (!grants.isEmpty() && !scoped) {
        throw new IllegalArgumentException(
            "--grant names a project an FDE keeps as it is narrowed; pass it with --scoped, or"
                + " grant a scoped FDE a project with '"
                + operator.sail("fde grant " + handle + " " + grants.getFirst())
                + "'.");
      }
    }

    /**
     * Widens before the role is set, so an FDE widened and made an admin is never a scoped admin,
     * and narrows after, so an admin demoted and narrowed in one call is never one either.
     */
    private Updated update(Sqlite db, OperatorCommand operator) {
      var fdes = new FdeStore(db);
      if (fdes.byHandle(handle).isEmpty()) {
        throw new IllegalArgumentException("Unknown FDE '" + handle + "'.");
      }
      var before = fdes.scopeOf(handle);
      if (unscoped && !before.unrestricted()) {
        fdes.unrestrict(handle);
      }
      var fde =
          displayName == null && email == null && role == null
              ? null
              : fdes.update(handle, displayName, email, role).orElseThrow();
      if (scoped) {
        narrow(db, fdes, before, operator);
      }
      var after = fdes.scopeOf(handle);
      var catalog = new ProjectStore(db).list().stream().map(ProjectStore.ProjectRow::name);
      return new Updated(
          fde, before, after, catalog.filter(project -> !after.admits(project)).toList());
    }

    private void narrow(Sqlite db, FdeStore fdes, ProjectScope before, OperatorCommand operator) {
      var projects = new ProjectStore(db);
      for (var project : grants) {
        if (projects.findByName(project).isEmpty()) {
          throw new IllegalArgumentException(unknownProject(project, operator));
        }
      }
      if (!before.unrestricted() && before.projects().containsAll(grants)) {
        return;
      }
      fdes.restrict(handle);
      grants.forEach(project -> fdes.grant(handle, project));
    }
  }

  /**
   * What an update did: the FDE as it now reads when a field was asked of it, and its scope before
   * and after, with the catalog's projects the scope after no longer admits.
   */
  record Updated(FdeStore.Fde fde, ProjectScope before, ProjectScope after, List<String> dropped) {

    boolean scopeChanged() {
      return !before.equals(after);
    }

    String describe(String handle, boolean dryRun, boolean json, OperatorCommand operator) {
      if (json) {
        var map = new LinkedHashMap<String, Object>();
        map.put("handle", handle);
        map.put("scope", after.unrestricted() ? "all" : "granted");
        map.put("projects", List.copyOf(after.projects()));
        map.put("changed", fde != null || scopeChanged());
        map.put("dry_run", dryRun);
        return YamlUtil.dumpJson(map);
      }
      var lines = new ArrayList<String>();
      if (fde != null) {
        lines.add(
            "  @|green ✓|@ "
                + (dryRun ? "Would update " : "Updated ")
                + fde.handle()
                + " ("
                + fde.role()
                + ")");
      }
      if (scopeChanged()) {
        lines.add("  @|green ✓|@ " + scopeLine(handle, dryRun, operator));
      } else if (fde == null) {
        lines.add(
            "  @|faint "
                + handle
                + (after.unrestricted()
                    ? " already sees every project"
                    : " is already scoped to " + named(after))
                + "; nothing to do.|@");
      }
      return Ansi.AUTO.string(String.join("\n", lines));
    }

    private String scopeLine(String handle, boolean dryRun, OperatorCommand operator) {
      if (after.unrestricted()) {
        return handle + (dryRun ? " would see" : " sees") + " every project again.";
      }
      var to =
          after.projects().isEmpty()
              ? "no project yet: grant with '"
                  + operator.sail("fde grant " + handle + " <project>")
                  + "'"
              : named(after);
      var drops = dropped.isEmpty() ? "" : " No longer sees " + String.join(", ", dropped) + ".";
      return (dryRun ? "Would scope " : "Scoped ") + handle + " to " + to + "." + drops;
    }

    private static String named(ProjectScope scope) {
      return scope.projects().isEmpty() ? "no project" : String.join(", ", scope.projects());
    }
  }

  private static String unknownProject(String project, OperatorCommand operator) {
    return "Unknown project '"
        + project
        + "'. List the catalog with '"
        + operator.sail("project list")
        + "'.";
  }

  @Command(
      name = "grant",
      description = "Grant a scoped FDE a project.",
      mixinStandardHelpOptions = true)
  static final class Grant implements Runnable {

    @Parameters(index = "0", description = "FDE handle.")
    private String handle;

    @Parameters(index = "1", description = "Project name.")
    private String project;

    @Option(names = "--dry-run", description = "Say what would change without changing it.")
    private boolean dryRun;

    @Option(names = "--json", description = "Output in JSON format.")
    private boolean json;

    @ParentCommand private FdeCommand command;

    @Override
    public void run() {
      CliCommand.run(
          () -> {
            var operator = operator();
            var box = command.box.get();
            requireRosterEdit();
            requireNotThisBoxsOwn(box, handle);
            try (var db = Sqlite.open(box.database())) {
              System.out.println(scopeEdit(db, handle, project, true, dryRun, json, operator));
            }
          });
    }
  }

  @Command(
      name = "revoke",
      description = "Take a project back from a scoped FDE.",
      mixinStandardHelpOptions = true)
  static final class Revoke implements Runnable {

    @Parameters(index = "0", description = "FDE handle.")
    private String handle;

    @Parameters(index = "1", description = "Project name.")
    private String project;

    @Option(names = "--dry-run", description = "Say what would change without changing it.")
    private boolean dryRun;

    @Option(names = "--json", description = "Output in JSON format.")
    private boolean json;

    @ParentCommand private FdeCommand command;

    @Override
    public void run() {
      CliCommand.run(
          () -> {
            var operator = operator();
            var box = command.box.get();
            requireRosterEdit();
            try (var db = Sqlite.open(box.database())) {
              System.out.println(scopeEdit(db, handle, project, false, dryRun, json, operator));
            }
          });
    }
  }

  /**
   * Grants ({@code grant}) or revokes {@code project} for the scoped FDE {@code handle} and says
   * what that did. A grant names a project in the catalog; a revoke takes back whatever was
   * granted. Either one repeated changes nothing.
   */
  static String scopeEdit(
      Sqlite db,
      String handle,
      String project,
      boolean grant,
      boolean dryRun,
      boolean json,
      OperatorCommand operator) {
    NameValidator.requireValidFdeHandle(handle);
    NameValidator.requireValidProjectName(project);
    var fdes = new FdeStore(db);
    if (grant && new ProjectStore(db).findByName(project).isEmpty()) {
      throw new IllegalArgumentException(unknownProject(project, operator));
    }
    var changed = fdes.grantsOf(handle).admits(project) != grant;
    if (changed && !dryRun) {
      if (grant) {
        fdes.grant(handle, project);
      } else {
        fdes.revoke(handle, project);
      }
    }
    var projects = List.copyOf(fdes.scopeOf(handle).projects());
    if (json) {
      var map = new LinkedHashMap<String, Object>();
      map.put("handle", handle);
      map.put("project", project);
      map.put(grant ? "granted" : "revoked", changed);
      map.put("dry_run", dryRun);
      map.put("projects", projects);
      return YamlUtil.dumpJson(map);
    }
    if (!changed) {
      return Ansi.AUTO.string(
          "  @|faint "
              + handle
              + (grant ? " already holds " : " does not hold ")
              + project
              + "; nothing to do.|@");
    }
    var did =
        grant ? (dryRun ? "Would grant " : "Granted ") : (dryRun ? "Would revoke " : "Revoked ");
    return Ansi.AUTO.string(
        "  @|green ✓|@ " + did + project + (grant ? " to " : " from ") + handle + ".");
  }

  @Command(
      name = "rm",
      description = "Remove an FDE and revoke everything that authenticates as it.",
      mixinStandardHelpOptions = true)
  static final class Remove implements Runnable {

    @Parameters(index = "0", description = "FDE handle.")
    private String handle;

    @Option(names = "--force", description = "Skip confirmation.")
    private boolean force;

    @ParentCommand private FdeCommand command;

    @Override
    public void run() {
      CliCommand.run(
          () -> {
            var operator = operator();
            var box = command.box.get();
            requireRosterEdit();
            if (!force) {
              ConsoleHelper.confirmDestructive(
                  "Remove FDE '" + handle + "' and revoke all its credentials?",
                  "Not removed",
                  "--force");
            }
            try (var db = Sqlite.open(box.database())) {
              var fdeStore = new FdeStore(db);
              var fde =
                  fdeStore
                      .byHandle(handle)
                      .orElseThrow(
                          () -> new IllegalArgumentException("Unknown FDE '" + handle + "'."));
              var hadSshKeys = !new FdeSshKeyStore(db).listForFde(fde.id()).isEmpty();
              fdeStore.requireRemovable(fde);
              fdeStore.remove(fde.id());
              System.out.println(Ansi.AUTO.string("  @|green ✓|@ FDE removed: " + fde.handle()));
              System.out.println(
                  "  "
                      + fde.handle()
                      + "'s workspaces lose their git tokens, gh login and keys, and their stored"
                      + " logins are erased, at the next sail-api pass: within a minute while it"
                      + " runs, or as it next starts.");
              System.out.println(
                  Ansi.AUTO.string(
                      "  @|faint Owned tokens, SSH keys, sessions, passkeys, and enrollment"
                          + " tickets are revoked.|@"));
              if (hadSshKeys) {
                applyKeys(db, operator);
              }
            }
          });
    }
  }

  @Command(name = "list", description = "List FDEs.", mixinStandardHelpOptions = true)
  static final class ListFdes implements Runnable {

    @ParentCommand private FdeCommand command;

    @Override
    public void run() {
      CliCommand.run(
          () -> {
            var operator = operator();
            var box = command.box.get();
            try (var db = Sqlite.open(box.database())) {
              var fdeStore = new FdeStore(db);
              var fdes = fdeStore.list();
              if (fdes.isEmpty()) {
                System.out.println(noFdes(operator));
                return;
              }
              Banner.printFdeTable(fdes, scopes(fdeStore), System.out, Ansi.AUTO);
            }
          });
    }
  }

  /** The scope each FDE's row shows. */
  static Function<String, Optional<ProjectScope>> scopes(FdeStore fdeStore) {
    return handle -> Optional.of(fdeStore.scopeOf(handle));
  }

  @Command(
      name = "enroll",
      description = "Mint a one-time passkey enrollment ticket for an FDE.",
      mixinStandardHelpOptions = true)
  static final class Enroll implements Runnable {

    @Parameters(index = "0", description = "FDE handle to enroll (must already exist).")
    private String handle;

    @Option(names = "--json", description = "Print the ticket as JSON.")
    private boolean json;

    @ParentCommand private FdeCommand command;

    @Override
    public void run() {
      CliCommand.run(
          () -> {
            var plane = controlPlane(command.box.get().apiListening());
            try (var db = Sqlite.open(command.database())) {
              var ticket =
                  new EnrollmentService(new EnrollmentTicketStore(db), new FdeStore(db))
                      .issue(handle);
              if (json) {
                System.out.println(YamlUtil.dumpJson(ticketJson(ticket, plane)));
                return;
              }
              said(ticket, plane).forEach(System.out::println);
            }
          });
    }

    /**
     * The address the Sail app reaches this control plane at: the private API door the running
     * server says it is bound to ({@code listening}), plain HTTP on the private network. Without
     * one the box knows no address a Mac reaches, such as a proxy's name in front of it.
     */
    private static Optional<String> controlPlane(Path listening) {
      return ListenConfig.said(listening).map(bound -> "http://" + bound);
    }

    /** The two values the Sail app's Enroll asks for, and no link, since none opens the app. */
    private static List<String> said(
        EnrollmentTickets.Ticket ticket, Optional<String> controlPlane) {
      var lines = new ArrayList<String>();
      lines.add(
          Ansi.AUTO.string(
              "  @|green ✓|@ Enrollment ticket for "
                  + ticket.fdeHandle()
                  + " (expires "
                  + DateTimeUtils.format(ticket.expiresAt())
                  + "). In the Sail app:"));
      controlPlane.ifPresent(plane -> lines.add("    Control plane      " + plane));
      lines.add("    Enrollment ticket  " + ticket.ticket());
      if (controlPlane.isEmpty()) {
        lines.add("  The app also needs the control plane's address.");
      }
      return lines;
    }

    private static Map<String, Object> ticketJson(
        EnrollmentTickets.Ticket ticket, Optional<String> controlPlane) {
      var map = new LinkedHashMap<String, Object>();
      map.put("ticket", ticket.ticket());
      map.put("fde", ticket.fdeHandle());
      map.put("expires_at", DateTimeUtils.format(ticket.expiresAt()));
      controlPlane.ifPresent(plane -> map.put("control_plane", plane));
      return map;
    }
  }

  @Command(
      name = "key",
      description = "Manage the SSH keys an FDE authenticates the terminal with.",
      mixinStandardHelpOptions = true,
      subcommands = {Key.Add.class, Key.ListKeys.class, Key.Remove.class})
  static final class Key implements Runnable {

    @ParentCommand private FdeCommand command;

    @Override
    public void run() {
      CommandLine.usage(this, System.out);
    }

    private Path database() {
      return command.database();
    }

    private Box box() {
      return command.box.get();
    }

    @Command(
        name = "add",
        description = "Register an SSH public key for an FDE.",
        mixinStandardHelpOptions = true)
    static final class Add implements Runnable {

      @Parameters(index = "0", description = "FDE handle (must already exist).")
      private String handle;

      @Parameters(
          index = "1",
          description = "SSH public key line, e.g. \"ssh-ed25519 AAAA... me@host\".")
      private String publicKey;

      @ParentCommand private Key key;

      @Override
      public void run() {
        CliCommand.run(
            () -> {
              var operator = operator();
              try (var db = Sqlite.open(key.database())) {
                var fde =
                    new FdeStore(db)
                        .byHandle(handle)
                        .orElseThrow(
                            () -> new IllegalArgumentException(unknownFde(handle, operator)));
                registerKey(db, fde, publicKey, operator);
                var keys = new ContainerAuthorizedKeys(key.box().shell());
                say(
                    () -> keys.addToWorkspacesOf(SshPublicKey.parse(publicKey), fde.id()),
                    "does not trust this key yet");
              }
            });
      }
    }

    @Command(
        name = "list",
        description = "List registered SSH keys.",
        mixinStandardHelpOptions = true)
    static final class ListKeys implements Runnable {

      @Parameters(index = "0", arity = "0..1", description = "Optional FDE handle to filter by.")
      private String handle;

      @ParentCommand private Key key;

      @Override
      public void run() {
        CliCommand.run(
            () -> {
              var operator = operator();
              try (var db = Sqlite.open(key.database())) {
                var keyStore = new FdeSshKeyStore(db);
                var keys =
                    handle == null
                        ? keyStore.list()
                        : new FdeStore(db)
                            .byHandle(handle)
                            .map(fde -> keyStore.listForFde(fde.id()))
                            .orElseThrow(
                                () ->
                                    new IllegalArgumentException("Unknown FDE '" + handle + "'."));
                if (keys.isEmpty()) {
                  System.out.println(noKeys(operator));
                  return;
                }
                Banner.printFdeKeyTable(keys, System.out, Ansi.AUTO);
              }
            });
      }
    }

    @Command(
        name = "rm",
        description = "Remove a registered SSH key by FDE handle or SHA256: fingerprint.",
        mixinStandardHelpOptions = true)
    static final class Remove implements Runnable {

      @Parameters(index = "0", description = "FDE handle, or a key's SHA256: fingerprint.")
      private String target;

      @ParentCommand private Key key;

      @Override
      public void run() {
        CliCommand.run(
            () -> {
              var operator = operator();
              try (var db = Sqlite.open(key.database())) {
                var keyStore = new FdeSshKeyStore(db);
                var fingerprint =
                    target.startsWith("SHA256:")
                        ? Optional.of(target)
                        : resolveByHandle(db, keyStore, operator);
                if (fingerprint.isEmpty()) {
                  return;
                }
                var removing = keyStore.findByFingerprint(fingerprint.get());
                if (keyStore.remove(fingerprint.get())) {
                  System.out.println(
                      Ansi.AUTO.string("  @|green ✓|@ Removed key " + fingerprint.get()));
                  applyKeys(db, operator);
                  var keys = new ContainerAuthorizedKeys(key.box().shell());
                  var removed = SshPublicKey.parse(removing.orElseThrow().publicKey());
                  say(() -> keys.removeFromEach(removed), "may still trust the removed key");
                } else {
                  System.out.println(
                      Ansi.AUTO.string(
                          "  @|yellow ⚠|@ No key with fingerprint " + fingerprint.get()));
                }
              }
            });
      }

      /**
       * Resolves a handle to the single key it owns, or empty after printing guidance — no keys, or
       * several (removing all on an ambiguous request would be a surprise revocation).
       */
      private Optional<String> resolveByHandle(
          Sqlite db, FdeSshKeyStore keyStore, OperatorCommand operator) {
        var fde =
            new FdeStore(db)
                .byHandle(target)
                .orElseThrow(
                    () ->
                        new IllegalArgumentException(
                            neitherHandleNorFingerprint(target, operator)));
        var keys = keyStore.listForFde(fde.id());
        if (keys.isEmpty()) {
          System.out.println(
              Ansi.AUTO.string("  @|yellow ⚠|@ No SSH keys registered for '" + target + "'."));
          return Optional.empty();
        }
        if (keys.size() > 1) {
          System.out.println("  '" + target + "' has " + keys.size() + " keys; specify one:");
          for (var key : keys) {
            System.out.println(keyRemoval(key.fingerprint(), operator));
          }
          return Optional.empty();
        }
        return Optional.of(keys.getFirst().fingerprint());
      }
    }
  }

  @Command(
      name = "passkey",
      description = "Manage the passkeys an FDE signs in to the web door with.",
      mixinStandardHelpOptions = true,
      subcommands = {Passkey.ListPasskeys.class, Passkey.Remove.class})
  static final class Passkey implements Runnable {

    @ParentCommand private FdeCommand command;

    @Override
    public void run() {
      CommandLine.usage(this, System.out);
    }

    private Path database() {
      return command.database();
    }

    private static FdeStore.Fde requireFde(Sqlite db, String handle) {
      return new FdeStore(db)
          .byHandle(handle)
          .orElseThrow(() -> new IllegalArgumentException("Unknown FDE '" + handle + "'."));
    }

    static String noMatchMessage(
        String handle,
        String prefix,
        List<WebauthnCredentialStore.Credential> credentials,
        OperatorCommand operator) {
      if (credentials.isEmpty()) {
        return "'"
            + handle
            + "' has no passkeys. Enroll one with '"
            + operator.sail("fde enroll " + handle)
            + "'.";
      }
      return "No passkey of '"
          + handle
          + "' matches '"
          + prefix
          + "'. Registered passkeys:\n"
          + candidateLines(credentials);
    }

    static String ambiguousMessage(
        String handle, String prefix, List<WebauthnCredentialStore.Credential> candidates) {
      return "'"
          + prefix
          + "' matches "
          + candidates.size()
          + " passkeys of '"
          + handle
          + "'; use a longer prefix:\n"
          + candidateLines(candidates);
    }

    private static String candidateLines(List<WebauthnCredentialStore.Credential> credentials) {
      return credentials.stream()
          .map(
              credential ->
                  "    "
                      + Passkeys.encodeId(credential.credentialId())
                      + "  "
                      + Passkeys.displayLabel(credential))
          .collect(Collectors.joining("\n"));
    }

    @Command(
        name = "list",
        description = "List an FDE's registered passkeys.",
        mixinStandardHelpOptions = true)
    static final class ListPasskeys implements Runnable {

      @Parameters(index = "0", description = "FDE handle.")
      private String handle;

      @ParentCommand private Passkey passkey;

      @Override
      public void run() {
        CliCommand.run(
            () -> {
              var operator = operator();
              try (var db = Sqlite.open(passkey.database())) {
                var fde = requireFde(db, handle);
                var credentials = new WebauthnCredentialStore(db).listForFde(fde.id());
                if (credentials.isEmpty()) {
                  System.out.println(noPasskeys(handle, operator));
                  return;
                }
                Banner.printFdePasskeyTable(credentials, handle, System.out, Ansi.AUTO);
              }
            });
      }
    }

    @Command(
        name = "rm",
        description =
            "Revoke one of an FDE's passkeys by credential id prefix. Sessions it minted stay"
                + " valid unless --revoke-sessions is passed.",
        mixinStandardHelpOptions = true)
    static final class Remove implements Runnable {

      @Parameters(index = "0", description = "FDE handle.")
      private String handle;

      @Option(
          names = "--credential",
          required = true,
          description = "Credential id or an unambiguous prefix; see fde passkey list <handle>.")
      private String credential;

      @Option(
          names = "--revoke-sessions",
          description = "Also end the FDE's active web sessions (the lost-device case).")
      private boolean revokeSessions;

      @ParentCommand private Passkey passkey;

      @Override
      public void run() {
        CliCommand.run(
            () -> {
              var operator = operator();
              try (var db = Sqlite.open(passkey.database())) {
                var fde = requireFde(db, handle);
                var store = new WebauthnCredentialStore(db);
                var credentials = store.listForFde(fde.id());
                var match =
                    switch (Passkeys.resolveByPrefix(credentials, credential)) {
                      case Passkeys.Match m -> m.credential();
                      case Passkeys.NotFound _ ->
                          throw new IllegalArgumentException(
                              noMatchMessage(handle, credential, credentials, operator));
                      case Passkeys.Ambiguous a ->
                          throw new IllegalArgumentException(
                              ambiguousMessage(handle, credential, a.candidates()));
                    };
                store.delete(match.credentialId());
                System.out.println(
                    Ansi.AUTO.string(
                        "  @|green ✓|@ Revoked passkey '"
                            + Passkeys.displayLabel(match)
                            + "' ("
                            + Passkeys.shortId(match.credentialId())
                            + ") of "
                            + handle));
                if (revokeSessions) {
                  var revoked = new AuthSessionStore(db).revokeForFde(fde.id());
                  System.out.println(
                      Ansi.AUTO.string(
                          "  @|green ✓|@ Revoked "
                              + revoked
                              + " active web session(s) of "
                              + handle));
                } else {
                  System.out.println(
                      Ansi.AUTO.string(
                          "  @|faint Sessions this passkey minted stay valid until they expire;"
                              + " pass --revoke-sessions to end them now.|@"));
                }
                if (credentials.size() == 1) {
                  System.out.println(Ansi.AUTO.string(noPasskeysLeft(handle, operator)));
                }
              }
            });
      }
    }
  }
}
