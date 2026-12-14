/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.BoxIdentity;
import ai.singlr.sail.engine.ContainerAgentProcess;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.Sqlite;
import java.nio.file.Path;
import java.util.function.Function;

/** The control-plane database and operations wiring shared by host commands and the server. */
public final class OperationsFactory {
  private OperationsFactory() {}

  /** The operations over this box's control-plane database. */
  public static HostOperations open() {
    return open(SailPaths.controlPlaneDb());
  }

  public static HostOperations open(Path path) {
    return open(path, db -> create(db, new ShellExecutor(false), SessionYield.NONE));
  }

  public static HostOperations open(ShellExec shell, SessionYield sessionYield) {
    return open(SailPaths.controlPlaneDb(), db -> create(db, shell, sessionYield));
  }

  static HostOperations open(Path path, Function<Sqlite, SailOperations> create) {
    var database = Sqlite.open(path);
    try {
      return create.apply(database).closeWith(database::close);
    } catch (RuntimeException e) {
      database.close();
      throw e;
    }
  }

  public static SailOperations create(Sqlite db, ShellExec shell, SessionYield sessionYield) {
    var projectStore = new ProjectStore(db);
    return new SailOperations(
            shell,
            ProjectReader.ofCatalog(projectStore),
            projectStore,
            new FdeStore(db),
            sessionYield,
            new ContainerAgentProcess(shell),
            Workspaces.onThisBox(shell),
            BoxIdentity::handle)
        .useControlPlane(db, SailPaths.projectsDir());
  }
}
