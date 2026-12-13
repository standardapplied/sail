/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.identity.Actor;
import java.time.InstantSource;
import java.util.Objects;

/**
 * The verbs of a channel's template as a request asks them (V5a2): a build, and an edit opened,
 * saved, discarded or taken over, each decided for an admin who is a member of the channel (rule 2)
 * from what the box last read, written and told in one transaction, and run by the box off the
 * request (rule 19). Nothing here waits on Incus.
 */
public final class EnvironmentTemplate {

  static final String NOT_AN_ADMINS =
      "Only an admin who is a member of this channel builds and edits its template.";
  static final String NO_ENVIRONMENT = "This channel has no Environment yet.";
  static final String UNREAD =
      "Sail has not read this channel's template yet: ask again in a moment.";
  static final String EDITED =
      "This channel's template is being edited: it is built once the edit is saved or discarded.";
  static final String NO_SIZE =
      "This channel's Environment sets no size, and a template is built at one: set its CPU,"
          + " memory and disk first.";
  static final String NOTHING_TO_BUILD =
      "This channel's template is built from the Environment as it is: there is nothing to build.";
  static final String BEING_BUILT =
      "This channel's template is being built: edit it once the build ends.";
  static final String NO_VERSION = "This channel's template has no version yet: build it first.";

  private final Sqlite db;
  private final EnvironmentStore environments;
  private final TemplateEdits edits;
  private final InstantSource clock;

  public EnvironmentTemplate(EnvironmentStore environments, InstantSource clock) {
    this.environments = Objects.requireNonNull(environments, "environments");
    this.db = environments.db;
    this.edits = new TemplateEdits(db);
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** The edit sessions of channels' templates, which the box settles off the request. */
  public TemplateEdits edits() {
    return edits;
  }

  /** Who types in a template being edited, as the terminal host and the server both decide it. */
  public TemplateTypists typists() {
    return new TemplateTypists(db);
  }

  /**
   * Member {@code personId} asks a build of channel {@code channelId}'s template (rule 2: an admin
   * who is a member), decided from what the box last read and written in one transaction: it says
   * building from now, and the box builds it off the request. Nothing begins when it is building
   * already.
   */
  public EnvironmentStore.Asked build(
      String personId, String channelId, EnvironmentStore.Facts facts) {
    return db.transaction(
        () -> {
          var seen = builder(personId, channelId);
          var template = known(seen, facts);
          if (template.state() == EnvironmentStore.State.BUILDING) {
            return asked(seen, personId, facts, false);
          }
          if (edits.find(channelId).isPresent()) {
            throw new MessagingConflictException(EDITED);
          }
          if (seen.definition().resources() == null) {
            throw new MessagingConflictException(NO_SIZE);
          }
          if (template.state() == EnvironmentStore.State.READY && !template.stale()) {
            throw new MessagingConflictException(NOTHING_TO_BUILD);
          }
          facts.asks(seen.project(), Actor.current().handle(), clock.instant());
          return asked(seen, personId, facts, true);
        });
  }

  /**
   * Member {@code personId}'s {@code ask} of channel {@code channelId}'s template's edit (rules 2
   * and 17), decided and written in one transaction ({@link TemplateEdits#ask}): the box runs it
   * off the request.
   */
  public EnvironmentStore.Asked edit(
      String personId, String channelId, TemplateEdits.Ask ask, EnvironmentStore.Facts facts) {
    return db.transaction(
        () -> {
          var seen = builder(personId, channelId);
          var template = known(seen, facts);
          if (ask instanceof TemplateEdits.Ask.Open && edits.find(channelId).isEmpty()) {
            if (template.state() == EnvironmentStore.State.BUILDING) {
              throw new MessagingConflictException(BEING_BUILT);
            }
            if (template.version() == null) {
              throw new MessagingConflictException(NO_VERSION);
            }
          }
          var began = edits.ask(channelId, personId, ask, clock.instant());
          if (began) {
            facts.asks(seen.project(), null, clock.instant());
          }
          return asked(seen, personId, facts, began);
        });
  }

  /**
   * The project whose template's terminal member {@code personId} opens in channel {@code
   * channelId}: the editor of its open edit alone (rule 27), no other admin, and not while the box
   * runs a verb on it.
   */
  public Positioned<String> typed(String personId, String channelId) {
    return db.read(
        () -> {
          var seen = builder(personId, channelId);
          edits.typedBy(channelId, personId);
          return new Positioned<>(seen.project(), environments.streamLog.position());
        });
  }

  /**
   * A verb's answer for {@code seen} as {@code personId} reads it: told to the channel when it
   * {@code began} something.
   */
  private EnvironmentStore.Asked asked(
      EnvironmentStore.Seen seen, String personId, EnvironmentStore.Facts facts, boolean began) {
    var environment = environments.render(seen, facts);
    var seq = began ? environments.tell(seen, environment) : environments.streamLog.position();
    return new EnvironmentStore.Asked(
        environments.personal(seen, personId, environment, facts), began, seq, seen.project());
  }

  /**
   * Channel {@code channelId} as member {@code personId}, who builds and edits its template, sees
   * it: refused to any other member, and while it has no Environment.
   */
  private EnvironmentStore.Seen builder(String personId, String channelId) {
    var seen = environments.seen(personId, channelId);
    if (!builds(seen)) {
      throw new MessagingRefusedException(NOT_AN_ADMINS);
    }
    if (seen.definition() == null) {
      throw new MessagingConflictException(NO_ENVIRONMENT);
    }
    return seen;
  }

  /** {@code seen}'s template as the box last read it: refused while it has none to say. */
  private static EnvironmentStore.Template known(
      EnvironmentStore.Seen seen, EnvironmentStore.Facts facts) {
    var template =
        facts
            .template(seen.project(), seen.definition())
            .orElseThrow(() -> new MessagingConflictException(UNREAD));
    if (template.state() == EnvironmentStore.State.UNAVAILABLE) {
      throw new EnvironmentStore.NoEngine();
    }
    return template;
  }

  /**
   * Whether the bound actor builds and edits {@code seen}'s template: an admin, as {@code
   * Access.decide(BUILD_TEMPLATE)} says it of the channel's project, or of the one its name would
   * make while it has none.
   */
  static boolean builds(EnvironmentStore.Seen seen) {
    var project = seen.row() == null ? seen.channelName() : seen.row().name();
    var createdBy = seen.row() == null ? Actor.current().handle() : seen.row().createdBy();
    return Access.decide(
            Actor.current(), Action.BUILD_TEMPLATE, Resources.project(project, createdBy))
        instanceof Decision.Allowed;
  }
}
