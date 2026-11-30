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
 * One drop's transfer, from its admission to its last answer kept: its id, whose it is and in which
 * workspace, the drop, the connection serving it (none while it waits to be resumed), and how it
 * ended. Each change of its state is one step under its monitor, so the connection serving it, a
 * resume taking it over, its expiry and its idle watch never see it half made.
 */
final class DropTransfer {

  /** What a resume finds of a transfer. */
  sealed interface Claim {

    /** It ended, and is answered as it was: landed or refused. */
    record Ended(PtyMessage answer) implements Claim {}

    /** {@code by} still serves it: once that connection let go, {@code given} completes. */
    record Served(ReadableByteChannel by, CompletableFuture<Void> given) implements Claim {

      /**
       * Closes the connection still serving it, so its reading wakes and lets it go, and waits for
       * that: at once when it waits on its client, once the workspace took its last piece when it
       * waits on that, which the idle watch bounds.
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
  private Drop drop;
  private ReadableByteChannel serving;
  private CompletableFuture<Void> given = new CompletableFuture<>();
  private CompletableFuture<Void> expiry;
  private PtyMessage ended;
  private long order;
  private volatile long moved;
  private boolean landing;
  private boolean idle;
  private boolean unstaged;

  DropTransfer(String id, String person, String container, ReadableByteChannel serving) {
    this.id = id;
    this.person = person;
    this.container = container;
    this.serving = serving;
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

  synchronized Drop drop() {
    return drop;
  }

  /** The drop it carries, once staged. */
  synchronized void staged(Drop drop) {
    this.drop = drop;
  }

  /** Whether it is still under way: served or waiting to be resumed, not ended. */
  synchronized boolean underWay() {
    return ended == null;
  }

  /** The order it ended in among the host's drops; zero while under way. */
  synchronized long order() {
    return order;
  }

  /**
   * Taken by a resume on {@code in}: answered as it ended, waited for while another connection
   * serves it, or served on {@code in} from now, its expiry called off.
   */
  synchronized Claim claim(ReadableByteChannel in) {
    if (ended != null) {
      return new Claim.Ended(ended);
    }
    if (serving != null) {
      return new Claim.Served(serving, given);
    }
    expiry.cancel(false);
    serving = in;
    given = new CompletableFuture<>();
    idle = false;
    return new Claim.Resumed(this);
  }

  /** Ended with {@code answer}, the {@code order}th drop to end; no connection serves it now. */
  synchronized void end(PtyMessage answer, long order) {
    ended = answer;
    this.order = order;
    letGo();
  }

  /** Waits to be resumed, cut by {@code expiry} unless it is; no connection serves it now. */
  synchronized void park(CompletableFuture<Void> expiry) {
    this.expiry = expiry;
    letGo();
  }

  /** Whether it waits to be resumed, and so its expiry may cut it. */
  synchronized boolean parked() {
    return serving == null && ended == null;
  }

  /** Lets in whoever waits to take it over: it is forgotten, or ended, or waits to be resumed. */
  synchronized void letGo() {
    serving = null;
    given.complete(null);
  }

  /** Its client or its workspace moved bytes at {@code now}, in nanoseconds. */
  void moved(long now) {
    moved = now;
  }

  /**
   * Watches {@code in}, serving it from {@code started} on {@code clock}: once it moved no bytes
   * for {@code idle}, from its client or into its workspace, and is not landing, {@code in}'s
   * reading is stopped and its workspace's run ended, so its reading wakes wherever it waits and
   * refuses it as idle; once its workspace's run ended before it lands (a full disk, a stopped
   * workspace), {@code in}'s reading is stopped, so its reading, waiting on its client, wakes and
   * refuses it in the run's words. Either answer still reaches the client on {@code in}.
   */
  void watch(ReadableByteChannel in, long started, LongSupplier clock, Duration idle) {
    moved(started);
    idleAfter(idle, in, clock, idle);
    drop()
        .onEnd(
            () -> {
              if (unstaged(in)) {
                unread(in);
              }
            });
  }

  private void idleAfter(
      Duration after, ReadableByteChannel in, LongSupplier clock, Duration idle) {
    DropSlots.later(
        after,
        () -> {
          var left = idleIn(in, clock.getAsLong(), idle.toNanos());
          if (left > 0) {
            idleAfter(Duration.ofNanos(left), in, clock, idle);
          } else if (left == 0) {
            unread(in);
            drop().stop();
          }
        });
  }

  /**
   * Its landing begun, unless its idle watch cut it first: false then, and it is refused as idle.
   */
  synchronized boolean landing() {
    if (idle) {
      return false;
    }
    landing = true;
    return true;
  }

  /**
   * How long, in nanoseconds, {@code in} may still serve it moving nothing before it is idle, at
   * {@code now}, of {@code bound}: zero once it has just become idle, so it is cut; below zero once
   * {@code in} no longer serves it or it lands, so it is watched no more.
   */
  private synchronized long idleIn(ReadableByteChannel in, long now, long bound) {
    if (serving != in || landing) {
      return -1;
    }
    var left = Math.max(0, bound - (now - moved));
    if (left == 0) {
      idle = true;
    }
    return left;
  }

  /** Whether its idle watch cut it. */
  synchronized boolean idle() {
    return idle;
  }

  /**
   * Its workspace's run ended while {@code in} serves it and before it lands: true then, and its
   * reading is refused in the run's words.
   */
  private synchronized boolean unstaged(ReadableByteChannel in) {
    if (serving != in || landing) {
      return false;
    }
    unstaged = true;
    return true;
  }

  /** Whether its workspace's run ended before it landed. */
  synchronized boolean unstaged() {
    return unstaged;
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
