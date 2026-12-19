/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermission;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class SessionMetaTest {

  @TempDir Path dir;

  private static SessionMeta sample() {
    return new SessionMeta(
        new PtySession.Origin(
            "s1", "inst-1", "uday", "acme", "design-talk", List.of("claude", "--resume")),
        "/home/dev/workspace",
        132,
        43,
        "uday",
        7,
        4242,
        1_700_000_000_000L,
        "0.42.0",
        true);
  }

  @Test
  void everyFieldRoundTripsAndTheFileIsOwnerOnly() throws Exception {
    var path = dir.resolve("s1.meta");
    var meta = sample();

    meta.write(path);

    assertEquals(meta, SessionMeta.read(path));
    assertFalse(Files.exists(dir.resolve("s1.meta.tmp")), "the temp file is renamed away");
    var permissions = Files.getPosixFilePermissions(path);
    assertEquals(
        java.util.EnumSet.of(PosixFilePermission.OWNER_READ, PosixFilePermission.OWNER_WRITE),
        permissions,
        "session facts are as private as the ring");
  }

  @Test
  void theHarnessASessionRunsRoundTripsAndASidecarWithoutOneRunsNone() throws Exception {
    var path = dir.resolve("s2.meta");
    var agent = new PtyMessage.Agent("codex", "full-access", true, true);
    var meta =
        new SessionMeta(
            new PtySession.Origin(
                "s2",
                "inst-2",
                "uday",
                "acme",
                "",
                List.of("codex", "--dangerously-bypass-approvals-and-sandbox"),
                "dock",
                agent),
            "/",
            80,
            24,
            "",
            0,
            1,
            1L,
            "0.74.0",
            false);
    meta.write(path);
    assertEquals(agent, SessionMeta.read(path).origin().agent());

    var before = Files.readString(path).replaceAll(",\\s*\"agent_[a-z_]+\"\\s*:\\s*[^,}]+", "");
    assertFalse(before.contains("agent_"), before);
    Files.writeString(path, before);
    assertEquals(PtyMessage.Agent.NONE, SessionMeta.read(path).origin().agent());
  }

  @Test
  void aRewriteReplacesTheWholeFileAndACrashMidWriteLeavesTheOldOne() throws Exception {
    var path = dir.resolve("s1.meta");
    sample().write(path);
    Files.writeString(dir.resolve("s1.meta.tmp"), "{ half a");

    var resized =
        new SessionMeta(sample().origin(), "/tmp", 80, 24, "", -1, 4242, 1L, "0.42.0", false);
    resized.write(path);

    assertEquals(resized, SessionMeta.read(path), "the newest write wins, whole");
  }

  @Test
  void aGarbledOrPartialSidecarIsRefusedWithTheReason() throws Exception {
    var path = dir.resolve("s1.meta");
    Files.writeString(path, "{\"version\": 1, \"name\": \"s1\"}");
    var partial = assertThrows(IOException.class, () -> SessionMeta.read(path));
    assertTrue(partial.getMessage().contains("s1.meta"), partial.getMessage());
    assertTrue(partial.getMessage().contains("missing field"), partial.getMessage());

    Files.writeString(path, "not json at all {{{");
    var garbled = assertThrows(IOException.class, () -> SessionMeta.read(path));
    assertTrue(garbled.getMessage().contains("unreadable"), garbled.getMessage());

    Files.writeString(path, "{\"version\": 2}");
    var future = assertThrows(IOException.class, () -> SessionMeta.read(path));
    assertTrue(future.getMessage().contains("version 2"), future.getMessage());

    assertThrows(IOException.class, () -> SessionMeta.read(dir.resolve("absent.meta")));
  }

  @Test
  void lastCwdRoundTripsAndDefaultsBlankForPreExistingSidecars() throws Exception {
    var path = dir.resolve("cwd.meta");
    var withCwd =
        new SessionMeta(
            sample().origin(),
            "/",
            80,
            24,
            "uday",
            1L,
            4242L,
            1L,
            "0.84.9",
            true,
            "/home/dev/workspace/app");
    withCwd.write(path);
    assertEquals("/home/dev/workspace/app", SessionMeta.read(path).lastCwd());
    assertEquals(withCwd, SessionMeta.read(path));

    var without = Files.readString(path).replaceAll(",\\s*\"last_cwd\"\\s*:\\s*\"[^\"]*\"", "");
    assertFalse(without.contains("last_cwd"), without);
    Files.writeString(path, without);
    assertEquals("", SessionMeta.read(path).lastCwd());
  }

  @Test
  void lastProgramRoundTripsOmitsWhenEmptyAndDefaultsNoneForLegacySidecars() throws Exception {
    var path = dir.resolve("prog.meta");
    var withProgram =
        new SessionMeta(
            sample().origin(),
            "/",
            80,
            24,
            "uday",
            1L,
            4242L,
            1L,
            "0.84.13",
            true,
            "/home/dev/workspace",
            new PtyMessage.Program("node", "codex"));
    withProgram.write(path);
    assertEquals(new PtyMessage.Program("node", "codex"), SessionMeta.read(path).lastProgram());
    assertEquals(withProgram, SessionMeta.read(path));

    var stripped =
        Files.readString(path).replaceAll(",\\s*\"last_program_argv[01]\"\\s*:\\s*\"[^\"]*\"", "");
    assertFalse(stripped.contains("last_program_"), stripped);
    Files.writeString(path, stripped);
    assertEquals(PtyMessage.Program.NONE, SessionMeta.read(path).lastProgram());

    var emptyPath = dir.resolve("empty-prog.meta");
    sample().write(emptyPath);
    assertFalse(Files.readString(emptyPath).contains("last_program_"));
    assertEquals(PtyMessage.Program.NONE, SessionMeta.read(emptyPath).lastProgram());
  }

  @Test
  void lastAttentionPersistsAcrossRoundTripAndDefaultsToNoneWhenAbsent() throws IOException {
    var path = dir.resolve("attn.meta");
    var attn = new PtyMessage.Attention("blocked", "permission", "Claude", "trust folder", 987654L);
    var withAttn =
        new SessionMeta(
            sample().origin(),
            "/",
            80,
            24,
            "uday",
            1L,
            4242L,
            1L,
            "0.84.16",
            true,
            "/home/dev/workspace",
            PtyMessage.Program.NONE,
            attn);
    withAttn.write(path);
    assertEquals(attn, SessionMeta.read(path).lastAttention());
    assertEquals(withAttn, SessionMeta.read(path));

    var emptyPath = dir.resolve("empty-attn.meta");
    sample().write(emptyPath);
    assertFalse(Files.readString(emptyPath).contains("last_attention_"));
    assertEquals(PtyMessage.Attention.NONE, SessionMeta.read(emptyPath).lastAttention());
  }
}
