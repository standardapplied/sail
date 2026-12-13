/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.engine.NameValidator;
import java.util.List;
import org.junit.jupiter.api.Test;

/**
 * The template's place among a project's workspaces ({@code -tmpl}): a place the terminal host
 * takes beside a workspace's name, which no workspace can be named, and whose session runs in the
 * project's template instance.
 */
class TemplatePlaceTest {

  @Test
  void aPlaceIsAWorkspacesNameOrTheTemplatesAndNothingElse() {
    assertDoesNotThrow(() -> PtyMessage.requireValidPlace("-tmpl"));
    assertDoesNotThrow(() -> PtyMessage.requireValidPlace("t-1a2b3c4d"));
    for (var refused : List.of("-tmpl2", "--tmpl", "-other", "Tmpl", "")) {
      assertEquals(
          "Invalid workspace name: '"
              + refused
              + "'. Must match [a-z0-9][a-z0-9-]*, as a project name does.",
          assertThrows(IllegalArgumentException.class, () -> PtyMessage.requireValidPlace(refused))
              .getMessage());
    }
  }

  @Test
  void noWorkspaceCanBeNamedAsTheTemplatesPlace() {
    assertFalse(NameValidator.isValidProjectName(PtyMessage.TEMPLATE_PLACE));
    assertThrows(
        IllegalArgumentException.class,
        () -> NameValidator.requireValidWorkspaceName(PtyMessage.TEMPLATE_PLACE));
  }

  @Test
  void aSessionInTheTemplatesPlaceRunsInTheProjectsTemplateInstance() {
    var origin =
        new PtySession.Origin(
            "app-1", "i-1", "ada", "app", null, List.of("bash"), PtyMessage.TEMPLATE_PLACE);

    assertEquals("app--tmpl", origin.instance());
  }
}
