/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.config;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

class RuntimeCatalogTest {

  @Test
  void catalogListsExactlyTheFiveStarterRuntimes() {
    assertEquals(List.of("jdk", "maven", "node", "bun", "sail-office"), RuntimeCatalog.names());
  }

  @Test
  void everyCatalogRecipePassesDefinitionValidationAndRoundTrips() {
    var samples =
        Map.of(
            "jdk",
            "26",
            "maven",
            "3.9.14",
            "node",
            "24.14.1",
            "bun",
            "1.3.3",
            "sail-office",
            "0.84.17");
    for (var name : RuntimeCatalog.names()) {
      var version = samples.get(name);
      var recipe = RuntimeCatalog.recipe(name, version);
      assertEquals(version, recipe.version());
      assertNotNull(recipe.install());
      assertFalse(recipe.install().isBlank());
      assertTrue(
          recipe.install().getBytes(StandardCharsets.UTF_8).length
              <= ProjectDefinition.Runtimes.MAX_INSTALL_SCRIPT_BYTES);
      assertNotNull(recipe.check());
      assertFalse(recipe.check().contains("\n"));

      var def =
          new ProjectDefinition(
              "acme",
              null,
              null,
              null,
              null,
              new ProjectDefinition.Runtimes(Map.of(name, recipe)),
              null,
              null,
              null,
              null);
      var written = ProjectDefinitionJson.write(ProjectDefinitionJson.validated(def));
      assertEquals(def, ProjectDefinitionJson.read(written), name);
    }
  }

  @Test
  void recipeRefusesUnknownNameMissingVersionAndInvalidVersion() {
    assertEquals(
        "'rust' is not in the runtime catalog. Available: jdk, maven, node, bun, sail-office.",
        assertThrows(IllegalArgumentException.class, () -> RuntimeCatalog.recipe("rust", "1.80"))
            .getMessage());
    assertEquals(
        "jdk needs a version: pass jdk=<version>.",
        assertThrows(IllegalArgumentException.class, () -> RuntimeCatalog.recipe("jdk", null))
            .getMessage());
    assertEquals(
        "bun needs a version: pass bun=<version>.",
        assertThrows(IllegalArgumentException.class, () -> RuntimeCatalog.recipe("bun", "   "))
            .getMessage());
    assertEquals(
        "Invalid runtimes.node.version: '24;id'. Must be a dotted numeric version (e.g. 3.9.9).",
        assertThrows(IllegalArgumentException.class, () -> RuntimeCatalog.recipe("node", "24;id"))
            .getMessage());
  }

  @Test
  void parseSplitsNameAndVersionAndRefusesBadSpecs() {
    var parsed = RuntimeCatalog.parse("bun=1.3.3");
    assertEquals("bun", parsed.name());
    assertEquals(RuntimeCatalog.recipe("bun", "1.3.3"), parsed.runtime());

    assertEquals(
        "jdk needs a version: pass jdk=<version>.",
        assertThrows(IllegalArgumentException.class, () -> RuntimeCatalog.parse("jdk"))
            .getMessage());
    assertEquals(
        "jdk needs a version: pass jdk=<version>.",
        assertThrows(IllegalArgumentException.class, () -> RuntimeCatalog.parse("jdk="))
            .getMessage());
    assertEquals(
        "'go' is not in the runtime catalog. Available: jdk, maven, node, bun, sail-office.",
        assertThrows(IllegalArgumentException.class, () -> RuntimeCatalog.parse("go=1.24"))
            .getMessage());
    assertEquals(
        "Runtime must be <name>=<version>. Available: jdk, maven, node, bun, sail-office.",
        assertThrows(IllegalArgumentException.class, () -> RuntimeCatalog.parse("  "))
            .getMessage());
  }

  @Test
  void starterRecipesMatchTheirExpectedContracts() {
    var jdk = RuntimeCatalog.recipe("jdk", "26");
    assertEquals("java -version 2>&1 | head -n 1 | cut -d'\"' -f2", jdk.check());
    assertTrue(
        jdk.install().contains("codename=$(. /etc/os-release && echo \"$VERSION_CODENAME\")"));
    assertTrue(jdk.install().contains("/etc/profile.d/jdk-env.sh"));
    assertTrue(jdk.install().contains("export JAVA_HOME=/usr/lib/jvm/${pkg}-${arch}"));
    assertTrue(jdk.install().contains("export PATH=\\$JAVA_HOME/bin:\\$PATH"));

    var maven = RuntimeCatalog.recipe("maven", "3.9.14");
    assertEquals("mvn -v | head -n 1 | cut -d' ' -f3", maven.check());
    assertTrue(maven.install().contains("major=\"${VERSION%%.*}\""));
    assertTrue(maven.install().contains("dlcdn.apache.org/maven/maven-${major}"));
    assertTrue(maven.install().contains("archive.apache.org/dist/maven/maven-${major}"));
    assertTrue(maven.install().contains("sha512sum -c -"));
    assertTrue(maven.install().contains("/etc/profile.d/maven-env.sh"));

    var node = RuntimeCatalog.recipe("node", "24.14.1");
    assertEquals("node --version", node.check());
    assertTrue(node.install().contains("deb.nodesource.com/setup_${major}.x"));
    assertTrue(node.install().contains("--allow-downgrades \"nodejs=${package}\""));

    var bun = RuntimeCatalog.recipe("bun", "1.3.3");
    assertEquals("bun --version", bun.check());
    assertTrue(bun.install().contains("SHASUMS256.txt"));
    assertTrue(bun.install().contains("sha256sum -c -"));
    assertTrue(bun.install().contains("install -m 0755"));
    assertFalse(bun.install().contains("| bash"), "bun recipe never pipes curl to bash");

    var office = RuntimeCatalog.recipe("sail-office", "0.84.17");
    assertEquals("sail-office --version", office.check());
    assertTrue(office.install().contains("sail-office-linux-"));
    assertTrue(office.install().contains("sha256sum -c -"));
    assertTrue(office.install().contains("install -m 0755"));
    assertFalse(office.install().contains("| bash"), "sail-office recipe never pipes curl to bash");
  }
}
