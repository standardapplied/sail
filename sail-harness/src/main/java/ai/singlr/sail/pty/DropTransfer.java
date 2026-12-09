/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.io.IOException;
import java.nio.channels.ReadableByteChannel;
import java.nio.channels.SocketChannel;
import java.time.Duration;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutionException;
import java.util.function.LongSupplier;

/**
 * One drop's transfer, from its admission to its end: its id, whose it is and in which workspace,
 * the drop, the connection serving it (none while it waits to be resumed), and where it stands
 * ({@link State}). Each change of its state is one step under its monitor, so the connection
 * serving it, a resume taking it over, its expiry and its idle watch never see it half made. Once
 * it ends it holds no drop, so whatever still refers to it holds a few names, never the drop's
 * buffers or its declared names.
 */
final class DropTransfer {

  /** Where a transfer stands. */
  enum State {
    /** A connection serves it. */
    SERVING,
    /** Its stream ended whole and it lands; nothing cuts it now. */
    LANDING,
    /** Its idle watch cut it, and its reading refuses it as idle. */
    IDLE,
    /**
     * Its workspace's run ended before it landed, and its reading refuses it in the run's words.
     */
    UNSTAGED,
    /** Its connection was lost and it waits to be resumed. */
    PARKED,
    /** It ended, and holds no drop. */
    ENDED
  }

  /** What a resume finds of a transfer. */
  sealed interface Claim {

    /** It ended, and is answered as it was: landed or refused; or it is none of theirs. */
    record Ended(PtyMessage answer) implements Claim {}

    /** {@code by} still serves it: once that connection let go, {@code given} completes. */
    record Served(ReadableByteChannel by, CompletableFuture<Void> given) implements Claim {

      /**
       * Closes the connection still serving it, so its reading wakes and lets it go, and waits for
       * that: at once when it waits on its client; when it waits on its workspace taking its bytes,
       * its stream's end among them, once the workspace took them or the idle watch cut it; when it
       * lands, once its landing ended.
       */
      void takeOver() throws InterruptedException {
        close(by);
        try {
          given.get();
        } catch (ExecutionException never) {
          throw new IllegalStateException(never);
        }
      }
    }

    /** It waited to be resumed, and the resuming connection serves it now. */
    record Resumed(DropTransfer transfer) implements Claim {}
  }

  private final String id;
  private final String person;
  private final String container;
  private final DropSlots.Later later;
  private Drop drop;
  private State state = State.SERVING;
  private ReadableByteChannel serving;
  private CompletableFuture<Void> given = new CompletableFuture<>();
  private CompletableFuture<Void> expiry;
  private volatile long moved;

  DropTransfer(
      String id,
      String person,
      String container,
      ReadableByteChannel serving,
      DropSlots.Later later) {
    this.id = id;
    this.person = person;
    this.container = container;
    this.serving = serving;
    this.later = later;
  }

  String id() {
    return id;
  }

  String person() {
    return person;
  }

  String container() {
    return container;
  }

  /** Whether it is {@code person}'s, in workspace {@code container}. */
  boolean of(String person, String container) {
    return this.person.equals(person) && this.container.equals(container);
  }

  /** The drop it carries once staged; null before, and once it ended. */
  synchronized Drop drop() {
    return drop;
  }

  /** The drop it carries, once staged. */
  synchronized void staged(Drop drop) {
    this.drop = drop;
  }

  synchronized State state() {
    return state;
  }

  /**
   * Taken by a resume on {@code in}: waited for while another connection serves it, or served on
   * {@code in} from now, its expiry called off.
   */
  synchronized Claim claim(ReadableByteChannel in) {
    if (serving != null) {
      return new Claim.Served(serving, given);
    }
    expiry.cancel(false);
    serving = in;
    state = State.SERVING;
    given = new CompletableFuture<>();
    return new Claim.Resumed(this);
  }

  /** Ended: no connection serves it now, and it lets go of its drop, which it answers. */
  synchronized Drop end() {
    var held = drop;
    drop = null;
    state = State.ENDED;
    letGo();
    return held;
  }

  /**
   * Its connection lost while it was served, not cut: true, and it is parked, so its expiry may cut
   * it from now, though a resume waits until {@link #parked(CompletableFuture)} lets it in; false
   * when its idle watch or its run's end cut it first.
   */
  synchronized boolean parking() {
    if (state != State.SERVING) {
      return false;
    }
    state = State.PARKED;
    return true;
  }

  /** Waits to be resumed, cut by {@code expiry} unless it is; no connection serves it now. */
  synchronized void parked(CompletableFuture<Void> expiry) {
    this.expiry = expiry;
    letGo();
  }

  /**
   * Whether it waits to be resumed, and so its expiry may cut it: from {@link #parking}, not from
   * {@link #parked(CompletableFuture)}, which is given an expiry already under way, so one that
   * looks before it is still an expiry of this wait and cuts it, never one that found nothing to
   * cut and left the drop its slot and its stage for good.
   */
  synchronized boolean parked() {
    return state == State.PARKED;
  }

  /** Its client or its workspace moved bytes at {@code now}, in nanoseconds. */
  void moved(long now) {
    moved = now;
  }

  /**
   * Watches {@code in}, serving it from {@code started} on {@code clock}: once it moved no bytes
   * for {@code idle}, from its client or into its workspace, and is not landing, it is cut as idle:
   * {@code in}'s reading is stopped and its workspace's run ended, so its reading wakes wherever it
   * waits; once its workspace's run ended before it lands (a full disk, a stopped workspace), it is
   * cut as unstaged and {@code in}'s reading is stopped, so its reading, waiting on its client,
   * wakes. Either answer still reaches the client on {@code in}. Each write of its bytes into its
   * workspace moves it, so a workspace taking its last bytes slowly is never cut as idle.
   */
  void watch(ReadableByteChannel in, long started, LongSupplier clock, Duration idle) {
    moved(started);
    idleAfter(idle, in, clock, idle);
    drop()
        .watched(
            () -> moved(clock.getAsLong()),
            () -> {
              if (cut(in, State.UNSTAGED)) {
                unread(in);
              }
            });
  }

  private void idleAfter(
      Duration after, ReadableByteChannel in, LongSupplier clock, Duration idle) {
    later.after(
        after,
        () -> {
          var left = idleIn(in, clock.getAsLong(), idle.toNanos());
          if (left > 0) {
            idleAfter(Duration.ofNanos(left), in, clock, idle);
          } else if (left == 0) {
            unread(in);
            var held = drop();
            if (held != null) {
              held.stop();
            }
          }
        });
  }

  /**
   * Its stream ended whole and its landing begins, unless it was cut first: false then, and its
   * reading refuses it as it was cut.
   */
  synchronized boolean landing() {
    if (state != State.SERVING) {
      return false;
    }
    state = State.LANDING;
    return true;
  }

  /**
   * How long, in nanoseconds, {@code in} may still serve it moving nothing before it is idle, at
   * {@code now}, of {@code bound}: zero once it has just become idle, so it is cut; below zero once
   * {@code in} no longer serves it or it is no longer streaming, so it is watched no more.
   */
  private synchronized long idleIn(ReadableByteChannel in, long now, long bound) {
    if (serving != in || state != State.SERVING) {
      return -1;
    }
    var left = Math.max(0, bound - (now - moved));
    if (left == 0) {
      state = State.IDLE;
    }
    return left;
  }

  /** Cut as {@code why} while {@code in} serves it streaming: true then, false once it is not. */
  private synchronized boolean cut(ReadableByteChannel in, State why) {
    if (serving != in || state != State.SERVING) {
      return false;
    }
    state = why;
    return true;
  }

  /** Lets in whoever waits to take it over: it ended, or waits to be resumed. */
  private void letGo() {
    serving = null;
    given.complete(null);
  }

  /**
   * Stops {@code in}'s reading, which wakes at the end of its stream: a socket's input alone is
   * shut, so the drop's answer still goes out on it; any other channel is closed.
   */
  private static void unread(ReadableByteChannel in) {
    try {
      if (in instanceof SocketChannel socket) {
        socket.shutdownInput();
      } else {
        in.close();
      }
    } catch (IOException ended) {
      var unused = ended;
    }
  }

  private static void close(ReadableByteChannel channel) {
    try {
      channel.close();
    } catch (IOException closed) {
      var unused = closed;
    }
  }
}
