/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.auth.Passkeys;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.AuthorizedKeysSync;
import ai.singlr.sail.engine.CliOperator;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.ssh.SshPublicKey;
import ai.singlr.sail.ssh.TestSshKeys;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.EnrollmentTicketStore;
import ai.singlr.sail.store.FdeSshKeyStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import ai.singlr.sail.store.WebauthnCredentialStore;
import ai.singlr.sail.webauthn.RegisteredCredential;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.function.Function;
import java.util.regex.Pattern;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import picocli.CommandLine;

class FdeCommandTest {

  private static final SshPublicKey LAPTOP =
      SshPublicKey.parse(TestSshKeys.ed25519("laptop", "me@mac"));

  private static final Pattern ENROLLED =
      Pattern.compile(
          "  ✓ Enrollment ticket for ada \\(expires \\d{4}-\\d\\d-\\d\\dT[0-9:.]+Z\\)\\. In the"
              + " Sail app:");

  private static final String TICKET_LINE = "    Enrollment ticket  ";

  @TempDir Path tempDir;

  private final PrintStream originalOut = System.out;
  private final PrintStream originalErr = System.err;
  private final ByteArrayOutputStream out = new ByteArrayOutputStream();
  private final ByteArrayOutputStream err = new ByteArrayOutputStream();
  private String refusal;
  private Exception refused;
  private String handle = "ada";

  @BeforeEach
  void setUp() throws IOException {
    System.setOut(new PrintStream(out, true, StandardCharsets.UTF_8));
    System.setErr(new PrintStream(err, true, StandardCharsets.UTF_8));
    try (var db = Sqlite.open(tempDir.resolve("sail.db"))) {
      new SchemaManager(db).migrate();
    }
  }

  @AfterEach
  void restoreStreams() {
    System.setOut(originalOut);
    System.setErr(originalErr);
    ConsoleStub.restore();
  }

  private <T> T inDb(Function<Sqlite, T> work) {
    try (var db = Sqlite.open(tempDir.resolve("sail.db"))) {
      return work.apply(db);
    }
  }

  private int fde(String... args) {
    out.reset();
    refusal = null;
    return fdeCommand().execute(args);
  }

  private FdeCommand.Box box() {
    return new FdeCommand.Box(
        tempDir.resolve("sail.db"),
        handle,
        apiListening(),
        new ScriptedShellExecutor(new ShellExec.Result(0, "[]", "")));
  }

  private CommandLine fdeCommand() {
    var command =
        SailCommandLine.of(
            new FdeCommand(this::box),
            () -> inDb(db -> CliOperator.of(box().handle(), new FdeStore(db))));
    command.setExecutionExceptionHandler(
        (failure, line, parsed) -> {
          refusal = failure.getMessage();
          refused =
              failure instanceof CliCommand.Printed printed
                  ? (Exception) printed.getCause()
                  : failure;
          return 1;
        });
    return command;
  }

  private Path apiListening() {
    return tempDir.resolve("api.listening");
  }

  private boolean valid(String ticket) {
    return inDb(db -> new EnrollmentTicketStore(db).validate(ticket)).isPresent();
  }

  private List<String> printed() {
    return out.toString(StandardCharsets.UTF_8).lines().toList();
  }

  private void catalog(String... projects) {
    inDb(
        db -> {
          Acting.system(
              () -> {
                for (var project : projects) {
                  new ProjectStore(db).upsert(TestDefinitions.named(project));
                }
              });
          return null;
        });
  }

  private List<String> credentialsOf(String fdeHandle) {
    return inDb(
        db ->
            db.query(
                """
                SELECT 'fde ' || id FROM fdes WHERE handle = ?1
                UNION ALL SELECT 'token ' || t.token_hash FROM api_tokens t
                  JOIN fdes f ON f.id = t.fde_id WHERE f.handle = ?1
                UNION ALL SELECT 'session ' || s.token_hash FROM sessions s
                  JOIN fdes f ON f.id = s.fde_id WHERE f.handle = ?1
                UNION ALL SELECT 'passkey ' || w.label FROM webauthn_credentials w
                  JOIN fdes f ON f.id = w.fde_id WHERE f.handle = ?1
                UNION ALL SELECT 'key ' || k.fingerprint FROM fde_ssh_keys k
                  JOIN fdes f ON f.id = k.fde_id WHERE f.handle = ?1""",
                row -> row.text(0),
                fdeHandle));
  }

  private String scopeColumnOf(String fdeHandle) {
    return inDb(
        db ->
            db.queryOne("SELECT scope FROM fdes WHERE handle = ?", row -> row.text(0), fdeHandle)
                .orElseThrow());
  }

  private List<String> grantRows() {
    return inDb(
        db ->
            db.query(
                "SELECT f.handle || ' ' || g.project FROM project_grants g JOIN fdes f"
                    + " ON f.id = g.fde_id ORDER BY 1",
                row -> row.text(0)));
  }

  private static WebauthnCredentialStore.Credential credential(String name, String label) {
    return new WebauthnCredentialStore.Credential(
        name.getBytes(StandardCharsets.UTF_8),
        "fde-1",
        new byte[] {1},
        -7,
        0,
        null,
        false,
        false,
        label,
        Instant.parse("2026-07-06T00:00:00Z"),
        null);
  }

  @Test
  void aRemovalWithNoTerminalToConfirmOnIsRefusedAndKeepsTheFdeAndItsKeys() {
    assertEquals(0, fde("add", "bob", "--key", LAPTOP.line()), refusal);
    ConsoleStub.answering("", false);

    assertEquals(1, fde("rm", "bob"));

    assertEquals("Not removed: no terminal to confirm on. Re-run with --force.", refusal);
    assertEquals(List.of(), printed());
    var bob = inDb(db -> new FdeStore(db).byHandle("bob")).orElseThrow();
    assertEquals(1, inDb(db -> new FdeSshKeyStore(db).listForFde(bob.id())).size());
  }

  @Test
  void aRemovalAnsweredWithAnEmptyLineOnATerminalIsAbortedAndExitsNonZero() {
    inDb(db -> new FdeStore(db).add("bob", null, null, "member"));
    ConsoleStub.answering("\n", true);

    assertEquals(1, fde("rm", "bob"));

    assertEquals("Aborted.", refusal);
    assertEquals(List.of("  Remove FDE 'bob' and revoke all its credentials? [y/N] "), printed());
    assertTrue(inDb(db -> new FdeStore(db).byHandle("bob")).isPresent());
  }

  @Test
  void aRemovalAnsweredYesOnATerminalRemoves() {
    inDb(db -> new FdeStore(db).add("bob", null, null, "member"));
    ConsoleStub.answering("y\n", true);

    assertEquals(0, fde("rm", "bob"), refusal);

    assertTrue(inDb(db -> new FdeStore(db).byHandle("bob")).isEmpty());
  }

  @Test
  void removingAnFdeRevokesItsCredentials() {
    inDb(db -> new FdeStore(db).add("bob", null, null, "member"));

    assertEquals(0, fde("rm", "bob", "--force"), refusal);

    assertTrue(printed().getFirst().contains("FDE removed: bob"), printed().toString());
    assertEquals(1, fde("rm", "bob", "--force"));
    assertEquals("Unknown FDE 'bob'.", refusal);
  }

  @Test
  void anFdeAddedScopedSeesNothingUntilGrantedAndGrantsAreIdempotent() {
    catalog("alpha", "beta");

    assertEquals(0, fde("add", "nia", "--scoped"));
    assertEquals(
        List.of("  ✓ FDE added: nia (member, scoped: grant projects with 'sail fde grant')"),
        printed());
    assertEquals(0, fde("add", "uma"));
    assertEquals(List.of("  ✓ FDE added: uma (member)"), printed());
    assertEquals(ProjectScope.of(List.of()), inDb(db -> new FdeStore(db).scopeOf("nia")));
    assertEquals(ProjectScope.all(), inDb(db -> new FdeStore(db).scopeOf("uma")));

    assertEquals(0, fde("grant", "nia", "alpha", "--dry-run"));
    assertEquals(ProjectScope.of(List.of()), inDb(db -> new FdeStore(db).scopeOf("nia")));

    assertEquals(0, fde("grant", "nia", "alpha"));
    assertEquals(0, fde("grant", "nia", "alpha"));
    assertEquals(List.of("  nia already holds alpha; nothing to do."), printed());
    assertEquals(0, fde("grant", "nia", "beta", "--json"));
    assertEquals(
        List.of(
            "{\"handle\": \"nia\", \"project\": \"beta\", \"granted\": true, \"dry_run\":"
                + " false, \"projects\": [\"alpha\", \"beta\"]}"),
        printed());

    assertEquals(0, fde("list"));
    var table = String.join("\n", printed());
    assertTrue(table.contains("SCOPE"), table);
    assertTrue(table.contains("2: alpha, beta"), table);
    assertTrue(table.lines().anyMatch(line -> line.contains("uma") && line.contains("all")), table);

    assertEquals(0, fde("revoke", "nia", "alpha", "--dry-run", "--json"));
    assertEquals(
        List.of(
            "{\"handle\": \"nia\", \"project\": \"alpha\", \"revoked\": true, \"dry_run\":"
                + " true, \"projects\": [\"alpha\", \"beta\"]}"),
        printed());
    assertEquals(0, fde("revoke", "nia", "alpha"));
    assertEquals(0, fde("revoke", "nia", "alpha"));
    assertEquals(List.of("  nia does not hold alpha; nothing to do."), printed());
    assertEquals(0, fde("revoke", "nia", "beta", "--dry-run"));
    assertEquals(ProjectScope.of(List.of("beta")), inDb(db -> new FdeStore(db).scopeOf("nia")));
  }

  @Test
  void aGrantNamesAScopedFdeAndAProjectInTheCatalog() {
    catalog("alpha");
    assertEquals(0, fde("add", "nia", "--scoped"));
    assertEquals(0, fde("add", "uma"));

    assertEquals(1, fde("grant", "nia", "ghost"));
    assertEquals("Unknown project 'ghost'. List the catalog with 'sail project list'.", refusal);
    assertEquals(1, fde("grant", "nobody", "alpha"));
    assertEquals("Unknown FDE 'nobody'.", refusal);
    assertEquals(1, fde("grant", "uma", "alpha"));
    assertEquals(
        "FDE 'uma' sees every project, so there is nothing to grant or revoke. Scope it first"
            + " with 'sail fde update uma --scoped'.",
        refusal);
    assertEquals(
        List.of(
            "FDE 'uma' sees every project, so there is nothing to grant or revoke. Scope it first"
                + " with 'sudo sail fde update uma --scoped'."),
        CliCommand.lines(refused, OperatorCommand.SUDO),
        "read through sudo on a system box");
    assertEquals(1, fde("add", "root", "--role", "admin", "--scoped"));
    assertEquals(
        "FDE 'root' cannot be both scoped and an admin: an admin edits the roster, and so could"
            + " grant itself any project. Scope a member or a viewer.",
        refusal);
    handle = "uma";
    var own =
        "FDE 'uma' is this box's own and acts as an admin here, so it cannot be scoped. Scope a"
            + " member or a viewer.";
    assertEquals(1, fde("grant", "uma", "alpha"));
    assertEquals(own, refusal);
    assertEquals(1, fde("add", "uma", "--scoped"), "an FDE already added is told the same");
    assertEquals(own, refusal);
    assertEquals(0, fde("grant", "nia", "alpha", "--dry-run"), "another FDE is granted as before");
    handle = null;
    assertTrue(
        inDb(db -> new FdeStore(db).byHandle("root")).isEmpty(), "the refused add left no FDE");
    assertEquals(1, fde("grant", "nia", "Not/A/Name"));
    assertEquals(
        "Invalid project name: 'Not/A/Name'. Must match [a-z0-9][a-z0-9-]*, max 63 characters.",
        refusal);
    assertEquals(1, fde("revoke", "Bad Handle", "alpha"));
    assertEquals(0, fde("revoke", "nia", "ghost"), "a project since pruned is still revocable");
    assertEquals(ProjectScope.of(List.of()), inDb(db -> new FdeStore(db).scopeOf("nia")));
  }

  @Test
  void anUnscopedMemberIsNarrowedInPlaceKeepingItsIdAndEveryCredential() {
    catalog("acme", "beta", "demo");
    assertEquals(0, fde("add", "client", "--key", LAPTOP.line()));
    inDb(
        db -> {
          var id = new FdeStore(db).byHandle("client").orElseThrow().id();
          new TokenStore(db).create("cli-client", "member", id, null);
          new AuthSessionStore(db).create(id, Duration.ofHours(1));
          new WebauthnCredentialStore(db)
              .save(
                  new RegisteredCredential(
                      new byte[] {7}, new byte[] {1}, -7, 0, null, false, false),
                  id,
                  "laptop");
          return null;
        });
    var credentials = credentialsOf("client");
    assertEquals(5, credentials.size(), credentials.toString());

    assertEquals(0, fde("update", "client", "--scoped", "--grant", "acme"));

    assertEquals(ProjectScope.of(List.of("acme")), inDb(db -> new FdeStore(db).scopeOf("client")));
    assertEquals(credentials, credentialsOf("client"));

    assertEquals(0, fde("update", "client", "--scoped", "--grant", "acme"));
    assertEquals(List.of("  client is already scoped to acme; nothing to do."), printed());
    assertEquals(List.of("client acme"), grantRows());
  }

  @Test
  void aNarrowingNamingAProjectOutsideTheCatalogWritesNothing() {
    catalog("acme");
    assertEquals(0, fde("add", "client"));

    assertEquals(1, fde("update", "client", "--scoped", "--grant", "acme,nope"));

    assertEquals("Unknown project 'nope'. List the catalog with 'sail project list'.", refusal);
    assertEquals("all", scopeColumnOf("client"));
    assertEquals(List.of(), grantRows());
  }

  @Test
  void neitherThisBoxsOwnFdeNorAnAdminIsEverNarrowed() {
    catalog("acme");
    for (var member : List.of("uday", "bob")) {
      assertEquals(0, fde("add", member));
    }
    assertEquals(0, fde("add", "ada", "--role", "admin"));
    handle = "uday";

    assertEquals(1, fde("update", "uday", "--scoped", "--grant", "acme"));
    assertEquals(
        "FDE 'uday' is this box's own and acts as an admin here, so it cannot be scoped. Scope a"
            + " member or a viewer.",
        refusal);
    var scopedAdmin =
        "cannot be both scoped and an admin: an admin edits the roster, and so could grant"
            + " itself any project. Scope a member or a viewer.";
    assertEquals(1, fde("update", "ada", "--scoped"));
    assertEquals("FDE 'ada' " + scopedAdmin, refusal);
    assertEquals(1, fde("update", "bob", "--scoped", "--role", "admin"));
    assertEquals("FDE 'bob' " + scopedAdmin, refusal);

    for (var each : List.of("uday", "ada", "bob")) {
      assertEquals("all", scopeColumnOf(each));
    }
    assertEquals("member", inDb(db -> new FdeStore(db).byHandle("bob").orElseThrow().role()));
    assertEquals(List.of(), grantRows());
  }

  @Test
  void aDryRunNarrowingSaysWhatTheRealOneDoesAndLeavesTheDatabase() {
    catalog("acme", "beta");
    assertEquals(0, fde("add", "client"));

    assertEquals(0, fde("update", "client", "--scoped", "--grant", "acme", "--dry-run", "--json"));

    assertEquals(
        List.of(
            "{\"handle\": \"client\", \"scope\": \"granted\", \"projects\": [\"acme\"],"
                + " \"changed\": true, \"dry_run\": true}"),
        printed());
    assertEquals("all", scopeColumnOf("client"));
    assertEquals(List.of(), grantRows());

    assertEquals(0, fde("update", "client", "--scoped", "--grant", "acme", "--json"));
    assertEquals(
        List.of(
            "{\"handle\": \"client\", \"scope\": \"granted\", \"projects\": [\"acme\"],"
                + " \"changed\": true, \"dry_run\": false}"),
        printed());
    assertEquals(0, fde("update", "client", "--scoped", "--dry-run"));
    assertEquals(List.of("  client is already scoped to acme; nothing to do."), printed());
  }

  @Test
  void aWideningForgetsTheGrantsSoALaterNarrowingGrantsOnlyWhatItNames() {
    catalog("acme", "beta");
    assertEquals(0, fde("add", "client", "--scoped"));
    assertEquals(0, fde("grant", "client", "acme"));

    assertEquals(0, fde("update", "client", "--unscoped", "--dry-run"));
    assertEquals(List.of("client acme"), grantRows());

    assertEquals(0, fde("update", "client", "--unscoped"));
    assertEquals("all", scopeColumnOf("client"));
    assertEquals(List.of(), grantRows());
  }

  @Test
  void updateChangesOnlyWhatIsPassedAndRefusesAnEmptyOrUnknownEdit() {
    assertEquals(0, fde("add", "ada", "--name", "Ada", "--email", "ada@example.com"));

    assertEquals(0, fde("update", "ada", "--role", "admin"));

    assertEquals(List.of("  ✓ Updated ada (admin)"), printed());
    var updated = inDb(db -> new FdeStore(db).byHandle("ada").orElseThrow());
    assertEquals("admin", updated.role());
    assertEquals("Ada", updated.displayName());
    assertEquals("ada@example.com", updated.email());
    assertEquals(1, fde("update", "ada"));
    assertEquals(
        "Nothing to update. Pass --name, --email, --role, --scoped (with --grant) or --unscoped.",
        refusal);
    assertEquals(1, fde("update", "ghost", "--role", "admin"));
    assertEquals("Unknown FDE 'ghost'.", refusal);
  }

  @Test
  void keyVerbsRegisterListAndRemoveAnFdesKeysOnThisBox() {
    var desk = SshPublicKey.parse(TestSshKeys.ed25519("desk", "me@desk"));
    assertEquals(0, fde("add", "ada"));

    assertEquals(0, fde("key", "list"));
    assertEquals(List.of("  No SSH keys. Register one with 'sail fde key add'."), printed());

    assertEquals(0, fde("key", "add", "ada", LAPTOP.line()));
    assertEquals("  ✓ Registered key for ada: " + LAPTOP.fingerprint(), printed().getFirst());
    assertEquals(1, fde("key", "add", "ada", LAPTOP.line()));
    assertEquals("That key (" + LAPTOP.fingerprint() + ") is already registered.", refusal);
    assertEquals(1, fde("key", "add", "ghost", desk.line()));
    assertEquals("Unknown FDE 'ghost'. Add it with 'sail fde add ghost'.", refusal);

    assertEquals(0, fde("key", "list", "ada"));
    assertTrue(printed().stream().anyMatch(line -> line.contains(LAPTOP.fingerprint())));
    assertEquals(1, fde("key", "list", "ghost"));
    assertEquals("Unknown FDE 'ghost'.", refusal);

    assertEquals(0, fde("key", "add", "ada", desk.line()));
    assertEquals(0, fde("key", "rm", "ada"));
    assertEquals(
        List.of(
            "  'ada' has 2 keys; specify one:",
            "    sail fde key rm " + LAPTOP.fingerprint(),
            "    sail fde key rm " + desk.fingerprint()),
        printed());
    assertEquals(0, fde("key", "rm", desk.fingerprint()));
    assertEquals("  ✓ Removed key " + desk.fingerprint(), printed().getFirst());
    assertEquals(0, fde("key", "rm", "ada"));
    assertEquals("  ✓ Removed key " + LAPTOP.fingerprint(), printed().getFirst());
    assertEquals(List.of(), inDb(db -> new FdeSshKeyStore(db).list()));

    assertEquals(0, fde("key", "rm", "ada"));
    assertEquals(List.of("  ⚠ No SSH keys registered for 'ada'."), printed());
    assertEquals(0, fde("key", "rm", "SHA256:nope"));
    assertEquals(List.of("  ⚠ No key with fingerprint SHA256:nope"), printed());
    assertEquals(1, fde("key", "rm", "ghost"));
    assertEquals(
        "'ghost' is neither a known FDE handle nor a SHA256: fingerprint. See 'sail fde key"
            + " list'.",
        refusal);
  }

  @Test
  void passkeyVerbsListAndRevokeAnFdesPasskeysAndOptionallyItsSessions() {
    assertEquals(0, fde("add", "ada"));
    var fdeId = inDb(db -> new FdeStore(db).byHandle("ada").orElseThrow().id());
    var id = "alpha".getBytes(StandardCharsets.UTF_8);

    assertEquals(0, fde("passkey", "list", "ada"));
    assertEquals(
        List.of("  No passkeys for 'ada'. Enroll one with 'sail fde enroll ada'."), printed());
    assertEquals(1, fde("passkey", "list", "ghost"));
    assertEquals("Unknown FDE 'ghost'.", refusal);

    inDb(
        db -> {
          new WebauthnCredentialStore(db)
              .save(
                  new RegisteredCredential(id, new byte[] {1}, -7, 0, null, false, false),
                  fdeId,
                  "macbook");
          return new AuthSessionStore(db).create(fdeId, Duration.ofHours(1));
        });
    assertEquals(0, fde("passkey", "list", "ada"));
    assertTrue(printed().stream().anyMatch(line -> line.contains("macbook")), printed().toString());

    assertEquals(1, fde("passkey", "rm", "ada", "--credential", "zz"));
    assertEquals(
        FdeCommand.Passkey.noMatchMessage(
            "ada",
            "zz",
            inDb(db -> new WebauthnCredentialStore(db).listForFde(fdeId)),
            OperatorCommand.PLAIN),
        refusal);

    assertEquals(
        0, fde("passkey", "rm", "ada", "--credential", Passkeys.encodeId(id), "--revoke-sessions"));

    assertEquals(
        List.of(
            "  ✓ Revoked passkey 'macbook' (" + Passkeys.shortId(id) + ") of ada",
            "  ✓ Revoked 1 active web session(s) of ada",
            "  'ada' has no passkeys left. Re-enroll with 'sail fde enroll ada'."),
        printed());
    assertEquals(List.of(), inDb(db -> new WebauthnCredentialStore(db).listForFde(fdeId)));
  }

  @Test
  void passkeyNoMatchMessageListsRegisteredCredentials() {
    var credentials = List.of(credential("alpha", "macbook"), credential("bravo", null));
    var message =
        FdeCommand.Passkey.noMatchMessage("uday", "zz", credentials, OperatorCommand.PLAIN);
    assertTrue(message.contains("No passkey of 'uday' matches 'zz'"));
    assertTrue(message.contains(Passkeys.encodeId("alpha".getBytes(StandardCharsets.UTF_8))));
    assertTrue(message.contains("macbook"));
    assertTrue(message.contains("passkey · 2026-07-06"), "unlabeled rows show the default label");
  }

  @Test
  void passkeyNoMatchMessagePointsAtEnrollWhenNoneRegistered() {
    var message = FdeCommand.Passkey.noMatchMessage("uday", "zz", List.of(), OperatorCommand.PLAIN);
    assertTrue(message.contains("'uday' has no passkeys"));
    assertTrue(message.contains("sail fde enroll uday"));
  }

  @Test
  void enrollSaysTheControlPlaneAndTheTicketTheAppAsksForAndNoLink() throws IOException {
    Files.writeString(apiListening(), "100.84.93.13:7443");
    assertEquals(0, fde("add", "ada"));

    assertEquals(0, fde("enroll", "ada"));
    var lines = printed();
    assertEquals(3, lines.size());
    assertTrue(
        ENROLLED.matcher(lines.get(0)).matches(), "the first line says whose and until when");
    assertEquals("    Control plane      http://100.84.93.13:7443", lines.get(1));
    assertTrue(lines.get(2).startsWith(TICKET_LINE));
    assertTrue(valid(lines.get(2).substring(TICKET_LINE.length())), "the ticket printed is minted");
    assertTrue(lines.stream().noneMatch(line -> line.contains("/enroll")), "no link is printed");

    assertEquals(0, fde("enroll", "ada", "--json"));
    var json = YamlUtil.parseMap(out.toString(StandardCharsets.UTF_8));
    assertEquals(
        List.of("ticket", "fde", "expires_at", "control_plane"), List.copyOf(json.keySet()));
    assertEquals("http://100.84.93.13:7443", json.get("control_plane"));
    assertEquals("ada", json.get("fde"));
    assertTrue(valid((String) json.get("ticket")), "the ticket in the JSON is the one minted");
  }

  @Test
  void enrollWithNoBoundPrivateApiSaysTheTicketAndThatTheAddressIsNeededToo() {
    assertEquals(0, fde("add", "ada"));

    assertEquals(0, fde("enroll", "ada"));
    var lines = printed();
    assertEquals(3, lines.size());
    assertTrue(
        ENROLLED.matcher(lines.get(0)).matches(), "the first line says whose and until when");
    assertTrue(valid(lines.get(1).substring(TICKET_LINE.length())), "the ticket printed is minted");
    assertEquals("  The app also needs the control plane's address.", lines.get(2));

    assertEquals(0, fde("enroll", "ada", "--json"));
    assertEquals(
        List.of("ticket", "fde", "expires_at"),
        List.copyOf(YamlUtil.parseMap(out.toString(StandardCharsets.UTF_8)).keySet()));
  }

  @Test
  void passkeyAmbiguousMessageListsEveryCandidate() {
    var candidates = List.of(credential("alpha-one", "a"), credential("alpha-two", "b"));
    var message = FdeCommand.Passkey.ambiguousMessage("uday", "YWxwaGE", candidates);
    assertTrue(message.contains("'YWxwaGE' matches 2 passkeys of 'uday'"));
    assertTrue(message.contains("use a longer prefix"));
    assertTrue(
        message.contains(Passkeys.encodeId("alpha-one".getBytes(StandardCharsets.UTF_8))),
        "candidates list full ids so one is always copy-pasteable");
    assertTrue(message.contains(Passkeys.encodeId("alpha-two".getBytes(StandardCharsets.UTF_8))));
  }

  @Test
  void aKeyChangeByANonRootCallerIsToldToSyncWithSudo() {
    assertEquals(
        "  @|faint Run 'sudo sail host keys sync' to apply.|@",
        FdeCommand.keysOutcome(new AuthorizedKeysSync.NeedsRoot(), OperatorCommand.UNPRIVILEGED));
  }

  @Test
  void anUnprovisionedHostIsToldItsRootOnlyRemedyPlainOnlyByRootLoggedInDirectly() {
    assertEquals(
        "  @|faint SSH-key login is not provisioned on this host. Run 'sail host ssh-identity' to"
            + " enable it.|@",
        FdeCommand.keysOutcome(new AuthorizedKeysSync.NotProvisioned(), OperatorCommand.PLAIN));
    assertEquals(
        "  @|faint SSH-key login is not provisioned on this host. Run 'sudo sail host"
            + " ssh-identity' to enable it.|@",
        FdeCommand.keysOutcome(
            new AuthorizedKeysSync.NotProvisioned(), OperatorCommand.UNPRIVILEGED));
  }

  @Test
  void aBoxWithNoFdeListsNone() {
    assertEquals(0, fde("list"));
    assertFalse(printed().isEmpty());
  }
}
