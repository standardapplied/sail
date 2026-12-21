/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Bounded, timeout-preempted {@code git} subprocess runner for {@code personal_mac} runners. Always
 * disables {@code core.fsmonitor} and pager, discards stderr to prevent pipe deadlocks, drains
 * stdout asynchronously with a hard byte cap, and forcibly destroys timed-out or oversized
 * processes.
 */
final class BoundedGit {

  record Result(int exitCode, byte[] bytes, boolean timedOut, boolean truncated) {
    boolean ok() {
      return !timedOut && !truncated && exitCode == 0;
    }
  }

  private BoundedGit() {}

  static Result run(Path repoDir, List<String> args, Duration timeout, int maxBytes)
      throws IOException, InterruptedException {
    var cmd = new ArrayList<String>(args.size() + 7);
    cmd.add("git");
    cmd.add("-c");
    cmd.add("core.fsmonitor=false");
    cmd.add("-c");
    cmd.add("core.pager=cat");
    cmd.add("-C");
    cmd.add(repoDir.toString());
    cmd.addAll(args);
    var process = new ProcessBuilder(cmd).redirectError(ProcessBuilder.Redirect.DISCARD).start();
    var captured = new AtomicReference<byte[]>(new byte[0]);
    var truncated = new boolean[] {false};
    var reader =
        Thread.ofVirtual()
            .name("sail-bounded-git-read")
            .start(
                () -> {
                  try (var in = process.getInputStream()) {
                    var out = new ByteArrayOutputStream(Math.min(maxBytes, 8192));
                    var buf = new byte[8192];
                    int n;
                    while ((n = in.read(buf)) != -1) {
                      var remaining = maxBytes - out.size();
                      if (n > remaining) {
                        if (remaining > 0) {
                          out.write(buf, 0, remaining);
                        }
                        truncated[0] = true;
                        process.destroyForcibly();
                        break;
                      }
                      out.write(buf, 0, n);
                    }
                    captured.set(out.toByteArray());
                  } catch (IOException ignored) {
                    var unused = ignored;
                  }
                });
    try {
      var finished = process.waitFor(timeout.toMillis(), TimeUnit.MILLISECONDS);
      if (!finished) {
        process.destroyForcibly();
        reader.join(1000L);
        return new Result(-1, new byte[0], true, false);
      }
      reader.join(1000L);
      return new Result(process.exitValue(), captured.get(), false, truncated[0]);
    } finally {
      process.destroyForcibly();
    }
  }
}
