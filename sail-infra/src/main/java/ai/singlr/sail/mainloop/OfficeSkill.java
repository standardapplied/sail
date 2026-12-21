/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.engine.OperatorCommand;

/**
 * Compact built-in {@code SKILL.md} teaching agents how to read, author, recalculate, and audit
 * native Office & PDF deliverables with {@code sail-office}, publish them to the Sail Artifacts
 * Library, and export them to Google Drive or OneDrive.
 */
public final class OfficeSkill {

  /** Markdown body without YAML frontmatter, for embedding inside plain system prompts. */
  public static final String BODY_MD =
      """
      # Sail Office & Artifacts
      Use the fast static `sail-office` CLI (JSON stdout, zero LibreOffice/Python needed):
      - `sail-office inspect <file>` — auto-detect `.xlsx/.xls/.ods/.csv/.docx/.pptx/.pdf` and summarize
      - `sail-office xlsx read <file> [--sheet S] [--range A1:Z50] [--format json|md|csv]`
      - `sail-office xlsx eval <file> [--out recalculated.xlsx]` — recalculate formulas via IronCalc; exits `2` on `#REF!/#DIV/0!/#VALUE!/#NAME?/#N/A`
      - `sail-office xlsx build --spec <spec.json|-> --out <out.xlsx> [--eval]` — create styled workbook with formulas & charts
      - `sail-office docx read <file> [--format json|md]` and `sail-office docx build (--spec <f> | --markdown <f>) --out <out.docx>`
      - `sail-office pptx read <file> [--format json|md]` and `sail-office pptx build --spec <spec.json|-> --out <out.pptx>`
      - `sail-office pdf read <file> [--pages 1-5]` and `sail-office pdf build (--spec <f> | --markdown <f>) --out <out.pdf>`
      Deliverables workflow:
      - Publish to the Sail Artifacts Library: `%s <path> --title "<t>" [--scope thread|channel|company|person]`
      - Export directly to Drive/OneDrive (up to 50 MiB): `%s <connector> drive.upload --workspace-file <path>` (or `--artifact <id>`)
      """
          .formatted(
              OperatorCommand.client("company artifact publish"),
              OperatorCommand.client("company connector call"));

  /** Compact YAML-frontmatter skill prompt for {@code CapabilityMaterializer}. */
  public static final String SKILL_MD =
      """
      ---
      name: sail-office
      description: Read, build, recalculate, and inspect .xlsx, .docx, .pptx, and .pdf files with sail-office, publish them to the Sail Artifacts Library, and export to Drive or OneDrive.
      ---
      """
          + BODY_MD;

  private OfficeSkill() {}
}
