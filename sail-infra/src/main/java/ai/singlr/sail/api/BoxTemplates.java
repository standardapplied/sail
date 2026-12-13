/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.WorkspaceTemplate;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.pty.PtyMessage;
import java.time.Instant;
import java.util.Collection;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Function;
import java.util.function.Supplier;

/**
 * This box's template verbs ({@link TemplateBox}): a build through the one door that builds ({@link
 * Operations#buildTemplate}, the bound actor's own tokens), an edit through the engine ({@link
 * TemplateEdit}), each under the template's own lock, which the command line's verbs hold too, and
 * each verb of an open edit on the edit its mark names and no other ({@link TemplateEdit#only}).
 */
final class BoxTemplates implements TemplateBox {

  /**
   * What this box reads beside its engine: {@code tokensOf} the git tokens a person, by handle,
   * stores, which a save searches the template for; {@code instances} what runs on this box; {@code
   * sessions} the terminal host's sessions; {@code acting} whom a person, by handle, acts as here.
   */
  record Reads(
      Function<String, Collection<String>> tokensOf,
      BoxInstances instances,
      SessionYield sessions,
      Function<String, Optional<Actor>> acting) {
    Reads {
      Objects.requireNonNull(tokensOf, "tokensOf");
      Objects.requireNonNull(instances, "instances");
      Objects.requireNonNull(sessions, "sessions");
      Objects.requireNonNull(acting, "acting");
    }
  }

  private final Operations operations;
  private final Supplier<TemplateEdit> edits;
  private final Supplier<TemplateBuild> builds;
  private final Reads reads;

  BoxTemplates(
      Operations operations,
      Supplier<TemplateEdit> edits,
      Supplier<TemplateBuild> builds,
      Reads reads) {
    this.operations = Objects.requireNonNull(operations, "operations");
    this.edits = Objects.requireNonNull(edits, "edits");
    this.builds = Objects.requireNonNull(builds, "builds");
    this.reads = Objects.requireNonNull(reads, "reads");
  }

  @Override
  public void build(String project) {
    if (operations.buildTemplate(project) instanceof Result.Failure<?> refused) {
      throw new ApiException(refused.errorCode(), refused.errorMessage(), refused.remedy());
    }
  }

  @Override
  public void neverBegan(String project, String by, Instant at, Exception failure) {
    builds.get().neverBegan(project, by, at, failure);
  }

  @Override
  public TemplateEdit.Opened open(String project, String by) throws Exception {
    return edits.get().open(project, by);
  }

  @Override
  public void save(String project, String by, String note, TemplateEdit.Editing mark)
      throws Exception {
    edits.get().only(mark).save(project, by, note, reads.tokensOf());
  }

  @Override
  public void discard(String project, TemplateEdit.Editing mark) throws Exception {
    edits.get().only(mark).discard(project);
  }

  @Override
  public void takeOver(String project, String by, Instant since, TemplateEdit.Editing mark)
      throws Exception {
    edits.get().only(mark).takeOver(project, by, since);
  }

  @Override
  public void resume(String project, TemplateEdit.Editing mark) throws Exception {
    edits.get().only(mark).resume(project);
  }

  @Override
  public boolean rest(String project, TemplateEdit.Editing mark, boolean whileAlone)
      throws Exception {
    return edits.get().only(mark).rest(project, () -> !whileAlone || alone(project));
  }

  @Override
  public TemplateEdit.Held held(String project, TemplateEdit.Editing mark) throws Exception {
    return edits.get().only(mark).held(project);
  }

  /**
   * Someone is at a terminal while a client is attached to one of the host's sessions in the
   * template, or while more runs in it than those sessions: each of them is one running Incus
   * operation, attached or not, and so is a shell the command line holds open ({@code sail project
   * template edit}), which ends with its terminal.
   */
  @Override
  public boolean attended(String project) throws Exception {
    var host = reads.sessions().attendance(project, PtyMessage.TEMPLATE_PLACE);
    return host.attached() > 0
        || reads.instances().operations().getOrDefault(WorkspaceTemplate.nameOf(project), 0)
            > host.live();
  }

  /**
   * Whether nobody is at a terminal in {@code project}'s template: a box that cannot say is taken
   * for one where someone is, so nothing is stopped on a read that failed.
   */
  private boolean alone(String project) {
    try {
      return !attended(project);
    } catch (Exception unread) {
      ComputerStarts.reasonOf(unread);
      return false;
    }
  }

  @Override
  public Optional<Actor> acting(String handle) {
    return reads.acting().apply(handle);
  }
}
