/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.pty.PtyMessage;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.attribute.FileTime;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

/**
 * Unit and real-shell verification for {@link PersonAuthMount} and {@link PersonAuthCapturer}:
 * template refusal (T1), Incus device lifecycle with strict {@code shift=true} + path/source check,
 * privilege-separated {@code runuser -u dev} sync, byte/file caps, symlink/FIFO refusal, mountpoint
 * verification, detach + strip isolation (T2/T3), lock serialization, and coalescing capture.
 */
class PersonAuthMountTest {

  @TempDir Path tempDir;

  @Test
  void containerPathLivesUnderRootOwnedSystemDataDir() {
    assertEquals("/var/lib/sail/person-auth", PersonAuthMount.CONTAINER_PATH);
  }

  @Test
  void refusesTemplateContainersLoudly() throws IOException {
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    var personDir = Files.createDirectories(tempDir.resolve("alice"));
    var locks = tempDir.resolve("locks");

    for (var tmpl : List.of("acme--tmpl", PtyMessage.TEMPLATE_PLACE)) {
      assertThrows(
          IllegalArgumentException.class,
          () -> PersonAuthMount.attach(shell, locks, tmpl, personDir));
      assertThrows(
          IllegalArgumentException.class, () -> PersonAuthMount.seedIntoContainer(shell, tmpl));
      assertThrows(
          IllegalArgumentException.class,
          () -> PersonAuthMount.captureFromContainer(shell, locks, tmpl));
    }
    assertEquals(List.of(), shell.invocations(), "no command runs against a template");
  }

  @Test
  void attachVerifiesTypeSourcePathAndShiftAndFailsLoudlyWithoutUnshiftedFallback()
      throws Exception {
    var locks = tempDir.resolve("locks");
    var aliceDir = Files.createDirectories(tempDir.resolve("person-auth/fde_alice"));
    var bobDir = Files.createDirectories(tempDir.resolve("person-auth/fde_bob"));

    // Fresh attach adds disk device at /var/lib/sail/person-auth with shift=true
    var fresh =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onOk("incus config device show acme-ws", "");
    PersonAuthMount.attach(fresh, locks, "acme-ws", aliceDir);
    assertEquals(
        List.of(
            "incus config device show acme-ws",
            "incus config device add acme-ws sail-person-auth disk source="
                + aliceDir
                + " path="
                + PersonAuthMount.CONTAINER_PATH
                + " shift=true"),
        fresh.invocations());

    // Idempotent when type, source, path, and shift=true all match
    var matchingYaml =
        """
        sail-person-auth:
          type: disk
          source: %s
          path: %s
          shift: "true"
        """
            .formatted(aliceDir, PersonAuthMount.CONTAINER_PATH);
    var same =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onOk("incus config device show acme-ws", matchingYaml);
    PersonAuthMount.attach(same, locks, "acme-ws", aliceDir);
    assertEquals(List.of("incus config device show acme-ws"), same.invocations());

    // Re-own replaces when source differs
    var reown =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onOk("incus config device show acme-ws", matchingYaml);
    PersonAuthMount.attach(reown, locks, "acme-ws", bobDir);
    assertEquals(
        List.of(
            "incus config device show acme-ws",
            "incus config device remove acme-ws sail-person-auth",
            "incus config device add acme-ws sail-person-auth disk source="
                + bobDir
                + " path="
                + PersonAuthMount.CONTAINER_PATH
                + " shift=true"),
        reown.invocations());

    // Replaces when path differs (e.g., stale /home/dev/.sail/person-auth mount)
    var wrongPathYaml =
        """
        sail-person-auth:
          type: disk
          source: %s
          path: /home/dev/.sail/person-auth
          shift: "true"
        """
            .formatted(aliceDir);
    var wrongPath =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onOk("incus config device show acme-ws", wrongPathYaml);
    PersonAuthMount.attach(wrongPath, locks, "acme-ws", aliceDir);
    assertEquals(
        List.of(
            "incus config device show acme-ws",
            "incus config device remove acme-ws sail-person-auth",
            "incus config device add acme-ws sail-person-auth disk source="
                + aliceDir
                + " path="
                + PersonAuthMount.CONTAINER_PATH
                + " shift=true"),
        wrongPath.invocations());

    // Replaces when shift=true is missing
    var unshiftedYaml =
        """
        sail-person-auth:
          type: disk
          source: %s
          path: %s
        """
            .formatted(aliceDir, PersonAuthMount.CONTAINER_PATH);
    var unshifted =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onOk("incus config device show acme-ws", unshiftedYaml);
    PersonAuthMount.attach(unshifted, locks, "acme-ws", aliceDir);
    assertEquals(3, unshifted.invocations().size());

    // Fails loudly when shift=true is unsupported (NO broken unshifted fallback)
    var noShift =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onOk("incus config device show acme-ws", "")
            .onFail("shift=true", "Error: Required idmapped mounts support isn't available");
    assertThrows(
        IOException.class, () -> PersonAuthMount.attach(noShift, locks, "acme-ws", aliceDir));
    assertEquals(2, noShift.invocations().size(), "must not fall back to unshifted mount");
  }

  @Test
  @EnabledOnOs({OS.LINUX, OS.MAC})
  void attachRefusesUnsafeHostDirs() throws IOException {
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    var locks = tempDir.resolve("locks");
    var realDir = Files.createDirectories(tempDir.resolve("real"));
    var symlink = Files.createSymbolicLink(tempDir.resolve("link"), realDir);
    var regularFile = Files.writeString(tempDir.resolve("file"), "x");

    assertThrows(
        IllegalArgumentException.class,
        () -> PersonAuthMount.attach(shell, locks, "acme-ws", Path.of("relative/dir")));
    assertThrows(IOException.class, () -> PersonAuthMount.attach(shell, locks, "acme-ws", symlink));
    assertThrows(
        IOException.class, () -> PersonAuthMount.attach(shell, locks, "acme-ws", regularFile));
  }

  @Test
  void detachIsIdempotentAllowsTemplatesAndNeverDeletesHostFiles() throws Exception {
    var locks = tempDir.resolve("locks");
    var hostDir = Files.createDirectories(tempDir.resolve("person-auth/fde_alice"));
    var hostToken = Files.writeString(hostDir.resolve(".claude.json"), "{\"oauth\":\"alice\"}");

    var missing =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail(
                "incus config device remove acme--tmpl sail-person-auth",
                "Error: Device \"sail-person-auth\" doesn't exist");
    PersonAuthMount.detach(missing, locks, "acme--tmpl");
    assertEquals(
        List.of("incus config device remove acme--tmpl sail-person-auth"), missing.invocations());
    assertEquals("{\"oauth\":\"alice\"}", Files.readString(hostToken));

    var denied =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail("incus config device remove", "Error: Permission denied");
    assertThrows(IOException.class, () -> PersonAuthMount.detach(denied, locks, "acme-ws"));
  }

  @Test
  void captureFromContainerIsNonFatalWhenContainerStoppedOrUnreachable() {
    var locks = tempDir.resolve("locks");
    var ok = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    assertTrue(PersonAuthMount.captureFromContainer(ok, locks, "acme-ws"));
    assertTrue(
        ok.invocations().stream().anyMatch(c -> c.contains(PersonAuthMount.CAPTURE_TAG)),
        String.join("\n", ok.invocations()));

    var stopped =
        new ScriptedShellExecutor(new ShellExec.Result(1, "", "Error: Instance is not running"));
    assertFalse(PersonAuthMount.captureFromContainer(stopped, locks, "acme-ws"));

    ShellExec throwing =
        new ShellExec() {
          @Override
          public Result exec(List<String> command) throws IOException {
            throw new IOException("incus socket closed");
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout)
              throws IOException {
            throw new IOException("incus socket closed");
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };
    assertFalse(PersonAuthMount.captureFromContainer(throwing, locks, "acme-ws"));
  }

  @Test
  void capturerCoalescesBurstsSwallowsErrorsSkipsTemplatesAndDrainsOnClose() throws Exception {
    var started = new CountDownLatch(1);
    var release = new CountDownLatch(1);
    var secondDone = new CountDownLatch(1);
    var runs = new AtomicInteger();

    try (var capturer = new PersonAuthCapturer()) {
      capturer.submit("acme--tmpl", runs::incrementAndGet);
      assertEquals(0, runs.get(), "templates are never captured");

      capturer.submit(
          "acme-ws",
          () -> {
            runs.incrementAndGet();
            started.countDown();
            try {
              assertTrue(release.await(10, TimeUnit.SECONDS));
            } catch (InterruptedException e) {
              Thread.currentThread().interrupt();
            }
            throw new IllegalStateException("simulated capture failure");
          });
      assertTrue(started.await(5, TimeUnit.SECONDS));
      // Submit multiple bursts while 1st capture is in flight: coalesces into 1 pending re-run
      Runnable rerun =
          () -> {
            runs.incrementAndGet();
            secondDone.countDown();
          };
      capturer.submit("acme-ws", rerun);
      capturer.submit("acme-ws", rerun);
      capturer.submit("acme-ws", rerun);
      release.countDown();
      assertTrue(secondDone.await(5, TimeUnit.SECONDS), "coalesced pending re-run executes");
    }
    assertEquals(2, runs.get(), "1 in-flight + 1 coalesced pending re-run");
  }

  @Test
  void holdLockSerializesCaptureAgainstStrip() throws Exception {
    var locks = tempDir.resolve("locks");
    var captureEntered = new CountDownLatch(1);
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));

    Thread worker;
    try (var held = PersonAuthMount.hold(shell, locks, "acme-ws")) {
      worker =
          Thread.ofPlatform()
              .start(
                  () -> {
                    captureEntered.countDown();
                    PersonAuthMount.captureFromContainer(shell, locks, "acme-ws");
                  });
      assertTrue(captureEntered.await(5, TimeUnit.SECONDS));
      Thread.sleep(50);
      assertEquals(
          List.of(), shell.invocations(), "capture must wait while strip holds person-auth lock");
    }
    worker.join(TimeUnit.SECONDS.toMillis(10));
    assertFalse(worker.isAlive());
    assertTrue(
        shell.invocations().stream().anyMatch(c -> c.contains(PersonAuthMount.CAPTURE_TAG)),
        "capture proceeds once lock is released");
  }

  @Test
  @EnabledOnOs(OS.LINUX)
  void realScriptsSeedRefreshCaptureAcrossContainersViaRunuserAndPreserveChannelSkills()
      throws Exception {
    var hostAuth = Files.createDirectories(tempDir.resolve("host-alice"));
    var containerA = Files.createDirectories(tempDir.resolve("container-a/home/dev"));
    var containerB = Files.createDirectories(tempDir.resolve("container-b/home/dev"));
    var runuserLog = tempDir.resolve("runuser.log");
    var bin = stubTools(tempDir.resolve("bin"), hostAuth, runuserLog);

    // Pre-existing host auth for all three harnesses
    Files.createDirectories(hostAuth.resolve(".claude/backups"));
    Files.writeString(hostAuth.resolve(".claude/.credentials.json"), "{\"access\":\"v1\"}");
    Files.writeString(hostAuth.resolve(".claude.json"), "{\"oauthAccount\":\"alice\"}");
    Files.writeString(hostAuth.resolve(".claude/backups/.claude.json.backup.1"), "{\"b\":1}");
    Files.createDirectories(hostAuth.resolve(".codex"));
    Files.writeString(hostAuth.resolve(".codex/auth.json"), "{\"tokens\":\"codex-v1\"}");
    Files.createDirectories(hostAuth.resolve(".gemini/sub"));
    Files.writeString(hostAuth.resolve(".gemini/oauth_creds.json"), "{\"google\":\"g-v1\"}");
    Files.writeString(hostAuth.resolve(".gemini/sub/state.json"), "{\"nested\":true}");

    // Container A has per-channel skills that must stay untouched
    var skillA = Files.createDirectories(containerA.resolve(".claude/skills/channel-a"));
    Files.writeString(skillA.resolve("SKILL.md"), "channel A skill");

    // Seed container A
    assertEquals(0, runSync(PersonAuthMount.SEED_SCRIPT, bin, hostAuth, containerA));
    assertTrue(
        Files.exists(runuserLog) && Files.readString(runuserLog).contains("runuser"),
        "seed must perform all /home/dev operations via runuser -u dev");
    assertEquals(
        "{\"access\":\"v1\"}", Files.readString(containerA.resolve(".claude/.credentials.json")));
    assertEquals(
        "{\"oauthAccount\":\"alice\"}", Files.readString(containerA.resolve(".claude.json")));
    assertEquals(
        "{\"b\":1}", Files.readString(containerA.resolve(".claude/backups/.claude.json.backup.1")));
    assertEquals(
        "{\"tokens\":\"codex-v1\"}", Files.readString(containerA.resolve(".codex/auth.json")));
    assertEquals(
        "{\"google\":\"g-v1\"}", Files.readString(containerA.resolve(".gemini/oauth_creds.json")));
    assertEquals(
        "{\"nested\":true}", Files.readString(containerA.resolve(".gemini/sub/state.json")));
    assertEquals("channel A skill", Files.readString(skillA.resolve("SKILL.md")));

    // Check strict 0600 / 0700 permissions on seeded entries
    assertEquals(
        "rw-------",
        PosixFilePermissions.toString(
            Files.getPosixFilePermissions(containerA.resolve(".claude/.credentials.json"))));
    assertEquals(
        "rw-------",
        PosixFilePermissions.toString(
            Files.getPosixFilePermissions(containerA.resolve(".codex/auth.json"))));
    assertEquals(
        "rwx------",
        PosixFilePermissions.toString(
            Files.getPosixFilePermissions(containerA.resolve(".gemini"))));

    // Simulate OAuth refresh via atomic write(tmp) + rename(tmp, target) in Container A
    var tmpRefresh = containerA.resolve(".codex/auth.json.tmp");
    Files.writeString(tmpRefresh, "{\"tokens\":\"codex-v2-refreshed\"}");
    var refreshedTime = Instant.now().plusSeconds(10);
    Files.setLastModifiedTime(tmpRefresh, FileTime.from(refreshedTime));
    Files.move(
        tmpRefresh,
        containerA.resolve(".codex/auth.json"),
        StandardCopyOption.ATOMIC_MOVE,
        StandardCopyOption.REPLACE_EXISTING);

    // Seed must NOT clobber container A's fresher local token with older host v1
    assertEquals(0, runSync(PersonAuthMount.SEED_SCRIPT, bin, hostAuth, containerA));
    assertEquals(
        "{\"tokens\":\"codex-v2-refreshed\"}",
        Files.readString(containerA.resolve(".codex/auth.json")));

    // Capture from container A -> host gets v2 -> seed into fresh container B -> B gets v2!
    assertEquals(0, runSync(PersonAuthMount.CAPTURE_SCRIPT, bin, hostAuth, containerA));
    assertEquals(
        "{\"tokens\":\"codex-v2-refreshed\"}",
        Files.readString(hostAuth.resolve(".codex/auth.json")));

    assertEquals(0, runSync(PersonAuthMount.SEED_SCRIPT, bin, hostAuth, containerB));
    assertEquals(
        "{\"tokens\":\"codex-v2-refreshed\"}",
        Files.readString(containerB.resolve(".codex/auth.json")));
    assertEquals(
        "{\"access\":\"v1\"}", Files.readString(containerB.resolve(".claude/.credentials.json")));
    assertEquals(
        "{\"google\":\"g-v1\"}", Files.readString(containerB.resolve(".gemini/oauth_creds.json")));
    assertFalse(
        Files.exists(containerB.resolve(".claude/skills/channel-a")),
        "channel skills from container A must never leak into container B");

    // Verify no temporary .sail-auth.* files remain anywhere
    try (var walk = Files.walk(hostAuth)) {
      assertEquals(
          List.of(),
          walk.filter(p -> p.getFileName().toString().startsWith(".sail-auth.")).toList());
    }
  }

  @Test
  @EnabledOnOs(OS.LINUX)
  void realScriptsEnforceByteCapsAndRejectSymlinksFifosAndUnmountedTargets() throws Exception {
    var hostAuth = Files.createDirectories(tempDir.resolve("host-alice"));
    var devHome = Files.createDirectories(tempDir.resolve("dev-home"));
    var secretOutside = Files.writeString(tempDir.resolve("etc-passwd"), "root:x:0:0:root");
    var bin = stubTools(tempDir.resolve("bin"), hostAuth, tempDir.resolve("runuser.log"));

    // Attack 1: file symlink (/home/dev/.codex/auth.json -> secretOutside)
    Files.createDirectories(devHome.resolve(".codex"));
    Files.createSymbolicLink(devHome.resolve(".codex/auth.json"), secretOutside);

    // Attack 2: symlink inside synced directory + oversized file (> 512 KiB) + valid sibling
    Files.createDirectories(devHome.resolve(".gemini"));
    Files.createSymbolicLink(devHome.resolve(".gemini/leak"), secretOutside);
    var huge = new byte[PersonAuthMount.MAX_FILE_BYTES + 1024];
    Arrays.fill(huge, (byte) 'A');
    Files.write(devHome.resolve(".gemini/huge.bin"), huge);
    Files.writeString(devHome.resolve(".gemini/legit.json"), "{\"ok\":true}");

    // Attack 3: FIFO inside synced directory must not hang capture
    var mkfifo =
        new ProcessBuilder("mkfifo", devHome.resolve(".gemini/hang.fifo").toString()).start();
    try (var in = mkfifo.getOutputStream();
        var out = mkfifo.getInputStream();
        var err = mkfifo.getErrorStream()) {
      in.close();
      out.readAllBytes();
      err.readAllBytes();
      assertTrue(mkfifo.waitFor(10, TimeUnit.SECONDS));
      assertEquals(0, mkfifo.exitValue());
    }

    // Attack 4: parent directory symlink (/home/dev/.claude -> tempDir/fake-etc)
    var fakeEtc = Files.createDirectories(tempDir.resolve("fake-etc"));
    Files.writeString(fakeEtc.resolve(".credentials.json"), "should-not-capture");
    Files.createSymbolicLink(devHome.resolve(".claude"), fakeEtc);

    assertEquals(0, runSync(PersonAuthMount.CAPTURE_SCRIPT, bin, hostAuth, devHome));

    assertFalse(
        Files.exists(hostAuth.resolve(".codex/auth.json")),
        "file symlink must never be copied into host person-auth");
    assertFalse(
        Files.exists(hostAuth.resolve(".gemini/leak")),
        "symlink inside directory must never be copied into host person-auth");
    assertFalse(
        Files.exists(hostAuth.resolve(".gemini/huge.bin")),
        "oversized file (> 512 KiB) must be skipped and never copied onto host");
    assertFalse(
        Files.exists(hostAuth.resolve(".gemini/hang.fifo")),
        "FIFO must be skipped without hanging");
    assertFalse(
        Files.exists(hostAuth.resolve(".claude/.credentials.json")),
        "file behind symlinked parent dir must never be copied");
    assertEquals(
        "{\"ok\":true}",
        Files.readString(hostAuth.resolve(".gemini/legit.json")),
        "regular sibling file still syncs cleanly");

    // Seed must also never overwrite through a symlink in /home/dev
    Files.createDirectories(hostAuth.resolve(".codex"));
    Files.writeString(hostAuth.resolve(".codex/auth.json"), "overwrite-attempt");
    assertEquals(0, runSync(PersonAuthMount.SEED_SCRIPT, bin, hostAuth, devHome));
    assertEquals(
        "root:x:0:0:root",
        Files.readString(secretOutside),
        "seed must never write through a symlink in /home/dev");

    // Unmounted CONTAINER_PATH must be a complete no-op (never writes stray local files)
    var unmounted = Files.createDirectories(tempDir.resolve("unmounted-local"));
    var devWithToken = Files.createDirectories(tempDir.resolve("dev-unmounted"));
    Files.writeString(devWithToken.resolve(".claude.json"), "{\"token\":\"secret\"}");
    assertEquals(0, runSync(PersonAuthMount.CAPTURE_SCRIPT, bin, unmounted, devWithToken));
    assertFalse(
        Files.exists(unmounted.resolve(".claude.json")),
        "unmounted person-auth dir must never receive stray files");
  }

  @Test
  @EnabledOnOs(OS.LINUX)
  void detachAndStripLeavesHostAuthIntactWhileWipingContainerA() throws Exception {
    var hostAuth = Files.createDirectories(tempDir.resolve("host-alice"));
    var rootA = Files.createDirectories(tempDir.resolve("root-a"));
    var devHomeA = Files.createDirectories(rootA.resolve("home/dev"));
    var devHomeB = Files.createDirectories(tempDir.resolve("root-b/home/dev"));
    var bin = stubTools(tempDir.resolve("bin"), hostAuth, tempDir.resolve("runuser.log"));

    // User signs in inside Container A and captures to host
    Files.createDirectories(devHomeA.resolve(".codex"));
    Files.writeString(devHomeA.resolve(".codex/auth.json"), "{\"token\":\"alice-oauth\"}");
    Files.writeString(devHomeA.resolve(".claude.json"), "{\"oauth\":\"alice-claude\"}");
    assertEquals(0, runSync(PersonAuthMount.CAPTURE_SCRIPT, bin, hostAuth, devHomeA));

    // Detach + strip Container A (simulate WorkspaceCredentials.STRIP on rootA)
    var stripScript =
        WorkspaceCredentials.STRIP
            .replace("/home/dev", devHomeA.toString())
            .replace(PersonAuthMount.CONTAINER_PATH, rootA + PersonAuthMount.CONTAINER_PATH)
            .replace(
                "PATH=/usr/sbin:/usr/bin:/sbin:/bin",
                "PATH=" + bin + ":/usr/sbin:/usr/bin:/sbin:/bin");
    var stripProc =
        new ProcessBuilder("bash", "-c", stripScript, "sail-strip")
            .redirectErrorStream(true)
            .start();
    try (var in = stripProc.getOutputStream();
        var out = stripProc.getInputStream();
        var err = stripProc.getErrorStream()) {
      in.close();
      var stripOut = new String(out.readAllBytes(), StandardCharsets.UTF_8);
      assertTrue(stripProc.waitFor(30, TimeUnit.SECONDS), stripOut);
      assertEquals(0, stripProc.exitValue(), stripOut);
    }

    // Container A has ZERO credentials left
    assertFalse(Files.exists(devHomeA.resolve(".codex/auth.json")));
    assertFalse(Files.exists(devHomeA.resolve(".claude.json")));

    // Host person-auth is untouched and seeds Container B cleanly!
    assertEquals(
        "{\"token\":\"alice-oauth\"}", Files.readString(hostAuth.resolve(".codex/auth.json")));
    assertEquals(0, runSync(PersonAuthMount.SEED_SCRIPT, bin, hostAuth, devHomeB));
    assertEquals(
        "{\"token\":\"alice-oauth\"}", Files.readString(devHomeB.resolve(".codex/auth.json")));
    assertEquals(
        "{\"oauth\":\"alice-claude\"}", Files.readString(devHomeB.resolve(".claude.json")));
  }

  private static Path stubTools(Path bin, Path mountedDir, Path runuserLog) throws IOException {
    Files.createDirectories(bin);
    stub(
        bin,
        "mountpoint",
        "[ \"$1\" = \"-q\" ] && [ \"$2\" = \"" + mountedDir + "\" ] && exit 0\nexit 1\n");
    stub(bin, "runuser", "echo runuser >> \"" + runuserLog + "\"\nshift 3\nexec \"$@\"\n");
    stub(bin, "id", "[ \"$*\" = \"-u dev\" ] && echo 1000 && exit 0\nexec /usr/bin/id \"$@\"\n");
    return bin;
  }

  private static void stub(Path bin, String name, String body) throws IOException {
    var file = bin.resolve(name);
    Files.writeString(file, "#!/bin/sh\n" + body);
    file.toFile().setExecutable(true);
  }

  private static int runSync(String script, Path bin, Path mountDir, Path devHome)
      throws Exception {
    var rooted =
        script.replace(
            "PATH=/usr/sbin:/usr/bin:/sbin:/bin", "PATH=" + bin + ":/usr/sbin:/usr/bin:/sbin:/bin");
    var command = new ArrayList<String>();
    command.addAll(
        List.of(
            "sh", "-c", rooted, "sail-person-auth-test", mountDir.toString(), devHome.toString()));
    command.addAll(PersonAuthStore.persistedPaths());
    var process = new ProcessBuilder(command).redirectErrorStream(true).start();
    String output;
    try (var in = process.getOutputStream();
        var out = process.getInputStream();
        var err = process.getErrorStream()) {
      in.close();
      output = new String(out.readAllBytes(), StandardCharsets.UTF_8);
      assertTrue(process.waitFor(30, TimeUnit.SECONDS), "sync script timed out: " + output);
      assertEquals(0, process.exitValue(), output);
      return process.exitValue();
    }
  }
}
