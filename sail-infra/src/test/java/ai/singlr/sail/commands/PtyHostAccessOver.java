/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */
package ai.singlr.sail.commands;

import ai.singlr.sail.api.HostOperations;
import ai.singlr.sail.api.HostPty;
import ai.singlr.sail.pty.PtyAdmission;
import java.lang.reflect.Proxy;

/**
 * The terminal host's own admission ({@link PtyHostAccess}) over a given {@link HostPty}, for a
 * test outside this package that asks the host's decisions as production asks them: every question
 * goes through the same lines, each over operations that hold only {@code pty}.
 */
public final class PtyHostAccessOver {

  private PtyHostAccessOver() {}

  /** {@link PtyHostAccess} answering through {@code pty}. */
  public static PtyAdmission over(HostPty pty) {
    var operations =
        (HostOperations)
            Proxy.newProxyInstance(
                HostOperations.class.getClassLoader(),
                new Class<?>[] {HostOperations.class},
                (proxy, method, args) ->
                    switch (method.getName()) {
                      case "pty" -> pty;
                      case "close" -> null;
                      default -> throw new UnsupportedOperationException(method.getName());
                    });
    return new PtyHostAccess(() -> operations);
  }
}
