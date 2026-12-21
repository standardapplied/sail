/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.CapabilityTypes.CreateSkill;
import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.IntegrationStore;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.engine.CapabilityMaterializer;
import java.net.InetAddress;
import java.nio.file.Path;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class OfficeSkillTest {

  @TempDir Path tempDir;

  @Test
  void officeSkillHasYamlFrontmatterAndCompactOfficeCommands() {
    assertTrue(OfficeSkill.SKILL_MD.startsWith("---\n"));
    assertTrue(OfficeSkill.SKILL_MD.contains("name: sail-office\n"));
    assertTrue(OfficeSkill.SKILL_MD.contains("description:"));
    assertFalse(OfficeSkill.BODY_MD.startsWith("---\n"));
    assertTrue(OfficeSkill.SKILL_MD.contains("sail-office inspect"));
    assertTrue(OfficeSkill.SKILL_MD.contains("sail-office xlsx eval"));
    assertTrue(OfficeSkill.SKILL_MD.contains("sail-office docx build"));
    assertTrue(OfficeSkill.SKILL_MD.contains("sail-office pptx build"));
    assertTrue(OfficeSkill.SKILL_MD.contains("sail-office pdf build"));
    assertTrue(OfficeSkill.SKILL_MD.contains("sail company artifact publish"));
    assertTrue(OfficeSkill.SKILL_MD.contains("--workspace-file"));
    var words = OfficeSkill.SKILL_MD.trim().split("\\s+").length;
    assertTrue(words <= 220, "OfficeSkill should stay concise, got words=" + words);
  }

  @Test
  void materializerIncludesBuiltInOfficeSkillWithOwnFrontmatterAndAllowsCompanyOverride()
      throws Exception {
    try (var world = new CompanyTestWorld(tempDir)) {
      var skills = new SkillRegistryStore(world.db, world.clock);
      var secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
      var validator =
          TransportValidator.strict(
              host -> new InetAddress[] {InetAddress.getByName("93.184.216.34")});
      var integrations = new IntegrationStore(world.db, secrets, validator, world.clock);
      var materializer =
          new CapabilityMaterializer(
              skills,
              integrations,
              Map.of("sail-company", CompanySkill.SKILL_MD, "sail-office", OfficeSkill.SKILL_MD));

      var bundle = materializer.renderBundle(world.opsChannelId);
      assertTrue(bundle.skillsMd().containsKey("sail-company"));
      assertTrue(bundle.skillsMd().containsKey("sail-office"));
      var officeMd = bundle.skillsMd().get("sail-office");
      assertTrue(officeMd.contains("name: sail-office"));
      assertFalse(
          officeMd.contains("Interact with Sail channels"),
          "sail-office must preserve its own frontmatter description");

      // Company DB skill with slug sail-office cleanly overrides the built-in default
      var custom =
          skills.create(
              world.adaId,
              new CreateSkill(
                  "sail-office",
                  "Custom Office",
                  "Custom company office policy",
                  "Use brand template.",
                  true));
      skills.attachToChannel(world.adaId, world.opsChannelId, custom.id());
      var overridden = materializer.renderBundle(world.opsChannelId).skillsMd().get("sail-office");
      assertTrue(overridden.contains("Use brand template."));
    }
  }
}
