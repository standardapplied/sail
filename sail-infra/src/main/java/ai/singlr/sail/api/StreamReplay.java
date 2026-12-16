/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.StreamLog;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.function.LongConsumer;

/**
 * The replay of one {@link StreamConnection}: the log's pages from the cursor the connection starts
 * after to the position read as it was registered (extended by {@link #catchUp} if a live burst
 * fills the connection's queue before replay finishes), and then the one frame that ends it. That
 * frame is {@code live}, or {@code reset} when the cursor the client asked for was refused or a
 * trim passed the replay, and it is in the batch of the last page, so nothing offered live is ever
 * handed out before it. Read by the connection's one writer.
 */
final class StreamReplay {

  private final StreamLog log;
  private final String personId;
  private final long start;
  private long liveAt;
  private boolean refused;
  private long cursor;
  private boolean ended;

  StreamReplay(StreamLog log, String personId, long start, long liveAt, boolean refused) {
    this.log = Objects.requireNonNull(log, "log");
    this.personId = Objects.requireNonNull(personId, "personId");
    this.start = start;
    this.liveAt = liveAt;
    this.refused = refused;
    this.cursor = start;
  }

  long liveAt() {
    return liveAt;
  }

  boolean ended() {
    return ended;
  }

  boolean atLive() {
    return cursor >= liveAt;
  }

  /**
   * Advances {@link #liveAt} atomically inside {@link StreamLog#open}'s snapshot and runs {@code
   * onSnapshot} before releasing the store's lock, so live offers that commit after the new
   * position are buffered while everything up to it is paged from the log. If a trim has already
   * passed {@link #start}, marks the replay refused and jumps straight to the new position so the
   * connection emits {@code reset} without paging rows after the gap.
   */
  void catchUp(LongConsumer onSnapshot) {
    log.open(
        personId,
        opening -> {
          if (refused || opening.floor() > start) {
            refused = true;
            cursor = opening.position();
          }
          liveAt = opening.position();
          onSnapshot.accept(liveAt);
          return null;
        });
  }

  /**
   * One page of at most {@link MessagingLimits#STREAM_PAGE} positions, possibly empty so the caller
   * can recheck between pages.
   */
  List<StreamConnection.Delivery> nextPage() {
    var page = new ArrayList<StreamConnection.Delivery>();
    var pageEnd = Math.min(liveAt, cursor + MessagingLimits.STREAM_PAGE);
    log.page(personId, cursor, pageEnd)
        .forEach(row -> page.add(StreamConnection.Delivery.change(row)));
    cursor = pageEnd;
    return page;
  }

  /**
   * Ends the replay after the last page: emits {@code reset} when the asked cursor was refused or a
   * trim passed {@link #start} during replay, otherwise appends {@code live} to {@code page}.
   */
  List<StreamConnection.Delivery> finish(List<StreamConnection.Delivery> page) {
    ended = true;
    if (refused || (cursor > start && log.floor() > start)) {
      return List.of(StreamConnection.Delivery.reset(liveAt));
    }
    page.add(StreamConnection.Delivery.live(liveAt));
    return page;
  }
}
