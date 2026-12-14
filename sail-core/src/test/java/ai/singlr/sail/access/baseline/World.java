/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.access.baseline;

import ai.singlr.sail.access.AccessRefused;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.FileStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.ByteArrayInputStream;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Supplier;

/**
 * The box every core corpus asks: a database holding projects {@code acme}, {@code beta} and {@code
 * delta} (created by ada), with a shared file in {@code acme} and {@code beta} and the roster's
 * people. What the corpus then asks is rehearsed ({@link #rehearse}) and leaves the box as it was.
 */
public final class World implements AutoCloseable {

  public static final String VIEWER_FDE = "vic";
  public static final String SCOPED_FDE = "sam";

  public final Sqlite db = Sqlite.openMemory();
  public final FileStore files = new FileStore(db);
  public final ProjectStore projects = new ProjectStore(db);
  private final Map<String, String> minted = new LinkedHashMap<>();

  public World() {
    new SchemaManager(db).migrate();
    Acting.system(this::roster);
    Acting.as(Cast.ADMIN, this::projects);
    Acting.as(Cast.OWNER, () -> projects.upsert(TestDefinitions.named("delta")));
    Acting.system(this::files);
  }

  private void roster() {
    var fdes = new FdeStore(db);
    fdes.add(Cast.OWNER, "Ada", "ada@x", "member");
    fdes.add(Cast.OTHER, "Bob", "bob@x", "member");
    fdes.add(Cast.ADMIN, "Root", "root@x", "admin");
    fdes.add(VIEWER_FDE, "Vic", "vic@x", "viewer");
    fdes.add(SCOPED_FDE, "Sam", "sam@x", "member");
    fdes.restrict(SCOPED_FDE);
    fdes.grant(SCOPED_FDE, "beta");
  }

  private void projects() {
    projects.upsert(TestDefinitions.named("acme"));
    projects.upsert(TestDefinitions.named("beta"));
  }

  private void files() {
    for (var project : java.util.List.of("acme", "beta")) {
      files.put(
          project,
          "notes.md",
          new ByteArrayInputStream(("notes of " + project).getBytes(StandardCharsets.UTF_8)),
          0644);
    }
  }

  public Map<String, String> minted() {
    return Map.copyOf(minted);
  }

  /** Runs {@code ask} as {@code actor} inside a rolled-back transaction so the box is unchanged. */
  public String rehearse(Actor actor, Supplier<String> ask) {
    var refused = new AtomicReference<AccessRefused>();
    var answer =
        db.rehearse(
            () -> {
              try {
                return Actor.call(actor, ask::get);
              } catch (AccessRefused denied) {
                refused.set(denied);
                return null;
              }
            });
    if (refused.get() != null) {
      throw refused.get();
    }
    return answer;
  }

  @Override
  public void close() {
    db.close();
  }
}
