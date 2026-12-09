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

/**
 * The replay of one {@link StreamConnection}: the log's pages from the cursor the connection starts
 * after to the position read as it was registered, and then the one frame that ends it. That frame
 * is {@code live}, or {@code reset} when the cursor the client asked for was refused or a trim
 * passed the replay, and it is in the batch of the last page, so nothing offered live is ever
 * handed out before it. Read by the connection's one writer.
 */
final class StreamReplay {

  private final StreamLog log;
  private final String personId;
  private final long start;
  private final long liveAt;
  private final boolean refused;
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

  boolean ended() {
    return ended;
  }

  /**
   * One page of at most {@link MessagingLimits#STREAM_PAGE} positions, possibly empty so the caller
   * can recheck between pages, and after the last one the frame that ends the replay. The cursor
   * was at or above the floor when the stream opened, but a trim may run between two pages and take
   * rows this replay had yet to read: after the last page the floor is asked once more, and a
   * replay it passed ends in a {@code reset}, so the client reads afresh instead of going on
   * without rows it was never sent.
   */
  List<StreamConnection.Delivery> next() {
    var page = new ArrayList<StreamConnection.Delivery>();
    var replayed = cursor < liveAt;
    if (replayed) {
      var pageEnd = Math.min(liveAt, cursor + MessagingLimits.STREAM_PAGE);
      log.page(personId, cursor, pageEnd)
          .forEach(row -> page.add(StreamConnection.Delivery.change(row)));
      cursor = pageEnd;
    }
    if (cursor < liveAt) {
      return page;
    }
    ended = true;
    if (refused || (replayed && log.floor() > start)) {
      return List.of(StreamConnection.Delivery.reset(liveAt));
    }
    page.add(StreamConnection.Delivery.live(liveAt));
    return page;
  }
}
