/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static ai.singlr.sail.api.ChatBench.as;
import static ai.singlr.sail.api.ChatBench.line;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.AgentUnit;
import ai.singlr.sail.engine.LiveStream;
import ai.singlr.sail.harness.HarnessChat;
import ai.singlr.sail.harness.Harnesses;
import java.nio.file.Path;
import java.time.Instant;
import java.util.Base64;
import java.util.List;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * A message carries what its person uploaded to the chat's own drops folder: named by path in the
 * log and to the harness, an image handed as an image, and nothing a send names is read before it
 * is known to be that chat's.
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class ChatAttachedTest {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String ENDS = line("02b-relay-stdio", 138);
  private static final String CLIENT = "0f8fad5b-d9cb-469f-a165-70867728950e";
  private static final String PNG = Base64.getEncoder().encodeToString(ImageHeaderTest.png(16, 16));

  /** What only the script that reads images says. */
  private static final String READS_IMAGES = "base64 -w0";

  /** What only the script that checks what is attached says. */
  private static final String CHECKS = "|| exit 3";

  @TempDir Path dir;
  private ChatBench bench;
  private String session;
  private String shot;
  private String report;

  @BeforeEach
  void setUp() {
    bench = new ChatBench(dir);
    session = bench.samsChat();
    shot = AgentUnit.dropsDir(session) + "/1-shot.png";
    report = AgentUnit.dropsDir(session) + "/2-report.pdf";
  }

  @AfterEach
  void tearDown() {
    bench.close();
  }

  private List<List<String>> ranInside(String fragment) {
    return bench.processes.container().commands().stream()
        .filter(command -> String.join(" ", command).contains(fragment))
        .toList();
  }

  @Test
  void aMessageNamesWhatItCarriesAndHandsAnImageAsAnImage() {
    bench.processes.container().wroteFile(shot, PNG);

    var sent = bench.send(session, "look", null, List.of(shot, report));

    assertEquals(new ChatHost.Sent(1, false), sent);
    assertEquals(
        List.of(
            LiveStream.userMessage(
                "look\n\nAttached:\n" + shot + "\n" + report,
                new LiveStream.Image("image/png", PNG))),
        bench.processes.latest().written);
    var logged = bench.items(session).getFirst();
    assertEquals(List.of(shot, report), logged.get("attachments"));
    assertEquals(
        "look", logged.get("text"), "the log holds the person's words and paths, no bytes");
    assertEquals(
        Harnesses.of("claude-code")
            .chat()
            .orElseThrow()
            .argv(
                new HarnessChat.Launch("default", null, null, AgentUnit.dropsDir(session), false)),
        bench.processes.starts.getFirst().command(),
        "the chat reads its drops folder without asking");
    var made = ranInside("mkdir").getFirst();
    assertEquals(
        List.of("mkdir", "-p", "-m", "700", "--", AgentUnit.dropsDir(session)),
        made.subList(made.indexOf("mkdir"), made.size()),
        "the folder is there before the harness is given it");
    assertEquals(1, ranInside(CHECKS).size());
    assertTrue(ranInside(CHECKS).getFirst().containsAll(List.of(shot, report)));
  }

  /** A message that carries nothing says no {@code attachments}, and one waiting so is handed. */
  @Test
  void aMessageThatCarriesNothingSaysNothingOfItAndIsHandedAsItIs() {
    bench.store.append(session, "message", "{\"text\":\"old\",\"queued\":true}", Instant.EPOCH);

    assertEquals(new ChatHost.Sent(2, true), bench.send(session, "new", null));

    assertEquals(List.of("message", "message", "delivered"), bench.kinds(session));
    assertFalse(bench.items(session).get(1).containsKey("attachments"));
    assertEquals(List.of(LiveStream.userMessage("old")), bench.processes.latest().written);
  }

  @Test
  void aMessageOfAttachmentsAloneNeedsNoWordsAndOneOfNeitherIsRefused() {
    bench.send(session, null, null, List.of(report));

    assertEquals(
        List.of(LiveStream.userMessage("Attached:\n" + report)), bench.processes.latest().written);
    assertEquals("", bench.items(session).getFirst().get("text"));
    assertEquals(List.of(report), bench.items(session).getFirst().get("attachments"));
    assertThrows(IllegalArgumentException.class, () -> bench.send(session, " ", null, List.of()));
    assertThrows(IllegalArgumentException.class, () -> bench.send(session, null, null, null));
  }

  @Test
  void aMessageLeftWaitingCarriesWhatItCarriedWhenItIsHanded() {
    bench.send(session, "first");
    bench.says(INIT);
    bench.processes.container().wroteFile(shot, PNG);

    var queued = bench.send(session, "second", null, List.of(shot));
    var fake = bench.says(ENDS);

    assertEquals(new ChatHost.Sent(3, true), queued);
    assertEquals(
        List.of(
            LiveStream.userMessage("first"),
            LiveStream.userMessage(
                "second\n\nAttached:\n" + shot, new LiveStream.Image("image/png", PNG))),
        fake.written);
    assertEquals(1, ranInside(READS_IMAGES).size(), "read when it is handed, once");
  }

  @Test
  void aForgedPathIsRefusedWithNothingReadLoggedOrStarted() {
    var other = bench.samsChat();
    var forged =
        List.<Object>of(
            "/etc/passwd",
            AgentUnit.dropsDir(session) + "/../" + session + "/1-shot.png",
            AgentUnit.dropsDir(other) + "/1-shot.png",
            AgentUnit.dropsDir(session) + "/1-a/../../../.ssh/id_ed25519");
    for (var path : forged) {
      assertEquals(
          ChatAttachments.NOT_UPLOADED,
          assertThrows(
                  IllegalArgumentException.class,
                  () -> bench.send(session, "look", null, List.of(shot, path)))
              .getMessage());
    }
    assertEquals(List.of(), bench.kinds(session));
    assertEquals(List.of(), bench.processes.starts);
    assertEquals(List.of(), ranInside("bash"), "nothing is asked of the workspace");
  }

  @Test
  void aChatThatIsNotTheCallersSaysNothingOfWhatANamedPathIs() {
    for (var paths : List.of(List.of(shot), List.of("/etc/passwd"))) {
      var refused =
          assertThrows(
              ApiException.class,
              () -> as("tom", () -> bench.host.send(session, "look", null, paths)));
      assertEquals("not_found", refused.code(), "no chat of theirs, whatever it names");
    }
    assertEquals(List.of(), ranInside("bash"));
  }

  @Test
  void aWorkspaceThatDoesNotSayWhatIsThereSendsNothing() {
    bench.processes.container().failing(CHECKS, "no answer");

    var refused =
        assertThrows(ApiException.class, () -> bench.send(session, "look", null, List.of(shot)));

    assertEquals("container_error", refused.code());
    assertEquals(List.of(), bench.kinds(session));
    assertEquals(List.of(), bench.processes.starts);
  }

  @Test
  void aSendAgainUnderItsIdIsTheFirstOnlyWithWhatItCarried() {
    var first = bench.send(session, "look", CLIENT, List.of(shot));

    assertEquals(first, bench.send(session, "look", CLIENT, List.of(shot)));
    assertEquals(1, ranInside(CHECKS).size(), "the first's answer, nothing asked again");
    for (var other : List.of(List.of(), List.of(report), List.of(shot, report))) {
      assertEquals(
          "conflict",
          assertThrows(ApiException.class, () -> bench.send(session, "look", CLIENT, other))
              .code());
    }
    assertEquals(List.of("message"), bench.kinds(session));
  }

  /**
   * The workspace is asked what is attached with the chat's lock free, so a workspace slow to
   * answer holds none of the chat's other sends; and a send under the same id that the chat took
   * while it answered is given that send's answer, logged once.
   */
  @Test
  void theWorkspaceIsAskedWithTheChatsLockFreeAndASendTakenMeanwhileIsAnsweredOnce()
      throws InterruptedException {
    var meanwhile = new AtomicReference<ChatHost.Sent>();
    var once = new AtomicBoolean();
    bench
        .processes
        .container()
        .before(
            CHECKS,
            () -> {
              if (once.compareAndSet(false, true)) {
                var other =
                    Thread.ofPlatform()
                        .start(
                            () ->
                                meanwhile.set(bench.send(session, "look", CLIENT, List.of(shot))));
                try {
                  other.join();
                } catch (InterruptedException interrupted) {
                  throw new IllegalStateException(interrupted);
                }
              }
            });

    var sent = bench.send(session, "look", CLIENT, List.of(shot));

    assertEquals(new ChatHost.Sent(1, false), meanwhile.get(), "sent while the workspace answered");
    assertEquals(meanwhile.get(), sent);
    assertEquals(List.of("message"), bench.kinds(session));
  }

  @Test
  void theChatsEndTakesWhatWasAttachedWithIt() {
    as(
        "sam",
        () -> {
          bench.host.end(session);
          return null;
        });

    var removal = ranInside("rm").getFirst();
    assertEquals(
        List.of(
            "rm",
            "-rf",
            "--one-file-system",
            "--",
            AgentUnit.dropsDir(session),
            AgentUnit.chatDir(session)),
        removal.subList(removal.indexOf("rm"), removal.size()));
    assertFalse(removal.contains("bash"), "its arguments are a list, never a shell's words");
  }
}
