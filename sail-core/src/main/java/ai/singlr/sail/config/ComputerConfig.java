/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */
package ai.singlr.sail.config;

import ai.singlr.sail.engine.SailPaths;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;

/**
 * Threads' computers on this box, the {@code computers} block of {@code host.yaml}: {@code
 * per_person}, how many computers of their own one person has starting or running at most ({@value
 * #PER_PERSON_KEY}, set with {@code sail host config set}). With no block the server's own default
 * holds. Read by the API server at its start.
 */
public record ComputerConfig(Integer perPerson) {

  /** The setting that names how many computers a person has running at most. */
  public static final String PER_PERSON_KEY = "computers-per-person";

  /** The most a person may be given: a computer is a whole workspace's memory and disk. */
  public static final int MAX_PER_PERSON = 64;

  private static final String PER_PERSON = "per_person";

  public ComputerConfig {
    if (perPerson != null && (perPerson < 1 || perPerson > MAX_PER_PERSON)) {
      throw new IllegalArgumentException(
          PER_PERSON_KEY + " must be between 1 and " + MAX_PER_PERSON + ", not " + perPerson + ".");
    }
  }

  public static ComputerConfig none() {
    return new ComputerConfig(null);
  }

  /** The block of this box's {@code host.yaml}; none when the file or the block is absent. */
  public static ComputerConfig load() {
    var path = SailPaths.hostConfigPath();
    if (!Files.exists(path)) {
      return none();
    }
    try {
      return HostYaml.fromMap(YamlUtil.parseFile(path)).computers();
    } catch (IOException e) {
      throw new UncheckedIOException("Cannot read the computers block from " + path, e);
    }
  }

  /** Whether nothing is set, so the server's defaults hold. */
  public boolean isEmpty() {
    return perPerson == null;
  }

  /** How many computers a person has running at most: this block's, else {@code fallback}. */
  public int perPerson(int fallback) {
    return perPerson == null ? fallback : perPerson;
  }

  /** This block with {@value #PER_PERSON_KEY} read from {@code value}, refused in words. */
  public static ComputerConfig ofPerPerson(String value) {
    try {
      return new ComputerConfig(Integer.parseInt(value.strip()));
    } catch (NumberFormatException notANumber) {
      throw new IllegalArgumentException(
          PER_PERSON_KEY + " must be a whole number between 1 and " + MAX_PER_PERSON + ".");
    }
  }

  public static ComputerConfig fromMap(Map<String, Object> map) {
    if (map == null) {
      return none();
    }
    for (var key : map.keySet()) {
      if (!Set.of(PER_PERSON).contains(key)) {
        throw new IllegalArgumentException(
            "computers." + key + " is not a computers setting; use " + PER_PERSON);
      }
    }
    var value = map.get(PER_PERSON);
    if (value == null) {
      return none();
    }
    if (!(value instanceof Number number) || number.doubleValue() != number.intValue()) {
      throw new IllegalArgumentException("computers." + PER_PERSON + " must be a whole number");
    }
    return new ComputerConfig(number.intValue());
  }

  public Map<String, Object> toMap() {
    var map = new LinkedHashMap<String, Object>();
    map.put(PER_PERSON, perPerson);
    return map;
  }
}
