/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TemplateStore;
import ai.singlr.sail.store.TemplateViews;
import java.util.HashMap;
import java.util.Map;
import java.util.Objects;

/**
 * Tracks deduplicated progress announcements ({@code foundations.changed { kind: "template" }}) for
 * standalone named templates that have zero assigned channels (AQ1).
 */
final class StandaloneTemplateProgress {

  private final Sqlite db;
  private final TemplateStore templateStore;
  private final Map<String, String> shown = new HashMap<>();

  StandaloneTemplateProgress(Sqlite db, TemplateStore templateStore) {
    this.db = Objects.requireNonNull(db, "db");
    this.templateStore = Objects.requireNonNull(templateStore, "templateStore");
  }

  synchronized void clear(String project) {
    shown.remove(project);
  }

  synchronized void tell(String project, EnvironmentStore.Facts facts, boolean force) {
    var fp = TemplateViews.standaloneFingerprint(templateStore, db, project, facts);
    if (fp == null) {
      shown.remove(project);
      return;
    }
    var prev = shown.get(project);
    if (force || !fp.equals(prev)) {
      templateStore.announceProgress(project);
    }
    shown.put(project, fp);
  }
}
