/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.stream.Collectors;
import java.util.stream.IntStream;
import org.junit.jupiter.api.Test;

class RuntimeInstallerTest {

  private static final String JAVA_VERSION_OUTPUT =
      """
      openjdk version "26.0.2" 2026-04-21
      OpenJDK Runtime Environment Temurin-26.0.2+9 (build 26.0.2+9)
      OpenJDK 64-Bit Server VM Temurin-26.0.2+9 (build 26.0.2+9, mixed mode, sharing)
      """;

  private static final String MAVEN_VERSION_OUTPUT =
      """
      Apache Maven 3.9.14 (3f2c4e2a8c28d74f4c8d1b51f1e0e5d7a3c0e2a1)
      Maven home: /opt/maven
      Java version: 26.0.2, vendor: Eclipse Adoptium, runtime: /usr/lib/jvm/temurin-26-jdk-amd64
      """;

  @Test
  void matchesVersionAcceptsWholeComponentsInRealToolOutputs() {
    assertTrue(RuntimeInstaller.matchesVersion(JAVA_VERSION_OUTPUT, "26"));
    assertTrue(RuntimeInstaller.matchesVersion(JAVA_VERSION_OUTPUT, "26.0.2"));
    assertTrue(RuntimeInstaller.matchesVersion(MAVEN_VERSION_OUTPUT, "3.9.14"));
    assertTrue(RuntimeInstaller.matchesVersion("v24.14.1\n", "24.14.1"));
    assertTrue(RuntimeInstaller.matchesVersion("v24.14.1\n", "24"));
    assertTrue(RuntimeInstaller.matchesVersion("1.3.3\n", "1.3.3"));
    assertTrue(RuntimeInstaller.matchesVersion("bun-v1.3.3\n", "1.3.3"));
  }

  @Test
  void matchesVersionRejectsPartialComponentsAndAdjacentDigitsOrDots() {
    assertFalse(RuntimeInstaller.matchesVersion(MAVEN_VERSION_OUTPUT, "3.9.1"));
    assertFalse(RuntimeInstaller.matchesVersion(MAVEN_VERSION_OUTPUT, "9.14"));
    assertFalse(RuntimeInstaller.matchesVersion("13.9.14", "3.9.14"));
    assertFalse(RuntimeInstaller.matchesVersion("3.9.140", "3.9.14"));
    assertFalse(RuntimeInstaller.matchesVersion(JAVA_VERSION_OUTPUT, "2"));
    assertFalse(RuntimeInstaller.matchesVersion(JAVA_VERSION_OUTPUT, "6"));
    assertFalse(RuntimeInstaller.matchesVersion(JAVA_VERSION_OUTPUT, "0.2"));
    assertFalse(RuntimeInstaller.matchesVersion("v24.14.1\n", "24.1"));
    assertFalse(RuntimeInstaller.matchesVersion("v24.14.1\n", "14.1"));
    assertFalse(RuntimeInstaller.matchesVersion(null, "1.0"));
    assertFalse(RuntimeInstaller.matchesVersion("1.0", null));
    assertFalse(RuntimeInstaller.matchesVersion("1.0", ""));
  }

  @Test
  void matchesVersionContinuesScanningPastANearMissToARealMatch() {
    assertTrue(RuntimeInstaller.matchesVersion("wrapper 13.9.14 (core 3.9.14)", "3.9.14"));
    assertTrue(RuntimeInstaller.matchesVersion("v3.9.140 then v3.9.14", "3.9.14"));
    assertFalse(RuntimeInstaller.matchesVersion("v3.9.140 then v13.9.14", "3.9.14"));
  }

  @Test
  void tailBoundsToLastTwentyLinesAndFourKilobytes() {
    assertEquals("", RuntimeInstaller.tail(null));
    assertEquals("", RuntimeInstaller.tail("   \n\t\n"));
    assertEquals("line1\nline2", RuntimeInstaller.tail("line1\nline2\n\n"));

    var twentyFive =
        IntStream.rangeClosed(1, 25).mapToObj(i -> "line-" + i).collect(Collectors.joining("\n"));
    var expectedTwenty =
        IntStream.rangeClosed(6, 25).mapToObj(i -> "line-" + i).collect(Collectors.joining("\n"));
    assertEquals(expectedTwenty, RuntimeInstaller.tail(twentyFive));

    var huge = "x".repeat(RuntimeInstaller.MAX_FAILURE_CHARS + 500) + "TAIL";
    var trimmed = RuntimeInstaller.tail(huge);
    assertEquals(RuntimeInstaller.MAX_FAILURE_CHARS, trimmed.length());
    assertTrue(trimmed.endsWith("TAIL"));
  }
}
