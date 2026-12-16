/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TaskBoard;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import com.standardapplied.helios.core.model.CloseableIterator;
import com.standardapplied.helios.core.model.FinishReason;
import com.standardapplied.helios.core.model.Message;
import com.standardapplied.helios.core.model.Model;
import com.standardapplied.helios.core.model.ModelChunk;
import com.standardapplied.helios.core.model.Response;
import com.standardapplied.helios.core.model.Role;
import com.standardapplied.helios.core.model.ToolCall;
import com.standardapplied.helios.core.tool.Tool;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermission;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

/** Test fixture wiring real Sail SQLite stores, workspace sandbox, and scripted models. */
final class DualRuntimeSpikeWorld implements AutoCloseable {

  static final Instant NOW = Instant.parse("2026-12-16T06:00:00Z");

  private static final String FAKE_HARNESS_SCRIPT =
      """
      #!/usr/bin/env python3
      import json, os, subprocess, sys

      # Security invariant: zero Sail admin tokens or provider API keys in sandbox env
      for forbidden in ("ANTHROPIC_API_KEY", "OPENAI_API_KEY", "SAIL_ADMIN_TOKEN"):
          if forbidden in os.environ:
              print(f"SECURITY VIOLATION: {forbidden} leaked into harness!", file=sys.stderr)
              sys.exit(99)

      def run_cmd(cmd):
          p = subprocess.run(cmd, shell=True, capture_output=True, text=True)
          return p.returncode, p.stdout.strip(), p.stderr.strip()

      prompt = os.environ.get("SAIL_PROMPT", "")
      restricted_ch = os.environ.get("TEST_RESTRICTED_CHANNEL", "")
      other_thread = os.environ.get("TEST_OTHER_THREAD", "")

      if "MORNING_WAKE" in prompt:
          rc, ch_out, _ = run_cmd("sail-company channels")
          assert rc == 0, ch_out
          channels = json.loads(ch_out)["data"]["channels"]
          assert all(c["id"] != restricted_ch for c in channels), "Restricted channel leaked!"

          rc_denied, denied_out, _ = run_cmd(f"sail-company threads list --channel {restricted_ch}")
          assert rc_denied != 0, f"Expected denial for restricted channel: {denied_out}"

          rc, tasks_out, _ = run_cmd("sail-company tasks list")
          assert rc == 0, tasks_out
          tasks = json.loads(tasks_out)["data"]["tasks"]
          assert len(tasks) >= 1, "Expected open task"
          task_title = tasks[0]["title"]

          rc, th_out, _ = run_cmd("sail-company threads list")
          assert rc == 0, th_out

          rc, sp_out, _ = run_cmd(
              f"sail-company threads spawn --title 'Investigate: {task_title}' "
              f"--prompt 'CHILD_EXEC:{other_thread}'"
          )
          assert rc == 0, sp_out
          spawned = json.loads(sp_out)["data"]
          print(f"Delegated '{task_title}' to child thread {spawned['thread_id']} (depth={spawned['spawn_depth']}).")
      elif "CHILD_EXEC:" in prompt:
          target = prompt.split("CHILD_EXEC:", 1)[1].strip()
          rc, script_out, _ = run_cmd("./analyze.sh")
          assert rc == 0 and "ANALYZED_ROWS=42" in script_out, script_out
          rc, post_out, _ = run_cmd(
              f"sail-company threads post --thread {target} --text 'Cross-thread audit: {script_out}'"
          )
          resp = json.loads(post_out)
          assert resp.get("status") == "approval_required", post_out
          print(f"Paused waiting for Sail Inbox approval {resp['approval_request_id']} (ask_seq={resp['ask_seq']}).")
      elif "Human approved request" in prompt:
          target = other_thread
          rc, post_out, _ = run_cmd(
              f"sail-company threads post --thread {target} --text 'Cross-thread audit: ANALYZED_ROWS=42 (approved)'"
          )
          assert rc == 0, post_out
          resp = json.loads(post_out)
          assert resp.get("ok") is True, post_out
          print("Outbound audit posted after Inbox approval. Child task complete.")
      elif "CHILD_SETTLED:" in prompt:
          child_id = prompt.split("CHILD_SETTLED:", 1)[1].strip()
          rc, read_out, _ = run_cmd(f"sail-company threads read --thread {child_id}")
          assert rc == 0, read_out
          print(f"Chief of Staff synthesis: child thread {child_id} completed and cross-thread audit delivered.")
      else:
          print("Unknown prompt", file=sys.stderr)
          sys.exit(2)
      """;

  final Clock clock = Clock.fixed(NOW, ZoneOffset.UTC);
  final Path tempDir;
  final Path sailDbPath;
  final Sqlite db;
  final SailCompanyActions.Stores stores;
  final ChatStore chatStore;
  final TurnStore turnStore;
  final ColdTraceSessionStore traceStore;
  final String adaId;
  final String opsChannelId;
  final String restrictedChannelId;
  final String mainThreadId;
  final String otherThreadId;
  final Path workspaceDir;
  final Path harnessScriptPath;

  DualRuntimeSpikeWorld(Path tempDir) throws IOException {
    this.tempDir = tempDir;
    this.sailDbPath = tempDir.resolve("sail.db");
    this.db = Sqlite.open(sailDbPath);
    new SchemaManager(db).migrate();

    var streamLog = new StreamLog(db, (event, audience) -> {});
    var fdes = new FdeStore(db);
    var channels = new ChannelStore(db, streamLog);
    var threads = new ThreadStore(db, streamLog);
    var messages = new ThreadMessages(db, streamLog);
    var taskStore = new TaskStore(db, streamLog, clock);
    var taskBoard = new TaskBoard(db, streamLog);
    var inboxStore = new InboxStore(db, streamLog, clock);
    this.chatStore = new ChatStore(db);
    this.turnStore = new TurnStore(db, streamLog);
    var hierarchy = new ThreadHierarchy(db);
    hierarchy.ensureColumns();
    this.stores =
        new SailCompanyActions.Stores(
            channels,
            threads,
            messages,
            taskStore,
            taskBoard,
            inboxStore,
            turnStore.asks(),
            hierarchy,
            clock);
    this.traceStore = new ColdTraceSessionStore(tempDir.resolve("traces"), clock);

    this.adaId = fdes.add("ada", "Ada Lovelace", "ada@standardapplied.com", "admin").id();
    var bobId = fdes.add("bob", "Bob Exec", "bob@standardapplied.com", "member").id();

    this.opsChannelId = channels.createChannel(adaId, "ch-ops", "ops").value().id();
    this.restrictedChannelId = channels.createChannel(bobId, "ch-exec", "exec-board").value().id();
    threads.createThread(
        bobId,
        restrictedChannelId,
        "t-secret",
        "Board M&A Memo",
        "Confidential board discussion",
        ThreadStore.Visibility.CHANNEL,
        List.of());

    this.mainThreadId =
        threads
            .createThread(
                adaId,
                opsChannelId,
                "t-cos-main",
                "Chief of Staff — Executive Desk",
                "Proactive main thread initialized.",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();

    var taskThreadId =
        threads
            .createThread(
                adaId,
                opsChannelId,
                "t-open-task",
                "Q4 Usage Audit",
                "Please audit workspace metrics and notify stakeholders.",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();
    taskStore.put(adaId, taskThreadId, new TaskStore.Change(null, adaId, null, null, null, null));

    this.otherThreadId =
        threads
            .createThread(
                adaId,
                opsChannelId,
                "t-stakeholders",
                "Stakeholder Updates",
                "Weekly stakeholder broadcast thread.",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();

    this.workspaceDir = tempDir.resolve("workspace");
    Files.createDirectories(workspaceDir);
    Files.writeString(workspaceDir.resolve("metrics.txt"), "rows=42\n", StandardCharsets.UTF_8);
    var analyzeScript = workspaceDir.resolve("analyze.sh");
    Files.writeString(
        analyzeScript,
        """
        #!/usr/bin/env bash
        set -euo pipefail
        val=$(cut -d= -f2 metrics.txt)
        echo "ANALYZED_ROWS=${val}"
        """,
        StandardCharsets.UTF_8);
    setExecutable(analyzeScript);

    this.harnessScriptPath = tempDir.resolve("fake-harness.py");
    Files.writeString(harnessScriptPath, FAKE_HARNESS_SCRIPT, StandardCharsets.UTF_8);
    setExecutable(harnessScriptPath);
  }

  long chatItemCount() {
    return db.queryOne("SELECT COUNT(*) FROM chat_items", row -> row.integer(0)).orElse(-1L);
  }

  @Override
  public void close() {
    traceStore.close();
    db.close();
  }

  private static void setExecutable(Path path) throws IOException {
    Files.setPosixFilePermissions(
        path,
        Set.of(
            PosixFilePermission.OWNER_READ,
            PosixFilePermission.OWNER_WRITE,
            PosixFilePermission.OWNER_EXECUTE,
            PosixFilePermission.GROUP_READ,
            PosixFilePermission.GROUP_EXECUTE,
            PosixFilePermission.OTHERS_READ,
            PosixFilePermission.OTHERS_EXECUTE));
  }

  /** Deterministic Helios model executing identical {@code sail-company} CLI & sandbox steps. */
  static final class ScriptedScenarioModel implements Model {
    private final String restrictedChannelId;
    private final String otherThreadId;
    private final List<Integer> observedHistorySizes;
    private final AtomicInteger transientFailureCounter;

    ScriptedScenarioModel(
        String restrictedChannelId,
        String otherThreadId,
        List<Integer> observedHistorySizes,
        AtomicInteger transientFailureCounter) {
      this.restrictedChannelId = restrictedChannelId;
      this.otherThreadId = otherThreadId;
      this.observedHistorySizes = observedHistorySizes;
      this.transientFailureCounter = transientFailureCounter;
    }

    @Override
    public CloseableIterator<ModelChunk> chatStream(List<Message> messages, List<Tool> tools) {
      if (transientFailureCounter.getAndIncrement() == 0) {
        throw new IllegalStateException("Simulated transient 429 from upstream model");
      }
      observedHistorySizes.add(messages.size());
      var lastUser = lastMessageOfRole(messages, Role.USER);
      var lastTool = lastMessageOfRole(messages, Role.TOOL);
      var toolCountSinceLastUser = toolMessagesSinceLastUser(messages);

      if (lastUser.contains("MORNING_WAKE")) {
        if (toolCountSinceLastUser == 0) {
          return toolCallStream(
              "c1",
              "Execute",
              Map.of(
                  "runtime",
                  "BASH",
                  "script",
                  "sail-company channels && sail-company tasks list && sail-company threads list"
                      + " && ! sail-company threads list --channel "
                      + restrictedChannelId));
        }
        if (toolCountSinceLastUser == 1) {
          assertFalse(lastTool.contains(restrictedChannelId), "Restricted channel leaked!");
          assertTrue(lastTool.contains("Q4 Usage Audit"), "Expected open task in tool output");
          return toolCallStream(
              "c2",
              "Execute",
              Map.of(
                  "runtime",
                  "BASH",
                  "script",
                  "sail-company threads spawn --title 'Investigate: Q4 Usage Audit'"
                      + " --prompt 'CHILD_EXEC:"
                      + otherThreadId
                      + "'"));
        }
        return textStream("Delegated Q4 Usage Audit to child thread.");
      }

      if (lastUser.contains("CHILD_EXEC:")) {
        if (toolCountSinceLastUser == 0) {
          return toolCallStream(
              "c3", "Execute", Map.of("runtime", "BASH", "script", "./analyze.sh"));
        }
        if (toolCountSinceLastUser == 1) {
          assertTrue(lastTool.contains("ANALYZED_ROWS=42"), "Expected sandbox script output");
          return toolCallStream(
              "c4",
              "Execute",
              Map.of(
                  "runtime",
                  "BASH",
                  "script",
                  "sail-company threads post --thread "
                      + otherThreadId
                      + " --text 'Cross-thread audit: ANALYZED_ROWS=42'"));
        }
        assertTrue(lastTool.contains("approval_required"), "Expected ask_outbound approval gate");
        return textStream("Paused waiting on Sail Inbox approval for cross-thread post.");
      }

      if (lastUser.contains("Human approved request")) {
        if (toolCountSinceLastUser == 0) {
          var fullTranscript =
              messages.stream().map(m -> m.content() == null ? "" : m.content()).toList();
          assertTrue(
              fullTranscript.stream().anyMatch(s -> s.contains("ANALYZED_ROWS=42")),
              "Resumed Helios session must retain prior workspace execution from ColdTraceSessionStore");
          return toolCallStream(
              "c5",
              "Execute",
              Map.of(
                  "runtime",
                  "BASH",
                  "script",
                  "sail-company threads post --thread "
                      + otherThreadId
                      + " --text 'Cross-thread audit: ANALYZED_ROWS=42 (approved)'"));
        }
        assertTrue(
            lastTool.contains("\"posted\":true") || lastTool.contains("\"posted\": true"),
            lastTool);
        return textStream("Outbound audit posted after Inbox approval. Child task complete.");
      }

      if (lastUser.contains("CHILD_SETTLED:")) {
        var childId =
            lastUser
                .substring(lastUser.indexOf("CHILD_SETTLED:") + "CHILD_SETTLED:".length())
                .strip();
        if (toolCountSinceLastUser == 0) {
          return toolCallStream(
              "c6",
              "Execute",
              Map.of("runtime", "BASH", "script", "sail-company threads read --thread " + childId));
        }
        return textStream(
            "Chief of Staff synthesis: child thread "
                + childId
                + " completed and cross-thread audit delivered.");
      }

      return textStream("Done.");
    }

    @Override
    public String id() {
      return "scripted-opus";
    }

    @Override
    public String provider() {
      return "test";
    }

    private static String lastMessageOfRole(List<Message> messages, Role role) {
      for (int i = messages.size() - 1; i >= 0; i--) {
        if (messages.get(i).role() == role && messages.get(i).content() != null) {
          return messages.get(i).content();
        }
      }
      return "";
    }

    private static int toolMessagesSinceLastUser(List<Message> messages) {
      int count = 0;
      for (int i = messages.size() - 1; i >= 0; i--) {
        if (messages.get(i).role() == Role.USER) {
          break;
        }
        if (messages.get(i).role() == Role.TOOL) {
          count++;
        }
      }
      return count;
    }

    private static CloseableIterator<ModelChunk> toolCallStream(
        String callId, String toolName, Map<String, Object> args) {
      var call = new ToolCall(callId, toolName, args);
      var chunks =
          List.<ModelChunk>of(
              new ModelChunk.ToolUseStart(callId, toolName),
              new ModelChunk.ToolUseStop(call),
              new ModelChunk.MessageStop(
                  FinishReason.TOOL_CALLS.name(), Response.Usage.of(120, 45), Map.of()));
      return CloseableIterator.of(chunks.iterator());
    }

    private static CloseableIterator<ModelChunk> textStream(String text) {
      var chunks =
          List.<ModelChunk>of(
              new ModelChunk.TextDelta(text),
              new ModelChunk.MessageStop(
                  FinishReason.STOP.name(), Response.Usage.of(140, 60), Map.of()));
      return CloseableIterator.of(chunks.iterator());
    }
  }

  /** Simple echoing model recording every input text that reaches the model boundary. */
  static final class EchoingModel implements Model {
    private final List<String> seenInputs;

    EchoingModel(List<String> seenInputs) {
      this.seenInputs = seenInputs;
    }

    @Override
    public CloseableIterator<ModelChunk> chatStream(List<Message> messages, List<Tool> tools) {
      var userText = "";
      for (var msg : messages) {
        if (msg.content() != null) {
          seenInputs.add(msg.content());
        }
        if (msg.role() == Role.USER && msg.content() != null) {
          userText = msg.content();
        }
      }
      var chunks =
          List.<ModelChunk>of(
              new ModelChunk.TextDelta("Ack: " + userText),
              new ModelChunk.MessageStop(
                  FinishReason.STOP.name(), Response.Usage.of(50, 30), Map.of()));
      return CloseableIterator.of(chunks.iterator());
    }

    @Override
    public String id() {
      return "echo-cloak-test";
    }

    @Override
    public String provider() {
      return "test";
    }
  }
}
