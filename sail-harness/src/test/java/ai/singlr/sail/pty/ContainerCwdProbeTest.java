/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ContainerCwdProbeTest {

  @TempDir Path dir;

  @Test
  void parseValidatesFormatAndPath() {
    assertEquals(
        Optional.of(new CwdProbe.Reading("/home/dev/workspace", true)),
        ContainerCwdProbe.parse("1\n/home/dev/workspace"));
    assertEquals(
        Optional.of(new CwdProbe.Reading("/home/dev/my folder", false)),
        ContainerCwdProbe.parse("0\n/home/dev/my folder"));
    assertEquals(Optional.empty(), ContainerCwdProbe.parse(null));
    assertEquals(Optional.empty(), ContainerCwdProbe.parse(""));
    assertEquals(Optional.empty(), ContainerCwdProbe.parse("2\n/home/dev"));
    assertEquals(Optional.empty(), ContainerCwdProbe.parse("1 /home/dev"));
    assertEquals(Optional.empty(), ContainerCwdProbe.parse("1\nrelative/dir"));
    assertEquals(Optional.empty(), ContainerCwdProbe.parse("1\n/tmp/gone (deleted)"));
  }

  @Test
  void sessionIdValidationRejectsControlAndEqualsCharacters() {
    assertTrue(ContainerCwdProbe.isValidSessionId("inst-abc-123"));
    assertFalse(ContainerCwdProbe.isValidSessionId(null));
    assertFalse(ContainerCwdProbe.isValidSessionId(""));
    assertFalse(ContainerCwdProbe.isValidSessionId("bad=id"));
    assertFalse(ContainerCwdProbe.isValidSessionId("bad\nid"));
    assertFalse(ContainerCwdProbe.isValidSessionId("bad\0id"));
  }

  @Test
  void scriptFindsTaggedPtySessionLeaderAndFollowsCdOnLinux() throws Exception {
    org.junit.jupiter.api.Assumptions.assumeTrue(
        System.getProperty("os.name", "").toLowerCase(java.util.Locale.ROOT).startsWith("linux"),
        "Linux /proc required");
    var localScripts =
        new FileScripts(
            command ->
                new ProcessBuilder(command).redirectError(ProcessBuilder.Redirect.DISCARD).start(),
            new FileScripts.Place(container -> List.of(), Duration.ofSeconds(5)),
            dir.toString());
    var sub = Files.createDirectory(dir.resolve("nested")).toRealPath();
    var sessionId = "inst-probe-" + System.nanoTime();
    var files = SessionFiles.in(dir, "tagged");
    var origin = new PtySession.Origin("tagged", sessionId, "uday", "", "", List.of("sh"));
    var argv = new ArrayList<>(PtyChildShim.onClassPath(files.exit()));
    argv.add("sh");
    try (var session =
        PtySession.start(
            origin,
            PtyEvents.NONE,
            argv,
            Map.of("TERM", "xterm-256color", ContainerCwdProbe.SESSION_ID_ENV, sessionId),
            dir.toRealPath(),
            files,
            64 * 1024,
            80,
            24,
            "test",
            SdNotify.NONE,
            CwdProbe.Tracking.NONE)) {
      var probe = ContainerCwdProbe.of(localScripts, "ignored-local", sessionId);
      var out = new StringBuilder();
      var id =
          session.attach(
              msg -> {
                if (msg instanceof PtyMessage.Output(var seq, var bytes)) {
                  synchronized (out) {
                    out.append(new String(bytes, StandardCharsets.UTF_8));
                  }
                }
              },
              true,
              "uday");
      session.input(id, 1, "echo READY\n".getBytes(StandardCharsets.UTF_8));
      awaitText(out, "READY");

      var initial = probe.read();
      assertEquals(Optional.of(dir.toRealPath().toString()), initial.map(CwdProbe.Reading::path));
      assertFalse(initial.orElseThrow().inFront(), "PtyChildShim sid differs from sh tpgid");

      session.input(id, 2, ("cd '" + sub + "' && echo MOVED\n").getBytes(StandardCharsets.UTF_8));
      awaitText(out, "MOVED");
      assertEquals(Optional.of(sub.toString()), probe.read().map(CwdProbe.Reading::path));
    }
  }

  @Test
  void fallbackPathReportsNotInFrontWhenTpgidDiffersFromSid() throws Exception {
    org.junit.jupiter.api.Assumptions.assumeTrue(
        System.getProperty("os.name", "").toLowerCase(java.util.Locale.ROOT).startsWith("linux"),
        "Linux /proc required");
    var tailIndex = ContainerCwdProbe.SCRIPT.indexOf("front=1");
    assertTrue(tailIndex >= 0, "expected front=1 calculation in SCRIPT");
    var fallbackScript =
        "PATH=/usr/bin:/bin; LC_ALL=C; export PATH LC_ALL; nl='\n'; sid=$$; tpgid=999999999;\n"
            + ContainerCwdProbe.SCRIPT.substring(tailIndex);
    var process = new ProcessBuilder("sh", "-c", fallbackScript).directory(dir.toFile()).start();
    var output = new String(process.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
    assertEquals(0, process.waitFor());
    assertEquals(
        Optional.of(new CwdProbe.Reading(dir.toRealPath().toString(), false)),
        ContainerCwdProbe.parse(output));
  }

  @Test
  void truncatedProbeOutputIsRejected() {
    var huge = "1\n/" + "a".repeat(ContainerCwdProbe.MAX_OUTPUT_BYTES + 128);
    var oversized =
        new FileScripts(
            command -> new ProcessBuilder("sh", "-c", "printf '%s' \"$1\"", "x", huge).start(),
            new FileScripts.Place(container -> List.of(), Duration.ofSeconds(5)),
            "/home/dev");
    var probe = ContainerCwdProbe.of(oversized, "acme", "inst-1");
    assertEquals(Optional.empty(), probe.read());
  }

  @Test
  void multilineEnvVarDoesNotFalseMatchSessionId() throws Exception {
    org.junit.jupiter.api.Assumptions.assumeTrue(
        System.getProperty("os.name", "").toLowerCase(java.util.Locale.ROOT).startsWith("linux"),
        "Linux /proc required");
    var decoy = "decoy-" + System.nanoTime();
    var localScripts =
        new FileScripts(
            command ->
                new ProcessBuilder(command).redirectError(ProcessBuilder.Redirect.DISCARD).start(),
            new FileScripts.Place(container -> List.of(), Duration.ofSeconds(5)),
            dir.toString());
    var files = SessionFiles.in(dir, "multiline");
    var origin = new PtySession.Origin("multiline", "real-" + decoy, "uday", "", "", List.of("sh"));
    var argv = new ArrayList<>(PtyChildShim.onClassPath(files.exit()));
    argv.add("sh");
    try (var session =
        PtySession.start(
            origin,
            PtyEvents.NONE,
            argv,
            Map.of(
                "TERM",
                "xterm-256color",
                "OTHER_VAR",
                "prefix\n" + ContainerCwdProbe.SESSION_ID_ENV + "=" + decoy),
            dir.toRealPath(),
            files,
            64 * 1024,
            80,
            24,
            "test",
            SdNotify.NONE,
            CwdProbe.Tracking.NONE)) {
      var probe = ContainerCwdProbe.of(localScripts, "ignored-local", decoy);
      assertEquals(Optional.empty(), probe.read());
    }
  }

  @Test
  void timeoutKillsStuckProbeProcessAndReturnsEmpty() {
    var hanging =
        new FileScripts(
            command -> new ProcessBuilder("sh", "-c", "sleep 30").start(),
            new FileScripts.Place(container -> List.of(), Duration.ofSeconds(5)),
            "/home/dev");
    var probe = ContainerCwdProbe.of(hanging, "acme", "inst-1", Duration.ofMillis(100));
    var started = System.nanoTime();
    assertEquals(Optional.empty(), probe.read());
    assertTrue(
        TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - started) < 5_000,
        "hanging probe must time out quickly");
  }

  @Test
  void ticketsRefuseClientSentCwdFrame() {
    var open = new PtyTickets.Ticket(PtyMessage.TicketAction.OPEN, "harbor", "h1", "dock");
    var attach = new PtyTickets.Ticket(PtyMessage.TicketAction.ATTACH, "s1", "h1");
    var files = new PtyTickets.Ticket(PtyMessage.TicketAction.FILES, "harbor", "h1", "dock");
    var cwd = new PtyMessage.Cwd("/home/dev/workspace");
    assertTrue(open.refusal(cwd, "s1", "s1") != null);
    assertTrue(attach.refusal(cwd, null, "s1") != null);
    assertTrue(files.refusal(cwd, null, null) != null);
  }

  private static void awaitText(StringBuilder out, String marker) throws InterruptedException {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10);
    while (true) {
      synchronized (out) {
        if (out.toString().contains(marker)) {
          return;
        }
      }
      if (System.nanoTime() > deadline) {
        throw new AssertionError("timed out waiting for " + marker);
      }
      Thread.sleep(20);
    }
  }
}
