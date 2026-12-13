/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.baseline.Cast;
import ai.singlr.sail.access.baseline.Corpus;
import ai.singlr.sail.access.baseline.World;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.EnvironmentTemplate;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TemplateEdits;
import java.time.Instant;
import java.time.InstantSource;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.function.Supplier;

/**
 * The doors of a channel's template in the permission snapshot ({@link AccessDoorsBaselineTest}; V5
 * rules 2, 17 and 27): its build, its edit opened, saved, discarded and taken over, and its
 * terminal ticket, each asked of the store that decides it ({@link EnvironmentTemplate}) by each
 * person of the roster, with the facts under which an admin who is a member is admitted, so a
 * refusal says who is not let in and never what state the template is in. The channel's members are
 * the box's owner, on main its operator and so an admin, and the member scoped to another project;
 * root, the roster's admin, is no member of it. That scoped member is asked once more as an admin
 * scoped to that other project (V5 rule 5 beside rule 2): membership grants the channel's reads,
 * and building and editing its template stays the project's admins', so they are refused here as
 * the terminal host refuses them the template's place.
 */
final class TemplateDoorRows {

  private static final Instant SINCE = Instant.parse("2026-12-12T10:00:00Z");
  private static final TemplateEdits.Mark MARK = new TemplateEdits.Mark("someone", SINCE);

  /**
   * A template the box read ready at {@code v1}, built from another definition than the one held
   * (stale, so a build has something to build), and running.
   */
  private static final EnvironmentStore.Facts READY_AND_STALE =
      new EnvironmentStore.Facts() {
        @Override
        public Optional<EnvironmentStore.Template> template(
            String project, ProjectDefinition definition) {
          return Optional.of(
              new EnvironmentStore.Template(
                  EnvironmentStore.State.READY, "v1", true, null, null, null, true, null));
        }

        @Override
        public Optional<EnvironmentStore.Sizing> sizing(String project) {
          return Optional.empty();
        }

        @Override
        public void resizes(String project, ProjectDefinition.Resources from) {}

        @Override
        public Optional<EnvironmentStore.Failure> failure(String project) {
          return Optional.empty();
        }

        @Override
        public void asks(String project, String builder, Instant at) {}
      };

  private TemplateDoorRows() {}

  /**
   * Opens an edit of channel {@code channel}'s template by the box's owner, on main an admin and a
   * member of that channel: committed, for the terminal host reads the box from its own threads.
   */
  static void seatEditor(World world, String channel) {
    new TemplateEdits(world.db)
        .adopted(
            channel,
            new FdeStore(world.db).byHandle(Cast.OWNER).orElseThrow().id(),
            new TemplateEdits.Mark(Cast.OWNER, SINCE));
  }

  /**
   * Asks each door of channel {@code channel}'s template, whose Environment is acme, as each person
   * of the roster as the role rule makes them. Each is rehearsed with what that door needs seated
   * first: acme sized and no edit open for a build and for an edit; the asker's own edit open for a
   * save, a discard and the terminal ticket; someone else's for a take-over.
   */
  static void ask(World world, RoleRule roles, String channel, Corpus corpus) {
    var fdes = new FdeStore(world.db);
    var verbs =
        new EnvironmentTemplate(
            new EnvironmentStore(
                world.db, new StreamLog(world.db, StreamLog.Listener.NONE), InstantSource.system()),
            () -> SINCE);
    var ada = fdes.byHandle(Cast.OWNER).orElseThrow().id();
    var sam = fdes.byHandle(World.SCOPED_FDE).orElseThrow().id();
    for (var fde :
        List.of(Cast.OWNER, Cast.OTHER, Cast.ADMIN, World.VIEWER_FDE, World.SCOPED_FDE)) {
      var id = fdes.byHandle(fde).orElseThrow().id();
      var actor = roles.principal(RoleRule.Credential.person(fde, Actor.Lane.API)).orElseThrow();
      doors(world, verbs, channel, id, id.equals(ada) ? sam : ada)
          .forEach(
              (label, door) ->
                  corpus.put(
                      "fde " + fde + " " + label + " of channel lab",
                      world.rehearse(actor, () -> AccessDoorsBaselineTest.messaging(door))));
    }
    var scoped =
        roles.principal(RoleRule.Credential.person(World.SCOPED_FDE, Actor.Lane.API)).orElseThrow();
    var scopedAdmin =
        new Actor(World.SCOPED_FDE, Role.ADMIN, Actor.Lane.API).withScope(scoped.scope());
    doors(world, verbs, channel, sam, ada)
        .forEach(
            (label, door) ->
                corpus.put(
                    "fde "
                        + World.SCOPED_FDE
                        + " as an admin scoped to beta "
                        + label
                        + " of channel lab",
                    world.rehearse(scopedAdmin, () -> AccessDoorsBaselineTest.messaging(door))));
  }

  /**
   * Each door by what the snapshot calls it: its question as person {@code asker}, once what it
   * needs is seated; {@code other} is someone else, whose edit a take-over takes.
   */
  private static Map<String, Supplier<String>> doors(
      World world, EnvironmentTemplate verbs, String channel, String asker, String other) {
    var edits = verbs.edits();
    Runnable none = () -> edits.closed(channel, TemplateEdits.Phase.OPEN);
    Runnable own =
        () -> {
          none.run();
          edits.adopted(channel, asker, MARK);
        };
    var doors = new LinkedHashMap<String, Supplier<String>>();
    doors.put(
        "builds the template",
        () -> {
          none.run();
          Acting.as(
              Cast.ADMIN,
              () ->
                  new ProjectStore(world.db)
                      .upsert(
                          TestDefinitions.yaml(
                              """
                                  name: acme
                                  resources:
                                    cpu: 4
                                    memory: 8GB
                                    disk: 50GB
                                  """)));
          return began(verbs.build(asker, channel, READY_AND_STALE));
        });
    doors.put(
        "opens an edit of the template",
        () -> {
          none.run();
          return began(edited(verbs, channel, asker, new TemplateEdits.Ask.Open()));
        });
    doors.put(
        "saves the edit of the template",
        () -> {
          own.run();
          return began(edited(verbs, channel, asker, new TemplateEdits.Ask.Save("Added jq.")));
        });
    doors.put(
        "discards the edit of the template",
        () -> {
          own.run();
          return began(edited(verbs, channel, asker, new TemplateEdits.Ask.Discard()));
        });
    doors.put(
        "takes over the edit of the template",
        () -> {
          none.run();
          edits.adopted(channel, other, MARK);
          return began(edited(verbs, channel, asker, new TemplateEdits.Ask.TakeOver(other)));
        });
    doors.put(
        "asks the terminal ticket of the template",
        () -> {
          own.run();
          return "ok project " + verbs.typed(asker, channel).value();
        });
    return doors;
  }

  private static EnvironmentStore.Asked edited(
      EnvironmentTemplate verbs, String channel, String asker, TemplateEdits.Ask ask) {
    return verbs.edit(asker, channel, ask, READY_AND_STALE);
  }

  private static String began(EnvironmentStore.Asked asked) {
    return "ok began " + asked.began();
  }
}
