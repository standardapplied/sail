/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.helios;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.PersonAuthMount;
import com.standardapplied.helios.core.model.CancellationToken;
import com.standardapplied.helios.core.tool.SessionContext;
import com.standardapplied.helios.session.execution.ExecutionProvider;
import com.standardapplied.helios.session.execution.ExecutionRequest;
import com.standardapplied.helios.session.execution.ExecutionResult;
import com.standardapplied.helios.session.execution.Runtime;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * Helios {@link ExecutionProvider} executing {@code bash}, {@code python}, and {@code node} scripts
 * inside an isolated Incus workspace container via {@link ContainerExec#asDevUser}.
 *
 * <p>Refuses template containers, scrubs LLM provider API keys from any requested environment so
 * host secrets never enter containers, injects {@code SAIL_COMPANY_SOCKET} when configured, and
 * delegates bounded child process execution and tree teardown to {@link BoundedProcessRunner}.
 */
public final class IncusExecutionProvider implements ExecutionProvider {

  /** Default per-command wall-clock timeout when a request specifies none. */
  public static final Duration DEFAULT_TIMEOUT = Duration.ofMinutes(2);

  /** Hard ceiling on per-command execution timeout. */
  public static final Duration MAX_TIMEOUT = Duration.ofMinutes(15);

  private static final Set<Runtime> SUPPORTED = Set.of(Runtime.BASH, Runtime.PYTHON, Runtime.NODE);

  private static final Set<String> SCRUBBED_ENV_KEYS =
      Set.of(
          "ANTHROPIC_API_KEY",
          "OPENAI_API_KEY",
          "GEMINI_API_KEY",
          "GOOGLE_API_KEY",
          "SAIL_ANTHROPIC_API_KEY",
          "SAIL_OPENAI_API_KEY",
          "SAIL_GEMINI_API_KEY");

  /** Seam constructing the host OS argv that executes {@code innerArgs} inside the sandbox. */
  @FunctionalInterface
  public interface CommandFactory {
    List<String> build(String cwd, Map<String, String> env, List<String> innerArgs);
  }

  private final String container;
  private final String companySocketPath;
  private final CommandFactory commandFactory;

  /** Creates a provider targeting Incus container {@code container} over {@code incus exec}. */
  public IncusExecutionProvider(String container, String companySocketPath) {
    this(
        validateContainer(container),
        companySocketPath,
        (cwd, env, inner) -> ContainerExec.asDevUser(container, cwd, env, inner));
  }

  /** Creates a provider with a custom {@link CommandFactory} (used by unit tests without Incus). */
  public IncusExecutionProvider(
      String container, String companySocketPath, CommandFactory commandFactory) {
    this.container = validateContainer(container);
    this.companySocketPath = Strings.isBlank(companySocketPath) ? null : companySocketPath.trim();
    this.commandFactory = Objects.requireNonNull(commandFactory, "commandFactory");
  }

  @Override
  public Set<Runtime> supportedRuntimes() {
    return SUPPORTED;
  }

  @Override
  public ExecutionResult execute(
      SessionContext session, ExecutionRequest request, CancellationToken cancellation) {
    Objects.requireNonNull(request, "request");
    if (!SUPPORTED.contains(request.runtime())) {
      return ExecutionResult.refusal("Unsupported execution runtime: " + request.runtime());
    }
    if (cancellation != null && cancellation.isCancelled()) {
      return ExecutionResult.refusal("Execution cancelled before start.");
    }
    var cwd = resolveCwd(request.workingDirectory());
    var env = sanitizeEnv(request.environment(), companySocketPath);
    var inner = interpreterArgs(request.runtime(), request.script(), request.args());
    var argv = commandFactory.build(cwd, env, inner);
    return BoundedProcessRunner.run(
        argv,
        SCRUBBED_ENV_KEYS,
        request.stdin().orElse(null),
        clampTimeout(request.timeout()),
        cancellation);
  }

  /** Returns the target container name validated at construction time. */
  public String container() {
    return container;
  }

  static Map<String, String> sanitizeEnv(Map<String, String> requested, String companySocketPath) {
    var env = new LinkedHashMap<String, String>();
    if (requested != null) {
      requested.forEach(
          (key, value) -> {
            if (key != null
                && value != null
                && !SCRUBBED_ENV_KEYS.contains(key.toUpperCase(Locale.ROOT))) {
              env.put(key, value);
            }
          });
    }
    if (companySocketPath != null) {
      env.put("SAIL_COMPANY_SOCKET", companySocketPath);
    }
    return Map.copyOf(env);
  }

  static List<String> interpreterArgs(Runtime runtime, String script, List<String> args) {
    var cmd = new ArrayList<String>();
    switch (runtime) {
      case BASH -> {
        cmd.add("bash");
        cmd.add("-lc");
        cmd.add(script);
        if (args != null && !args.isEmpty()) {
          cmd.add("bash");
          cmd.addAll(args);
        }
      }
      case PYTHON -> {
        cmd.add("python3");
        cmd.add("-c");
        cmd.add(script);
        if (args != null) {
          cmd.addAll(args);
        }
      }
      case NODE -> {
        cmd.add("node");
        cmd.add("-e");
        cmd.add(script);
        if (args != null) {
          cmd.addAll(args);
        }
      }
      default -> throw new IllegalArgumentException("Unsupported runtime: " + runtime);
    }
    return List.copyOf(cmd);
  }

  private static Duration clampTimeout(Duration requested) {
    if (requested == null || requested.toMillis() < 1L) {
      return DEFAULT_TIMEOUT;
    }
    return requested.compareTo(MAX_TIMEOUT) > 0 ? MAX_TIMEOUT : requested;
  }

  private static String resolveCwd(Path workingDirectory) {
    if (workingDirectory == null || Strings.isBlank(workingDirectory.toString())) {
      return ContainerExec.DEV_WORKSPACE;
    }
    return workingDirectory.toString();
  }

  private static String validateContainer(String container) {
    NameValidator.requireValidProjectName(container);
    if (PersonAuthMount.isTemplate(container)) {
      throw new IllegalArgumentException(
          "Refusing to run Helios execution provider against template container: " + container);
    }
    return container;
  }
}
