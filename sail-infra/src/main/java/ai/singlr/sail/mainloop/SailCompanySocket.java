/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.config.YamlUtil;
import java.io.BufferedReader;
import java.io.BufferedWriter;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStreamWriter;
import java.net.StandardProtocolFamily;
import java.net.UnixDomainSocketAddress;
import java.nio.channels.Channels;
import java.nio.channels.ServerSocketChannel;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermission;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Host-side scoped Unix domain socket exposing {@link SailCompanyActions} via newline-delimited
 * JSON. Bound on the Sail host to a single thread/person/policy scope so zero auth tokens or
 * secrets ever enter the sandbox container.
 */
public final class SailCompanySocket implements AutoCloseable {

  /**
   * Compact (~150 tokens) FreeHand skill injected into every agent sandbox across both runtimes.
   */
  public static final String SKILL_MD =
      """
      # Sail Company CLI (`sail-company`)
      Scoped to your acting owner's Sail permissions over `$SAIL_COMPANY_SOCKET` (no tokens needed):
      - `sail-company channels` — list channels you can access
      - `sail-company threads list [--channel <id>]` — list threads in a channel
      - `sail-company threads read --thread <id> [--limit <n>]` — read thread messages
      - `sail-company threads spawn [--channel <id>] --title <t> --prompt <p>` — spawn child thread (max depth 2)
      - `sail-company threads post --thread <id> --text <t>` — post message (cross-thread posts gate via Inbox approval)
      - `sail-company tasks list [--mine] [--stage <s>]` — list visible tasks
      - `sail-company tasks upsert --thread <id> [--stage <s>]` — create/update a task
      - `sail-company inbox list [--state active|done]` — list owner's Inbox items
      - `sail-company ask --question <q>` — ask owner in Sail Inbox
      Outputs compact JSON (`{"ok":true,"data":...}` or `{"ok":false,"status":"approval_required",...}`).
      """;

  private static final String CLI_SCRIPT =
      """
      #!/usr/bin/env python3
      import argparse, json, os, socket, sys

      def call(action, args):
          sock_path = os.environ.get("SAIL_COMPANY_SOCKET")
          if not sock_path:
              print(json.dumps({"ok": False, "error": "SAIL_COMPANY_SOCKET not set"}))
              sys.exit(2)
          req = json.dumps({"action": action, "args": args}) + "\\n"
          with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
              s.connect(sock_path)
              s.sendall(req.encode("utf-8"))
              data = b""
              while not data.endswith(b"\\n"):
                  chunk = s.recv(65536)
                  if not chunk:
                      break
                  data += chunk
          text = data.decode("utf-8").strip()
          print(text)
          resp = json.loads(text) if text else {"ok": False}
          if not resp.get("ok") and resp.get("status") != "approval_required":
              sys.exit(1)

      def main():
          p = argparse.ArgumentParser(prog="sail-company")
          sub = p.add_subparsers(dest="cmd", required=True)
          sub.add_parser("channels")
          th = sub.add_parser("threads")
          ts = th.add_subparsers(dest="sub", required=True)
          tl = ts.add_parser("list"); tl.add_argument("--channel")
          tr = ts.add_parser("read"); tr.add_argument("--thread", required=True); tr.add_argument("--limit", type=int, default=25)
          tsp = ts.add_parser("spawn"); tsp.add_argument("--channel"); tsp.add_argument("--title", required=True); tsp.add_argument("--prompt", required=True)
          tp = ts.add_parser("post"); tp.add_argument("--thread", required=True); tp.add_argument("--text", required=True)
          tk = sub.add_parser("tasks")
          tks = tk.add_subparsers(dest="sub", required=True)
          tkl = tks.add_parser("list"); tkl.add_argument("--mine", action="store_true"); tkl.add_argument("--stage")
          tku = tks.add_parser("upsert"); tku.add_argument("--thread", required=True); tku.add_argument("--stage")
          ib = sub.add_parser("inbox")
          ibs = ib.add_subparsers(dest="sub", required=True)
          ibl = ibs.add_parser("list"); ibl.add_argument("--state", default="active")
          ak = sub.add_parser("ask"); ak.add_argument("--question", required=True)
          a = p.parse_args()
          if a.cmd == "channels":
              call("list_channels", {})
          elif a.cmd == "threads" and a.sub == "list":
              call("list_threads", {"channel_id": a.channel} if a.channel else {})
          elif a.cmd == "threads" and a.sub == "read":
              call("read_thread", {"thread_id": a.thread, "limit": a.limit})
          elif a.cmd == "threads" and a.sub == "spawn":
              d = {"title": a.title, "prompt": a.prompt}
              if a.channel: d["channel_id"] = a.channel
              call("spawn_thread", d)
          elif a.cmd == "threads" and a.sub == "post":
              call("post_message", {"thread_id": a.thread, "text": a.text})
          elif a.cmd == "tasks" and a.sub == "list":
              d = {"mine": a.mine}
              if a.stage: d["stage"] = a.stage
              call("list_tasks", d)
          elif a.cmd == "tasks" and a.sub == "upsert":
              d = {"thread_id": a.thread}
              if a.stage: d["stage"] = a.stage
              call("upsert_task", d)
          elif a.cmd == "inbox" and a.sub == "list":
              call("list_inbox", {"state": a.state})
          elif a.cmd == "ask":
              call("ask_human", {"question": a.question})

      if __name__ == "__main__":
          main()
      """;

  private static final int MAX_LINE_CHARS = 256 * 1024;

  private final Path socketPath;
  private final SailCompanyActions actions;
  private final ServerSocketChannel server;
  private final AtomicBoolean closed = new AtomicBoolean(false);
  private final Thread acceptThread;

  private SailCompanySocket(
      Path socketPath, SailCompanyActions actions, ServerSocketChannel server) {
    this.socketPath = socketPath;
    this.actions = actions;
    this.server = server;
    this.acceptThread = Thread.ofVirtual().name("sail-co-sock").start(this::acceptLoop);
  }

  public static SailCompanySocket start(Path socketPath, SailCompanyActions actions)
      throws IOException {
    Objects.requireNonNull(socketPath, "socketPath");
    Objects.requireNonNull(actions, "actions");
    Files.createDirectories(socketPath.getParent());
    Files.deleteIfExists(socketPath);
    var server = ServerSocketChannel.open(StandardProtocolFamily.UNIX);
    server.bind(UnixDomainSocketAddress.of(socketPath));
    return new SailCompanySocket(socketPath, actions, server);
  }

  /** Installs the tiny {@code sail-company} CLI helper and {@code SKILL.md} into a sandbox dir. */
  public static Path installCli(Path binDir, Path workspaceDir) throws IOException {
    Files.createDirectories(binDir);
    Files.createDirectories(workspaceDir);
    var cliPath = binDir.resolve("sail-company");
    Files.writeString(cliPath, CLI_SCRIPT, StandardCharsets.UTF_8);
    Files.setPosixFilePermissions(
        cliPath,
        Set.of(
            PosixFilePermission.OWNER_READ,
            PosixFilePermission.OWNER_WRITE,
            PosixFilePermission.OWNER_EXECUTE,
            PosixFilePermission.GROUP_READ,
            PosixFilePermission.GROUP_EXECUTE,
            PosixFilePermission.OTHERS_READ,
            PosixFilePermission.OTHERS_EXECUTE));
    Files.writeString(workspaceDir.resolve("SKILL.md"), SKILL_MD, StandardCharsets.UTF_8);
    return cliPath;
  }

  public Path socketPath() {
    return socketPath;
  }

  private void acceptLoop() {
    while (!closed.get()) {
      try {
        var client = server.accept();
        Thread.ofVirtual().name("sail-co-conn").start(() -> handleClient(client));
      } catch (IOException e) {
        if (!closed.get()) {
          break;
        }
      }
    }
  }

  @SuppressWarnings("unchecked")
  private void handleClient(SocketChannel client) {
    try (client;
        var reader =
            new BufferedReader(
                new InputStreamReader(Channels.newInputStream(client), StandardCharsets.UTF_8));
        var writer =
            new BufferedWriter(
                new OutputStreamWriter(Channels.newOutputStream(client), StandardCharsets.UTF_8))) {
      var line = reader.readLine();
      if (line == null || line.isBlank()) {
        return;
      }
      var req = YamlUtil.parseJsonLine(line, MAX_LINE_CHARS);
      var action = req.get("action") == null ? "" : String.valueOf(req.get("action"));
      var argsObj = req.get("args");
      var args =
          argsObj instanceof Map<?, ?> map ? (Map<String, Object>) map : Map.<String, Object>of();
      var resp = actions.execute(action, args);
      writer.write(YamlUtil.dumpJson(resp));
      writer.newLine();
      writer.flush();
    } catch (Exception ignored) {
      // Connection closed or malformed line; host remains healthy.
    }
  }

  @Override
  public void close() throws IOException {
    if (closed.compareAndSet(false, true)) {
      server.close();
      acceptThread.interrupt();
      Files.deleteIfExists(socketPath);
    }
  }
}
