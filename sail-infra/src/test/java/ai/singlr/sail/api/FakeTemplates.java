/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.TemplateRecord;
import ai.singlr.sail.identity.Actor;
import java.time.Instant;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.function.Function;

/**
 * A box's templates for tests of {@link TemplateJobs} and {@link Environments}: each template it
 * holds by project (its version, the engine's mark of an open edit, whether it runs, its last
 * build), changed only as a verb asks, and every verb it was asked with the actor it was asked as.
 * It answers only for what it holds: a verb of a project it holds no template of, of an edit that
 * is not open, or of another edit than the one open (its mark is not the one asked of), is refused
 * as the engine refuses it.
 */
final class FakeTemplates implements TemplateBox {

  /** One verb asked of the box: which, of which project, as whom, and with what. */
  record Call(String verb, String project, String as, List<Object> with) {}

  private static final class Held {
    private final ProjectDefinition definition;
    private String version;
    private TemplateEdit.Editing editing;
    private TemplateEdit.Saved saved;
    private TemplateRecord build;
    private boolean running;
    private boolean gone;

    private Held(ProjectDefinition definition, String version) {
      this.definition = definition;
      this.version = version;
    }
  }

  final List<Call> calls = new ArrayList<>();

  /**
   * The projects whose template the box's listing shows with none of its keys, as Incus lists an
   * instance another change holds: read as gone, or as carrying no edit, while it is so; read under
   * the template's lock ({@link #held}) as it is.
   */
  final Set<String> unlisted = new HashSet<>();

  /** The projects in whose template someone is at a terminal now. */
  final Set<String> attended = new HashSet<>();

  /** Each project whose template was asked whether someone is at a terminal in it, in order. */
  final List<String> looked = new ArrayList<>();

  /** The mark each verb of an open edit was asked with, in order. */
  final List<TemplateEdit.Editing> marks = new ArrayList<>();

  /** Whom each person, by handle, acts as on this box: an admin, until a test says otherwise. */
  volatile Function<String, Optional<Actor>> acting =
      handle -> Optional.of(TemplateBench.admin(handle));

  volatile Exception failure;
  volatile Exception unseen;
  volatile Runnable onVerb = () -> {};

  /** Run after each look at who is at a terminal, for a test to move the box between two. */
  volatile Runnable onLook = () -> {};

  /** Run before each read of the templates, for a test to act between a verb and its telling. */
  volatile Runnable onRead = () -> {};

  private final Map<String, Held> held = new LinkedHashMap<>();
  private final InstantSource clock;

  FakeTemplates(InstantSource clock) {
    this.clock = clock;
  }

  /** Holds {@code definition}'s template at {@code version}, null for one never built. */
  synchronized void hold(ProjectDefinition definition, String version) {
    held.put(definition.name(), new Held(definition, version));
  }

  /** {@code by} opens an edit of {@code project} on the box, as the command line does. */
  synchronized void editedOnTheBox(String project, String by, Instant since) {
    var template = of(project);
    template.editing = new TemplateEdit.Editing(by, since);
    template.running = true;
  }

  /** The open edit of {@code project} is discarded on the box, as the command line does. */
  synchronized void discardedOnTheBox(String project) {
    var template = of(project);
    template.editing = null;
    template.running = false;
  }

  /**
   * {@code project}'s template is deleted from the box under whatever edit it had open: its
   * instance, its versions and its mark go with it.
   */
  synchronized void lost(String project) {
    var template = of(project);
    template.gone = true;
    template.version = null;
    template.editing = null;
    template.saved = null;
    template.running = false;
  }

  /** {@code project}'s template stops or starts under the server, as a box restart does. */
  synchronized void runs(String project, boolean running) {
    of(project).running = running;
  }

  /**
   * The build of {@code project} under way ends having made {@code version}: its record at its last
   * step, built, with no reason and no remedy, as the engine writes it.
   */
  synchronized void built(String project, String version) {
    var template = of(project);
    template.build =
        template
            .build
            .at(TemplateBuild.STEPS, clock.instant())
            .ended(TemplateRecord.Outcome.BUILT, clock.instant(), null, null);
    template.version = version;
    template.saved = null;
    template.running = false;
  }

  /** {@code project}'s last build is {@code record}, its template stopped, as a build ends. */
  synchronized void ended(String project, TemplateRecord record) {
    var template = of(project);
    template.build = record;
    template.running = false;
  }

  /** Whether {@code project}'s template runs now. */
  synchronized boolean running(String project) {
    return of(project).running;
  }

  /** The engine's mark of {@code project}'s open edit. */
  synchronized Optional<TemplateEdit.Editing> mark(String project) {
    return Optional.ofNullable(of(project).editing);
  }

  /** The verbs asked so far, by name. */
  synchronized List<String> verbs() {
    return calls.stream().map(Call::verb).toList();
  }

  /** Reads the templates it holds, as the box's builds keep them. */
  EnvironmentTemplates.Reader reader() {
    return definitions -> {
      onRead.run();
      synchronized (this) {
        var statuses = new LinkedHashMap<String, TemplateBuildService.Status>();
        for (var definition : definitions) {
          var template = held.get(definition.name());
          if (template != null && unlisted.contains(definition.name())) {
            statuses.put(
                definition.name(),
                TemplateStatuses.held(
                    template.definition,
                    null,
                    Optional.empty(),
                    Optional.empty(),
                    Optional.empty(),
                    template.running,
                    false));
          } else if (template != null) {
            statuses.put(
                definition.name(),
                TemplateStatuses.held(
                    template.definition,
                    template.version,
                    Optional.ofNullable(template.build),
                    Optional.ofNullable(template.editing),
                    Optional.ofNullable(template.saved),
                    template.running,
                    !template.gone));
          }
        }
        return statuses;
      }
    };
  }

  @Override
  public synchronized void build(String project) throws Exception {
    asked("build", project);
    var template = of(project);
    template.build =
        TemplateRecord.started(Actor.reader().handle(), clock.instant(), TemplateBuild.STEPS);
    template.running = true;
  }

  @Override
  public synchronized void neverBegan(String project, String by, Instant at, Exception failure) {
    calls.add(new Call("neverBegan", project, Actor.reader().handle(), List.of(by, at, failure)));
    of(project).build =
        TemplateRecord.started(by, at, TemplateBuild.STEPS)
            .ended(
                TemplateRecord.Outcome.FAILED,
                clock.instant(),
                Remedied.reasonOf(failure),
                Remedied.remedyOf(failure));
  }

  @Override
  public synchronized TemplateEdit.Opened open(String project, String by) throws Exception {
    asked("open", project, by);
    var template = of(project);
    if (template.editing != null) {
      template.running = true;
      return new TemplateEdit.Opened(template.editing, true);
    }
    if (template.version == null) {
      throw Remedied.state(project + "'s template has no current version to edit.", Remedy.NONE);
    }
    template.editing = new TemplateEdit.Editing(by, clock.instant());
    template.running = true;
    return new TemplateEdit.Opened(template.editing, false);
  }

  @Override
  public synchronized void save(String project, String by, String note, TemplateEdit.Editing mark)
      throws Exception {
    asked("save", project, by, note);
    var template = edited(project, mark);
    template.version = "v" + (Integer.parseInt(template.version.substring(1)) + 1);
    template.saved = new TemplateEdit.Saved(by, clock.instant(), note);
    template.editing = null;
    template.running = false;
  }

  @Override
  public synchronized void discard(String project, TemplateEdit.Editing mark) throws Exception {
    asked("discard", project);
    var template = edited(project, mark);
    template.editing = null;
    template.running = false;
  }

  @Override
  public synchronized void takeOver(
      String project, String by, Instant since, TemplateEdit.Editing mark) throws Exception {
    asked("takeOver", project, by, since);
    var handed = new TemplateEdit.Editing(by, since);
    if (handed.equals(of(project).editing)) {
      return;
    }
    var template = edited(project, mark);
    template.editing = handed;
    template.running = false;
  }

  @Override
  public synchronized void resume(String project, TemplateEdit.Editing mark) throws Exception {
    asked("resume", project);
    edited(project, mark).running = true;
  }

  @Override
  public synchronized boolean rest(String project, TemplateEdit.Editing mark, boolean whileAlone)
      throws Exception {
    asked("rest", project);
    var template = edited(project, mark);
    if (whileAlone && attended(project)) {
      return false;
    }
    var ran = template.running;
    template.running = false;
    return ran;
  }

  @Override
  public synchronized boolean attended(String project) throws Exception {
    looked.add(project);
    if (unseen != null) {
      throw unseen;
    }
    of(project);
    var there = attended.contains(project);
    onLook.run();
    return there;
  }

  @Override
  public synchronized TemplateEdit.Held held(String project, TemplateEdit.Editing mark)
      throws Exception {
    if (unseen != null) {
      throw unseen;
    }
    var template = of(project);
    if (template.gone) {
      return TemplateEdit.Held.GONE;
    }
    if (template.editing == null) {
      return TemplateEdit.Held.NONE;
    }
    return template.editing.equals(mark) ? TemplateEdit.Held.OPEN : TemplateEdit.Held.ANOTHER;
  }

  @Override
  public Optional<Actor> acting(String handle) {
    return acting.apply(handle);
  }

  private void asked(String verb, String project, Object... with) throws Exception {
    calls.add(new Call(verb, project, Actor.reader().handle(), List.of(with)));
    onVerb.run();
    if (failure != null) {
      throw failure;
    }
  }

  private Held of(String project) {
    var template = held.get(project);
    if (template == null) {
      throw new IllegalArgumentException("Project '" + project + "' has no template here.");
    }
    return template;
  }

  /** {@code project}'s template when the edit open on it is the one marked {@code mark}. */
  private Held edited(String project, TemplateEdit.Editing mark) {
    marks.add(mark);
    var template = of(project);
    if (template.editing == null) {
      throw Remedied.state(project + "'s template has no edit open.", Remedy.NONE);
    }
    if (!template.editing.equals(mark)) {
      throw new TemplateEdit.NotThatEdit(project);
    }
    return template;
  }
}
