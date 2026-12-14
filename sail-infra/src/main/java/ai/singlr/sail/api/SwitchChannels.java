/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.Resource;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SwitchStore;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.regex.Pattern;

/**
 * Every project made a channel by the switch (V8, rules 6 to 8), once ({@link
 * SwitchStore#channel}): named like the project, cut to a channel's 64 characters, or numbered when
 * another channel holds the name; made by the project's creator while they are active, else by the
 * box's first admin; and joined by every active person who could see the project, as {@link Access}
 * decides it for them (admins, members of every project, members granted it, and viewers, who
 * read). Each is said on the server's log.
 */
final class SwitchChannels {

  /** Where a project stands in the switch. */
  sealed interface Standing {}

  /** It is channel {@code name}, {@code id}. */
  record Channel(String id, String name) implements Standing {}

  /** It is no channel yet: the next pass tries again. */
  record Waiting() implements Standing {}

  /** It is no channel, and the switch leaves it so. */
  record Never() implements Standing {}

  /** Where each project stands after one pass, by name, and whether the pass wrote anything. */
  record Pass(Map<String, Standing> standings, boolean wrote) {}

  /** The longest name a channel has ({@code MessagingLimits.CHANNEL_NAME}). */
  static final int LONGEST = 64;

  /** How many numbered names a project is offered once its own is another channel's. */
  static final int NUMBERED = 98;

  private static final Pattern NAMEABLE = Pattern.compile("[a-z0-9][a-z0-9-]*");

  private final SwitchStore store;
  private final Function<String, Optional<Actor>> people;
  private final Consumer<String> say;

  /**
   * @param people whom a person acts as here, by id, while they may act: what {@link Access}
   *     decides for them
   * @param say writes a line on the server's log
   */
  SwitchChannels(
      SwitchStore store, Function<String, Optional<Actor>> people, Consumer<String> say) {
    this.store = Objects.requireNonNull(store, "store");
    this.people = Objects.requireNonNull(people, "people");
    this.say = Objects.requireNonNull(say, "say");
  }

  /**
   * Makes each of {@code projects} a channel, unless the switch made it one ({@code switched}, by
   * project), with the people of {@code roster} who are active now.
   */
  Pass pass(
      List<ProjectStore.ProjectRow> projects,
      Map<String, SwitchStore.Recorded> switched,
      List<FdeStore.Fde> roster) {
    var active = roster.stream().filter(FdeStore.Fde::active).toList();
    var standings = new LinkedHashMap<String, Standing>();
    var wrote = false;
    for (var project : projects) {
      if (DefaultCompanyTemplate.PROJECT.equals(project.name())) {
        continue;
      }
      var recorded = switched.get(project.name());
      var standing =
          recorded == null
              ? standing(project, active)
              : new Stood(
                  recorded.name() == null
                      ? new Never()
                      : new Channel(recorded.channelId(), recorded.name()),
                  false);
      wrote |= standing.wrote();
      standings.put(project.name(), standing.standing());
    }
    return new Pass(Map.copyOf(standings), wrote);
  }

  private record Stood(Standing standing, boolean wrote) {}

  private Stood standing(ProjectStore.ProjectRow project, List<FdeStore.Fde> active) {
    var name = project.name();
    var names = names(name);
    if (names.isEmpty()) {
      say.accept(
          "Project "
              + name
              + " gets no channel: its name cannot name one (a channel's name is lowercase"
              + " letters, digits and hyphens).");
      return new Stood(new Never(), false);
    }
    var members =
        active.stream()
            .map(FdeStore.Fde::id)
            .filter(id -> decides(id, Action.READ, Resources.project(name, project.createdBy())))
            .sorted()
            .toList();
    var creator = creator(project, active, members);
    if (creator.isEmpty()) {
      say.accept(noCreator(name));
      return new Stood(new Waiting(), false);
    }
    var channeled = store.channel(name, names, creator.get(), members);
    return switch (channeled.way()) {
      case SWITCHED -> new Stood(new Channel(channeled.channelId(), channeled.name()), false);
      case NO_NAME -> {
        say.accept("Project " + name + " gets no channel: every name offered for it is another's.");
        yield new Stood(new Never(), false);
      }
      case NO_CREATOR -> {
        say.accept(noCreator(name));
        yield new Stood(new Waiting(), false);
      }
      case HELD, LINKED, MADE -> {
        say.accept(said(channeled));
        yield new Stood(new Channel(channeled.channelId(), channeled.name()), true);
      }
    };
  }

  /**
   * The names offered for project {@code project}'s channel, in order: its own, cut to {@value
   * #LONGEST} characters, then the same numbered from 2; none when it cannot name a channel.
   */
  static List<String> names(String project) {
    if (!NAMEABLE.matcher(project).matches()) {
      return List.of();
    }
    var names = new ArrayList<String>();
    names.add(cut(project, LONGEST));
    for (var n = 2; n < NUMBERED + 2; n++) {
      var suffix = "-" + n;
      names.add(cut(project, LONGEST - suffix.length()) + suffix);
    }
    return List.copyOf(names);
  }

  /**
   * Who creates project {@code project}'s channel (rule 8): its creator while active and while they
   * could see it (one of {@code members}: the channel's creator joins it, and membership is the
   * grant), else the first of the box's active people, by when they joined, whom {@link Access}
   * lets manage people.
   */
  private Optional<String> creator(
      ProjectStore.ProjectRow project, List<FdeStore.Fde> active, List<String> members) {
    return active.stream()
        .filter(person -> person.handle().equals(project.createdBy()))
        .map(FdeStore.Fde::id)
        .filter(members::contains)
        .findFirst()
        .or(
            () ->
                active.stream()
                    .sorted(
                        Comparator.comparing(FdeStore.Fde::createdAt)
                            .thenComparing(FdeStore.Fde::id))
                    .map(FdeStore.Fde::id)
                    .filter(id -> decides(id, Action.MANAGE_PEOPLE, Resources.people()))
                    .findFirst());
  }

  private boolean decides(String personId, Action action, Resource on) {
    return people
        .apply(personId)
        .map(actor -> Access.decide(actor, action, on) instanceof Decision.Allowed)
        .orElse(false);
  }

  /** What the server's log says of a project made, linked or kept a channel. */
  static String said(SwitchStore.Channeled channeled) {
    var project = channeled.project();
    var channel = channeled.name();
    var how =
        switch (channeled.way()) {
          case HELD -> "Project " + project + " is channel " + channel + "'s Environment already";
          case LINKED ->
              "Channel "
                  + channel
                  + " was named like project "
                  + project
                  + " and not linked to it: it is that project's channel now";
          default ->
              channel.equals(project)
                  ? "Project " + project + " is now channel " + channel
                  : "Project "
                      + project
                      + (channel.equals(cut(project, LONGEST))
                          ? "'s name is longer than a channel's " + LONGEST + " characters"
                          : "'s name is another channel's")
                      + ", so it is now channel "
                      + channel;
        };
    var full =
        channeled.unjoined() == 0
            ? ""
            : " The channel is full, so " + people(channeled.unjoined()) + " more did not join.";
    return how + ": " + people(channeled.joined()) + " joined it." + full;
  }

  private static String noCreator(String project) {
    return "Project "
        + project
        + " gets no channel yet: its creator is not active here, and the box has no active admin"
        + " to create it.";
  }

  private static String people(int count) {
    return count == 1 ? "1 person" : count + " people";
  }

  private static String cut(String name, int length) {
    return name.length() <= length ? name : name.substring(0, length);
  }
}
