/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Strings;
import java.util.List;
import java.util.Objects;
import java.util.regex.Pattern;

/**
 * A harness's own sign-in, which a person makes inside their workspace with a subscription or the
 * vendor's account, and which Sail never holds: the {@code name} a person knows it by, {@code how}
 * it goes in the one line the New Session panel says of a terminal, what a person must do first
 * that the line cannot hold ({@code more}, said behind Learn more; none for nothing), the {@code
 * command} that runs it in a terminal of its own, which the person completes there and the harness
 * keeps in their workspace, and the {@code status} command that says whether the workspace holds
 * it, by its exit alone: 0 for yes, the {@code signedOut} exit the harness is measured to give for
 * no, and any other end, a status that does not finish in time or cannot run included, no answer,
 * never taken for no. Neither is ever read beyond that, and the harness's store is never opened by
 * Sail. Both are run as a shell reads them, as the harness's own commands are.
 *
 * <p>What a client shows beside the command's terminal is declared here too: the one {@code line}
 * that says what the person does there, and the {@code hosts} the sign-in page's link is on, as the
 * command prints it. A client opens a printed link in the person's browser only when it is {@code
 * https} on one of them exactly, since a workspace's profile prints into the same terminal first.
 */
public record SignIn(
    String name,
    Remedy how,
    Remedy more,
    String command,
    String status,
    int signedOut,
    Remedy line,
    List<String> hosts) {

  /** The highest exit a status can give of its own: from 124 up, a timeout's or the shell's. */
  public static final int LAST_OWN_EXIT = 123;

  private static final Pattern HOST =
      Pattern.compile("[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+");

  public SignIn {
    Strings.requireNonBlank(name, "name");
    Objects.requireNonNull(how, "how");
    Objects.requireNonNull(more, "more");
    Strings.requireNonBlank(command, "command");
    Strings.requireNonBlank(status, "status");
    if (signedOut < 1 || signedOut > LAST_OWN_EXIT) {
      throw new IllegalArgumentException(
          "a status's signed-out exit is its own, 1 to "
              + LAST_OWN_EXIT
              + ", never 0 or the shell's or a timeout's: "
              + signedOut);
    }
    Objects.requireNonNull(line, "line");
    hosts = List.copyOf(hosts);
    if (hosts.isEmpty()) {
      throw new IllegalArgumentException("a sign-in names the hosts its page's link is on");
    }
    for (var host : hosts) {
      if (!HOST.matcher(host).matches()) {
        throw new IllegalArgumentException(
            "'" + host + "' is not a host in lower case with no port, path or trailing dot");
      }
    }
  }
}
