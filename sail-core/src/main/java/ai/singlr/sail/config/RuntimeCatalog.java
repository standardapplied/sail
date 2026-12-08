/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.config;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.NameValidator;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Starter runtime recipes bundled as classpath resources under {@code runtimes/}. Callers copy a
 * recipe into a {@link ProjectDefinition}; provisioning never consults this catalog and runs only
 * what the definition holds.
 */
public final class RuntimeCatalog {

  private static final String BASE = "/runtimes/";
  private static final Map<String, Template> RECIPES = load();
  private static final List<String> NAMES = List.copyOf(RECIPES.keySet());

  private record Template(String install, String check) {}

  /** A parsed {@code <name>=<version>} CLI runtime choice and the recipe copied for it. */
  public record Choice(String name, ProjectDefinition.Runtime runtime) {}

  private RuntimeCatalog() {}

  /** The starter runtime names shipped in this catalog, in index order. */
  public static List<String> names() {
    return NAMES;
  }

  /**
   * Copies the starter recipe named {@code name} pinned to {@code version} into a {@link
   * ProjectDefinition.Runtime}. Refused when {@code name} is not in the catalog or {@code version}
   * is missing or not a valid dotted numeric version.
   */
  public static ProjectDefinition.Runtime recipe(String name, String version) {
    var template = RECIPES.get(name);
    if (template == null) {
      throw new IllegalArgumentException(
          "'"
              + name
              + "' is not in the runtime catalog. Available: "
              + String.join(", ", NAMES)
              + ".");
    }
    if (Strings.isBlank(version)) {
      throw new IllegalArgumentException(name + " needs a version: pass " + name + "=<version>.");
    }
    NameValidator.requireValidVersion(version, "runtimes." + name + ".version");
    return ProjectDefinition.Runtime.script(version, template.install(), template.check());
  }

  /** Parses a {@code <name>=<version>} CLI argument against the catalog. */
  public static Choice parse(String spec) {
    if (Strings.isBlank(spec)) {
      throw new IllegalArgumentException(
          "Runtime must be <name>=<version>. Available: " + String.join(", ", NAMES) + ".");
    }
    var eq = spec.indexOf('=');
    var name = eq < 0 ? spec : spec.substring(0, eq);
    return new Choice(name, recipe(name, eq < 0 ? null : spec.substring(eq + 1)));
  }

  private static Map<String, Template> load() {
    var index = readResource(BASE + "index");
    var loaded = new LinkedHashMap<String, Template>();
    for (var line : index.lines().toList()) {
      var name = line.strip();
      if (name.isEmpty()) {
        continue;
      }
      var install = readResource(BASE + name + ".install.sh");
      var check = readResource(BASE + name + ".check").strip();
      loaded.put(name, new Template(install, check));
    }
    return Collections.unmodifiableMap(loaded);
  }

  private static String readResource(String path) {
    try (var in = RuntimeCatalog.class.getResourceAsStream(path)) {
      if (in == null) {
        throw new IllegalStateException("Missing bundled runtime resource: " + path);
      }
      return new String(in.readAllBytes(), StandardCharsets.UTF_8);
    } catch (IOException e) {
      throw new UncheckedIOException("Failed to read bundled runtime resource: " + path, e);
    }
  }
}
