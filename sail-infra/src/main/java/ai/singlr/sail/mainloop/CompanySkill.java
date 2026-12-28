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
      Scoped to owner's permissions via `$SAIL_COMPANY_SOCKET`:
      - `%s` — channels
      - `%s [--channel <id>]` — threads
      - `%s` — read thread
      - `%s [--mine]` — tasks
      - `%s` — Inbox
      - `%s` — connectors & tools
      - `%s [--json '<args>'] [--workspace-file <f>|--artifact <id>] [--in <f>] [--out <f>]` — call connector (writes gate)
      - `%s <path> --title <t> [--kind widget] [--artifact-id <id>] [--state-file <f>] [--reset-state] [--scope thread|channel|company|person]` — publish artifact/widget
      - `%s` — widget state
      - `%s <glob|grep|search|read|write|edit|append>` — shared company/channel/personal memory
      - `%s --name <n> --prompt <p> [--slug <s>] [--channel <id>] [--schedule "<cron>" [--timezone <tz>]] [--event <thread.added|task.changed>] [--webhook] [--runtime <harness|helios>]` — propose company agent (Inbox approval)
      - `%s --channel <id> --title <t> --prompt <p> [--agent <a>] [--runtime <r>]` — spawn child (depth<=2)
      - `%s [--mention <id>...]` — post (cross-thread gates)
      - `%s [--stage <s>] [--accountable <id>] [--needs <id>]` — update task
      - `%s [--option <o>...]` — ask Inbox
      JSON stdout. Exit `0` ok, `2` approval_required, `1` error.
      """
          .formatted(
              OperatorCommand.client("company channels"),
              OperatorCommand.client("company threads"),
              OperatorCommand.client("company thread <thread_id>"),
              OperatorCommand.client("company tasks"),
              OperatorCommand.client("company inbox"),
              OperatorCommand.client("company connectors"),
              OperatorCommand.client("company connector call <connector> <tool>"),
              OperatorCommand.client("company artifact publish"),
              OperatorCommand.client("company widget state <artifact_id>"),
              OperatorCommand.client("company knowledge"),
              OperatorCommand.client("company agent create"),
              OperatorCommand.client("company spawn"),
              OperatorCommand.client("company post <thread_id> <text>"),
              OperatorCommand.client("company task set <thread_id>"),
              OperatorCommand.client("company ask <question>"));

  private CompanySkill() {}
}
