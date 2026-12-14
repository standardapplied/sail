/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */
package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.ActingAs;
import ai.singlr.sail.store.FileStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.util.HexFormat;
import java.util.Random;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

@ActingAs
class BlobStreamingTest {
  @TempDir Path dir;

  @Test
  void aFileLargerThanTheHeapIsIngestedAndMaterialized() throws Exception {
    probe(Probe.class);
  }

  private void probe(Class<?> probe) throws Exception {
    var log = dir.resolve("probe.log");
    var process =
        new ProcessBuilder(
                Path.of(System.getProperty("java.home"), "bin", "java").toString(),
                "-Xmx24m",
                "--enable-native-access=ALL-UNNAMED",
                "-cp",
                System.getProperty(
                    "surefire.test.class.path", System.getProperty("java.class.path")),
                probe.getName(),
                dir.toString())
            .redirectErrorStream(true)
            .redirectOutput(log.toFile())
            .redirectInput(Child.NO_INPUT)
            .start();
    process.getErrorStream().close();
    try {
      assertTrue(process.waitFor(2, TimeUnit.MINUTES), "streaming probe timed out");
      assertEquals(
          0,
          process.exitValue(),
          () -> {
            try {
              return Files.readString(log);
            } catch (java.io.IOException e) {
              return e.toString();
            }
          });
    } finally {
      process.destroyForcibly();
    }
  }

  public static final class Probe {
    public static void main(String[] args) throws Exception {
      Acting.system(() -> run(args));
    }

    private static void run(String[] args) throws Exception {
      var directory = Path.of(args[0]);
      var source = directory.resolve("source.bin");
      var random = new Random(615);
      var buffer = new byte[64 * 1024];
      try (var output = Files.newOutputStream(source)) {
        for (var i = 0; i < 1024; i++) {
          random.nextBytes(buffer);
          output.write(buffer);
        }
      }
      try (var db = Sqlite.open(directory.resolve("sail.db"))) {
        new SchemaManager(db).migrate();
        var files = new FileStore(db);
        try (var input = Files.newInputStream(source)) {
          files.put("project", "data.bin", input, 0750);
        }
        new FileMaterializer(files, directory.resolve("projects")).materialize("project");
        var destination = directory.resolve("projects/project/files/data.bin");
        if (!sha256(source).equals(sha256(destination))) {
          throw new AssertionError("content hash mismatch");
        }
      }
    }

    private static String sha256(Path file) throws Exception {
      var digest = MessageDigest.getInstance("SHA-256");
      var buffer = new byte[64 * 1024];
      try (var input = Files.newInputStream(file)) {
        int read;
        while ((read = input.read(buffer)) != -1) {
          digest.update(buffer, 0, read);
        }
      }
      return HexFormat.of().formatHex(digest.digest());
    }
  }
}
