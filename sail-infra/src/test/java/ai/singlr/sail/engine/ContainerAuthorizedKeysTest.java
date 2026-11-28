/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.ssh.SshPublicKey;
import ai.singlr.sail.ssh.TestSshKeys;
import java.util.List;
import org.junit.jupiter.api.Test;

class ContainerAuthorizedKeysTest {

  private static final SshPublicKey LAPTOP =
      SshPublicKey.parse(TestSshKeys.ed25519("laptop", "ada@laptop"));

  private static final String BOX =
      """
      [{"name": "acme", "status": "Running", "type": "container"},
       {"name": "acme-w", "status": "Running", "type": "container",
        "config": {"user.sail.project": "acme", "user.sail.workspace": "w",
                   "user.sail.ready": "1", "user.sail.owner": "uday",
                   "user.sail.owner_id": "fde_uday"}},
       {"name": "acme-b", "status": "Stopped", "type": "container",
        "config": {"user.sail.project": "acme", "user.sail.workspace": "b",
                   "user.sail.ready": "1", "user.sail.owner": "ana",
                   "user.sail.owner_id": "fde_ana"}},
       {"name": "acme-half", "status": "Running", "type": "container",
        "config": {"user.sail.project": "acme", "user.sail.workspace": "half",
                   "user.sail.owner": "uday", "user.sail.owner_id": "fde_uday"}},
       {"name": "acme--tmpl", "status": "Stopped", "type": "container",
        "config": {"user.sail.template.of": "acme"}},
       {"name": "bravo-w", "status": "Running", "type": "container",
        "config": {"user.sail.project": "bravo", "user.sail.workspace": "w",
                   "user.sail.ready": "1", "user.sail.owner": "uday",
                   "user.sail.owner_id": "fde_uday"}},
       {"name": "bravo-a", "status": "Running", "type": "container",
        "config": {"user.sail.project": "bravo", "user.sail.workspace": "a",
                   "user.sail.ready": "1", "user.sail.owner": "ana",
                   "user.sail.owner_id": "fde_ana"}}]
      """;

  private static ScriptedShellExecutor box() {
    return new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
        .onOk("incus list --format json", BOX);
  }

  /** The instances whose sail-api-sock device was asked of, in order: those an addition reached. */
  private static List<String> reached(ScriptedShellExecutor shell) {
    return shell.arguments().stream()
        .filter(
            argv ->
                argv.size() > 4
                    && argv.subList(0, 4).equals(List.of("incus", "config", "device", "get")))
        .map(argv -> argv.get(4))
        .distinct()
        .toList();
  }

  /**
   * Scenario 9: the box's workstation key reaches the project's container and its person's whole
   * workspaces, of any project, never another person's workspace, a half-made one or a template.
   */
  @Test
  void theWorkstationKeyReachesTheContainerAndTheBoxPersonsWorkspacesAlone() throws Exception {
    var shell = box();

    new ContainerAuthorizedKeys(shell).add(LAPTOP, List.of("acme"), "uday");

    assertEquals(List.of("acme", "acme-w", "bravo-w"), reached(shell));
  }

  /**
   * A key a person registers reaches each whole workspace of theirs, of any project, and no more.
   */
  @Test
  void aPersonsKeyReachesTheirWholeWorkspacesAloneAndNoContainer() throws Exception {
    var shell = box();

    new ContainerAuthorizedKeys(shell).addToWorkspacesOf(LAPTOP, "fde_ana");

    assertEquals(List.of("acme-b", "bravo-a"), reached(shell));
  }

  /**
   * Both of an edit's reads, {@code /etc/passwd} and the account's file, are run once more when
   * Incus's SFTP server closed before their handshake, and the edit goes on as if it had not.
   */
  @Test
  void eachReadWhoseSftpServerClosedBeforeItsHandshakeIsRunOnceMore() throws Exception {
    var closed =
        "Error: error receiving version packet from server: server unexpectedly closed connection:"
            + " unexpected EOF\n";
    var shell =
        box()
            .onceOnFail("pull acme/etc/passwd", closed)
            .onOk("file pull acme/etc/passwd", "dev:x:1000:1000::/home/dev:/bin/bash\n")
            .onceOnFail("pull acme/home/dev/.ssh/authorized_keys", closed)
            .onOk("file pull acme/home/dev/.ssh/authorized_keys", LAPTOP.line() + "\n");

    assertEquals(List.of("acme"), new ContainerAuthorizedKeys(shell).remove(LAPTOP));

    var pulls =
        shell.arguments().stream()
            .filter(argv -> argv.subList(0, 3).equals(List.of("incus", "file", "pull")))
            .filter(argv -> argv.get(3).startsWith("acme/"))
            .toList();
    var passwd = List.of("incus", "file", "pull", "acme/etc/passwd", "-");
    var keys = List.of("incus", "file", "pull", "acme/home/dev/.ssh/authorized_keys", "-");
    assertEquals(List.of(passwd, passwd, keys, keys), pulls);
    assertEquals(List.of(""), shell.pushed(), "the key is gone from the file");
  }
}
