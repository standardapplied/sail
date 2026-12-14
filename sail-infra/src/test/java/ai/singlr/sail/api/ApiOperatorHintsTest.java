/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.engine.OperatorCommand;
import java.util.List;
import org.junit.jupiter.api.Test;

/**
 * Every operations-layer message that names a {@code sail} command for its operator to type,
 * rendered for the operator the layer is given.
 */
class ApiOperatorHintsTest {

  private static final OperatorCommand SUDO = OperatorCommand.SUDO;
  private static final OperatorCommand PLAIN = OperatorCommand.PLAIN;

  private static List<String> hints(OperatorCommand operator) {
    return List.of(
        operator.render(ProjectLoader.stopped("gamma").remedy()),
        operator.render(ProjectReader.absent("gamma").remedy()),
        operator.render((Remedied) SailOperations.storeUnavailable("Run store")));
  }

  @Test
  void aSudoCallerOnARootBoxIsToldEveryCommandWithSudo() {
    assertEquals(
        List.of(
            "Start the container before retrying.",
            "Create it with 'sudo sail project create gamma'.",
            "Run store not available. Start the server with 'sudo sail server start'."),
        hints(SUDO));
  }

  @Test
  void rootOrABoxsOwnAccountIsToldEveryCommandAsToday() {
    assertEquals(
        List.of(
            "Start the container before retrying.",
            "Create it with 'sail project create gamma'.",
            "Run store not available. Start the server with 'sail server start'."),
        hints(PLAIN));
  }
}
