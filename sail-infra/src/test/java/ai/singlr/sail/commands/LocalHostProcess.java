/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.pty.Account;
import ai.singlr.sail.pty.Locales;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;

/**
 * {@code sail _pty-host --local}'s process, for this account at home in {@code args[0]}: the same
 * process shell ({@link PtyHostCommand#serveThisMachine}, {@link PtyHostCommand#untilTerminated}),
 * in a home of the test's own, since the account database's is the account's real one. Its binary
 * is the launcher {@code args[1]} names, which runs this class, and a binary it becomes is run with
 * no argument, as a launcher is; it stops by itself after {@code args[2]} milliseconds with nothing
 * to serve.
 */
final class LocalHostProcess {

  private LocalHostProcess() {}

  public static void main(String[] args) throws Exception {
    var account = Account.current();
    var access =
        new LocalPtyAccess(
            new Account(account.name(), Path.of(args[0]), account.shell()),
            System.getenv(),
            Locales::installed,
            LocalPtyAccess::peer);
    var run =
        new LocalPtyHost.Run(
            PtyHostCommand::shimCommand,
            Path.of(args[1]),
            binary -> List.of(binary.toString()),
            Duration.ofMillis(Long.parseLong(args[2])),
            LocalPtyHost.Run.handedHere());
    try {
      System.exit(PtyHostCommand.untilTerminated(PtyHostCommand.serveThisMachine(access, run)));
    } catch (IOException refused) {
      System.err.println(refused.getMessage());
      System.exit(1);
    }
  }
}
