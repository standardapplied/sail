/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.ProjectDefinitionJson;
import ai.singlr.sail.config.RuntimeCatalog;
import ai.singlr.sail.engine.Banner;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.gen.ServicePresets;
import ai.singlr.sail.harness.Harnesses;
import java.io.InputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.BooleanSupplier;
import java.util.function.Supplier;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;
import picocli.CommandLine.Option;
import picocli.CommandLine.Parameters;

@Command(
    name = "create",
    description =
        "Create a project in the catalog: from flags, from a definition on stdin, or by"
            + " answering questions on a terminal.",
    mixinStandardHelpOptions = true)
public final class ProjectCreateCommand implements Runnable {

  private static final String DEFAULT_IMAGE = "ubuntu/24.04";

  @Parameters(
      index = "0",
      arity = "0..1",
      description = "Project name. Asked for on a terminal; read from --definition when given.")
  private String name;

  @Option(
      names = "--definition",
      description = "Read the whole definition, a JSON document, from stdin (-).")
  private String definition;

  @Option(names = "--description", description = "What the project is.")
  private String description;

  @Option(names = "--image", description = "The container image (default ubuntu/24.04).")
  private String image;

  @Option(names = "--cpu", description = "CPU cores (default 2).")
  private Integer cpu;

  @Option(names = "--memory", description = "Memory (default 8GB).")
  private String memory;

  @Option(names = "--disk", description = "Disk (default 50GB).")
  private String disk;

  @Option(
      names = "--runtime",
      description = "A starter runtime from the catalog as <name>=<version>. Repeatable.")
  private List<String> runtimes;

  @Option(
      names = "--repo",
      description = "An https repository to clone, its folder named after it. Repeatable.")
  private List<String> repos;

  @Option(
      names = "--service",
      description = "A service preset, optionally at a version (postgres, redis:7). Repeatable.")
  private List<String> services;

  @Option(
      names = "--agent",
      description =
          "The harness the project's agent runs (default claude-code; none for no agent).")
  private String agent;

  @Option(names = "--dry-run", description = "Print the definition instead of creating it.")
  private boolean dryRun;

  @Option(names = "--json", description = "Output in JSON format.")
  private boolean json;

  private final Supplier<InputStream> stdin;
  private final BooleanSupplier console;
  private final ProjectMutations mutations;
  private final ShellExec incus;

  public ProjectCreateCommand() {
    this(
        () -> System.in,
        ConsoleHelper::hasConsole,
        ProjectMutations.here(),
        new ShellExecutor(false));
  }

  /**
   * {@code incus} reads this box's instances, so no project takes a workspace's or template's name.
   */
  ProjectCreateCommand(
      Supplier<InputStream> stdin,
      BooleanSupplier console,
      ProjectMutations mutations,
      ShellExec incus) {
    this.stdin = stdin;
    this.console = console;
    this.mutations = mutations;
    this.incus = incus;
  }

  @Override
  public void run() {
    CliCommand.run(this::execute);
  }

  private void execute() throws Exception {
    var operator = OperatorCommand.here();
    var ansi = Ansi.AUTO;
    var out = System.out;
    var created = ProjectDefinitionJson.validated(definition(out, ansi));
    BoxInstances.requireNotTakenFor(
        created.name(), new BoxInstances(incus).namedIfReadable(created.name()));
    var catalog = mutations.catalog();
    if (dryRun) {
      out.println(ProjectDefinitionJson.write(created));
      return;
    }
    catalog.create(created, mutations.writer(created.name()));
    if (json) {
      out.println(ProjectDefinitionJson.write(created));
      return;
    }
    out.println();
    out.println(
        ansi.string("  @|bold,green \u2713|@ Created " + created.name() + " in the catalog."));
    out.println(
        ansi.string(
            "    @|faint Next:|@ build its template with @|bold "
                + operator.sail("project template build " + created.name())
                + "|@"));
  }

  /** The definition this create was given, by stdin, by its questions, or by its flags. */
  ProjectDefinition definition(PrintStream out, Ansi ansi) throws Exception {
    if (definition != null) {
      return fromStdin();
    }
    if (!flagsGiven() && !json && console.getAsBoolean()) {
      Banner.printBranding(out, ansi);
      out.println();
      out.println(ansi.string("  @|bold Creating a project|@"));
      out.println(ansi.string("  @|faint Press Enter to accept defaults shown in [brackets].|@"));
      out.println();
      return collectInputs(out, ansi);
    }
    return fromFlags();
  }

  private ProjectDefinition fromStdin() throws Exception {
    if (!"-".equals(definition)) {
      throw new IllegalArgumentException(
          "--definition reads the definition from stdin: pass --definition -.");
    }
    if (flagsGiven()) {
      throw new IllegalArgumentException(
          "--definition carries the whole definition: drop the section flags, or the definition.");
    }
    var read =
        ProjectDefinitionJson.read(new String(stdin.get().readAllBytes(), StandardCharsets.UTF_8));
    if (Strings.isNotBlank(name) && !name.equals(read.name())) {
      throw new IllegalArgumentException(
          "The definition names project '"
              + read.name()
              + "', not '"
              + name
              + "'. Name the one it names, or none.");
    }
    return read;
  }

  private boolean flagsGiven() {
    return description != null
        || image != null
        || cpu != null
        || memory != null
        || disk != null
        || runtimes != null
        || repos != null
        || services != null
        || agent != null;
  }

  private ProjectDefinition fromFlags() {
    if (Strings.isBlank(name)) {
      throw new IllegalArgumentException(
          "Name the project to create, or pass its definition with --definition -.");
    }
    NameValidator.requireNewProjectName(name);
    var parsedRuntimes = runtimes == null || runtimes.isEmpty() ? null : parseRuntimes(runtimes);
    return new ProjectDefinition(
        name,
        description,
        new ProjectDefinition.Resources(
            cpu == null ? 2 : cpu,
            memory == null ? "8GB" : ProjectDefinition.normalizeSize(memory),
            disk == null ? "50GB" : ProjectDefinition.normalizeSize(disk)),
        image == null ? DEFAULT_IMAGE : image,
        null,
        parsedRuntimes,
        repos == null
            ? null
            : repos.stream()
                .map(
                    url ->
                        new ProjectDefinition.Repo(url, ProjectDefinition.Repo.pathOf(url), null))
                .toList(),
        services == null ? null : presets(services),
        null,
        agentNamed(agent == null ? Harnesses.DEFAULT.yamlName() : agent));
  }

  private static ProjectDefinition.Runtimes parseRuntimes(List<String> specs) {
    var chosen = new LinkedHashMap<String, ProjectDefinition.Runtime>();
    for (var spec : specs) {
      var parsed = RuntimeCatalog.parse(spec);
      if (chosen.containsKey(parsed.name())) {
        throw new IllegalArgumentException(
            "Runtime '" + parsed.name() + "' was given more than once.");
      }
      chosen.put(parsed.name(), parsed.runtime());
    }
    return new ProjectDefinition.Runtimes(chosen);
  }

  /** The services {@code named} presets give, each at its version when one is named. */
  static Map<String, ProjectDefinition.Service> presets(List<String> named) {
    var chosen = new LinkedHashMap<String, ProjectDefinition.Service>();
    for (var entry : named) {
      var colon = entry.indexOf(':');
      var key = colon < 0 ? entry : entry.substring(0, colon);
      var preset =
          ServicePresets.all().stream()
              .filter(candidate -> candidate.key().equals(key))
              .findFirst()
              .orElseThrow(
                  () ->
                      new IllegalArgumentException(
                          "'"
                              + key
                              + "' is not a service preset. The presets are: "
                              + String.join(
                                  ", ",
                                  ServicePresets.all().stream()
                                      .map(ServicePresets.Preset::key)
                                      .toList())
                              + "."));
      chosen.put(
          preset.key(),
          colon < 0 ? preset.service() : preset.withVersion(entry.substring(colon + 1)));
    }
    return chosen;
  }

  /** The agent a project gets for the harness {@code type}; null for {@code none}. */
  static ProjectDefinition.Agent agentNamed(String type) {
    if ("none".equalsIgnoreCase(type)) {
      return null;
    }
    return ProjectDefinition.Agent.created(type, null);
  }

  /**
   * Asks which harness the project's agent runs, offering the default, and which others to install
   * beside it. Answers {@code null} for a project that wants no agent.
   */
  static ProjectDefinition.Agent promptAgent(PrintStream out, Ansi ansi) {
    var agentType =
        ConsoleHelper.promptWithDefault(out, ansi, agentTypePrompt(), Harnesses.DEFAULT.yamlName());
    if ("none".equalsIgnoreCase(agentType)) {
      return null;
    }
    List<String> install = null;
    if (ConsoleHelper.confirmNo("Install additional agent CLIs?")) {
      install = new ArrayList<>();
      install.add(agentType);
      do {
        var other = ConsoleHelper.promptRequired(out, ansi, agentCliPrompt());
        if (!other.equals(agentType)) {
          install.add(other);
        }
      } while (ConsoleHelper.confirmNo("Add another?"));
    }
    return ProjectDefinition.Agent.created(agentType, install);
  }

  static String agentTypePrompt() {
    return "Agent type (" + String.join("/", Harnesses.names()) + "/none)";
  }

  static String agentCliPrompt() {
    return "Agent CLI name (" + String.join("/", Harnesses.names()) + ")";
  }

  private ProjectDefinition collectInputs(PrintStream out, Ansi ansi) {
    var name =
        Strings.isNotBlank(this.name)
            ? this.name
            : ConsoleHelper.promptWithDefault(
                out,
                ansi,
                "Project name",
                sanitizeProjectName(Path.of("").toAbsolutePath().getFileName().toString()));
    NameValidator.requireNewProjectName(name);

    var description = ConsoleHelper.promptWithDefault(out, ansi, "Description", "");
    if (description.isEmpty()) description = null;

    out.println();
    out.println(ansi.string("  @|bold Resources|@"));
    var cpu = promptInt(out, ansi, "CPU cores", 2);
    var memory =
        ProjectDefinition.normalizeSize(
            ConsoleHelper.promptWithDefault(out, ansi, "Memory", "8GB"));
    var disk =
        ProjectDefinition.normalizeSize(ConsoleHelper.promptWithDefault(out, ansi, "Disk", "50GB"));
    var resources = new ProjectDefinition.Resources(cpu, memory, disk);

    out.println();
    List<ProjectDefinition.Repo> repos = null;
    if (ConsoleHelper.confirmNo("Add repositories to clone?")) {
      repos = new ArrayList<>();
      do {
        var url = ConsoleHelper.promptRequired(out, ansi, "Repo URL");
        var pathDefault = ProjectDefinition.Repo.pathOf(url);
        var path = ConsoleHelper.promptWithDefault(out, ansi, "Local path", pathDefault);
        var branch = ConsoleHelper.promptWithDefault(out, ansi, "Branch (blank for default)", "");
        repos.add(new ProjectDefinition.Repo(url, path, branch.isEmpty() ? null : branch));
      } while (ConsoleHelper.confirmNo("Add another repository?"));
    }

    out.println();
    out.println(ansi.string("  @|bold Infrastructure services (Podman containers)|@"));
    Map<String, ProjectDefinition.Service> services = new LinkedHashMap<>();
    for (var preset : ServicePresets.all()) {
      var ports =
          preset.service().ports().stream()
              .map(String::valueOf)
              .reduce((a, b) -> a + ", " + b)
              .orElse("");
      var label = preset.displayName() + ansi.string(" @|faint (port " + ports + ")|@") + "?";
      if (ConsoleHelper.confirmNo(label)) {
        var version =
            ConsoleHelper.promptWithDefault(out, ansi, "  Version", preset.defaultVersion());
        var service = customizePresetEnv(preset.withVersion(version), out, ansi);
        services.put(preset.key(), service);
      }
    }
    if (ConsoleHelper.confirmNo("Add a custom service?")) {
      collectCustomServices(out, ansi, services);
    }
    if (services.isEmpty()) {
      services = null;
    }

    var processes = promptApp(out, ansi, repos);

    out.println();
    var agent = promptAgent(out, ansi);

    return new ProjectDefinition(
        name, description, resources, DEFAULT_IMAGE, null, null, repos, services, processes, agent);
  }

  private static ProjectDefinition.Service customizePresetEnv(
      ProjectDefinition.Service service, PrintStream out, Ansi ansi) {
    var defaultEnv = service.environment();
    var env = new LinkedHashMap<String, String>();
    if (defaultEnv != null && !defaultEnv.isEmpty()) {
      for (var entry : defaultEnv.entrySet()) {
        var value =
            ConsoleHelper.promptWithDefault(out, ansi, "  " + entry.getKey(), entry.getValue());
        if (!value.isEmpty()) {
          env.put(entry.getKey(), value);
        }
      }
    }
    if (ConsoleHelper.confirmNo("Add environment variables?")) {
      do {
        var kv = ConsoleHelper.promptRequired(out, ansi, "Environment variable as KEY=VALUE");
        var eqIdx = kv.indexOf('=');
        if (eqIdx > 0) {
          env.put(kv.substring(0, eqIdx), kv.substring(eqIdx + 1));
        }
      } while (ConsoleHelper.confirmNo("Add another env var?"));
    }
    return new ProjectDefinition.Service(
        service.image(),
        service.ports(),
        env.isEmpty() ? null : env,
        service.command(),
        service.volumes());
  }

  /**
   * Asks for the app the project runs: the command that starts it and the port it listens on, which
   * the portal forwards and opens. It runs from the first repo's folder. Null when the command is
   * left blank.
   */
  static Map<String, ProjectDefinition.Process> promptApp(
      PrintStream out, Ansi ansi, List<ProjectDefinition.Repo> repos) {
    out.println();
    out.println(ansi.string("  @|bold App|@ @|faint (the portal brings it up and opens it)|@"));
    var command =
        ConsoleHelper.promptWithDefault(out, ansi, "Command that starts it (blank to skip)", "");
    if (command.isBlank()) {
      return null;
    }
    var port = promptInt(out, ansi, "Port it listens on", 8080);
    var workdir = repos == null || repos.isEmpty() ? null : repos.getFirst().path();
    return Map.of("app", new ProjectDefinition.Process(command, workdir, port, Map.of()));
  }

  private static int promptInt(PrintStream out, Ansi ansi, String label, int def) {
    var raw = ConsoleHelper.promptWithDefault(out, ansi, label, String.valueOf(def));
    try {
      return Integer.parseInt(raw);
    } catch (NumberFormatException e) {
      return def;
    }
  }

  private static String sanitizeProjectName(String dirName) {
    var sanitized =
        dirName
            .toLowerCase()
            .replaceAll("[^a-z0-9-]", "-")
            .replaceAll("-+", "-")
            .replaceAll("^-|-$", "");
    return sanitized.isEmpty() ? "my-project" : sanitized;
  }

  /**
   * Interactively collects custom service definitions (any Podman image) and adds them to the
   * services map.
   */
  private static void collectCustomServices(
      PrintStream out, Ansi ansi, Map<String, ProjectDefinition.Service> services) {
    do {
      out.println();
      out.println(ansi.string("  @|bold Custom Podman service|@"));
      var svcName =
          ConsoleHelper.promptRequired(
              out, ansi, "Service name \u2014 a label for this service (e.g. mysql, redis)");
      var image =
          ConsoleHelper.promptRequired(
              out, ansi, "Podman image (e.g. mysql:8.0, mongo:7, redis:latest)");
      var portsStr =
          ConsoleHelper.promptWithDefault(
              out, ansi, "Host ports to expose (comma-separated, blank for none)", "");
      List<Integer> ports = null;
      if (!portsStr.isEmpty()) {
        ports = new ArrayList<>();
        for (var p : portsStr.split("[,\\s]+")) {
          try {
            ports.add(Integer.parseInt(p.strip()));
          } catch (NumberFormatException ignored) {
          }
        }
        if (ports.isEmpty()) ports = null;
      }
      Map<String, String> env = null;
      if (ConsoleHelper.confirmNo("Add environment variables?")) {
        env = new LinkedHashMap<>();
        do {
          var kv = ConsoleHelper.promptRequired(out, ansi, "Environment variable as KEY=VALUE");
          var eqIdx = kv.indexOf('=');
          if (eqIdx > 0) {
            env.put(kv.substring(0, eqIdx), kv.substring(eqIdx + 1));
          }
        } while (ConsoleHelper.confirmNo("Add another env var?"));
      }
      List<String> volumes = null;
      if (ConsoleHelper.confirmNo("Add volumes?")) {
        volumes = new ArrayList<>();
        do {
          var vol =
              ConsoleHelper.promptRequired(
                  out, ansi, "Volume as name:path (e.g. mydata:/var/lib/data)");
          volumes.add(vol);
        } while (ConsoleHelper.confirmNo("Add another volume?"));
      }
      services.put(svcName, new ProjectDefinition.Service(image, ports, env, null, volumes));
    } while (ConsoleHelper.confirmNo("Add another custom service?"));
  }
}
