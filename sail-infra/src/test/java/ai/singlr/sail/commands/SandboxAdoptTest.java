/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.store.ActiveChannelThreads;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.function.Function;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Unit tests for {@link SandboxAdopt} and {@link ai.singlr.sail.store.SandboxAdoption}. */
class SandboxAdoptTest {

  @TempDir Path tempDir;

  private Sqlite db;
  private StreamLog streamLog;
  private FdeStore fdes;
  private ChannelStore channels;
  private ThreadStore threads;
  private String udayId;
  private String channelId;
  private Path locks;

  @BeforeEach
  void setUp() throws Exception {
    db = Sqlite.open(tempDir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    streamLog = new StreamLog(db, StreamLog.Listener.NONE);
    fdes = new FdeStore(db);
    channels = new ChannelStore(db, streamLog);
    threads = new ThreadStore(db, streamLog);
    udayId = fdes.add("uday", "Uday", "uday@example.com", "admin").id();
    channelId = channels.createChannel(udayId, "ch-eng", "engineering").value().id();
    locks = Files.createDirectories(tempDir.resolve("locks"));
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void adoptsRunningContainerIdempotentlyAndSyncsIncusLabels() throws Exception {
    var setCalls = new ArrayList<List<String>>();
    var instJson =
        """
        {
          "name": "sail-dev",
          "type": "container",
          "status": "Running",
          "config": {
            "user.sail.project": "sail",
            "user.sail.workspace": "dev",
            "user.sail.ready": "true",
            "user.sail.owner": "uday",
            "user.sail.owner_id": "%s",
            "user.sail.template": "v3"
          }
        }"""
            .formatted(udayId);
    var fakeShell =
        stubShell(
            cmd -> {
              if (cmd.size() >= 3
                  && "query".equals(cmd.get(1))
                  && "/1.0/instances/sail-dev".equals(cmd.get(2))) {
                return new ShellExec.Result(0, instJson, "");
              }
              if (cmd.size() >= 3 && "config".equals(cmd.get(1)) && "set".equals(cmd.get(2))) {
                setCalls.add(List.copyOf(cmd));
                return new ShellExec.Result(0, "", "");
              }
              return new ShellExec.Result(1, "", "unexpected cmd: " + cmd);
            });

    var adopt = new SandboxAdopt(db, streamLog, fakeShell, locks);
    var first = adopt.adopt("sail-dev", "engineering", null, "Sail Main Workspace");
    assertFalse(first.alreadyAdopted());
    assertEquals("sail", first.project());
    assertEquals("dev", first.workspace());
    assertEquals(channelId, first.channelId());
    assertEquals(udayId, first.ownerId());
    assertEquals(ComputerStore.State.RUNNING, first.state());
    assertEquals(1, setCalls.size());
    assertTrue(setCalls.getFirst().contains("user.sail.thread=" + first.threadId()));
    assertTrue(setCalls.getFirst().contains("user.sail.owner_id=" + udayId));

    // Verify private keep_alive thread appears in terminalThreads!
    var termThreads = ActiveChannelThreads.terminalThreads(threads, udayId).value();
    assertEquals(1, termThreads.size());
    var t = termThreads.getFirst().thread();
    assertEquals(first.threadId(), t.id());
    assertEquals(ThreadStore.Visibility.RESTRICTED, t.visibility());
    assertEquals("Sail Main Workspace", t.title());
    assertTrue(t.computer().keepAlive());
    assertEquals(ComputerStore.State.RUNNING, t.computer().state());

    // Re-running is idempotent and creates no duplicate thread.
    var second = adopt.adopt("sail-dev", "engineering", null, null);
    assertTrue(second.alreadyAdopted());
    assertEquals(first.threadId(), second.threadId());
    assertEquals(1, ActiveChannelThreads.terminalThreads(threads, udayId).value().size());

    // Conflicting --channel or --owner on an already-adopted container is rejected!
    var otherChannel = channels.createChannel(udayId, "ch-ops", "ops").value().id();
    assertThrows(IllegalArgumentException.class, () -> adopt.adopt("sail-dev", "ops", null, null));
    var bobId = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    channels.addMember(udayId, channelId, bobId);
    assertThrows(
        IllegalArgumentException.class, () -> adopt.adopt("sail-dev", "engineering", "bob", null));

    // Non-member owner is rejected for a new container.
    var outsider = fdes.add("eve", "Eve", "eve@example.com", "member").id();
    assertThrows(
        IllegalArgumentException.class,
        () ->
            ai.singlr.sail.store.SandboxAdoption.adopt(
                db,
                streamLog,
                otherChannel,
                outsider,
                "sail",
                "newbox",
                "New Box",
                null,
                ComputerStore.State.RUNNING));

    // Promoting an existing keep_alive=0 thread emits a computer.changed event.
    var regularThread =
        threads
            .createThread(
                udayId,
                channelId,
                "th-reg",
                "Regular",
                "hi",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();
    db.execute(
        "INSERT INTO thread_computers"
            + " (thread_id, project, workspace, state, shared, keep_alive, since)"
            + " VALUES (?1, 'sail', 'promo', 'running', 0, 0, 100)",
        regularThread);
    var beforeEvents =
        db.queryOne(
                "SELECT COUNT(*) FROM stream_events"
                    + " WHERE type = 'computer.changed' AND thread_id = ?1",
                row -> row.integer(0),
                regularThread)
            .orElse(0L);
    var promoted =
        ai.singlr.sail.store.SandboxAdoption.adopt(
            db,
            streamLog,
            "engineering",
            "uday",
            "sail",
            "promo",
            "Regular",
            null,
            ComputerStore.State.RUNNING);
    assertTrue(promoted.alreadyAdopted());
    assertEquals(regularThread, promoted.threadId());
    var afterEvents =
        db.queryOne(
                "SELECT COUNT(*) FROM stream_events"
                    + " WHERE type = 'computer.changed' AND thread_id = ?1",
                row -> row.integer(0),
                regularThread)
            .orElse(0L);
    assertEquals(beforeEvents + 1, afterEvents);
    assertTrue(threads.thread(udayId, regularThread).value().computer().keepAlive());
  }

  @Test
  void refusesMissingUppercaseTemplateOrSpecContainer() {
    var adopt =
        new SandboxAdopt(
            db,
            streamLog,
            stubShell(cmd -> new ShellExec.Result(1, "", "Error: not found")),
            locks);
    assertThrows(
        IllegalArgumentException.class,
        () -> adopt.adopt("UpperCaseBox", "engineering", "uday", null));
    assertThrows(
        IllegalArgumentException.class,
        () -> adopt.adopt("missing-box", "engineering", "uday", null));

    var tmplJson =
        """
        {"name": "sail--tmpl", "type": "container", "status": "Stopped",
          "config": {"user.sail.template.of": "sail"}}""";
    var adoptTmpl =
        new SandboxAdopt(
            db, streamLog, stubShell(cmd -> new ShellExec.Result(0, tmplJson, "")), locks);
    assertThrows(
        IllegalArgumentException.class,
        () -> adoptTmpl.adopt("sail--tmpl", "engineering", "uday", null));

    var specJson =
        """
        {"name": "sail-spec1", "type": "container", "status": "Running",
          "config": {"user.sail.project": "sail", "user.sail.workspace": "spec1", "user.sail.spec": "sp-1"}}""";
    var adoptSpec =
        new SandboxAdopt(
            db, streamLog, stubShell(cmd -> new ShellExec.Result(0, specJson, "")), locks);
    assertThrows(
        IllegalArgumentException.class,
        () -> adoptSpec.adopt("sail-spec1", "engineering", "uday", null));
  }

  private static ShellExec stubShell(Function<List<String>, ShellExec.Result> handler) {
    return new ShellExec() {
      @Override
      public Result exec(List<String> command) {
        return handler.apply(command);
      }

      @Override
      public Result exec(List<String> command, Path workDir, Duration timeout) {
        return handler.apply(command);
      }

      @Override
      public boolean isDryRun() {
        return false;
      }
    };
  }
}
