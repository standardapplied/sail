/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Strings;
import java.util.Objects;

/**
 * A harness's own sign-in, which a person makes inside their workspace with a subscription or the
 * vendor's account, and which Sail never holds: the {@code name} a person knows it by, {@code how}
 * it goes in the one line the New Session panel says of a terminal, what a person must do first
 * that the line cannot hold ({@code more}, said behind Learn more; none for nothing), the {@code
 * command} that runs it in a terminal of its own, which the person completes there and the harness
 * keeps in their workspace, and the {@code status} command that says whether the workspace holds
 * it, by its exit alone (0 for yes): neither is ever read beyond that, and the harness's store is
 * never opened by Sail. Both are run as a shell reads them, as the harness's own commands are.
 */
public record SignIn(String name, Remedy how, Remedy more, String command, String status) {

  public SignIn {
    Strings.requireNonBlank(name, "name");
    Objects.requireNonNull(how, "how");
    Objects.requireNonNull(more, "more");
    Strings.requireNonBlank(command, "command");
    Strings.requireNonBlank(status, "status");
  }
}
