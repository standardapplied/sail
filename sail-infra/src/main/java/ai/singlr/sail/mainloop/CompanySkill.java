/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.engine.OperatorCommand;

/**
 * Compact (~150-token) {@code SKILL.md} injected into every agent sandbox across all runtimes
 * (Helios, Claude Code, Codex, Antigravity) teaching the scoped company CLI over {@code
 * SAIL_COMPANY_SOCKET}.
 */
public final class CompanySkill {

  /** Compact skill prompt documenting the scoped company CLI subcommands. */
  public static final String SKILL_MD =
      """
      # Sail Company CLI
      Scoped to your owner's Sail permissions over `$SAIL_COMPANY_SOCKET` (zero tokens):
      - `%s` — list visible channels
      - `%s [--channel <id>]` — list threads in a channel
      - `%s` — read a thread and its messages
      - `%s [--mine]` — list visible tasks
      - `%s` — list owner's Inbox items
      - `%s` — list visible org, channel, and personal connectors and their tools
      - `%s [--json '<args>'] [--in <file>] [--out <file>]` — invoke a host-brokered connector tool (writes gate in Inbox)
      - `%s --channel <id> --title <t> --prompt <p> [--agent <a>] [--runtime <r>]` — spawn child thread (depth <= 2)
      - `%s [--mention <id>...]` — post message (cross-thread posts gate in Inbox)
      - `%s [--stage <s>] [--accountable <id>] [--needs <id>]` — update task
      - `%s [--option <o>...]` — ask owner in Sail Inbox
      Prints JSON (`{"ok":true,"data":...}` or `{"ok":false,"status":"approval_required",...}`). Exits `0` ok, `2` approval_required, `1` error.
      """
          .formatted(
              OperatorCommand.client("company channels"),
              OperatorCommand.client("company threads"),
              OperatorCommand.client("company thread <thread_id>"),
              OperatorCommand.client("company tasks"),
              OperatorCommand.client("company inbox"),
              OperatorCommand.client("company connectors"),
              OperatorCommand.client("company connector call <connector> <tool>"),
              OperatorCommand.client("company spawn"),
              OperatorCommand.client("company post <thread_id> <text>"),
              OperatorCommand.client("company task set <thread_id>"),
              OperatorCommand.client("company ask <question>"));

  private CompanySkill() {}
}
