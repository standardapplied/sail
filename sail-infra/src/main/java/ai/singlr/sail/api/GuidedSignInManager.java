/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.SignIn;
import ai.singlr.sail.pty.PtyMessage;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.CharBuffer;
import java.nio.charset.CharsetDecoder;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.Comparator;
import java.util.LinkedHashSet;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeUnit;

/**
 * Manages active and recently finished server-driven guided sign-in flows (P6) for {@code
 * POST/GET/DELETE /v1/agents/{harness}/sign-in}. Runs each harness login inside a real {@code
 * sign_in} PTY via {@link GuidedSignInPty} so local {@code PersonAuthMount} and remote {@code
 * cloud_incus} {@code auth.capture} fire identically before {@code SessionEnded("exited(0)")}.
 */
final class GuidedSignInManager implements AutoCloseable {

  static final int MAX_FLOWS = 256;
  static final Duration DEFAULT_FLOW_TTL = Duration.ofMinutes(15);
  static final Duration DEFAULT_RETENTION = Duration.ofMinutes(5);
  static final Duration DEFAULT_START_TIMEOUT = Duration.ofSeconds(20);
  static final Duration DEFAULT_SUBMIT_TIMEOUT = Duration.ofSeconds(25);
  private static final int MAX_BUFFER_CHARS = 64 * 1024;
  private static final int MAX_DELTA_CHARS = 16 * 1024;
  private static final String EXPIRED_MESSAGE =
      "This sign-in expired after 15 minutes. Start a new sign-in.";
  private static final String CREDENTIALS_NOT_SAVED =
      "Sign-in finished, but credentials were not saved. Please try again.";

  enum State {
    STARTING("starting"),
    AWAITING_CODE("awaiting_code"),
    AWAITING_BROWSER("awaiting_browser"),
    COMPLETED("completed"),
    FAILED("failed"),
    EXPIRED("expired");

    private final String wire;

    State(String wire) {
      this.wire = wire;
    }

    String wire() {
      return wire;
    }

    boolean terminal() {
      return this == COMPLETED || this == FAILED || this == EXPIRED;
    }
  }

  record Snapshot(
      String id,
      String harness,
      State state,
      String url,
      String userCode,
      boolean codeRequired,
      String codeHint,
      String hint,
      String error,
      Instant expiresAt) {}

  sealed interface SubmitOutcome {
    record Completed(Snapshot snapshot) implements SubmitOutcome {}

    record Retryable(String message) implements SubmitOutcome {}

    record Terminal(String message) implements SubmitOutcome {}

    record Busy() implements SubmitOutcome {}

    record NotAcceptingCode(String message) implements SubmitOutcome {}

    record TimedOut(String message) implements SubmitOutcome {}
  }

  /**
   * Post-{@code exited(0)} verification and propagation hook (U1). Returns an empty optional when
   * durable sign-in is confirmed, or a user-facing error message causing the flow to end {@link
   * State#FAILED} instead of falsely reporting {@link State#COMPLETED}.
   */
  @FunctionalInterface
  interface CompletionHook {
    default Instant beforeStart(String personId, String harness) {
      return null;
    }

    Optional<String> onCompleted(
        String personId,
        String harness,
        String threadId,
        ComputerDoors.SignInPlace target,
        boolean interactive,
        Instant previousCredentialsModifiedAt);
  }

  private final GuidedSignInPty pty;
  private final InstantSource clock;
  private final CompletionHook onCompleted;
  private final Duration flowTtl;
  private final Duration retention;
  private final Duration startTimeout;
  private final Duration submitTimeout;
  private final int maxFlows;
  private final ConcurrentHashMap<String, Flow> flows = new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, Object> startLocks = new ConcurrentHashMap<>();

  GuidedSignInManager(GuidedSignInPty pty, InstantSource clock, CompletionHook onCompleted) {
    this(
        pty,
        clock,
        onCompleted,
        DEFAULT_FLOW_TTL,
        DEFAULT_RETENTION,
        DEFAULT_START_TIMEOUT,
        DEFAULT_SUBMIT_TIMEOUT,
        MAX_FLOWS);
  }

  GuidedSignInManager(
      GuidedSignInPty pty,
      InstantSource clock,
      Runnable onCompleted,
      Duration flowTtl,
      Duration retention,
      Duration startTimeout,
      Duration submitTimeout,
      int maxFlows) {
    this(
        pty,
        clock,
        (personId, harness, threadId, target, interactive, prevCredAt) -> {
          try {
            onCompleted.run();
          } catch (RuntimeException ignored) {
            var unused = ignored;
          }
          return Optional.empty();
        },
        flowTtl,
        retention,
        startTimeout,
        submitTimeout,
        maxFlows);
  }

  GuidedSignInManager(
      GuidedSignInPty pty,
      InstantSource clock,
      CompletionHook onCompleted,
      Duration flowTtl,
      Duration retention,
      Duration startTimeout,
      Duration submitTimeout,
      int maxFlows) {
    this.pty = Objects.requireNonNull(pty, "pty");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.onCompleted = Objects.requireNonNull(onCompleted, "onCompleted");
    this.flowTtl = Objects.requireNonNull(flowTtl, "flowTtl");
    this.retention = Objects.requireNonNull(retention, "retention");
    this.startTimeout = Objects.requireNonNull(startTimeout, "startTimeout");
    this.submitTimeout = Objects.requireNonNull(submitTimeout, "submitTimeout");
    this.maxFlows = maxFlows;
  }

  Snapshot start(
      String personId,
      String credential,
      String handle,
      Harness harness,
      ComputerDoors.SignInPlace target) {
    return start(personId, credential, handle, harness, null, target);
  }

  Snapshot start(
      String personId,
      String credential,
      String handle,
      Harness harness,
      String threadId,
      ComputerDoors.SignInPlace target) {
    var key = personId + "\0" + harness.yamlName();
    var startLock = startLocks.computeIfAbsent(key, ignored -> new Object());
    synchronized (startLock) {
      prune();
      var existingActive = findActive(personId, harness.yamlName());
      if (existingActive == null && countActive() >= maxFlows) {
        throw new ApiException(
            ErrorCode.RATE_LIMITED,
            "Too many active agent sign-ins right now. Wait a moment and try again.");
      }
      var id = "sflow_" + Secrets.hex(16);
      var sessionName = "signin-" + Secrets.hex(8);
      var prevCredAt = onCompleted.beforeStart(personId, harness.yamlName());
      GuidedSignInPty.Session session;
      try {
        session = pty.open(target, credential, handle, sessionName, harness.yamlName());
      } catch (IOException failed) {
        throw ApiException.of(ErrorCode.TERMINAL_UNAVAILABLE, failed);
      }
      var now = clock.instant();
      var flow =
          new Flow(
              id,
              personId,
              harness,
              threadId,
              target,
              prevCredAt,
              session,
              now.plus(flowTtl),
              onCompleted,
              clock);
      if (existingActive != null) {
        flows.remove(existingActive.id, existingActive);
        existingActive.cancel();
      }
      flows.put(id, flow);
      flow.startReader();
      try {
        return flow.awaitReady(startTimeout);
      } catch (ApiException failed) {
        flows.remove(id, flow);
        flow.cancel();
        throw failed;
      }
    }
  }

  Optional<Snapshot> status(String personId, String harness, String flowId) {
    prune();
    var flow = owned(personId, harness, flowId);
    if (flow == null) {
      return Optional.empty();
    }
    flow.expireIfPastDeadline();
    return Optional.of(flow.snapshot());
  }

  Optional<SubmitOutcome> submitCode(String personId, String harness, String flowId, String code) {
    prune();
    var flow = owned(personId, harness, flowId);
    if (flow == null) {
      return Optional.empty();
    }
    return Optional.of(flow.submitCode(code, submitTimeout));
  }

  boolean cancel(String personId, String harness, String flowId) {
    prune();
    var flow = owned(personId, harness, flowId);
    if (flow == null) {
      return false;
    }
    flows.remove(flowId, flow);
    flow.cancel();
    return true;
  }

  @Override
  public void close() {
    for (var entry : flows.entrySet()) {
      if (flows.remove(entry.getKey(), entry.getValue())) {
        entry.getValue().cancel();
      }
    }
  }

  private Flow owned(String personId, String harness, String flowId) {
    var flow = flows.get(flowId);
    if (flow == null
        || !flow.personId.equals(personId)
        || !flow.harness.yamlName().equals(harness)) {
      return null;
    }
    return flow;
  }

  private Flow findActive(String personId, String harness) {
    for (var flow : flows.values()) {
      if (flow.personId.equals(personId)
          && flow.harness.yamlName().equals(harness)
          && !flow.isTerminal()) {
        return flow;
      }
    }
    return null;
  }

  private long countActive() {
    return flows.values().stream().filter(flow -> !flow.isTerminal()).count();
  }

  private void prune() {
    var now = clock.instant();
    for (var entry : flows.entrySet()) {
      var flow = entry.getValue();
      flow.expireIfPastDeadline();
      if (flow.shouldDrop(now, retention)) {
        flows.remove(entry.getKey(), flow);
        flow.closeQuietly();
      }
    }
    var retainedCap = maxFlows * 2;
    if (flows.size() > retainedCap) {
      flows.values().stream()
          .filter(Flow::isTerminal)
          .sorted(Comparator.comparing(Flow::endedAtOrEpoch))
          .limit(flows.size() - retainedCap)
          .forEach(old -> flows.remove(old.id, old));
    }
  }

  /** One live or recently-finished sign-in session. All mutable state guarded by {@code lock}. */
  private static final class Flow {

    private final Object lock = new Object();
    private final String id;
    private final String personId;
    private final Harness harness;
    private final String threadId;
    private final ComputerDoors.SignInPlace target;
    private final Instant previousCredentialsModifiedAt;
    private final SignIn signIn;
    private final GuidedSignInPty.Session session;
    private final Instant expiresAt;
    private final CompletionHook onCompleted;
    private final InstantSource clock;

    private final CharsetDecoder utf8 =
        StandardCharsets.UTF_8
            .newDecoder()
            .onMalformedInput(CodingErrorAction.REPLACE)
            .onUnmappableCharacter(CodingErrorAction.REPLACE);
    private byte[] pendingUtf8 = new byte[0];
    private final StringBuilder output = new StringBuilder();
    private final StringBuilder submitDelta = new StringBuilder();
    private final Set<String> submittedCodes = new LinkedHashSet<>();
    private State state = State.STARTING;
    private String url;
    private String userCode;
    private String error;
    private boolean harnessMissing;
    private Instant endedAt;
    private boolean submitting;
    private boolean hasSubmitted;
    private long inputSeq;
    private boolean cancelled;

    Flow(
        String id,
        String personId,
        Harness harness,
        String threadId,
        ComputerDoors.SignInPlace target,
        Instant previousCredentialsModifiedAt,
        GuidedSignInPty.Session session,
        Instant expiresAt,
        CompletionHook onCompleted,
        InstantSource clock) {
      this.id = id;
      this.personId = personId;
      this.harness = harness;
      this.threadId = threadId;
      this.target = target;
      this.previousCredentialsModifiedAt = previousCredentialsModifiedAt;
      this.signIn = harness.signIn();
      this.session = session;
      this.expiresAt = expiresAt;
      this.onCompleted = onCompleted;
      this.clock = clock;
    }

    void startReader() {
      Thread.ofVirtual().name("sail-guided-signin-" + id).start(this::readLoop);
    }

    private void readLoop() {
      try {
        while (true) {
          var message = session.read();
          if (message instanceof PtyMessage.Output(_, var bytes)) {
            onOutput(bytes);
          } else if (message instanceof PtyMessage.SessionEnded(var reason)) {
            onSessionEnded(reason);
            return;
          } else if (message instanceof PtyMessage.Err(var reason, _, _)) {
            failIfActive(reason == null || reason.isBlank() ? "Sign-in failed." : reason);
            return;
          }
        }
      } catch (IOException ended) {
        failIfActive(
            hasSubmitted
                ? "That code wasn't accepted. Start a new sign-in to get a fresh code."
                : "The sign-in session ended unexpectedly.");
      } finally {
        closeQuietly();
      }
    }

    private String decodeUtf8(byte[] incoming) {
      var combined = new byte[pendingUtf8.length + incoming.length];
      System.arraycopy(pendingUtf8, 0, combined, 0, pendingUtf8.length);
      System.arraycopy(incoming, 0, combined, pendingUtf8.length, incoming.length);
      var inBuf = ByteBuffer.wrap(combined);
      var outBuf = CharBuffer.allocate(combined.length + 1);
      utf8.decode(inBuf, outBuf, false);
      pendingUtf8 = new byte[inBuf.remaining()];
      inBuf.get(pendingUtf8);
      outBuf.flip();
      return outBuf.toString();
    }

    private static void appendRolling(StringBuilder buf, String chunk, int limit) {
      buf.append(chunk);
      if (buf.length() > limit) {
        buf.delete(0, buf.length() - limit);
      }
    }

    private void onOutput(byte[] bytes) {
      var chunk = decodeUtf8(bytes);
      synchronized (lock) {
        appendRolling(output, chunk, MAX_BUFFER_CHARS);
        if (hasSubmitted) {
          appendRolling(submitDelta, chunk, MAX_DELTA_CHARS);
        }
        if (state == State.STARTING) {
          tryPromoteReadyLocked();
        }
        lock.notifyAll();
      }
    }

    private void tryPromoteReadyLocked() {
      var text = output.toString();
      var foundUrl = GuidedSignInUrls.extract(text, signIn.hosts());
      if (foundUrl.isEmpty()) {
        return;
      }
      if (signIn.flow() == SignIn.Flow.DEVICE_CODE) {
        var foundCode = GuidedSignInParser.extractDeviceCode(text, foundUrl.get());
        if (foundCode.isPresent()) {
          url = foundUrl.get();
          userCode = foundCode.get();
          state = State.AWAITING_BROWSER;
        }
        return;
      }
      if (GuidedSignInParser.hasCodePrompt(text)) {
        url = foundUrl.get();
        state = State.AWAITING_CODE;
      }
    }

    private void onSessionEnded(String reason) {
      if ("exited(0)".equals(reason)) {
        boolean interactive;
        synchronized (lock) {
          if (cancelled || state.terminal()) {
            lock.notifyAll();
            return;
          }
          interactive = state != State.STARTING;
        }
        Optional<String> failure;
        try {
          failure =
              onCompleted.onCompleted(
                  personId,
                  harness.yamlName(),
                  threadId,
                  target,
                  interactive,
                  previousCredentialsModifiedAt);
        } catch (RuntimeException failed) {
          ApiLog.unexpected("completing guided sign-in for " + harness.yamlName(), failed);
          failure = Optional.of(CREDENTIALS_NOT_SAVED);
        }
        synchronized (lock) {
          if (!cancelled && !state.terminal()) {
            if (failure.isPresent()) {
              state = State.FAILED;
              error = failure.get();
            } else {
              state = State.COMPLETED;
              error = null;
            }
            endedAt = clock.instant();
            submitting = false;
          }
          lock.notifyAll();
        }
        return;
      }
      synchronized (lock) {
        if (cancelled || state.terminal()) {
          lock.notifyAll();
          return;
        }
        endedAt = clock.instant();
        if ("exited(124)".equals(reason) || "exited(137)".equals(reason)) {
          state = State.EXPIRED;
          error = EXPIRED_MESSAGE;
        } else {
          state = State.FAILED;
          harnessMissing = "exited(127)".equals(reason);
          error = extractEndErrorLocked(reason);
        }
        submitting = false;
        lock.notifyAll();
      }
    }

    private String extractEndErrorLocked(String reason) {
      var slice = hasSubmitted ? submitDelta.toString() : output.toString();
      var fallback =
          harnessMissing
              ? harness.displayName() + " is not installed in this workspace."
              : hasSubmitted
                  ? "That code wasn't accepted. Start a new sign-in to get a fresh code."
                  : harness.displayName() + " sign-in ended unexpectedly (" + reason + ").";
      return GuidedSignInParser.extractError(slice, submittedCodes, fallback);
    }

    private void failIfActive(String reason) {
      synchronized (lock) {
        if (!cancelled && !state.terminal()) {
          state = State.FAILED;
          error = reason;
          endedAt = clock.instant();
          submitting = false;
        }
        lock.notifyAll();
      }
    }

    Snapshot awaitReady(Duration timeout) {
      var deadlineNanos = System.nanoTime() + timeout.toNanos();
      synchronized (lock) {
        while (state == State.STARTING) {
          if (!waitBeforeLocked(deadlineNanos)) {
            throw new ApiException(
                ErrorCode.TERMINAL_UNAVAILABLE,
                "Timed out waiting for " + harness.displayName() + " to produce a sign-in link.");
          }
        }
        if (state == State.FAILED) {
          var code =
              harnessMissing ? ErrorCode.HARNESS_NOT_INSTALLED : ErrorCode.TERMINAL_UNAVAILABLE;
          throw new ApiException(code, error);
        }
        if (state == State.EXPIRED) {
          throw new ApiException(ErrorCode.CONFLICT, error);
        }
        return snapshotLocked();
      }
    }

    SubmitOutcome submitCode(String code, Duration timeout) {
      expireIfPastDeadline();
      long seq;
      synchronized (lock) {
        if (state == State.COMPLETED) {
          return new SubmitOutcome.Completed(snapshotLocked());
        }
        if (state == State.EXPIRED || state == State.FAILED) {
          return new SubmitOutcome.Terminal(error);
        }
        if (!signIn.flow().requiresCode()) {
          return new SubmitOutcome.NotAcceptingCode(
              "This sign-in completes in your browser and does not take a code.");
        }
        if (submitting) {
          return new SubmitOutcome.Busy();
        }
        submitting = true;
        hasSubmitted = true;
        submitDelta.setLength(0);
        submittedCodes.add(code);
        seq = ++inputSeq;
      }
      try {
        session.sendInput(seq, (code + "\r").getBytes(StandardCharsets.UTF_8));
      } catch (IOException failed) {
        failIfActive("The sign-in session ended before the code could be sent.");
        var snap = snapshot();
        return snap.state() == State.COMPLETED
            ? new SubmitOutcome.Completed(snap)
            : new SubmitOutcome.Terminal(snap.error());
      }
      var deadlineNanos = System.nanoTime() + timeout.toNanos();
      var killExpired = false;
      SubmitOutcome result;
      synchronized (lock) {
        try {
          while (true) {
            if (expireIfPastDeadlineLocked()) {
              killExpired = true;
              result = new SubmitOutcome.Terminal(EXPIRED_MESSAGE);
              break;
            }
            if (state == State.COMPLETED) {
              result = new SubmitOutcome.Completed(snapshotLocked());
              break;
            }
            if (state == State.EXPIRED || state == State.FAILED) {
              result = new SubmitOutcome.Terminal(error);
              break;
            }
            var delta = submitDelta.toString();
            if (GuidedSignInParser.hasRepromptAfterEcho(delta)) {
              var msg =
                  GuidedSignInParser.extractError(
                      delta,
                      submittedCodes,
                      "That code wasn't accepted. Check that you copied the full code and try"
                          + " again.");
              result = new SubmitOutcome.Retryable(msg);
              break;
            }
            if (!waitBeforeLocked(deadlineNanos)) {
              result =
                  new SubmitOutcome.TimedOut(
                      "Timed out waiting for "
                          + harness.displayName()
                          + " to verify the code. Try again.");
              break;
            }
          }
        } finally {
          submitting = false;
        }
      }
      if (killExpired) {
        killAndCloseQuietly();
      }
      return result;
    }

    private boolean waitBeforeLocked(long deadlineNanos) {
      var remainingMs = TimeUnit.NANOSECONDS.toMillis(deadlineNanos - System.nanoTime());
      if (remainingMs <= 0) {
        return false;
      }
      try {
        lock.wait(remainingMs);
        return true;
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
        return false;
      }
    }

    void expireIfPastDeadline() {
      boolean killNow;
      synchronized (lock) {
        killNow = expireIfPastDeadlineLocked();
      }
      if (killNow) {
        killAndCloseQuietly();
      }
    }

    private boolean expireIfPastDeadlineLocked() {
      if (!state.terminal() && !clock.instant().isBefore(expiresAt)) {
        state = State.EXPIRED;
        error = EXPIRED_MESSAGE;
        endedAt = clock.instant();
        lock.notifyAll();
        return true;
      }
      return false;
    }

    boolean isTerminal() {
      synchronized (lock) {
        return state.terminal();
      }
    }

    Instant endedAtOrEpoch() {
      synchronized (lock) {
        return endedAt == null ? Instant.EPOCH : endedAt;
      }
    }

    boolean shouldDrop(Instant now, Duration retention) {
      synchronized (lock) {
        return endedAt != null && !now.isBefore(endedAt.plus(retention));
      }
    }

    Snapshot snapshot() {
      synchronized (lock) {
        return snapshotLocked();
      }
    }

    private Snapshot snapshotLocked() {
      var more = signIn.more().isEmpty() ? null : signIn.more().plain();
      var hint = signIn.codeHint().isEmpty() ? null : signIn.codeHint();
      return new Snapshot(
          id,
          harness.yamlName(),
          state,
          url,
          userCode,
          signIn.flow().requiresCode(),
          hint,
          more,
          error,
          expiresAt);
    }

    void cancel() {
      synchronized (lock) {
        cancelled = true;
        if (!state.terminal()) {
          state = State.FAILED;
          error = "Sign-in was cancelled.";
          endedAt = clock.instant();
        }
        lock.notifyAll();
      }
      killAndCloseQuietly();
    }

    private void killAndCloseQuietly() {
      try {
        session.kill();
      } catch (IOException ignored) {
        var unused = ignored;
      }
      closeQuietly();
    }

    void closeQuietly() {
      try {
        session.close();
      } catch (IOException ignored) {
        var unused = ignored;
      }
    }
  }
}
