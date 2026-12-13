/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.ProvisionListener;
import java.util.List;
import java.util.Objects;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.function.Consumer;

/**
 * Tells who listens that a project's template may have moved, by this server's own hand: a build's
 * step, its end, an edit opened, saved or discarded. What another process moves (the command line)
 * is found by the {@link Environments} pass instead.
 */
public final class TemplateMoves {

  private final List<Consumer<String>> listeners = new CopyOnWriteArrayList<>();

  /** {@code listener} is told each project whose template may have moved, from now on. */
  public void listen(Consumer<String> listener) {
    listeners.add(Objects.requireNonNull(listener, "listener"));
  }

  /** {@code project}'s template may have moved: every listener is told, on the caller's thread. */
  void moved(String project) {
    listeners.forEach(listener -> listener.accept(project));
  }

  /** What a build of {@code project} tells of its steps: each step it starts moves its template. */
  ProvisionListener steps(String project) {
    return new Steps(project);
  }

  private final class Steps implements ProvisionListener {
    private final String project;

    private Steps(String project) {
      this.project = project;
    }

    @Override
    public void onStep(int step, int total, String description) {
      moved(project);
    }

    @Override
    public void onStepDone(int step, int total, String detail) {}
  }
}
