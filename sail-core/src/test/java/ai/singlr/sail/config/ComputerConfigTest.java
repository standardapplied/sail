/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */
package ai.singlr.sail.config;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.Map;
import org.junit.jupiter.api.Test;

/** The {@code computers} block of {@code host.yaml}: how many computers a person runs at most. */
class ComputerConfigTest {

  @Test
  void theBlockSaysHowManyAPersonRunsElseTheServersDefaultHolds() {
    assertEquals(4, ComputerConfig.none().perPerson(4));
    assertTrue(ComputerConfig.none().isEmpty());
    assertEquals(6, ComputerConfig.ofPerPerson(" 6 ").perPerson(4));
    assertEquals(new ComputerConfig(6), ComputerConfig.fromMap(Map.of("per_person", 6)));
    assertEquals(ComputerConfig.none(), ComputerConfig.fromMap(null));
    assertEquals(ComputerConfig.none(), ComputerConfig.fromMap(Map.of()));
    assertEquals(Map.of("per_person", 6), new ComputerConfig(6).toMap());
    var host = new HostYaml("zfs", "p", "d", "b", "prof", "img", "6", "10.0.0.1", "t");
    assertFalse(host.toMap().containsKey("computers"));
    assertEquals(
        new ComputerConfig(6),
        HostYaml.fromMap(host.withComputers(new ComputerConfig(6)).toMap()).computers(),
        "kept through host.yaml");
  }

  @Test
  void aValueOutsideOneToSixtyFourOrNotAWholeNumberIsRefusedInWords() {
    assertEquals(
        "computers-per-person must be between 1 and 64, not 0.",
        assertThrows(IllegalArgumentException.class, () -> new ComputerConfig(0)).getMessage());
    assertThrows(IllegalArgumentException.class, () -> new ComputerConfig(65));
    assertEquals(
        "computers-per-person must be a whole number between 1 and 64.",
        assertThrows(IllegalArgumentException.class, () -> ComputerConfig.ofPerPerson("four"))
            .getMessage());
    assertEquals(
        "computers.per_person must be a whole number",
        assertThrows(
                IllegalArgumentException.class,
                () -> ComputerConfig.fromMap(Map.of("per_person", 1.5)))
            .getMessage());
    assertEquals(
        "computers.max is not a computers setting; use per_person",
        assertThrows(IllegalArgumentException.class, () -> ComputerConfig.fromMap(Map.of("max", 2)))
            .getMessage());
  }
}
