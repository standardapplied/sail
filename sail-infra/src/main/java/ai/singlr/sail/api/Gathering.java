/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.time.Duration;
import java.time.Instant;
import java.util.Objects;
import java.util.Optional;
import java.util.function.BiFunction;
import java.util.function.Consumer;
import java.util.function.Supplier;

/**
 * Gathers consecutive pieces arriving within {@link #DELTA_WINDOW} into one when {@code joined}
 * merges them, delivering each finished piece to {@code out} when the window passes, when a piece
 * does not join, or on {@link #flush()}. Everything it does, {@code out} included, runs holding
 * {@code lock}, its owner's own monitor: what the owner does holding it never interleaves with a
 * window's end.
 */
final class Gathering<T> {

  static final Duration DELTA_WINDOW = Duration.ofMillis(50);

  @FunctionalInterface
  interface Delay {
    void pause(Duration duration) throws InterruptedException;
  }

  private final Object lock;
  private final String threadName;
  private final Supplier<Instant> clock;
  private final Delay delay;
  private final BiFunction<T, T, Optional<T>> joined;
  private final Consumer<T> out;
  private T pending;
  private Instant pendingSince = Instant.MIN;

  Gathering(
      Object lock,
      String threadName,
      Supplier<Instant> clock,
      Delay delay,
      BiFunction<T, T, Optional<T>> joined,
      Consumer<T> out) {
    this.lock = Objects.requireNonNull(lock, "lock");
    this.threadName = Objects.requireNonNull(threadName, "threadName");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.delay = Objects.requireNonNull(delay, "delay");
    this.joined = Objects.requireNonNull(joined, "joined");
    this.out = Objects.requireNonNull(out, "out");
  }

  void take(T piece) {
    Objects.requireNonNull(piece, "piece");
    synchronized (lock) {
      var now = clock.get();
      if (pending != null && now.isBefore(pendingSince.plus(DELTA_WINDOW))) {
        var merged = joined.apply(pending, piece);
        if (merged.isPresent()) {
          pending = merged.get();
          return;
        }
      }
      flush();
      pending = piece;
      pendingSince = now;
      Thread.ofVirtual().name(threadName).start(this::flushLater);
    }
  }

  void flush() {
    synchronized (lock) {
      if (pending != null) {
        var ready = pending;
        pending = null;
        out.accept(ready);
      }
    }
  }

  private void flushLater() {
    try {
      delay.pause(DELTA_WINDOW);
    } catch (InterruptedException stopping) {
      Thread.currentThread().interrupt();
      return;
    }
    flush();
  }
}
