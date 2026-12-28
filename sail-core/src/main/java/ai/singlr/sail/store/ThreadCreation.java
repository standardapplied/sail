/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.identity.Actor;
import java.time.Instant;
import java.util.List;
import java.util.Optional;

/** Thread creation and private-thread opening backing {@link ThreadStore}. */
public final class ThreadCreation {

  /** A thread whose first message, {@code seq} 1, is its newest. */
  private static final String INSERT_THREAD_SQL =
      "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
          + " last_seq, last_author_id, last_text, last_at, activity, created_at,"
          + " agent, direct, agent_handed, cross_channel_scope, template)"
          + " VALUES (?1, ?2, ?3, ?4, ?5, ?6, 1, ?7, ?8, ?9, ?10, ?11, ?12, ?13, 0, ?14, ?15)";

  private static final String FIND_THREAD_BY_CLIENT_ID_SQL =
      """
      SELECT t.id, t.title, t.visibility, first.text, first.mentions, first.target_agents,
             t.cross_channel_scope, first.refs_json, t.template
      FROM threads t
      JOIN messages first ON first.thread_id = t.id AND first.seq = 1
      WHERE t.channel_id = ?1 AND t.owner_id = ?2 AND t.client_id = ?3""";

  private ThreadCreation() {}

  public static Created<ThreadStore.Thread> createThread(
      ThreadStore threads,
      String personId,
      String channelId,
      String clientId,
      String title,
      String text,
      ThreadStore.Visibility visibility,
      List<String> mentions,
      String agent,
      boolean crossChannelScope,
      List<MessageRefs.Ref> refs) {
    return createThread(
        threads,
        personId,
        channelId,
        clientId,
        title,
        text,
        visibility,
        mentions,
        agent,
        crossChannelScope,
        refs,
        null);
  }

  public static Created<ThreadStore.Thread> createThread(
      ThreadStore threads,
      String personId,
      String channelId,
      String clientId,
      String title,
      String text,
      ThreadStore.Visibility visibility,
      List<String> mentions,
      String agent,
      boolean crossChannelScope,
      List<MessageRefs.Ref> refs,
      String template) {
    return createThread(
        threads.db,
        threads.streamLog,
        threads.access,
        personId,
        channelId,
        clientId,
        title,
        text,
        visibility,
        mentions,
        agent,
        crossChannelScope,
        refs,
        template);
  }

  static Created<ThreadStore.Thread> createThread(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      String personId,
      String channelId,
      String clientId,
      String title,
      String text,
      ThreadStore.Visibility visibility,
      List<String> mentions,
      String agent) {
    return createThread(
        db,
        streamLog,
        access,
        personId,
        channelId,
        clientId,
        title,
        text,
        visibility,
        mentions,
        agent,
        false);
  }

  static Created<ThreadStore.Thread> createThread(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      String personId,
      String channelId,
      String clientId,
      String title,
      String text,
      ThreadStore.Visibility visibility,
      List<String> mentions,
      String agent,
      boolean crossChannelScope) {
    return createThread(
        db,
        streamLog,
        access,
        personId,
        channelId,
        clientId,
        title,
        text,
        visibility,
        mentions,
        agent,
        crossChannelScope,
        List.of());
  }

  static Created<ThreadStore.Thread> createThread(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      String personId,
      String channelId,
      String clientId,
      String title,
      String text,
      ThreadStore.Visibility visibility,
      List<String> mentions,
      String agent,
      boolean crossChannelScope,
      List<MessageRefs.Ref> refs) {
    return createThread(
        db,
        streamLog,
        access,
        personId,
        channelId,
        clientId,
        title,
        text,
        visibility,
        mentions,
        agent,
        crossChannelScope,
        refs,
        null);
  }

  static Created<ThreadStore.Thread> createThread(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      String personId,
      String channelId,
      String clientId,
      String title,
      String text,
      ThreadStore.Visibility visibility,
      List<String> mentions,
      String agent,
      boolean crossChannelScope,
      List<MessageRefs.Ref> refs,
      String template) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    MessagingLimits.requireClientId(clientId);
    var checkedTitle = MessagingLimits.requireTitle(title);
    MessagingLimits.requireText(text);
    var cleanTitle = checkedTitle.isBlank() ? ThreadTitles.fromFirstMessage(text) : checkedTitle;
    var vis = visibility == null ? ThreadStore.Visibility.CHANNEL : visibility;
    if (crossChannelScope && vis != ThreadStore.Visibility.RESTRICTED) {
      throw new MessagingConflictException(
          "Cross-channel agent access requires a restricted thread.");
    }
    var cleanTemplate = template == null || template.isBlank() ? null : template.trim();
    var cleanMentions = Mentions.clean(mentions);
    var cleanRefs = MessageRefs.clean(refs);
    if (agent != null && !ChannelAgents.NONE.equals(agent)) {
      MessagingLimits.requirePersonId(agent, "Agent id");
    }
    return db.transaction(
        () -> {
          var channelAccess = access.requireChannelMember(personId, channelId);
          if (cleanTemplate != null
              && db.queryOne("SELECT 1 FROM projects WHERE name = ?1", row -> 1, cleanTemplate)
                  .isEmpty()) {
            throw MessagingNotFoundException.template(cleanTemplate);
          }
          var expectedAgents =
              ChannelAgents.resolveInitialAgents(
                  db, personId, channelId, channelAccess.defaultAgent(), cleanMentions, agent);
          var existingId =
              db.queryOne(
                  FIND_THREAD_BY_CLIENT_ID_SQL,
                  row -> {
                    var same =
                        row.text(1).equals(cleanTitle)
                            && row.text(3).equals(text)
                            && ThreadStore.Visibility.of(row.text(2)).orElseThrow() == vis
                            && Mentions.decode(row.text(4)).equals(cleanMentions)
                            && Mentions.decode(row.text(5)).equals(expectedAgents)
                            && (row.integer(6) != 0) == crossChannelScope
                            && MessageRefs.decode(row.text(7)).equals(cleanRefs)
                            && java.util.Objects.equals(row.text(8), cleanTemplate);
                    return same ? row.text(0) : "";
                  },
                  channelId,
                  personId,
                  clientId);
          if (existingId.isPresent()) {
            var matchedId = existingId.get();
            return (!matchedId.isEmpty()
                    ? db.queryOne(
                        MessagingAccess.THREAD_DETAIL_SQL,
                        ThreadStore::mapThread,
                        matchedId,
                        personId)
                    : Optional.<ThreadStore.Thread>empty())
                .map(seen -> new Created<>(seen, false, streamLog.position()))
                .orElseThrow(
                    () ->
                        new MessagingConflictException(
                            "Client id '" + clientId + "' was already used for another thread."));
          }
          var initialAgents = expectedAgents;
          var activeAgent = initialAgents.isEmpty() ? null : initialAgents.getLast();
          var threadId = Ids.newId().toString();
          var now = DateTimeUtils.now();
          var preview = MessagingLimits.preview(text);
          var last = new ThreadStore.LastMessage(1L, personId, preview, now);
          var participants = List.of(personId);
          var draft =
              new ThreadStore.Thread(
                  threadId,
                  clientId,
                  channelId,
                  cleanTitle,
                  vis,
                  personId,
                  participants,
                  activeAgent,
                  initialAgents,
                  ThreadAgents.Direct.OF_A_NEW_THREAD,
                  0L,
                  null,
                  null,
                  null,
                  null,
                  null,
                  last,
                  1L,
                  0L,
                  now,
                  false,
                  null,
                  0,
                  null,
                  null,
                  crossChannelScope,
                  null);
          var audience =
              StreamLog.Audience.thread(
                  channelId,
                  threadId,
                  vis == ThreadStore.Visibility.RESTRICTED ? participants : null);
          var added =
              streamLog.appendMoving(
                  audience,
                  StreamLog.EventType.THREAD_ADDED,
                  seq -> MessagingObjects.threadObject(draft.withActivity(seq), false),
                  now);
          var activity =
              ThreadMessages.announceFirstMessage(
                  streamLog,
                  audience,
                  threadId,
                  clientId,
                  personId,
                  now,
                  false,
                  text,
                  cleanMentions,
                  cleanRefs);
          db.execute(
              INSERT_THREAD_SQL,
              threadId,
              channelId,
              cleanTitle,
              vis.wire(),
              personId,
              clientId,
              personId,
              preview,
              now,
              activity,
              now,
              activeAgent,
              ThreadAgents.Direct.OF_A_NEW_THREAD.wire(),
              crossChannelScope ? 1 : 0,
              cleanTemplate);
          for (var i = 0; i < initialAgents.size(); i++) {
            ThreadAgents.insertAgent(
                db, threadId, initialAgents.get(i), 0L, now.toEpochMilli() + i);
          }
          db.execute(ThreadStore.INSERT_PARTICIPANT_SQL, threadId, personId, added);
          db.execute(
              "INSERT INTO thread_reads (thread_id, person_id, seq) VALUES (?1, ?2, 1)",
              threadId,
              personId);
          db.execute(ThreadStore.ADVANCE_UNREAD_ABOVE_SQL, channelId, personId, activity);
          ThreadMessages.insertFirstMessage(
              db,
              streamLog,
              channelId,
              threadId,
              clientId,
              personId,
              now,
              activity,
              false,
              text,
              cleanMentions,
              initialAgents,
              cleanRefs);
          if (vis == ThreadStore.Visibility.CHANNEL) {
            CountsChanged.announceForNewChannelThread(db, streamLog, channelId, personId, now);
          }
          return new Created<>(draft.withActivity(activity), true, streamLog.position());
        });
  }

  static ThreadStore.Thread openPrivate(
      Sqlite db,
      StreamLog streamLog,
      String ownerId,
      String channelId,
      String title,
      String note,
      ThreadStore.Computer computer,
      Instant now) {
    var threadId = Ids.newId().toString();
    var participants = List.of(ownerId);
    var preview = MessagingLimits.preview(note);
    var draft =
        new ThreadStore.Thread(
            threadId,
            null,
            channelId,
            MessagingLimits.requireTitle(title),
            ThreadStore.Visibility.RESTRICTED,
            ownerId,
            participants,
            null,
            List.of(),
            ThreadAgents.Direct.OF_A_NEW_THREAD,
            0L,
            null,
            null,
            null,
            computer,
            null,
            new ThreadStore.LastMessage(1L, Actor.SYSTEM_HANDLE, preview, now),
            0L,
            0L,
            now,
            false,
            null,
            0,
            null,
            null,
            false,
            null);
    var audience = StreamLog.Audience.thread(channelId, threadId, participants);
    var added =
        streamLog.appendMoving(
            audience,
            StreamLog.EventType.THREAD_ADDED,
            seq -> MessagingObjects.threadObject(draft.withActivity(seq), false),
            now);
    var firstClientId = Ids.newId().toString();
    var activity =
        ThreadMessages.announceFirstMessage(
            streamLog,
            audience,
            threadId,
            firstClientId,
            Actor.SYSTEM_HANDLE,
            now,
            true,
            note,
            List.of());
    db.execute(
        INSERT_THREAD_SQL,
        threadId,
        channelId,
        draft.title(),
        ThreadStore.Visibility.RESTRICTED.wire(),
        ownerId,
        null,
        Actor.SYSTEM_HANDLE,
        preview,
        now,
        activity,
        now,
        null,
        ThreadAgents.Direct.OF_A_NEW_THREAD.wire(),
        0,
        null);
    db.execute(ThreadStore.INSERT_PARTICIPANT_SQL, threadId, ownerId, added);
    ThreadMessages.insertFirstMessage(
        db,
        streamLog,
        channelId,
        threadId,
        firstClientId,
        Actor.SYSTEM_HANDLE,
        now,
        activity,
        true,
        note,
        List.of(),
        List.of());
    CountsChanged.announceForPerson(db, streamLog, ownerId, now);
    return draft.withActivity(activity);
  }
}
