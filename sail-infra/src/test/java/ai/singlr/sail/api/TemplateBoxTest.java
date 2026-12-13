/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.engine.TemplateEdit;
import java.io.IOException;
import java.time.Instant;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.function.Executable;

/** The box of a server with no container engine: every template verb says it builds none. */
class TemplateBoxTest {

  private static final Instant AT = Instant.parse("2026-12-12T10:00:00Z");
  private static final TemplateEdit.Editing MARK = new TemplateEdit.Editing("ada", AT);

  @Test
  void aServerWithNoEngineRefusesEveryVerbInTheSameWords() {
    var none = TemplateBox.NONE;
    var verbs =
        List.<Executable>of(
            () -> none.build("app"),
            () -> none.open("app", "ada"),
            () -> none.save("app", "ada", "Added jq.", MARK),
            () -> none.discard("app", MARK),
            () -> none.takeOver("app", "ada", AT, MARK),
            () -> none.resume("app", MARK),
            () -> none.rest("app", MARK, true),
            () -> none.attended("app"),
            () -> none.held("app", MARK));

    for (var verb : verbs) {
      var refused = assertThrows(ApiException.class, verb);
      assertEquals(ErrorCode.CONTAINER_ERROR, refused.failure().errorCode());
      assertEquals(
          "This server has no container engine, so it builds no templates.",
          refused.failure().errorMessage());
    }
    assertDoesNotThrow(
        () -> none.neverBegan("app", "ada", AT, new IOException("no engine")),
        "it keeps no record to write one in");
    assertEquals(Optional.empty(), none.acting("ada"), "and nobody acts on a box it has not");
  }
}
