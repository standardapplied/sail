/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.PrivateDirectory;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.Harnesses;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.FileVisitResult;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.SimpleFileVisitor;
import java.nio.file.attribute.BasicFileAttributes;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Instant;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.regex.Pattern;

/**
 * Host-side per-person directory store for persisted harness OAuth subscription logins. Each person
 * gets their own {@code 0700} directory under {@link SailPaths#personAuthDir()}, strictly isolated
 * by validated {@code personId}, symlink rejection, and {@link Path#toRealPath} containment checks.
 */
public final class PersonAuthStore {

  /** Strict identifier pattern for per-person auth directories: no separators, no traversal. */
  public static final Pattern SAFE_PERSON_ID = Pattern.compile("[A-Za-z0-9][A-Za-z0-9._-]{0,127}");

  /**
   * Empty in-memory store for databases with no file on disk: reports no persisted subscription
   * credentials without ever inspecting the host's {@code ~/.sail/person-auth} directory.
   */
  public static final PersonAuthStore EMPTY = new PersonAuthStore();

  private final Path root;

  private PersonAuthStore() {
    this.root = null;
  }

  /**
   * Creates a store backed by {@code root}.
   *
   * @param root base directory holding one {@code 0700} subdirectory per person
   */
  public PersonAuthStore(Path root) {
    this.root = Objects.requireNonNull(root, "root").toAbsolutePath().normalize();
  }

  /** Returns the store backed by this box's {@link SailPaths#personAuthDir()}. */
  public static PersonAuthStore onThisBox() {
    return new PersonAuthStore(SailPaths.personAuthDir());
  }

  /**
   * Returns the store beside {@code dbPath} ({@code <db-parent>/person-auth}), or {@link #EMPTY}
   * when {@code dbPath} is null (in-memory database).
   */
  public static PersonAuthStore beside(Path dbPath) {
    if (dbPath == null) {
      return EMPTY;
    }
    var parent = dbPath.toAbsolutePath().normalize().getParent();
    return parent == null ? EMPTY : new PersonAuthStore(parent.resolve("person-auth"));
  }

  /** Returns the configured store root path. */
  public Path root() {
    return root;
  }

  /**
   * Canonical list of home-relative harness login paths persisted per person, derived directly from
   * {@link Harnesses#all()} so the store and credential strip can never drift.
   */
  public static List<String> persistedPaths() {
    return Harnesses.all().stream()
        .flatMap(harness -> harness.storedLogins().stream())
        .distinct()
        .toList();
  }

  /**
   * Validates {@code personId} as a single safe path segment without traversal, separators, or NUL
   * bytes.
   */
  public static String requireSafePersonId(String personId) {
    if (personId == null
        || personId.indexOf('\0') >= 0
        || personId.contains("..")
        || !SAFE_PERSON_ID.matcher(personId).matches()) {
      throw new IllegalArgumentException(
          "Invalid person id for auth store: must match [A-Za-z0-9][A-Za-z0-9._-]{0,127} with no"
              + " '..' segments.");
    }
    return personId;
  }

  /**
   * Ensures the {@code 0700} host directory for {@code personId} exists and returns its real path,
   * refusing symlinks and verifying containment inside the store root.
   */
  public Path personDir(String personId) throws IOException {
    var safeId = requireSafePersonId(personId);
    var rootReal = ensureRoot();
    var candidate = rootReal.resolve(safeId);
    rejectSymlink(candidate);
    ensurePrivate(candidate);
    return requireContained(rootReal, candidate);
  }

  /**
   * Returns whether {@code personId} holds non-empty persisted subscription credentials for {@code
   * harness} on this host, without creating any directories or following symlinks.
   */
  public boolean hasCredentials(String personId, Harness harness) throws IOException {
    return credentialsModifiedAt(personId, harness).isPresent();
  }

  /**
   * Returns the newest modification instant of non-empty regular credential file(s) under {@code
   * harness.primaryLoginPath()} for {@code personId}, or empty when absent/empty. Never creates
   * directories and refuses symlinks along any path segment.
   */
  public Optional<Instant> credentialsModifiedAt(String personId, Harness harness)
      throws IOException {
    return PersonAuthProbe.modifiedAt(root, personId, harness);
  }

  /**
   * Safely deletes {@code personId}'s persisted auth directory and all of its contents without
   * following symlinks, verifying containment inside the store root. No-op when absent.
   *
   * <p>Callers must detach any container mounts pointing at {@code personId}'s directory before
   * calling {@code clear}; otherwise a live bind mount would retain the unlinked inode.
   */
  public void clear(String personId) throws IOException {
    var safeId = requireSafePersonId(personId);
    if (!Files.exists(root, LinkOption.NOFOLLOW_LINKS)) {
      return;
    }
    rejectSymlink(root);
    if (!Files.isDirectory(root, LinkOption.NOFOLLOW_LINKS)) {
      throw new IOException("Person auth root is not a directory: " + root);
    }
    var rootReal = root.toRealPath();
    var candidate = rootReal.resolve(safeId);
    if (!Files.exists(candidate, LinkOption.NOFOLLOW_LINKS)) {
      return;
    }
    rejectSymlink(candidate);
    var targetReal = requireContained(rootReal, candidate);
    var posix = targetReal.getFileSystem().supportedFileAttributeViews().contains("posix");
    var ownerRwx = PosixFilePermissions.fromString("rwx------");
    Files.walkFileTree(
        targetReal,
        new SimpleFileVisitor<>() {
          @Override
          public FileVisitResult preVisitDirectory(Path dir, BasicFileAttributes attrs)
              throws IOException {
            rejectSymlink(dir);
            requireWithin(targetReal, dir);
            if (posix) {
              Files.setPosixFilePermissions(dir, ownerRwx);
            }
            return FileVisitResult.CONTINUE;
          }

          @Override
          public FileVisitResult visitFile(Path file, BasicFileAttributes attrs)
              throws IOException {
            requireWithin(targetReal, file);
            Files.deleteIfExists(file);
            return FileVisitResult.CONTINUE;
          }

          @Override
          public FileVisitResult postVisitDirectory(Path dir, IOException exc) throws IOException {
            if (exc != null) {
              throw exc;
            }
            requireWithin(targetReal, dir);
            Files.deleteIfExists(dir);
            return FileVisitResult.CONTINUE;
          }
        });
  }

  private Path ensureRoot() throws IOException {
    var parent = root.getParent();
    if (parent != null) {
      Files.createDirectories(parent);
    }
    rejectSymlink(root);
    ensurePrivate(root);
    return root.toRealPath();
  }

  private static void ensurePrivate(Path dir) throws IOException {
    try {
      PrivateDirectory.ensure(dir);
    } catch (UncheckedIOException e) {
      throw e.getCause() instanceof IOException io ? io : new IOException(e);
    }
  }

  private static void rejectSymlink(Path path) throws IOException {
    if (Files.isSymbolicLink(path)) {
      throw new IOException("Refusing symlink in person auth store: " + path);
    }
  }

  private static Path requireContained(Path rootReal, Path candidate) throws IOException {
    rejectSymlink(candidate);
    var real = candidate.toRealPath();
    if (!real.startsWith(rootReal) || real.equals(rootReal)) {
      throw new IOException("Person auth directory escapes store root: " + candidate);
    }
    return real;
  }

  private static void requireWithin(Path targetReal, Path entry) throws IOException {
    var normalized = entry.toAbsolutePath().normalize();
    if (!normalized.startsWith(targetReal)) {
      throw new IOException("Refusing to delete path outside person auth directory: " + entry);
    }
  }
}
