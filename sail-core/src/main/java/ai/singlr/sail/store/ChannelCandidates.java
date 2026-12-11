/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.identity.ProjectScope;
import java.util.Comparator;
import java.util.List;
import java.util.Objects;
import java.util.Set;

/**
 * Whom a member can add to a channel: the one read of messaging that lists from the roster, and so
 * the one that takes the scope its caller reads the roster in.
 */
public final class ChannelCandidates {

  /**
   * A person who can be added to a channel: the id an add takes, the name their member would have,
   * and their handle, which tells two people of one name apart.
   */
  public record Candidate(String id, String name, String handle) {}

  static final String ACTIVE_MEMBER_IDS_SQL =
      "SELECT member_id FROM channel_members WHERE channel_id = ?1 AND left_at IS NULL";

  private final Sqlite db;
  private final StreamLog streamLog;
  private final MessagingAccess access;
  private final FdeStore fdes;

  public ChannelCandidates(Sqlite db, StreamLog streamLog) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.access = new MessagingAccess(db);
    this.fdes = new FdeStore(db);
  }

  /**
   * The people {@code personId}, a member of the channel who reads the roster in {@code scope}, can
   * add to it, by id: the active people of the roster as they may read it ({@link
   * FdeStore#visibleTo}) who are not members now. So it names no one the roster would not list
   * them, and one who left the channel is listed again. At most {@link
   * MessagingLimits#CANDIDATES_MAX}, the first by id. The roster is one read for a caller whose
   * projects are not restricted, whatever it holds; a restricted caller's costs one more read a
   * person, of that person's scope ({@link FdeStore#scopeOf}), as the roster's own listing does.
   */
  public Positioned<List<Candidate>> of(String personId, String channelId, ProjectScope scope) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    Objects.requireNonNull(scope, "scope");
    return db.read(
        () -> {
          access.requireChannelMember(personId, channelId);
          var position = streamLog.position();
          var here = Set.copyOf(db.query(ACTIVE_MEMBER_IDS_SQL, row -> row.text(0), channelId));
          var reader = fdes.byId(personId).orElseThrow(MessagingNotFoundException::person);
          var candidates =
              fdes.visibleTo(reader.handle(), scope).stream()
                  .filter(fde -> fde.active() && !here.contains(fde.id()))
                  .sorted(Comparator.comparing(FdeStore.Fde::id))
                  .limit(MessagingLimits.CANDIDATES_MAX)
                  .map(
                      fde ->
                          new Candidate(
                              fde.id(),
                              ChannelStore.nameOf(fde.displayName(), fde.handle()),
                              fde.handle()))
                  .toList();
          return new Positioned<>(candidates, position);
        });
  }
}
