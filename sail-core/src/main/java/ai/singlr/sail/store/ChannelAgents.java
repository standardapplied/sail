/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.config.ProjectDefinitionJson;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.HarnessChat;
import ai.singlr.sail.harness.Harnesses;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Set;
import java.util.TreeMap;
import java.util.TreeSet;
import java.util.stream.Stream;

/**
 * Resolves which chat-capable agents a channel offers from the project its Environment is ({@link
 * EnvironmentStore}) or the default company template fallback ({@link DefaultCompanyTemplate}), and
 * whether a harness takes direction from the thread's owner alone.
 */
final class ChannelAgents {

  /** Sentinel wire value clearing a channel default agent or opting out of it on a new thread. */
  static final String NONE = "none";

  private static final String CHANNEL_PROJECT_SQL =
      "SELECT project FROM ("
          + "SELECT COALESCE("
          + "(SELECT project FROM channel_environments WHERE channel_id = ?1), "
          + "(SELECT project FROM default_template WHERE id = 1)) AS project"
          + ") WHERE project IS NOT NULL";

  static final String VISIBLE_CHANNEL_PROJECTS_SQL =
      """
      SELECT m.channel_id, p.name, p.definition
      FROM channel_members m
      LEFT JOIN channel_environments e ON e.channel_id = m.channel_id
      LEFT JOIN default_template dt ON dt.id = 1 AND e.channel_id IS NULL
      JOIN projects p ON p.name = COALESCE(e.project, dt.project)
      WHERE m.member_id = ?1 AND m.left_at IS NULL
      ORDER BY m.channel_id ASC""";

  private record ChannelProject(String channelId, String project, String definition) {}

  private ChannelAgents() {}

  /**
   * Resolves the ordered initial participating agents for a new thread from an explicit {@code
   * agent} override, {@code @agent} mentions, or the channel's default agent.
   */
  static List<String> resolveInitialAgents(
      Sqlite db, String channelId, String channelDefault, List<String> mentions, String explicit) {
    return resolveInitialAgents(db, null, channelId, channelDefault, mentions, explicit);
  }

  static List<String> resolveInitialAgents(
      Sqlite db,
      String personId,
      String channelId,
      String channelDefault,
      List<String> mentions,
      String explicit) {
    var mentionedAgents = Mentions.resolveAgents(db, personId, channelId, mentions);
    if (NONE.equals(explicit)) {
      if (!mentionedAgents.isEmpty()) {
        throw new IllegalArgumentException(
            "Cannot specify agent \"none\" while also mentioning an agent.");
      }
      return List.of();
    }
    if (explicit != null) {
      var resolvedExplicit = explicit;
      if (!offered(db, channelId).contains(explicit)) {
        var companyAgent = VisibleCompanyAgents.resolveVisibleEnabled(db, personId, explicit);
        if (companyAgent == null) {
          throw new IllegalArgumentException(
              "Agent '" + explicit + "' is not offered in this channel.");
        }
        resolvedExplicit = companyAgent;
      }
      var combined = new ArrayList<String>(mentionedAgents.size() + 1);
      combined.add(resolvedExplicit);
      for (var mentioned : mentionedAgents) {
        if (!combined.contains(mentioned)) {
          combined.add(mentioned);
        }
      }
      return List.copyOf(combined);
    }
    if (!mentionedAgents.isEmpty()) {
      return mentionedAgents;
    }
    if (channelDefault != null) {
      if (offered(db, channelId).contains(channelDefault)) {
        return List.of(channelDefault);
      }
      var companyDefault = VisibleCompanyAgents.resolveEnabledId(db, personId, channelDefault);
      if (companyDefault != null) {
        return List.of(companyDefault);
      }
    }
    return List.of();
  }

  /** Returns {@code existing} with {@code added} inserted in sorted order. */
  static List<String> addSorted(List<String> existing, String added) {
    return Stream.concat(existing.stream(), Stream.of(added)).sorted().toList();
  }

  /**
   * Channel {@code channelId}'s people, offered harnesses, and visible Company Agents (K4e, O2–O4).
   */
  static List<ChannelStore.Member> members(
      Sqlite db, String personId, String channelId, List<ChannelStore.Member> people) {
    var workingThreads = VisibleCompanyAgents.openTurnsByAgent(db, channelId, personId);
    var agents =
        offered(db, channelId).stream()
            .map(
                agent ->
                    new ChannelStore.Member(
                        channelId,
                        ChannelStore.MemberKind.AGENT,
                        agent,
                        Harnesses.displayName(agent),
                        agent,
                        false,
                        agent,
                        null,
                        null,
                        0,
                        null,
                        null,
                        workingThreads.getOrDefault(agent, 0),
                        null,
                        null,
                        null));
    var companyAgents =
        VisibleCompanyAgents.members(db, personId, channelId, workingThreads).stream();
    return Stream.concat(Stream.concat(people.stream(), agents), companyAgents).toList();
  }

  /**
   * The chat-capable harnesses the project of the channel's Environment (or the default company
   * template when the channel has no Environment of its own) installs, in the order the definition
   * names them. No Environment and no default template, a project the catalog no longer holds, an
   * unset agent section, or an unreadable definition yields an empty list so a channel's people and
   * posts never fail on a broken project definition.
   */
  static List<String> offered(Sqlite db, String channelId) {
    var project = db.queryOne(CHANNEL_PROJECT_SQL, found -> found.text(0), channelId).orElse(null);
    return offeredForProject(db, project);
  }

  /**
   * Validates and normalizes an optional {@code default_agent} value for channel creation ({@code
   * channelId == null}) or update ({@code channelId != null}): {@code null} and {@code "none"}
   * normalize to {@code null}; otherwise the value must be an offered harness (or one of {@link
   * EnvironmentObjects#CHATTING} when no environment/default template applies) or an enabled
   * Company Agent visible to {@code personId} (canonicalized to its routine id; paused Company
   * Agents are refused).
   */
  static String normalizeDefaultAgent(Sqlite db, String personId, String channelId, String raw) {
    if (raw == null || NONE.equals(raw)) {
      return null;
    }
    MessagingLimits.requirePersonId(raw, "Default agent");
    var ownEnv = channelId != null && hasOwnEnvironment(db, channelId);
    var allowedHarnesses =
        ownEnv
            ? offered(db, channelId)
            : DefaultCompanyTemplate.findInScope(db)
                .map(state -> offeredForProject(db, state.project()))
                .filter(list -> !list.isEmpty())
                .orElse(EnvironmentObjects.CHATTING);
    if (allowedHarnesses.contains(raw)) {
      return raw;
    }
    var companyAgent = VisibleCompanyAgents.resolveVisibleEnabled(db, personId, raw);
    if (companyAgent != null) {
      return companyAgent;
    }
    throw new IllegalArgumentException(
        ownEnv
            ? "Agent '" + raw + "' is not offered in this channel."
            : "Default agent '" + raw + "' is not an available chatting harness.");
  }

  /** Whether {@code agent}'s harness asks a person before an action it was not pre-approved for. */
  static boolean asksFirst(String agent) {
    return Harnesses.all().stream()
        .filter(harness -> harness.yamlName().equals(agent))
        .findFirst()
        .flatMap(Harness::chat)
        .map(HarnessChat::asks)
        .orElse(true);
  }

  /**
   * Whether only the thread's owner may direct {@code agent}: true for Company Agents (preventing
   * cross-channel participants who lack access to the routine's home channel from steering it) and
   * for any harness that never asks a person before a call it was not allowed.
   */
  static boolean ownerDirectsAlone(String agent) {
    return agent != null && (!Harnesses.names().contains(agent) || !asksFirst(agent));
  }

  private static boolean hasOwnEnvironment(Sqlite db, String channelId) {
    return db.queryOne(
            "SELECT 1 FROM channel_environments WHERE channel_id = ?1",
            row -> row.integer(0),
            channelId)
        .isPresent();
  }

  /**
   * Every chat-capable harness offered across the active channels {@code personId} is a member of,
   * ordered by harness id, each listing the visible active channel ids that offer it.
   */
  static List<ChannelStore.CompanyAgent> offeredAcrossVisibleChannels(Sqlite db, String personId) {
    var rows =
        db.query(
            VISIBLE_CHANNEL_PROJECTS_SQL,
            row -> new ChannelProject(row.text(0), row.text(1), row.text(2)),
            personId);
    var parsedByProject = new HashMap<String, List<String>>();
    var channelsByHarness = new TreeMap<String, List<String>>();
    for (var row : rows) {
      var harnesses =
          parsedByProject.computeIfAbsent(row.project(), ignored -> safeOffered(row.definition()));
      for (var harness : harnesses) {
        channelsByHarness
            .computeIfAbsent(harness, ignored -> new ArrayList<>())
            .add(row.channelId());
      }
    }
    return channelsByHarness.entrySet().stream()
        .map(
            entry -> {
              var harness = entry.getKey();
              return new ChannelStore.CompanyAgent(
                  harness,
                  Harnesses.displayName(harness),
                  harness,
                  asksFirst(harness),
                  List.copyOf(entry.getValue()));
            })
        .toList();
  }

  /**
   * Emits one {@code foundations.changed} ({@code kind: "agent", id: harness}) event for each
   * harness added to or removed from the offered set, in sorted harness order.
   */
  static void announceOfferChanged(
      Sqlite db, StreamLog.Audience audience, List<String> before, List<String> after, Instant at) {
    var beforeSet = Set.copyOf(before);
    var afterSet = Set.copyOf(after);
    if (beforeSet.equals(afterSet)) {
      return;
    }
    var changed = new TreeSet<String>();
    for (var harness : beforeSet) {
      if (!afterSet.contains(harness)) {
        changed.add(harness);
      }
    }
    for (var harness : afterSet) {
      if (!beforeSet.contains(harness)) {
        changed.add(harness);
      }
    }
    for (var harness : changed) {
      StreamLog.foundationChanged(db, audience, "agent", harness, at);
    }
  }

  static List<String> safeOffered(String document) {
    try {
      return EnvironmentObjects.offeredBy(ProjectDefinitionJson.read(document));
    } catch (IllegalArgumentException broken) {
      return List.of();
    }
  }

  static List<String> offeredForProject(Sqlite db, String project) {
    if (project == null) {
      return List.of();
    }
    var row = new ProjectStore(db).findByName(project).orElse(null);
    if (row == null) {
      return List.of();
    }
    return safeOffered(row.document());
  }
}
