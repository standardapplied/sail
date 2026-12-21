/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.ProjectSkillInstaller;
import ai.singlr.sail.engine.StageSkill;
import ai.singlr.sail.harness.Harnesses;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.Comparator;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;

/**
 * Synchronizes Sail-managed company/personal skills and {@code .sail/mcp.json} inside a {@code
 * personal_mac} local workspace directory, stamping managed skill folders with {@link
 * ProjectSkillInstaller#COMPANY_STAMP} so user-created skills are never pruned.
 */
final class PersonalMacSkillSync {

  private PersonalMacSkillSync() {}

  static String sync(
      Path realWs, Path root, String harness, Map<String, String> skills, String mcpJson)
      throws IOException {
    var sailDir = realWs.resolve(".sail");
    PersonalMacWorkspaceStore.ensurePrivateDirectory(sailDir, root);
    var resolvedHarness =
        Harnesses.of(Strings.isBlank(harness) ? Harnesses.DEFAULT.yamlName() : harness);
    var skillsRel = resolvedHarness.skillsDir();
    if (skillsRel.endsWith("/")) {
      skillsRel = skillsRel.substring(0, skillsRel.length() - 1);
    }
    var skillsDir = ensureNestedPrivateDir(realWs, root, skillsRel);
    var desiredSlugs = new HashSet<String>();
    for (var entry : skills.entrySet()) {
      var slug = entry.getKey();
      if (slug == null || !StageSkill.isName(slug)) {
        continue;
      }
      var dir = skillsDir.resolve(slug);
      var stamp = dir.resolve(ProjectSkillInstaller.COMPANY_STAMP);
      if (Files.exists(dir, LinkOption.NOFOLLOW_LINKS)
          && !Files.isRegularFile(stamp, LinkOption.NOFOLLOW_LINKS)) {
        continue;
      }
      desiredSlugs.add(slug);
      PersonalMacWorkspaceStore.ensurePrivateDirectory(dir, root);
      writePrivateAtomic(dir.resolve("SKILL.md"), entry.getValue());
      writePrivateAtomic(stamp, "");
    }
    pruneStaleManagedSkills(skillsDir, desiredSlugs);
    var mcpFile = sailDir.resolve("mcp.json");
    if (Strings.isBlank(mcpJson)) {
      if (!Files.isSymbolicLink(mcpFile)) {
        Files.deleteIfExists(mcpFile);
      }
      return null;
    }
    writePrivateAtomic(mcpFile, mcpJson);
    return mcpFile.toString();
  }

  private static Path ensureNestedPrivateDir(Path base, Path root, String relPath)
      throws IOException {
    var cur = base;
    for (var part : relPath.split("/")) {
      if (part.isBlank()) {
        continue;
      }
      cur = cur.resolve(part);
      PersonalMacWorkspaceStore.ensurePrivateDirectory(cur, root);
    }
    return cur;
  }

  private static void pruneStaleManagedSkills(Path skillsDir, Set<String> desiredSlugs)
      throws IOException {
    try (var children = Files.list(skillsDir)) {
      for (var child : children.toList()) {
        var name = child.getFileName().toString();
        if (desiredSlugs.contains(name)
            || Files.isSymbolicLink(child)
            || !Files.isDirectory(child, LinkOption.NOFOLLOW_LINKS)) {
          continue;
        }
        var stamp = child.resolve(ProjectSkillInstaller.COMPANY_STAMP);
        if (Files.isRegularFile(stamp, LinkOption.NOFOLLOW_LINKS)) {
          try (var walk = Files.walk(child)) {
            for (var p : walk.sorted(Comparator.reverseOrder()).toList()) {
              Files.deleteIfExists(p);
            }
          }
        }
      }
    }
  }

  private static void writePrivateAtomic(Path target, String content) throws IOException {
    if (Files.isSymbolicLink(target)) {
      throw new SecurityException("Refusing to write through symlink: " + target);
    }
    var tmp = Files.createTempFile(target.getParent(), ".sail-tmp-", ".tmp");
    try {
      try {
        Files.setPosixFilePermissions(tmp, PosixFilePermissions.fromString("rw-------"));
      } catch (UnsupportedOperationException ignored) {
        var unused = ignored;
      }
      Files.writeString(tmp, content, StandardCharsets.UTF_8);
      Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
    } finally {
      Files.deleteIfExists(tmp);
    }
  }
}
