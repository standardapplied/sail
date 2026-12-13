/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.identity.Actor;
import java.time.Instant;
import java.util.Optional;

/**
 * The box's side of a channel's template verbs (V5a2): each changes Incus, so each runs off the
 * request that asked it, never inside one (rule 19). The one seam between {@link TemplateJobs},
 * which settles what a verb ended in, and Incus ({@link BoxTemplates}), which a unit test never
 * reaches. Each throws, in words for a person where it has them, when the box did not do it.
 */
public interface TemplateBox {

  /** A box that builds and edits no template: every verb says so. */
  TemplateBox NONE = new NoBox();

  /**
   * Builds {@code project}'s template as the bound actor, with their own git tokens: answers once
   * the build holds the template's lock and its record says it runs, or once it ended having built
   * nothing; throws when it could not begin.
   */
  void build(String project) throws Exception;

  /** Records that a build {@code by} asked at {@code at} ended at once with {@code failure}. */
  void neverBegan(String project, String by, Instant at, Exception failure);

  /** Opens an edit of {@code project}'s template for {@code by}, or answers the one open. */
  TemplateEdit.Opened open(String project, String by) throws Exception;

  /**
   * Saves the edit of {@code project}'s template marked {@code mark} as its next version, saved by
   * {@code by} with a note. Every verb that names a mark acts on that edit alone: one closed on the
   * box, another opened there since, is refused ({@link TemplateEdit.NotThatEdit}) and untouched.
   */
  void save(String project, String by, String note, TemplateEdit.Editing mark) throws Exception;

  /** Discards the edit of {@code project}'s template marked {@code mark}. */
  void discard(String project, TemplateEdit.Editing mark) throws Exception;

  /**
   * Stops {@code project}'s template, edited under {@code mark}, and marks its edit {@code by}'s
   * since {@code since}; nothing when it is marked so already.
   */
  void takeOver(String project, String by, Instant since, TemplateEdit.Editing mark)
      throws Exception;

  /** Starts {@code project}'s template, edited under {@code mark}, when it stopped. */
  void resume(String project, TemplateEdit.Editing mark) throws Exception;

  /**
   * Stops {@code project}'s template, edited under {@code mark}, its edit left open: whether it
   * stopped it. {@code whileAlone}: only while nobody is at a terminal in it ({@link #attended}),
   * decided under the template's lock with the stop, so a shell the command line opens there
   * meanwhile is not stopped under it.
   */
  boolean rest(String project, TemplateEdit.Editing mark, boolean whileAlone) throws Exception;

  /**
   * Whether someone is at a terminal in {@code project}'s template now (rule 18): a client attached
   * to a session the terminal host runs there, or a shell the command line holds open in it. A
   * session whose window was closed, no client attached, is nobody.
   */
  boolean attended(String project) throws Exception;

  /** How {@code project}'s template stands to the edit marked {@code mark}. */
  TemplateEdit.Held held(String project, TemplateEdit.Editing mark) throws Exception;

  /**
   * Whom person {@code handle} acts as on this box now, their role and scope as its doors resolve
   * them; empty for one who may not act here at all.
   */
  Optional<Actor> acting(String handle);

  /** The box of a server with no container engine. */
  final class NoBox implements TemplateBox {

    private NoBox() {}

    private static ApiException none() {
      return new ApiException(
          ErrorCode.CONTAINER_ERROR,
          "This server has no container engine, so it builds no templates.");
    }

    @Override
    public void build(String project) {
      throw none();
    }

    @Override
    public void neverBegan(String project, String by, Instant at, Exception failure) {}

    @Override
    public TemplateEdit.Opened open(String project, String by) {
      throw none();
    }

    @Override
    public void save(String project, String by, String note, TemplateEdit.Editing mark) {
      throw none();
    }

    @Override
    public void discard(String project, TemplateEdit.Editing mark) {
      throw none();
    }

    @Override
    public void takeOver(String project, String by, Instant since, TemplateEdit.Editing mark) {
      throw none();
    }

    @Override
    public void resume(String project, TemplateEdit.Editing mark) {
      throw none();
    }

    @Override
    public boolean rest(String project, TemplateEdit.Editing mark, boolean whileAlone) {
      throw none();
    }

    @Override
    public boolean attended(String project) {
      throw none();
    }

    @Override
    public TemplateEdit.Held held(String project, TemplateEdit.Editing mark) {
      throw none();
    }

    @Override
    public Optional<Actor> acting(String handle) {
      return Optional.empty();
    }
  }
}
