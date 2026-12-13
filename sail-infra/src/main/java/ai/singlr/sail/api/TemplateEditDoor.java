/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TemplateEdits;

/**
 * One editor at a time (V5 rule 17) on the project-keyed template routes ({@code POST
 * /v1/projects/{p}/template:edit}, {@code :save}, {@code :discard}): while the server holds an edit
 * of the project's template for someone else, opened in the channel whose Environment the project
 * is or adopted there from the box, no other admin enters, saves or discards it by these routes.
 * They take it over in the channel, where the take-over stops the template and is told. With no
 * edit held, or the caller's own, the routes do what they did.
 */
final class TemplateEditDoor {

  static final String SOMEONE_ELSE =
      "Someone else is editing this template from its channel: take the edit over in the channel's"
          + " Environment.";

  private TemplateEditDoor() {}

  /**
   * Refuses the bound actor the edit of {@code project}'s template when the server holds it as
   * someone else's, or as the edit of someone the roster does not hold, whose edit only the box's
   * own command line enters.
   */
  static void requireOwn(Sqlite db, String project) {
    if (new TemplateEdits(db).heldFromAnother(project, Actor.current().handle())) {
      throw new ApiException(ErrorCode.CONFLICT, SOMEONE_ELSE);
    }
  }
}
