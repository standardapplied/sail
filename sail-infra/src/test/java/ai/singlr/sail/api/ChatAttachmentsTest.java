/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.HarnessChat;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collections;
import java.util.List;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

/**
 * What a message carries is a claim until it is checked: by shape with nothing read, then by the
 * scripts themselves, run here on real files, links and folders, as the dev user runs them.
 *
 * <p>The scripts are the workspace's, written for its GNU tools: run where those are.
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
@EnabledOnOs(OS.LINUX)
class ChatAttachmentsTest {

  private static final String SESSION = "0f8fad5b-d9cb-469f-a165-70867728950e";
  private static final String OTHER = "7c9e6679-7425-40de-944b-e07fc1f90ae7";
  private static final String FOLDER = "/home/dev/.sail/drops/" + SESSION + "/";
  private static final byte[] PNG = ImageHeaderTest.png(16, 16);
  private static final byte[] JPEG = ImageHeaderTest.jpeg(0xc0, 16, 16);

  @TempDir Path dir;

  /** A shell that runs what follows {@code --} here, as the workspace would. */
  private static final class Here implements ShellExec {
    final List<List<String>> ran = new ArrayList<>();
    final List<String> printed = new ArrayList<>();

    @Override
    public Result exec(List<String> command) {
      throw new UnsupportedOperationException();
    }

    @Override
    public Result exec(List<String> command, Path workDir, Duration timeout)
        throws IOException, InterruptedException {
      ran.add(command);
      var process =
          new ProcessBuilder(command.subList(command.indexOf("--") + 1, command.size())).start();
      var out = new String(process.getInputStream().readAllBytes(), StandardCharsets.ISO_8859_1);
      printed.add(out);
      return new Result(process.waitFor(), out, "");
    }

    @Override
    public boolean isDryRun() {
      return false;
    }
  }

  /** A shell that answers every command with {@code answer}, or fails as {@code failure}. */
  private record Scripted(Result answer, Exception failure) implements ShellExec {
    @Override
    public Result exec(List<String> command) {
      throw new UnsupportedOperationException();
    }

    @Override
    public Result exec(List<String> command, Path workDir, Duration timeout)
        throws IOException, InterruptedException, TimeoutException {
      switch (failure) {
        case IOException io -> throw io;
        case InterruptedException interrupted -> throw interrupted;
        case TimeoutException late -> throw late;
        case null, default -> {}
      }
      return answer;
    }

    @Override
    public boolean isDryRun() {
      return false;
    }
  }

  private String file(String name, byte[] head, int size) throws IOException {
    var bytes = Arrays.copyOf(head, size);
    return Files.write(dir.resolve(name), bytes).toString();
  }

  private static String line(byte[] head, int size) {
    return Base64.getEncoder().encodeToString(Arrays.copyOf(head, size));
  }

  @Test
  void aSendNamesOnlyNamesDirectlyInItsChatsOwnDropsFolder() {
    assertEquals(List.of(), ChatAttachments.checked(SESSION, null));
    assertEquals(List.of(), ChatAttachments.checked(SESSION, List.of()));
    var named = List.of(FOLDER + "1-shot.png", FOLDER + "22-a.b_c-d." + "x".repeat(88));
    assertEquals(named, ChatAttachments.checked(SESSION, named));
    assertEquals(numbered(20), ChatAttachments.checked(SESSION, numbered(20)));

    var forged =
        List.<Object>of(
            FOLDER + "1-shot.png\n",
            FOLDER + "shot.png",
            FOLDER + "1-",
            FOLDER + "1-" + "x".repeat(97),
            FOLDER + "1-a/b",
            FOLDER + "1-a b",
            FOLDER + "../" + SESSION + "/1-a",
            FOLDER + "1-a/../../../../.ssh/id",
            "/home/dev/.sail/drops/" + OTHER + "/1-a",
            "/home/dev/.sail/drops/" + SESSION,
            "/home/dev/.sail/dropsX" + SESSION + "/1-a",
            "x" + FOLDER + "1-a",
            "/etc/passwd",
            "~/.sail/drops/" + SESSION + "/1-a",
            "",
            7,
            List.of(FOLDER + "1-a"));
    for (var path : forged) {
      assertEquals(
          ChatAttachments.NOT_UPLOADED,
          assertThrows(
                  IllegalArgumentException.class,
                  () -> ChatAttachments.checked(SESSION, List.of(path)),
                  String.valueOf(path))
              .getMessage());
    }
    for (var body : List.of("a string", numbered(21), List.of(FOLDER + "1-a", FOLDER + "1-a"))) {
      assertThrows(
          IllegalArgumentException.class,
          () -> ChatAttachments.checked(SESSION, body),
          "no list, 21 of them, or one named twice");
    }
    assertThrows(
        IllegalArgumentException.class,
        () -> ChatAttachments.checked("not-a-chat", List.of(FOLDER + "1-a")));
  }

  private static List<String> numbered(int count) {
    return java.util.stream.IntStream.rangeClosed(1, count)
        .mapToObj(n -> FOLDER + n + "-a")
        .toList();
  }

  @Test
  void whatIsAttachedIsAFileOrAFolderReachedThroughNoLink() throws Exception {
    var here = new Here();
    var attachments = new ChatAttachments(here, "acme-try");
    var file = file("1-notes.log", new byte[] {'h', 'i'}, 2);
    var folder = Files.createDirectory(dir.resolve("2-tree")).toString();
    var outside = Files.createTempFile("outside", ".txt");
    var link = Files.createSymbolicLink(dir.resolve("3-link"), outside).toString();
    var linked = Files.createSymbolicLink(dir.resolve("linked"), dir);
    var pipe = dir.resolve("5-pipe").toString();
    assertEquals(0, new ProcessBuilder("mkfifo", pipe).start().waitFor());

    attachments.present(List.of());
    assertEquals(List.of(), here.ran, "nothing attached asks the workspace nothing");
    attachments.present(List.of(file, folder));
    assertEquals(
        List.of("incus", "exec", "acme-try", "--user", "1000"),
        here.ran.getFirst().subList(0, 5),
        "asked in the workspace, as the dev user");

    for (var absent :
        List.of(
            link,
            linked.resolve("1-notes.log").toString(),
            dir.resolve("4-never").toString(),
            pipe,
            dir + "/./1-notes.log",
            "-e")) {
      assertEquals(
          ChatAttachments.NOT_UPLOADED,
          assertThrows(
                  IllegalArgumentException.class,
                  () -> attachments.present(List.of(file, absent)),
                  absent)
              .getMessage());
    }
    Files.delete(outside);
  }

  @Test
  void aWorkspaceThatDoesNotSayRefusesTheSendAsNoAnswer() {
    var failures =
        Arrays.<Exception>asList(
            new IOException("gone"), new TimeoutException("late"), new InterruptedException());
    for (var failure : failures) {
      var attachments = new ChatAttachments(new Scripted(null, failure), "acme-try");
      var refused =
          assertThrows(ApiException.class, () -> attachments.present(List.of(FOLDER + "1-a")));
      assertEquals("container_error", refused.code());
      assertEquals(List.of(), attachments.images(List.of(FOLDER + "1-a")), "paths only");
      assertThrows(IOException.class, () -> attachments.folder(SESSION));
    }
    assertTrue(Thread.interrupted(), "an interrupt is kept for the caller");
    var failed =
        new ChatAttachments(new Scripted(new ShellExec.Result(1, "", "denied"), null), "acme-try");
    assertEquals(
        "container_error",
        assertThrows(ApiException.class, () -> failed.present(List.of(FOLDER + "1-a"))).code(),
        "an exit that is not the script's own says nothing of the path");
    assertEquals(
        "denied", assertThrows(IOException.class, () -> failed.folder(SESSION)).getMessage());
  }

  @Test
  void anImageIsOneByItsFirstBytesWhateverItsNameSays() throws IOException {
    var here = new Here();
    var attachments = new ChatAttachments(here, "acme-try");
    var gif = ImageHeaderTest.gif("GIF89a", 16, 16);
    var old = ImageHeaderTest.gif("GIF87a", 16, 16);
    var webp = ImageHeaderTest.webp(16, 16);
    var wave = "RIFF____WAVE".getBytes(StandardCharsets.ISO_8859_1);
    var outside = Files.write(Files.createTempFile("outside", ".png"), Arrays.copyOf(PNG, 64));
    var paths =
        List.of(
            file("1-shot.txt", PNG, 64),
            file("2-says.png", "not a png at all".getBytes(StandardCharsets.ISO_8859_1), 16),
            file("3-photo", JPEG, 40),
            file("4-a.gif", gif, 12),
            file("5-b.gif", old, 13),
            file("6-c.webp", webp, 30),
            file("7-sound.png", wave, 20),
            file("8-big.png", PNG, ChatAttachments.IMAGE_BYTES + 1),
            Files.createSymbolicLink(dir.resolve("9-link.png"), outside).toString(),
            Files.createDirectory(dir.resolve("10-tree")).toString(),
            dir.resolve("11-never.png").toString(),
            file("12-short.png", new byte[] {(byte) 0x89, 'P', 'N', 'G'}, 4),
            file("13-most.png", PNG, ChatAttachments.IMAGE_BYTES),
            file("14-long.png", ImageHeaderTest.png(1200, ChatAttachments.IMAGE_SIDE + 1), 64),
            file("15-wide.jpg", ImageHeaderTest.jpeg(0xc0, ChatAttachments.IMAGE_SIDE + 1, 9), 40),
            file("16-side.png", ImageHeaderTest.png(ChatAttachments.IMAGE_SIDE, 1), 24));

    assertEquals(List.of(), attachments.images(List.of()));
    assertEquals(List.of(), here.ran, "nothing attached reads nothing");
    var images = attachments.images(paths);

    assertEquals(
        List.of(
            new HarnessChat.Image("image/png", line(PNG, 64)),
            new HarnessChat.Image("image/jpeg", line(JPEG, 40)),
            new HarnessChat.Image("image/gif", line(gif, 12)),
            new HarnessChat.Image("image/gif", line(old, 13)),
            new HarnessChat.Image("image/webp", line(webp, 30)),
            new HarnessChat.Image("image/png", line(PNG, ChatAttachments.IMAGE_BYTES)),
            new HarnessChat.Image(
                "image/png", line(ImageHeaderTest.png(ChatAttachments.IMAGE_SIDE, 1), 24))),
        images,
        "a PNG named .txt is an image; a .png that is none, one past 5 MB, a link, a folder, a"
            + " name never uploaded, four bytes, and a picture longer or wider than the model"
            + " reads are not");
    assertEquals(
        images.size() + 2,
        here.printed.getLast().lines().filter(line -> !line.isEmpty()).count(),
        "the workspace sends the bytes of nothing that does not begin as an image, and of"
            + " nothing past 5 MB; the two too large a side are refused where they are read");
    Files.delete(outside);
  }

  /**
   * The read is bounded before bytes cross into the host: a file's size is asked first, and once
   * the 20 MB a message hands as images are printed, no byte of a further image is.
   */
  @Test
  void theWorkspaceReadsNoMoreThanAMessagesImages() throws IOException {
    var here = new Here();
    var paths = new ArrayList<String>();
    for (var n = 1; n <= 5; n++) {
      paths.add(file(n + "-shot.png", PNG, ChatAttachments.IMAGE_BYTES));
    }
    paths.add(file("6-small.png", PNG, 24));

    var images = new ChatAttachments(here, "acme-try").images(paths);

    assertEquals(4, images.size());
    assertEquals(
        List.of(true, true, true, true, false, false),
        here.printed.getLast().lines().map(line -> !line.isEmpty()).toList(),
        "the fifth and what follows it are not read once 20 MB were");
    var asked = here.ran.getLast();
    assertEquals(
        List.of(
            Integer.toString(ChatAttachments.IMAGE_BYTES),
            Integer.toString(ChatAttachments.MESSAGE_IMAGE_BYTES)),
        asked.subList(asked.indexOf("sail-chat-attachments") + 1, asked.size() - paths.size()));
  }

  /** The workspace is the dev user's: what the script prints is checked again where it is read. */
  @Test
  void whatTheWorkspacePrintsIsCheckedAgainAndBoundedAMessage() {
    var most = line(PNG, ChatAttachments.IMAGE_BYTES);
    var refused =
        String.join(
            "\n",
            line(PNG, ChatAttachments.IMAGE_BYTES + 1),
            line(PNG, 24) + "\"}",
            line(PNG, 24) + "A",
            line(ImageHeaderTest.png(1, ChatAttachments.IMAGE_SIDE + 1), 24),
            line(new byte[] {(byte) 0x89, 'P', 'N', 'G', 'x', 'x', 'x', 'x'}, 12),
            "!" + line(PNG, 24).substring(1),
            "",
            line(PNG, 30));
    assertEquals(
        List.of(),
        new ChatAttachments(new Scripted(new ShellExec.Result(0, refused, ""), null), "acme-try")
            .images(numbered(7)),
        "one past 5 MB, one that is not base64, one cut short, one taller"
            + " than the model reads, one that only begins as a PNG"
            + " does, one of another alphabet and nothing are no image, and a line past the paths"
            + " asked is no one's");
    var five = String.join("\n", most, most, most, most, line(JPEG, 30));
    assertEquals(
        Collections.nCopies(4, new HarnessChat.Image("image/png", most)),
        new ChatAttachments(new Scripted(new ShellExec.Result(0, five, ""), null), "acme-try")
            .images(numbered(5)),
        "four of 5 MB are the 20 MB a message hands as images; the fifth goes as its path");
  }

  @Test
  void theHarnessIsToldThePersonsWordsThenEachPath() {
    assertEquals("hi", ChatAttachments.said("hi", List.of()));
    assertEquals(
        "look\n\nAttached:\n" + FOLDER + "1-a.pdf\n" + FOLDER + "2-b.log",
        ChatAttachments.said("look", List.of(FOLDER + "1-a.pdf", FOLDER + "2-b.log")));
    assertEquals(
        "Attached:\n" + FOLDER + "1-a.pdf", ChatAttachments.said(" ", List.of(FOLDER + "1-a.pdf")));
  }
}
