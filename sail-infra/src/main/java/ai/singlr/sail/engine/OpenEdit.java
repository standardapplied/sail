/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.stream.Collectors;
import java.util.stream.Stream;

/**
 * The edit open on a template, as its instance carries it, and which one a lane of {@link
 * TemplateEdit} acts on: {@code asked} is the mark of the one edit its verbs are for, empty for a
 * lane that acts on whichever is open.
 *
 * <p>An edit is open while the instance carries the edit mark, and while a save of it was cut
 * between its key write and its snapshot ({@link #cut}). Beside the mark the instance carries
 * everyone who entered the edit since it opened ({@value #EDITORS_KEY}): its opener, anyone the
 * command line put back in it, and each editor it was handed to. A save searches the template for
 * the tokens of every one of them ({@link #searched}), since the mark alone names only the last.
 * The list is cleared with the mark when an edit is discarded, and by a save once its version is
 * snapshotted, never before: a save cut between its key write and its snapshot is still the edit of
 * everyone who typed in it, whoever saves it again or takes it over. A version's snapshot may carry
 * the list of the edit it saved, which nothing reads there.
 */
record OpenEdit(Optional<TemplateEdit.Editing> asked) {

  /** The handles, in the order they entered, comma-separated: no handle holds a comma. */
  static final String EDITORS_KEY = "user.sail.template.editing.editors";

  /** Whichever edit is open. */
  static final OpenEdit ANY = new OpenEdit(Optional.empty());

  private static final String BETWEEN = ",";

  OpenEdit {
    Objects.requireNonNull(asked, "asked");
  }

  /** The edit marked {@code mark}, and no other. */
  static OpenEdit marked(TemplateEdit.Editing mark) {
    return new OpenEdit(Optional.of(Objects.requireNonNull(mark, "mark")));
  }

  /**
   * Everyone who entered the edit open on {@code instance}, in the order they did: who its mark
   * names alone for one marked before the list was kept, and nobody for a template with no edit.
   */
  static List<String> editors(BoxInstances.Instance instance) {
    var listed =
        instance.key(EDITORS_KEY).stream()
            .flatMap(handles -> Stream.of(handles.split(BETWEEN)))
            .filter(handle -> !handle.isBlank())
            .toList();
    return listed.isEmpty()
        ? TemplateEdit.editingOf(instance).map(TemplateEdit.Editing::by).stream().toList()
        : listed;
  }

  /**
   * The assignment of {@value #EDITORS_KEY} once {@code by} entered the edit open on {@code
   * instance}.
   */
  static String editorsWith(BoxInstances.Instance instance, String by) {
    return EDITORS_KEY
        + "="
        + Stream.concat(editors(instance).stream(), Stream.of(by))
            .distinct()
            .collect(Collectors.joining(BETWEEN));
  }

  /**
   * Whose tokens a save by {@code by} of the edit open on {@code instance} searches the template
   * for, each once: the saver's, those of whom the mark names (of whoever saved it, for a save that
   * was cut), and those of everyone who entered the edit.
   */
  static List<String> searched(BoxInstances.Instance instance, String by) {
    var marked =
        TemplateEdit.editingOf(instance)
            .map(TemplateEdit.Editing::by)
            .or(() -> TemplateEdit.savedOf(instance).map(TemplateEdit.Saved::by));
    return Stream.of(Stream.of(by), marked.stream(), editors(instance).stream())
        .flatMap(handles -> handles)
        .distinct()
        .toList();
  }

  /**
   * Whether a save of the template read as {@code inspected} was cut between its key write and its
   * snapshot: it carries a save's facts and no version is current. The key write clears the edit
   * mark, so a version's snapshot never carries one; this is how save and discard still know there
   * is an edit to finish.
   */
  static boolean cut(WorkspaceTemplate.Inspection inspected) {
    return inspected.current().isEmpty()
        && inspected.instance().flatMap(TemplateEdit::savedOf).isPresent();
  }

  /**
   * The instance of a template read as {@code inspected} when an edit of it is open to save or
   * discard: it carries the edit mark, or a save of it was cut.
   */
  private static Optional<BoxInstances.Instance> edited(WorkspaceTemplate.Inspection inspected) {
    return inspected
        .instance()
        .filter(instance -> TemplateEdit.editingOf(instance).isPresent() || cut(inspected));
  }

  /** How the template read as {@code inspected} stands to the edit asked of. */
  TemplateEdit.Held held(WorkspaceTemplate.Inspection inspected) {
    if (inspected.instance().isEmpty()) {
      return TemplateEdit.Held.GONE;
    }
    return edited(inspected)
        .map(instance -> isAsked(instance) ? TemplateEdit.Held.OPEN : TemplateEdit.Held.ANOTHER)
        .orElse(TemplateEdit.Held.NONE);
  }

  /**
   * The instance of {@code project}'s template, read as {@code inspected}, when an edit is open on
   * it and is the one asked of: refused in words while none is, and as {@link
   * TemplateEdit.NotThatEdit} when it is another.
   */
  BoxInstances.Instance require(String project, WorkspaceTemplate.Inspection inspected) {
    var instance =
        edited(inspected)
            .orElseThrow(
                () ->
                    Remedied.state(
                        project + "'s template has no edit open.",
                        Remedy.of(
                            "Open one first: ",
                            Remedy.sail("project template edit", project),
                            ".")));
    if (!isAsked(instance)) {
      throw new TemplateEdit.NotThatEdit(project);
    }
    return instance;
  }

  private boolean isAsked(BoxInstances.Instance edited) {
    return asked.filter(mark -> !mark.marks(edited)).isEmpty();
  }
}
