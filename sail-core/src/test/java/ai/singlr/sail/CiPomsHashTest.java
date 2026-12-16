/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;

import ai.singlr.sail.engine.Child;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * {@code ci/poms-hash}, the poms' part of the darwin sail's cache key: the root pom's own version
 * is no part of it and every other line of every pom is.
 */
class CiPomsHashTest {

  private static final Path SCRIPT = Path.of("..", "ci", "poms-hash").toAbsolutePath();

  @TempDir Path repo;
  private String base;

  @BeforeEach
  void aTreeOfThreePoms() throws Exception {
    git("init", "-q");
    var script = repo.resolve("ci/poms-hash");
    Files.createDirectories(script.getParent());
    Files.copy(SCRIPT, script, StandardCopyOption.REPLACE_EXISTING);
    script.toFile().setExecutable(true);
    poms("0.84.7", "1.2.3", "3.1.0");
    base = hash();
  }

  @Test
  void aVersionBumpKeepsTheHash() throws Exception {
    poms("0.84.8", "1.2.3", "3.1.0");

    assertEquals(base, hash());
  }

  @Test
  void aDependencyThatChangesWithTheBumpIsAnotherHash() throws Exception {
    poms("0.84.8", "1.2.4", "3.1.0");

    assertNotEquals(base, hash());
  }

  @Test
  void aPluginThatChangesWithTheBumpIsAnotherHash() throws Exception {
    poms("0.84.8", "1.2.3", "3.2.0");

    assertNotEquals(base, hash());
  }

  @Test
  void aChangeWithoutABumpIsAnotherHash() throws Exception {
    poms("0.84.7", "1.2.4", "3.1.0");

    assertNotEquals(base, hash());
  }

  @Test
  void aModuleAddedIsAnotherHash() throws Exception {
    write("sail-new/pom.xml", pom("0.84.7", "1.2.3", "3.1.0"));

    assertNotEquals(base, hash());
  }

  private void poms(String version, String dependency, String plugin) throws Exception {
    for (var path : List.of("pom.xml", "sail-core/pom.xml")) {
      write(path, pom(version, dependency, plugin));
    }
  }

  private static String pom(String version, String dependency, String plugin) {
    return """
    <project>
      <artifactId>sail</artifactId>
      <version>%s</version>
      <dependency><artifactId>lib</artifactId></dependency>
      <dependencies>
        <dependency>
          <artifactId>lib</artifactId>
          <version>%s</version>
        </dependency>
      </dependencies>
      <plugin>
        <version>%s</version>
      </plugin>
    </project>
    """
        .formatted(version, dependency, plugin);
  }

  private String hash() throws Exception {
    git("add", "-A");
    return run(List.of("bash", "ci/poms-hash")).strip();
  }

  private void write(String path, String content) throws IOException {
    var file = repo.resolve(path);
    Files.createDirectories(file.getParent());
    Files.writeString(file, content);
  }

  private String git(String... args) throws Exception {
    var command =
        new ArrayList<>(List.of("git", "-c", "user.name=CI", "-c", "user.email=ci@example.com"));
    command.addAll(Arrays.asList(args));
    return run(command);
  }

  private String run(List<String> command) throws Exception {
    var builder = new ProcessBuilder(command).directory(repo.toFile());
    builder.environment().put("GIT_CONFIG_GLOBAL", "/dev/null");
    builder.environment().put("GIT_CONFIG_NOSYSTEM", "1");
    var ran = Child.run(builder);
    assertEquals(0, ran.exit(), String.join(" ", command) + " failed: " + ran.stderr());
    return ran.stdout();
  }
}
