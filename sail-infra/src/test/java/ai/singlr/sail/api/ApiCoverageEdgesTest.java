/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;

/**
 * Edge-branch tests added to keep every class under {@code ai.singlr.sail.api.*} at 100% line +
 * method coverage as required by the project's JaCoCo policy.
 */
class ApiCoverageEdgesTest {

  @Test
  void boundedVirtualExecutorReleasesPermitWhenSubmitFails() {
    var hostile = new RejectingExecutor();
    try (var ex = new BoundedVirtualExecutor(2, hostile)) {
      assertThrows(RejectedExecutionException.class, () -> ex.tryRun(() -> {}));
      assertEquals(0, ex.inFlight(), "permit released after submit failure");
    }
  }

  /** Executor that always rejects submissions; used to exercise the cap-failure rethrow. */
  private static final class RejectingExecutor implements AutoCloseable, ExecutorService {
    private final ExecutorService delegate = Executors.newSingleThreadExecutor();

    @Override
    public void execute(Runnable command) {
      throw new RejectedExecutionException("test-only");
    }

    @Override
    public void shutdown() {
      delegate.shutdown();
    }

    @Override
    public java.util.List<Runnable> shutdownNow() {
      return delegate.shutdownNow();
    }

    @Override
    public boolean isShutdown() {
      return delegate.isShutdown();
    }

    @Override
    public boolean isTerminated() {
      return delegate.isTerminated();
    }

    @Override
    public boolean awaitTermination(long timeout, TimeUnit unit) throws InterruptedException {
      return delegate.awaitTermination(timeout, unit);
    }

    @Override
    public <T> java.util.concurrent.Future<T> submit(java.util.concurrent.Callable<T> task) {
      throw new RejectedExecutionException("test-only");
    }

    @Override
    public <T> java.util.concurrent.Future<T> submit(Runnable task, T result) {
      throw new RejectedExecutionException("test-only");
    }

    @Override
    public java.util.concurrent.Future<?> submit(Runnable task) {
      throw new RejectedExecutionException("test-only");
    }

    @Override
    public <T> java.util.List<java.util.concurrent.Future<T>> invokeAll(
        java.util.Collection<? extends java.util.concurrent.Callable<T>> tasks) {
      throw new RejectedExecutionException("test-only");
    }

    @Override
    public <T> java.util.List<java.util.concurrent.Future<T>> invokeAll(
        java.util.Collection<? extends java.util.concurrent.Callable<T>> tasks,
        long timeout,
        TimeUnit unit) {
      throw new RejectedExecutionException("test-only");
    }

    @Override
    public <T> T invokeAny(java.util.Collection<? extends java.util.concurrent.Callable<T>> tasks) {
      throw new RejectedExecutionException("test-only");
    }

    @Override
    public <T> T invokeAny(
        java.util.Collection<? extends java.util.concurrent.Callable<T>> tasks,
        long timeout,
        TimeUnit unit) {
      throw new RejectedExecutionException("test-only");
    }

    @Override
    public void close() {
      delegate.close();
    }
  }
}
