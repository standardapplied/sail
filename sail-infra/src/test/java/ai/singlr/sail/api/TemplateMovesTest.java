/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.Test;

/**
 * Each move of a template this server makes, told to every listener: a build's step started, and
 * nothing for a step done.
 */
class TemplateMovesTest {

  @Test
  void everyListenerIsToldEachStepABuildStartsAndNothingOfAStepDone() {
    var moves = new TemplateMoves();
    var first = new ArrayList<String>();
    var second = new ArrayList<String>();
    moves.listen(first::add);
    moves.listen(second::add);
    var steps = moves.steps("app");

    steps.onStep(1, 18, "Container created");
    steps.onStepDone(1, 18, "done");
    moves.moved("web");

    assertEquals(List.of("app", "web"), first);
    assertEquals(first, second);
  }
}
