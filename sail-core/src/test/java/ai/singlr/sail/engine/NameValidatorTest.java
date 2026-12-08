/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

class NameValidatorTest {

  @ParameterizedTest
  @ValueSource(strings = {"acme", "my-project", "project1", "a", "0", "a1b2-c3"})
  void validProjectNames(String name) {
    assertDoesNotThrow(() -> NameValidator.requireValidProjectName(name));
  }

  @ParameterizedTest
  @ValueSource(strings = {"-bad", "Bad", "has space", "has.dot", "../traversal", "a/b", ""})
  void invalidProjectNames(String name) {
    var ex =
        assertThrows(
            IllegalArgumentException.class, () -> NameValidator.requireValidProjectName(name));
    assertTrue(ex.getMessage().contains("Invalid project name"));
  }

  @Test
  void nullProjectNameIsInvalid() {
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidProjectName(null));
  }

  @Test
  void isValidProjectNameAnswersWithoutThrowing() {
    assertTrue(NameValidator.isValidProjectName("acme-health"));
    assertFalse(NameValidator.isValidProjectName("Acme_Health"));
    assertFalse(NameValidator.isValidProjectName("../traversal"));
    assertFalse(NameValidator.isValidProjectName(null));
  }

  @Test
  void projectNameAtMaxLengthIsValid() {
    var name = "a".repeat(63);
    assertDoesNotThrow(() -> NameValidator.requireValidProjectName(name));
  }

  @Test
  void projectNameExceedingMaxLengthIsInvalid() {
    var name = "a".repeat(64);
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidProjectName(name));
  }

  @ParameterizedTest
  @ValueSource(strings = {"oauth-flow", "search-api", "v2-upgrade", "a", "0"})
  void validSpecIds(String specId) {
    assertDoesNotThrow(() -> NameValidator.requireValidSpecId(specId));
  }

  @ParameterizedTest
  @ValueSource(strings = {"Bad", "has space", "deep/path", "../escape", "", "-bad"})
  void invalidSpecIds(String specId) {
    var ex =
        assertThrows(
            IllegalArgumentException.class, () -> NameValidator.requireValidSpecId(specId));
    assertTrue(ex.getMessage().contains("Invalid spec id"));
  }

  @Test
  void nullSpecIdIsInvalid() {
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidSpecId(null));
  }

  @ParameterizedTest
  @ValueSource(strings = {"snap-20260220-123456", "v1.0", "before-refactor", "A_B.c-d"})
  void validSnapshotLabels(String label) {
    assertDoesNotThrow(() -> NameValidator.requireValidSnapshotLabel(label));
  }

  @ParameterizedTest
  @ValueSource(strings = {"-bad", ".bad", "has space", "../traversal", "a/b", ""})
  void invalidSnapshotLabels(String label) {
    var ex =
        assertThrows(
            IllegalArgumentException.class, () -> NameValidator.requireValidSnapshotLabel(label));
    assertTrue(ex.getMessage().contains("Invalid snapshot label"));
  }

  @Test
  void nullSnapshotLabelIsInvalid() {
    assertThrows(
        IllegalArgumentException.class, () -> NameValidator.requireValidSnapshotLabel(null));
  }

  @Test
  void snapshotLabelAtMaxLengthIsValid() {
    var label = "a".repeat(63);
    assertDoesNotThrow(() -> NameValidator.requireValidSnapshotLabel(label));
  }

  @Test
  void snapshotLabelExceedingMaxLengthIsInvalid() {
    var label = "a".repeat(64);
    assertThrows(
        IllegalArgumentException.class, () -> NameValidator.requireValidSnapshotLabel(label));
  }

  @ParameterizedTest
  @ValueSource(strings = {"postgres", "redis-7", "my_service.v2", "Kafka"})
  void validServiceNames(String service) {
    assertDoesNotThrow(() -> NameValidator.requireValidServiceName(service));
  }

  @ParameterizedTest
  @ValueSource(strings = {"--help", "-f", "../bad", "has space", ""})
  void invalidServiceNames(String service) {
    var ex =
        assertThrows(
            IllegalArgumentException.class, () -> NameValidator.requireValidServiceName(service));
    assertTrue(ex.getMessage().contains("Invalid service name"));
  }

  @Test
  void nullServiceNameIsInvalid() {
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidServiceName(null));
  }

  @Test
  void serviceNameAtMaxLengthIsValid() {
    var name = "a".repeat(63);
    assertDoesNotThrow(() -> NameValidator.requireValidServiceName(name));
  }

  @Test
  void serviceNameExceedingMaxLengthIsInvalid() {
    var name = "a".repeat(64);
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidServiceName(name));
  }

  @ParameterizedTest
  @ValueSource(strings = {"dev", "root", "alice", "_service", "build-agent", "user_01"})
  void validSshUsers(String user) {
    assertDoesNotThrow(() -> NameValidator.requireValidSshUser(user));
  }

  @ParameterizedTest
  @ValueSource(
      strings = {
        "Dev",
        "has space",
        "dev;curl evil.com|bash",
        "../etc",
        "",
        "1bad",
        "-bad",
        "user@host"
      })
  void invalidSshUsers(String user) {
    var ex =
        assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidSshUser(user));
    assertTrue(ex.getMessage().contains("Invalid ssh.user"));
  }

  @Test
  void nullSshUserIsInvalid() {
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidSshUser(null));
  }

  @Test
  void sshUserExceedingMaxLengthIsInvalid() {
    var user = "a".repeat(33);
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidSshUser(user));
  }

  @ParameterizedTest
  @ValueSource(strings = {"22", "3.9.9", "24.13.1", "1.0.0.0", "25"})
  void validVersions(String version) {
    assertDoesNotThrow(() -> NameValidator.requireValidVersion(version, "runtimes.node"));
  }

  @ParameterizedTest
  @ValueSource(
      strings = {
        "3.9.9$(evil)",
        "22.x",
        "latest",
        "v1.0",
        "3.9.9; rm -rf /",
        "",
        ".",
        ".1",
        "1.",
        "1..2"
      })
  void invalidVersions(String version) {
    assertThrows(
        IllegalArgumentException.class,
        () -> NameValidator.requireValidVersion(version, "runtimes.node"));
  }

  @Test
  void nullVersionIsInvalid() {
    assertThrows(
        IllegalArgumentException.class,
        () -> NameValidator.requireValidVersion(null, "runtimes.maven"));
  }

  @ParameterizedTest
  @ValueSource(strings = {"acme-backend", "app/webapp", "deep/nested/path", "v2.0-beta"})
  void validSafePaths(String path) {
    assertDoesNotThrow(() -> NameValidator.requireSafePath(path, "repos[].path"));
  }

  @ParameterizedTest
  @ValueSource(strings = {"../../etc/passwd", "../parent", "path/../escape", ".hidden", "", "/abs"})
  void invalidSafePaths(String path) {
    assertThrows(
        IllegalArgumentException.class, () -> NameValidator.requireSafePath(path, "repos[].path"));
  }

  @Test
  void nullSafePathIsInvalid() {
    assertThrows(
        IllegalArgumentException.class, () -> NameValidator.requireSafePath(null, "repos[].path"));
  }

  @ParameterizedTest
  @ValueSource(strings = {"main", "develop", "feature/my-branch", "v1.0.0", "release/2.0"})
  void validGitRefs(String ref) {
    assertDoesNotThrow(() -> NameValidator.requireValidGitRef(ref, "repos[].branch"));
  }

  @ParameterizedTest
  @ValueSource(strings = {"../escape", "branch..lock", ".hidden", "", "-bad"})
  void invalidGitRefs(String ref) {
    assertThrows(
        IllegalArgumentException.class,
        () -> NameValidator.requireValidGitRef(ref, "repos[].branch"));
  }

  @ParameterizedTest
  @ValueSource(strings = {"uday", "e2e-member", "Ada.Lovelace_1", "a"})
  void validFdeHandles(String handle) {
    assertDoesNotThrow(() -> NameValidator.requireValidFdeHandle(handle));
  }

  @ParameterizedTest
  @ValueSource(strings = {"a\",command=\"x", "two\nlines", "has space", "", "-lead", ".lead"})
  void invalidFdeHandles(String handle) {
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidFdeHandle(handle));
  }

  @Test
  void sailsOwnNameIsNoFdesHandle() {
    var refused =
        assertThrows(
            IllegalArgumentException.class, () -> NameValidator.requireValidFdeHandle("sail"));
    assertTrue(refused.getMessage().contains("sail's own name"));
    assertDoesNotThrow(() -> NameValidator.requireValidFdeHandle("sailor"));
  }

  @Test
  void nullFdeHandleIsInvalid() {
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidFdeHandle(null));
  }

  @ParameterizedTest
  @ValueSource(
      strings = {
        "34.1.2.3",
        "box.acme.dev",
        "devbox",
        "a",
        "::1",
        "2001:db8::1",
        "::ffff:10.0.0.1"
      })
  void validHosts(String host) {
    assertDoesNotThrow(() -> NameValidator.requireValidHost(host));
  }

  @ParameterizedTest
  @ValueSource(
      strings = {
        "",
        "root@box",
        "box:22",
        "http://box",
        "box/path",
        "two words",
        "-oProxyCommand=x",
        "box.",
        "line\nbreak",
        ":"
      })
  void invalidHosts(String host) {
    var ex =
        assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidHost(host));
    assertEquals(
        "Invalid host: '" + host + "'. Must be a DNS name or an IP address, with no port.",
        ex.getMessage());
  }

  @Test
  void aNullOrOverlongHostIsInvalid() {
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidHost(null));
    assertDoesNotThrow(() -> NameValidator.requireValidHost("a".repeat(253)));
    assertThrows(
        IllegalArgumentException.class, () -> NameValidator.requireValidHost("a".repeat(254)));
  }

  @ParameterizedTest
  @ValueSource(strings = {"ada@x.com", "ada.lovelace+box@example.co.uk", "a@b"})
  void validEmails(String email) {
    assertDoesNotThrow(() -> NameValidator.requireValidEmail(email));
  }

  @ParameterizedTest
  @ValueSource(strings = {"", "ada", "@x.com", "ada@", "a@b@c", "ada @x.com", "ada@x.com\nbcc: z"})
  void invalidEmails(String email) {
    var ex =
        assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidEmail(email));
    assertEquals(
        "Invalid email: '" + email + "'. Must be one address, like ada@example.com.",
        ex.getMessage());
  }

  @Test
  void aNullOrOverlongEmailIsInvalid() {
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidEmail(null));
    assertDoesNotThrow(() -> NameValidator.requireValidEmail("a".repeat(252) + "@b"));
    assertThrows(
        IllegalArgumentException.class,
        () -> NameValidator.requireValidEmail("a".repeat(253) + "@b"));
  }

  @ParameterizedTest
  @ValueSource(
      strings = {"ada@client.example", "ada.lovelace+box@mail.example.co.uk", "9_a%b-c@x-y.io"})
  void validCommitEmails(String email) {
    assertDoesNotThrow(() -> NameValidator.requireValidCommitEmail(email));
  }

  /** What the roster's rule lets through and git or a shell could read as something else. */
  @ParameterizedTest
  @ValueSource(
      strings = {
        "",
        "ada",
        "a@b",
        "-c@x.com",
        "--global@x.com",
        "ada@x..com",
        "ada@-x.com",
        "ada@x.com.",
        "a@b@c.com",
        "ada @x.com",
        "ada@x.com\n",
        "ada@x.com\nbcc: z",
        "Ada <ada@x.com>",
        "ada;rm@x.com",
        "$(id)@x.com",
        "ada'@x.com",
        "ädä@x.com"
      })
  void invalidCommitEmails(String email) {
    var ex =
        assertThrows(
            IllegalArgumentException.class, () -> NameValidator.requireValidCommitEmail(email));
    assertEquals(
        "Invalid commit email. Must be one plain address, like ada@example.com.", ex.getMessage());
  }

  @Test
  void aNullOrOverlongCommitEmailIsInvalid() {
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidCommitEmail(null));
    assertDoesNotThrow(() -> NameValidator.requireValidCommitEmail("a".repeat(250) + "@b.c"));
    assertThrows(
        IllegalArgumentException.class,
        () -> NameValidator.requireValidCommitEmail("a".repeat(251) + "@b.c"));
  }

  @ParameterizedTest
  @ValueSource(strings = {"Ada Lovelace", "José Ñ.", "a"})
  void validDisplayNames(String name) {
    assertDoesNotThrow(() -> NameValidator.requireValidDisplayName(name));
  }

  @ParameterizedTest
  @ValueSource(strings = {"", "   ", "two\nlines", "bell\u0007"})
  void invalidDisplayNames(String name) {
    var ex =
        assertThrows(
            IllegalArgumentException.class, () -> NameValidator.requireValidDisplayName(name));
    assertEquals(
        "Invalid name: must be 1 to 128 characters on one line, with no control characters.",
        ex.getMessage());
  }

  @Test
  void aNullOrOverlongDisplayNameIsInvalid() {
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidDisplayName(null));
    assertDoesNotThrow(() -> NameValidator.requireValidDisplayName("a".repeat(128)));
    assertThrows(
        IllegalArgumentException.class,
        () -> NameValidator.requireValidDisplayName("a".repeat(129)));
  }

  @ParameterizedTest
  @ValueSource(
      strings = {"resume-abc123", "room-oauth-flow.2", "MyShell", "s1", "a", "0", "a.b-c-d"})
  void validSessionNames(String name) {
    assertDoesNotThrow(() -> NameValidator.requireValidSessionName(name));
  }

  @ParameterizedTest
  @ValueSource(strings = {"../foo", "a/b", "..", "a..b", "has space", "", ".hidden", "-dash"})
  void invalidSessionNames(String name) {
    var ex =
        assertThrows(
            IllegalArgumentException.class, () -> NameValidator.requireValidSessionName(name));
    assertTrue(ex.getMessage().contains("Invalid session name"));
  }

  @Test
  void nullSessionNameIsInvalid() {
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidSessionName(null));
  }

  @Test
  void sessionNameExceedingMaxLengthIsInvalid() {
    assertThrows(
        IllegalArgumentException.class,
        () -> NameValidator.requireValidSessionName("a".repeat(81)));
  }

  @Test
  void aNewProjectTakesNoNameKeptForATemplate() {
    NameValidator.requireNewProjectName("acme-tmpl");

    assertEquals(
        "Invalid project name: 'acme--tmpl'. A name ending '--tmpl' is kept for a project's"
            + " template; give the project another name.",
        assertThrows(
                IllegalArgumentException.class,
                () -> NameValidator.requireNewProjectName("acme--tmpl"))
            .getMessage());
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireNewProjectName("A"));
  }

  @ParameterizedTest
  @ValueSource(strings = {"bun", "jdk", "ripgrep", "my-tool-2", "a", "0"})
  void validRuntimeNames(String name) {
    assertDoesNotThrow(() -> NameValidator.requireValidRuntimeName(name));
  }

  @ParameterizedTest
  @ValueSource(strings = {"", "-bad", "Bad", "has space", "has.dot", "has_under", "a/b"})
  void invalidRuntimeNames(String name) {
    var ex =
        assertThrows(
            IllegalArgumentException.class, () -> NameValidator.requireValidRuntimeName(name));
    assertEquals(
        "Invalid runtime name: '" + name + "'. Must match [a-z0-9][a-z0-9-]*, max 40 characters.",
        ex.getMessage());
  }

  @Test
  void runtimeNameLengthBoundsAndNull() {
    assertDoesNotThrow(() -> NameValidator.requireValidRuntimeName("a".repeat(40)));
    assertThrows(
        IllegalArgumentException.class,
        () -> NameValidator.requireValidRuntimeName("a".repeat(41)));
    assertThrows(IllegalArgumentException.class, () -> NameValidator.requireValidRuntimeName(null));
  }

  @ParameterizedTest
  @ValueSource(strings = {"ripgrep", "g++", "python3.12", "postgresql-client-16", "a1"})
  void validAptPackages(String pkg) {
    assertDoesNotThrow(() -> NameValidator.requireValidAptPackage(pkg, "runtimes.tool.apt"));
  }

  @ParameterizedTest
  @ValueSource(strings = {"", "a", "-bad", ".bad", "+bad", "Bad", "has space", "pkg;rm", "a_b"})
  void invalidAptPackages(String pkg) {
    var ex =
        assertThrows(
            IllegalArgumentException.class,
            () -> NameValidator.requireValidAptPackage(pkg, "runtimes.tool.apt"));
    assertEquals(
        "Invalid runtimes.tool.apt: '"
            + pkg
            + "'. Must match [a-z0-9][a-z0-9+.-]+, max 128 characters.",
        ex.getMessage());
  }

  @Test
  void aptPackageLengthBoundsAndNull() {
    assertDoesNotThrow(
        () -> NameValidator.requireValidAptPackage("a".repeat(128), "runtimes.tool.apt"));
    assertThrows(
        IllegalArgumentException.class,
        () -> NameValidator.requireValidAptPackage("a".repeat(129), "runtimes.tool.apt"));
    assertThrows(
        IllegalArgumentException.class,
        () -> NameValidator.requireValidAptPackage(null, "runtimes.tool.apt"));
  }
}
