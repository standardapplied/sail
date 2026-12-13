/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.TemplateEdits;
import ai.singlr.sail.store.TemplateTypists;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.ConcurrentHashMap;
import java.util.stream.Collectors;

/**
 * Keeps the templates of open edits to who is at them (V5a2): one nobody was at a terminal in for
 * {@link #LEFT_ALONE} is stopped, its edit left open and said left (rule 18); one whose editor
 * stopped being a person who types in it ({@link TemplateTypists#unseated}) is stopped at once,
 * which ends every session in it, its edit left open for another admin to take over. Each stop is
 * decided again under the project's lock, on the edit and the box as they are then, and never waits
 * behind a verb on a pass: a project whose lock is held is looked at again by the next.
 */
final class TemplateTending {

  /** Rule 18: how long an edited template runs with nobody at a terminal before it is stopped. */
  static final Duration LEFT_ALONE = Duration.ofHours(2);

  private final Environments environments;
  private final TemplateEdits edits;
  private final TemplateTypists typists;
  private final TemplateBox box;
  private final InstantSource clock;
  private final Instant started;
  private final Map<String, Instant> attended = new ConcurrentHashMap<>();

  /**
   * @param clock read once here as this process's start, which a template's idle time counts from
   */
  TemplateTending(
      Environments environments,
      TemplateEdits edits,
      TemplateTypists typists,
      TemplateBox box,
      InstantSource clock) {
    this.environments = Objects.requireNonNull(environments, "environments");
    this.edits = Objects.requireNonNull(edits, "edits");
    this.typists = Objects.requireNonNull(typists, "typists");
    this.box = Objects.requireNonNull(box, "box");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.started = clock.instant();
  }

  /** {@code project}'s template was entered now: opened, or started for its editor's terminal. */
  void entered(String project) {
    attended.put(project, clock.instant());
  }

  /**
   * On the pass: each open edit of a channel of {@code linked} whose template runs is stopped when
   * its editor no longer types in it, counts as attended now when someone is at a terminal in it,
   * and is stopped once nobody was for {@link #LEFT_ALONE}. A template that cannot be read is left
   * for the next pass.
   */
  void tend(List<EnvironmentStore.Linked> linked) {
    var projects = projects(linked);
    var now = clock.instant();
    var open = open(projects);
    attended.keySet().retainAll(open.stream().map(edit -> projects.get(edit.channelId())).toList());
    for (var edit : open) {
      var project = projects.get(edit.channelId());
      if (!environments.running(project)) {
        continue;
      }
      try {
        if (unseated(project)) {
          environments.settledIfFree(project, () -> strand(edit.channelId(), project));
        } else if (box.attended(project)) {
          attended.put(project, now);
        } else if (!aloneSince(project, edit).plus(LEFT_ALONE).isAfter(now)) {
          environments.settledIfFree(project, () -> rest(edit.channelId(), project));
        }
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
        return;
      } catch (Exception unread) {
        ComputerStarts.reasonOf(unread);
      }
    }
  }

  /**
   * Stops, now, the template of each open edit of a channel of {@code linked} whose editor no
   * longer types in it: what a removal from a channel settles without waiting for the pass.
   */
  void unseat(List<EnvironmentStore.Linked> linked) {
    var projects = projects(linked);
    for (var edit : open(projects)) {
      var project = projects.get(edit.channelId());
      if (unseated(project)) {
        environments.settled(project, () -> strand(edit.channelId(), project));
      }
    }
  }

  private List<TemplateEdits.Edit> open(Map<String, String> projects) {
    return edits.all().stream()
        .filter(edit -> edit.phase() == TemplateEdits.Phase.OPEN)
        .filter(edit -> projects.containsKey(edit.channelId()))
        .toList();
  }

  /** The project each channel of {@code linked} has for its Environment, by channel. */
  static Map<String, String> projects(List<EnvironmentStore.Linked> linked) {
    return linked.stream()
        .collect(
            Collectors.toMap(EnvironmentStore.Linked::channelId, EnvironmentStore.Linked::project));
  }

  private boolean unseated(String project) {
    return typists.unseated(project, box::acting);
  }

  /** Since when nobody was at {@code project}'s template: never before this process started. */
  private Instant aloneSince(String project, TemplateEdits.Edit edit) {
    var since = edit.since().isAfter(started) ? edit.since() : started;
    var held = attended.get(project);
    return held != null && held.isAfter(since) ? held : since;
  }

  /** Under the project's lock: stopped and said left, when it is open and nobody is at it still. */
  private void rest(String channelId, String project) {
    stopped(
        channelId,
        mark -> {
          if (box.rest(project, mark, true)) {
            edits.rested(channelId, clock.instant());
          }
        });
  }

  /** Under the project's lock: stopped, when it is open and its editor no longer types in it. */
  private void strand(String channelId, String project) {
    stopped(
        channelId,
        mark -> {
          if (unseated(project)) {
            box.rest(project, mark, false);
          }
        });
  }

  /** What stops the template of an open edit the box holds under {@code mark}. */
  @FunctionalInterface
  private interface Stop {
    void stop(TemplateEdit.Editing mark) throws Exception;
  }

  /** Runs {@code stop} on channel {@code channelId}'s edit when no verb runs on it now. */
  private void stopped(String channelId, Stop stop) {
    try {
      var idle = edits.find(channelId).filter(edit -> edit.phase() == TemplateEdits.Phase.OPEN);
      if (idle.isPresent()) {
        stop.stop(TemplateJobs.markOf(idle.get()));
      }
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    } catch (Exception failed) {
      ComputerStarts.reasonOf(failed);
    }
  }
}
