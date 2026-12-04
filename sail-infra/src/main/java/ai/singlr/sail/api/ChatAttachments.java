/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.AgentUnit;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.HarnessChat;
import java.io.IOException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Base64;
import java.util.HashSet;
import java.util.List;
import java.util.Objects;
import java.util.concurrent.TimeoutException;
import java.util.regex.Pattern;

/**
 * What a person's message carries: files their app uploaded to the chat's own drops folder in its
 * workspace, named to the send by their paths. A path is a claim until it is checked: by its exact
 * shape first, which nothing outside that folder has, then in the workspace, as the dev user, where
 * it must be a file or a folder reached through no link. The harness is told each path, and given
 * an image as an image; the log holds paths, never bytes.
 */
final class ChatAttachments {

  /** The most a message carries. */
  static final int MOST = 20;

  /** The most bytes of an image the model reads. */
  static final int IMAGE_BYTES = 5 << 20;

  /**
   * The most bytes of images one message hands the harness as images: past it the request the
   * harness makes of its API is refused whole, so the rest go as their paths.
   */
  static final int MESSAGE_IMAGE_BYTES = 20 << 20;

  /**
   * The most pixels on a side of an image the model reads: the harness's API refuses a request that
   * holds a larger one, and the image stays in the conversation it then resumes.
   */
  static final int IMAGE_SIDE = 8000;

  /** How long the workspace has to answer for a message's attachments. */
  static final Duration PATIENCE = Duration.ofSeconds(30);

  /** What a send that names something not uploaded to its chat is told. */
  static final String NOT_UPLOADED =
      "Something you attached is not in this chat any more. Attach it again.";

  /** The exit of {@link #PRESENT} for a path that is no file or folder of its own. */
  private static final int ABSENT = 3;

  private static final String NAME = "[0-9]+-[A-Za-z0-9._-]{1,96}";

  private static final Pattern BASE64 = Pattern.compile("[A-Za-z0-9+/]+={0,2}");

  /**
   * Exits {@value #ABSENT} unless each path is the path {@code realpath} gives it, so no part of it
   * is a link, and a file or a folder.
   */
  private static final String PRESENT =
      """
      for path in "$@"; do
        [ "$(realpath -e -- "$path" 2>/dev/null)" = "$path" ] || exit 3
        [ -f "$path" ] || [ -d "$path" ] || exit 3
      done
      """;

  /**
   * Prints a line per path: the file in base64 when it is a file reached through no link that
   * starts as an image does, of at most {@code $1} bytes and of no more than is left of the {@code
   * $2} bytes a message hands as images, else nothing. A file's size is asked before a byte of it
   * is read, so no more than a message's images cross into the host from a workspace that runs this
   * script as it is. What it prints is checked again where it is read ({@link #images}).
   */
  private static final String IMAGES =
      """
      most=$1
      left=$2
      shift 2
      for path in "$@"; do
        if [ "$(realpath -e -- "$path" 2>/dev/null)" = "$path" ] && [ -f "$path" ]; then
          size=$(stat -c %s -- "$path")
          if [ "$size" -le "$most" ] && [ "$size" -le "$left" ]; then
            case $(head -c 12 -- "$path" | od -An -tx1 | tr -d ' \\n') in
              89504e470d0a1a0a*|ffd8ff*|474946383[79]61*|52494646????????57454250)
                head -c "$size" -- "$path" | base64 -w0
                left=$((left - size)) ;;
            esac
          fi
        fi
        echo
      done
      """;

  private final ShellExec shell;
  private final String instance;

  /**
   * The attachments of a chat in workspace {@code instance}, checked and read through {@code
   * shell}.
   */
  ChatAttachments(ShellExec shell, String instance) {
    this.shell = Objects.requireNonNull(shell, "shell");
    this.instance = Objects.requireNonNull(instance, "instance");
  }

  /**
   * The attachments a send of chat {@code session} names ({@code named}, null for none): at most
   * {@link #MOST} paths, each once, each a name directly in the chat's own drops folder.
   *
   * @throws IllegalArgumentException for anything else, with nothing read
   */
  static List<String> checked(String session, Object named) {
    if (named == null) {
      return List.of();
    }
    var shape = Pattern.compile(Pattern.quote(AgentUnit.dropsDir(session) + "/") + NAME);
    if (!(named instanceof List<?> paths)
        || paths.size() > MOST
        || new HashSet<>(paths).size() != paths.size()
        || !paths.stream()
            .allMatch(path -> path instanceof String s && shape.matcher(s).matches())) {
      throw new IllegalArgumentException(NOT_UPLOADED);
    }
    return paths.stream().map(String.class::cast).toList();
  }

  /**
   * Makes chat {@code session}'s drops folder in the workspace, the dev user's alone, so the
   * harness started for it is given a folder that is there.
   */
  void folder(String session) throws IOException {
    var made = run(List.of("mkdir", "-p", "-m", "700", "--", AgentUnit.dropsDir(session)));
    if (!made.ok()) {
      throw new IOException(made.reason());
    }
  }

  /**
   * Checks in the workspace that each of {@code paths} is a file or a folder reached through no
   * link.
   *
   * @throws IllegalArgumentException when one is not
   * @throws ApiException {@code container_error} when the workspace does not say
   */
  void present(List<String> paths) {
    if (paths.isEmpty()) {
      return;
    }
    int exit;
    try {
      exit = run(script(PRESENT, paths)).exitCode();
    } catch (IOException unanswered) {
      exit = -1;
    }
    if (exit == ABSENT) {
      throw new IllegalArgumentException(NOT_UPLOADED);
    }
    if (exit != 0) {
      throw new ApiException(
          ErrorCode.CONTAINER_ERROR,
          "The workspace did not say whether what you attached is there, so the message was not"
              + " sent.",
          "Send it again.");
    }
  }

  /**
   * The images among {@code paths} in the workspace, each as the harness is handed it: a file of at
   * most {@link #IMAGE_BYTES} that starts as a PNG, a JPEG, a GIF or a WebP does, whatever its name
   * says, and whose header declares at most {@link #IMAGE_SIDE} pixels a side, {@link
   * #MESSAGE_IMAGE_BYTES} of them a message at most. A workspace that does not answer gives none:
   * every attachment is still named by its path.
   */
  List<HarnessChat.Image> images(List<String> paths) {
    if (paths.isEmpty()) {
      return List.of();
    }
    String printed;
    try {
      var arguments = new ArrayList<String>();
      arguments.add(Integer.toString(IMAGE_BYTES));
      arguments.add(Integer.toString(MESSAGE_IMAGE_BYTES));
      arguments.addAll(paths);
      printed = run(script(IMAGES, arguments)).stdout();
    } catch (IOException unanswered) {
      return List.of();
    }
    var images = new ArrayList<HarnessChat.Image>();
    var left = MESSAGE_IMAGE_BYTES;
    for (var line : printed.lines().limit(paths.size()).toList()) {
      var header = header(line, Math.min(left, IMAGE_BYTES));
      if (header != null && header.within(IMAGE_SIDE)) {
        images.add(new HarnessChat.Image(header.mediaType(), line));
        left -= size(line);
      }
    }
    return List.copyOf(images);
  }

  /**
   * What the harness is told a message of {@code text} carrying {@code paths} says: the person's
   * words, then each path, which it reads as it reads any file.
   */
  static String said(String text, List<String> paths) {
    if (paths.isEmpty()) {
      return text;
    }
    var attached = "Attached:\n" + String.join("\n", paths);
    return text.isBlank() ? attached : text + "\n\n" + attached;
  }

  /**
   * The header of the image {@code data} is in base64, of at most {@code most} bytes; null for what
   * is larger, not base64 in whole quads, or no image by its own bytes.
   */
  private static ImageHeader header(String data, int most) {
    if (data.length() % 4 != 0 || !BASE64.matcher(data).matches() || size(data) > most) {
      return null;
    }
    return ImageHeader.read(Base64.getDecoder().decode(data));
  }

  /** How many bytes {@code data}, base64 in whole quads, holds. */
  private static int size(String data) {
    var padding = data.endsWith("==") ? 2 : data.endsWith("=") ? 1 : 0;
    return data.length() / 4 * 3 - padding;
  }

  private static List<String> script(String script, List<String> arguments) {
    var command = new ArrayList<>(List.of("bash", "-c", script, "sail-chat-attachments"));
    command.addAll(arguments);
    return command;
  }

  private ShellExec.Result run(List<String> command) throws IOException {
    try {
      return shell.exec(ContainerExec.asDevUser(instance, command), null, PATIENCE);
    } catch (TimeoutException unanswered) {
      throw new IOException(unanswered);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new IOException(interrupted);
    }
  }
}
