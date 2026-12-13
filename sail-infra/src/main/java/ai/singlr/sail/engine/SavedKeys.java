/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.IOException;
import java.util.List;
import java.util.concurrent.TimeoutException;

/**
 * The keys a save of a template's edit writes ({@link TemplateEdit#save}), put back when it fails
 * and the edit's editors cleared once its version is snapshotted.
 */
final class SavedKeys {

  private SavedKeys() {}

  /**
   * Clears the editors of an edit whose save was snapshotted: kept until then, so a save cut before
   * its snapshot is still the edit of everyone who typed in it. One that cannot be cleared is left,
   * as it harms nothing: no edit is open, an edit opened next writes its own, restoring a version
   * clears it ({@link TemplateEdit#CLOSED}) and a clone drops it ({@link Workspaces}). Whether they
   * were cleared.
   */
  static boolean forgetEditors(ContainerConfig config, String template)
      throws InterruptedException {
    try {
      return config.set(template, List.of(OpenEdit.EDITORS_KEY + "=")).ok();
    } catch (IOException | TimeoutException leftAsItIs) {
      return false;
    }
  }

  /**
   * Puts back on {@code template} every key a save of the edit read as {@code before} changed,
   * after the save {@code failure}: its version, its saved facts, the edit mark and its editors.
   * What cannot be put back is added to {@code failure}.
   */
  static void restore(
      ContainerConfig config, String template, BoxInstances.Instance before, Exception failure)
      throws InterruptedException {
    var revert =
        List.of(
            WorkspaceTemplate.CURRENT_KEY
                + "="
                + before.key(WorkspaceTemplate.CURRENT_KEY).orElse(""),
            TemplateEdit.SAVED_BY_KEY + "=" + before.key(TemplateEdit.SAVED_BY_KEY).orElse(""),
            TemplateEdit.SAVED_AT_KEY + "=" + before.key(TemplateEdit.SAVED_AT_KEY).orElse(""),
            TemplateEdit.NOTE_KEY + "=" + before.key(TemplateEdit.NOTE_KEY).orElse(""),
            TemplateEdit.EDITING_BY_KEY + "=" + before.key(TemplateEdit.EDITING_BY_KEY).orElse(""),
            TemplateEdit.EDITING_SINCE_KEY
                + "="
                + before.key(TemplateEdit.EDITING_SINCE_KEY).orElse(""),
            OpenEdit.EDITORS_KEY + "=" + before.key(OpenEdit.EDITORS_KEY).orElse(""));
    try {
      var reverted = config.set(template, revert);
      if (!reverted.ok()) {
        failure.addSuppressed(
            new IOException("Could not restore keys on " + template + ": " + reverted.reason()));
      }
    } catch (IOException | TimeoutException reverting) {
      failure.addSuppressed(reverting);
    }
  }
}
