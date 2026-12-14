/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.identity.Actor;
import java.util.Objects;
import java.util.Optional;
import java.util.function.BooleanSupplier;
import java.util.function.Function;

/**
 * The box's side of threads' computers ({@link ThreadTurns}): {@code maker} makes them, each as the
 * person {@code people} says its owner acts as, by id, while they may act here, and a person has at
 * most {@code runningCap} of their own starting or running (rule 13: {@link
 * ComputerRules#RUNNING_CAP} unless {@code host.yaml} says otherwise).
 */
public record ThreadMachines(
    ComputerMaker maker,
    Function<String, Optional<Actor>> people,
    int runningCap,
    BooleanSupplier defaultTemplateWarming,
    TurnComputers.PreTurnHook preTurn) {

  public ThreadMachines(
      ComputerMaker maker,
      Function<String, Optional<Actor>> people,
      int runningCap,
      BooleanSupplier defaultTemplateWarming) {
    this(maker, people, runningCap, defaultTemplateWarming, TurnComputers.PreTurnHook.NONE);
  }

  public ThreadMachines {
    Objects.requireNonNull(maker, "maker");
    Objects.requireNonNull(people, "people");
    Objects.requireNonNull(defaultTemplateWarming, "defaultTemplateWarming");
    Objects.requireNonNull(preTurn, "preTurn");
    if (runningCap < 1) {
      throw new IllegalArgumentException("A person has at least one computer running.");
    }
  }

  ThreadMachines withPreTurn(TurnComputers.PreTurnHook hook) {
    return new ThreadMachines(maker, people, runningCap, defaultTemplateWarming, hook);
  }
}
