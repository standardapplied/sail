/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.config;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.NameValidator;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.regex.Pattern;
import java.util.stream.Stream;

/**
 * A project's definition: what its container is made of and how its agents work, in named sections.
 * Each section is the unit of storage, editing, sync and merge ({@link Section}); {@link
 * ProjectDefinitionJson} is its one codec. Nothing personal is in it: the git identity and the key
 * a container trusts are this box's, read when a container is provisioned, and every agent, shell
 * and hook runs as {@link #USER}.
 */
public record ProjectDefinition(
    String name,
    String description,
    Resources resources,
    String image,
    List<String> packages,
    Runtimes runtimes,
    List<Repo> repos,
    Map<String, Service> services,
    Map<String, Process> processes,
    Agent agent) {

  /** The account every agent, shell and hook in a project's container runs as (uid 1000). */
  public static final String USER = "dev";

  /** The keys a definition holds: its name and one per {@link Section}. */
  static final List<String> KEYS =
      Stream.concat(Stream.of("name"), Arrays.stream(Section.values()).map(Section::key)).toList();

  private static final List<String> RETIRED_KEYS = List.of("pipeline");
  private static final List<String> RETIRED_AGENT_KEYS =
      List.of("guardrails", "notifications", "member", "budget");

  /** A definition's sections, each written and compared on its own. */
  public enum Section {
    DESCRIPTION("description"),
    IMAGE("image"),
    RESOURCES("resources"),
    RUNTIMES("runtimes"),
    REPOS("repos"),
    SERVICES("services"),
    PROCESSES("processes"),
    PACKAGES("packages"),
    AGENT("agent");

    private final String key;

    Section(String key) {
      this.key = key;
    }

    /** The section's key in a definition document, and its name on every door. */
    public String key() {
      return key;
    }

    /** The section a door names, or a refusal listing the ones there are. */
    public static Section of(String key) {
      for (var section : values()) {
        if (section.key.equals(key)) {
          return section;
        }
      }
      throw new IllegalArgumentException(
          "'"
              + key
              + "' is not a section of a project definition. The sections are: "
              + String.join(", ", Arrays.stream(values()).map(Section::key).toList())
              + ".");
    }
  }

  static ProjectDefinition fromMap(Map<String, Object> map) {
    var ignored = new ArrayList<String>();
    var active = stripRetired(map, RETIRED_KEYS, "", ignored);
    Fields.only(active, "", KEYS);
    var name = FieldsRefused.naming("name", () -> name(map));
    var resourcesRaw = Fields.map(map, "resources", "resources");
    var runtimesRaw = Fields.map(map, "runtimes", "runtimes");
    var reposRaw = Fields.list(map, "repos", "repos");
    var servicesRaw = Fields.map(map, "services", "services");
    var processesRaw = Fields.map(map, "processes", "processes");
    var agentRaw = Fields.map(map, "agent", "agent");
    var agent = agentRaw != null ? Agent.fromMap(agentRaw, ignored) : null;
    if (!ignored.isEmpty()) {
      System.err.println(
          "Project '"
              + name
              + "': ignoring retired definition keys ("
              + String.join(", ", ignored)
              + ").");
    }
    return new ProjectDefinition(
        name,
        Fields.text(map, "description", "description"),
        resourcesRaw != null ? Resources.fromMap(resourcesRaw) : null,
        Fields.text(map, "image", "image"),
        Fields.textList(map, "packages", "packages"),
        runtimesRaw != null ? Runtimes.fromMap(runtimesRaw) : null,
        reposRaw != null ? repos(reposRaw) : null,
        servicesRaw != null ? services(servicesRaw) : null,
        processesRaw != null ? processes(processesRaw) : null,
        agent);
  }

  private static Map<String, Object> stripRetired(
      Map<String, Object> map, List<String> retired, String prefix, List<String> ignored) {
    var found = false;
    for (var key : retired) {
      if (map.containsKey(key)) {
        ignored.add(prefix + key);
        found = true;
      }
    }
    if (!found) {
      return map;
    }
    var copy = new LinkedHashMap<>(map);
    retired.forEach(copy::remove);
    return copy;
  }

  private static String name(Map<String, Object> map) {
    var name = Fields.text(map, "name", "name");
    if (name == null) {
      throw new IllegalArgumentException("name is required: the project's name.");
    }
    NameValidator.requireValidProjectName(name);
    return name;
  }

  private static List<Repo> repos(List<Object> raw) {
    var repos = new ArrayList<Repo>();
    for (var i = 0; i < raw.size(); i++) {
      repos.add(Repo.fromMap(Fields.element(raw, i, "repos")));
    }
    return List.copyOf(repos);
  }

  private static Map<String, Service> services(Map<String, Object> raw) {
    var services = new LinkedHashMap<String, Service>();
    raw.forEach(
        (service, declared) ->
            services.put(
                service, Service.fromMap(service, Fields.asMap(declared, "services." + service))));
    return services;
  }

  private static Map<String, Process> processes(Map<String, Object> raw) {
    var processes = new LinkedHashMap<String, Process>();
    raw.forEach(
        (process, declared) ->
            processes.put(
                process, Process.fromMap(process, Fields.asMap(declared, "processes." + process))));
    return processes;
  }

  /**
   * This definition, refused unless it holds the rules a definition is written under and not read
   * under ({@link #requirePortsClaimedOnce}, {@link #requireOwnPaths}): one a release before a rule
   * stored, or a box on one syncs, stays readable, repairable and deletable.
   */
  public ProjectDefinition requireWritable() {
    return requireOwnPaths().requirePortsClaimedOnce();
  }

  /** What a repository's address with a user part in it is refused with. */
  public static final String USER_IN_ADDRESS =
      "A repository's address carries no user or token: Sail uses your own git sign-in.";

  private static final Pattern USER_INFO = Pattern.compile("^[a-zA-Z][a-zA-Z0-9+.-]*://[^/@]+@");

  /**
   * Refuses a repository whose address carries a user part ({@code https://user:token@host/}),
   * naming each one's row: every member of a channel reads its addresses, and a clone signs in with
   * its person's own git sign-in. Asked of what is written, never of what is read, so a definition
   * stored with one before still loads.
   */
  public ProjectDefinition requireNoUserInAddresses() {
    var fields = new LinkedHashMap<String, String>();
    if (repos != null) {
      for (var i = 0; i < repos.size(); i++) {
        if (USER_INFO.matcher(repos.get(i).url()).find()) {
          fields.put("repos[" + i + "].url", USER_IN_ADDRESS);
        }
      }
    }
    if (!fields.isEmpty()) {
      throw new FieldsRefused(USER_IN_ADDRESS, fields);
    }
    return this;
  }

  /**
   * Refuses repositories cloned to one path, or one listed before the repository whose path holds
   * it, naming each of their rows: the later clone would find a folder there and stop the build.
   */
  public ProjectDefinition requireOwnPaths() {
    var paths =
        repos == null
            ? List.<Path>of()
            : repos.stream().map(repo -> Path.of(repo.path()).normalize()).toList();
    var fields = new LinkedHashMap<String, String>();
    var sentences = new LinkedHashSet<String>();
    for (var i = 0; i < paths.size(); i++) {
      for (var j = i + 1; j < paths.size(); j++) {
        var clash = clash(paths.get(i), paths.get(j));
        if (clash != null) {
          sentences.add(clash);
          fields.putIfAbsent("repos[" + i + "].path", clash);
          fields.putIfAbsent("repos[" + j + "].path", clash);
        }
      }
    }
    if (!fields.isEmpty()) {
      throw new FieldsRefused(String.join(" ", sentences), fields);
    }
    return this;
  }

  /**
   * Why {@code earlier}, a repository listed before {@code later}, cannot be cloned beside it: one
   * path for both, or {@code earlier} inside {@code later}, whose clone would then find a folder
   * that is no checkout. A repository inside one listed before it is cloned into that checkout, a
   * nest a run branches in by its deepest repository, and is not refused.
   */
  private static String clash(Path earlier, Path later) {
    if (earlier.equals(later)) {
      return "More than one repository is cloned to " + earlier + ": give each its own path.";
    }
    if (earlier.startsWith(later)) {
      return earlier + " is listed before " + later + ", which holds it: list " + later + " first.";
    }
    return null;
  }

  /**
   * Refuses a definition where two processes, or a process and a service, claim one port: the
   * portal forwards a declared port to exactly one app. The one rule that spans sections, so a
   * definition is read without it: a sync merge of two boxes' sections, each sound alone, stays
   * readable and replicates, and the clash is refused where it is written and where it is served.
   */
  public ProjectDefinition requirePortsClaimedOnce() {
    var claimed = new LinkedHashMap<Integer, String>();
    if (services != null) {
      services.forEach(
          (service, declared) -> {
            if (declared != null && declared.ports() != null) {
              declared
                  .ports()
                  .forEach(port -> claimed.putIfAbsent(port, "service '" + service + "'"));
            }
          });
    }
    if (processes != null) {
      processes.forEach(
          (process, declared) -> {
            if (declared.port() == null) {
              return;
            }
            var other = claimed.putIfAbsent(declared.port(), "process '" + process + "'");
            if (other != null) {
              throw new IllegalArgumentException(
                  "Port "
                      + declared.port()
                      + " is claimed by both "
                      + other
                      + " and process '"
                      + process
                      + "'. Give one of them another port.");
            }
          });
    }
    return this;
  }

  /** This definition as its document's map, a key for each section it sets. */
  Map<String, Object> toMap() {
    var map = new LinkedHashMap<String, Object>();
    map.put("name", name);
    if (description != null) map.put("description", description);
    if (resources != null) map.put("resources", resources.toMap());
    if (image != null) map.put("image", image);
    if (packages != null) map.put("packages", packages);
    if (runtimes != null) map.put("runtimes", runtimes.toMap());
    if (repos != null) {
      map.put("repos", repos.stream().map(Repo::toMap).toList());
    }
    if (services != null) {
      var svcs = new LinkedHashMap<String, Object>();
      for (var entry : services.entrySet()) {
        svcs.put(entry.getKey(), entry.getValue().toMap());
      }
      map.put("services", svcs);
    }
    if (processes != null) {
      var procs = new LinkedHashMap<String, Object>();
      for (var entry : processes.entrySet()) {
        procs.put(entry.getKey(), entry.getValue().toMap());
      }
      map.put("processes", procs);
    }
    if (agent != null) map.put("agent", agent.toMap());
    return map;
  }

  /**
   * The size of everything a project runs in. Every way one is made, a stored definition, an API
   * write, a flag or a prompt, is checked here, so no value Incus would refuse on every container
   * reaches the catalog: {@code cpu} a count of cores from 1 to {@value #MAX_CPU}, {@code memory}
   * and {@code disk} a whole number of 1 or more and a unit Incus reads.
   */
  public record Resources(int cpu, String memory, String disk) {

    /** The most cores a project may name: more than any box sail runs on has. */
    public static final int MAX_CPU = 1024;

    /** A size as Incus reads one: a whole number, no leading zero, and one of its byte units. */
    private static final Pattern SIZE =
        Pattern.compile("[1-9][0-9]{0,8}(B|kB|MB|GB|TB|PB|EB|KiB|MiB|GiB|TiB|PiB|EiB)");

    public Resources {
      if (cpu < 1 || cpu > MAX_CPU) {
        throw new IllegalArgumentException(
            "resources.cpu must be a whole number of cores from 1 to "
                + MAX_CPU
                + ", such as 4; got "
                + cpu
                + ".");
      }
      requireSize("memory", memory, "8GB");
      requireSize("disk", disk, "50GB");
    }

    private static void requireSize(String field, String value, String example) {
      if (value == null || !SIZE.matcher(value).matches()) {
        throw new IllegalArgumentException(
            "resources."
                + field
                + " must be a size such as "
                + example
                + ": a whole number, 1 or more, and a unit (MB, GB, TB, MiB, GiB, TiB); got '"
                + value
                + "'.");
      }
    }

    static Resources fromMap(Map<String, Object> map) {
      Fields.only(map, "resources", List.of("cpu", "memory", "disk"));
      var cpu = Fields.integer(map, "cpu", "resources.cpu");
      if (cpu == null) {
        throw new IllegalArgumentException(
            "resources.cpu is required: a whole number of cores, 1 or more.");
      }
      return new Resources(cpu, size(map, "memory", "\"8GB\""), size(map, "disk", "\"50GB\""));
    }

    private static String size(Map<String, Object> map, String key, String example) {
      var value = map.get(key);
      if (!(value instanceof String) && !(value instanceof Integer)) {
        throw new IllegalArgumentException(
            "resources." + key + " is required: a size such as " + example + ".");
      }
      return normalizeSize(value);
    }

    public Map<String, Object> toMap() {
      var map = new LinkedHashMap<String, Object>();
      map.put("cpu", cpu);
      map.put("memory", memory);
      map.put("disk", disk);
      return map;
    }
  }

  /**
   * One runtime declared under {@code runtimes.<name>}: either an Ubuntu package ({@code apt}) or
   * an install script ({@code install}, optionally pinned by {@code version} and probed by {@code
   * check}).
   */
  public record Runtime(String apt, String version, String install, String check) {

    /** An apt-managed runtime installing the Debian/Ubuntu package {@code pkg}. */
    public static Runtime apt(String pkg) {
      return new Runtime(pkg, null, null, null);
    }

    /** A scripted runtime with optional {@code version} and {@code check} command. */
    public static Runtime script(String version, String install, String check) {
      return new Runtime(null, version, install, check);
    }

    /** Whether this runtime installs an Ubuntu package via apt rather than running a script. */
    public boolean isApt() {
      return apt != null;
    }

    static Runtime fromMap(String field, Map<String, Object> block) {
      Fields.only(block, field, List.of("apt", "install", "version", "check"));
      var apt = Fields.text(block, "apt", field + ".apt");
      var install = Fields.text(block, "install", field + ".install");
      if (apt != null && install != null) {
        throw new IllegalArgumentException(field + " cannot set both apt and install: choose one.");
      }
      if (apt == null && install == null) {
        throw new IllegalArgumentException(field + " must set apt or install.");
      }
      if (apt != null) {
        return parseApt(field, block, apt);
      }
      return parseScript(field, block, install);
    }

    private static Runtime parseApt(String field, Map<String, Object> block, String apt) {
      NameValidator.requireValidAptPackage(apt, field + ".apt");
      if (block.get("version") != null) {
        throw new IllegalArgumentException(
            field
                + ".version cannot be set with apt: Ubuntu's repository supplies the package"
                + " version.");
      }
      if (block.get("check") != null) {
        throw new IllegalArgumentException(
            field + ".check cannot be set with apt: dpkg checks whether the package is installed.");
      }
      return Runtime.apt(apt);
    }

    private static Runtime parseScript(String field, Map<String, Object> block, String install) {
      if (install.isBlank()) {
        throw new IllegalArgumentException(field + ".install must not be blank.");
      }
      var bytes = install.getBytes(StandardCharsets.UTF_8).length;
      if (bytes > Runtimes.MAX_INSTALL_SCRIPT_BYTES) {
        throw new IllegalArgumentException(
            field
                + ".install is "
                + bytes
                + " bytes; the limit is "
                + Runtimes.MAX_INSTALL_SCRIPT_BYTES
                + " bytes.");
      }
      var version = Runtimes.toVersionString(block.get("version"), field + ".version");
      if (version != null) {
        NameValidator.requireValidVersion(version, field + ".version");
      }
      var check = Fields.text(block, "check", field + ".check");
      if (check != null) {
        validateCheck(field + ".check", check);
      }
      return Runtime.script(version, install, check);
    }

    private static void validateCheck(String field, String check) {
      if (check.isBlank()) {
        throw new IllegalArgumentException(field + " must not be blank.");
      }
      if (check.length() > Runtimes.MAX_CHECK_LENGTH) {
        throw new IllegalArgumentException(
            field
                + " is "
                + check.length()
                + " characters; the limit is "
                + Runtimes.MAX_CHECK_LENGTH
                + ".");
      }
      if (check
          .codePoints()
          .anyMatch(cp -> Character.isISOControl(cp) || cp == '\u2028' || cp == '\u2029')) {
        throw new IllegalArgumentException(
            field + " must be one command line with no line breaks or control characters.");
      }
    }

    public Map<String, Object> toMap() {
      var map = new LinkedHashMap<String, Object>();
      if (apt != null) map.put("apt", apt);
      if (version != null) map.put("version", version);
      if (install != null) map.put("install", install);
      if (check != null) map.put("check", check);
      return map;
    }
  }

  /**
   * The runtimes declared for a project, in the order they run during provisioning. Every runtime
   * is an entry of {@link #entries}; reading an older stored definition whose {@code jdk}, {@code
   * node}, or {@code maven} key holds a scalar expands it via {@link RuntimeCatalog}.
   */
  public record Runtimes(Map<String, Runtime> entries) {

    /** The most runtimes a single project definition may declare. */
    public static final int MAX_RUNTIMES = 32;

    /** The largest UTF-8 byte length allowed for a runtime's {@code install} script. */
    public static final int MAX_INSTALL_SCRIPT_BYTES = 16 * 1024;

    /** The longest {@code check} command line allowed for a runtime. */
    public static final int MAX_CHECK_LENGTH = 1024;

    private static final List<String> LEGACY_SCALAR_KEYS = List.of("jdk", "node", "maven");

    public Runtimes {
      entries =
          entries == null || entries.isEmpty()
              ? Map.of()
              : Collections.unmodifiableMap(new LinkedHashMap<>(entries));
    }

    /** Whether no runtimes are declared. */
    public boolean isEmpty() {
      return entries.isEmpty();
    }

    static Runtimes fromMap(Map<String, Object> map) {
      if (map.size() > MAX_RUNTIMES) {
        throw new IllegalArgumentException(
            "runtimes has " + map.size() + " runtimes; the limit is " + MAX_RUNTIMES + ".");
      }
      var entries = new LinkedHashMap<String, Runtime>();
      for (var entry : map.entrySet()) {
        var key = entry.getKey();
        NameValidator.requireValidRuntimeName(key);
        var field = "runtimes." + key;
        var value = entry.getValue();
        if (value instanceof Map<?, ?>) {
          entries.put(key, Runtime.fromMap(field, Fields.asMap(value, field)));
        } else if (LEGACY_SCALAR_KEYS.contains(key)) {
          if (value == null) {
            continue;
          }
          entries.put(key, expandLegacyScalar(map, key, field, value));
        } else {
          throw new IllegalArgumentException(field + " takes apt or install.");
        }
      }
      return new Runtimes(entries);
    }

    private static Runtime expandLegacyScalar(
        Map<String, Object> map, String key, String field, Object value) {
      if ("jdk".equals(key)) {
        var jdk = Fields.integer(map, "jdk", "runtimes.jdk");
        if (jdk < 1) {
          throw new IllegalArgumentException(
              "runtimes.jdk must be a JDK major version such as 25, got: " + jdk);
        }
        return RuntimeCatalog.recipe(key, String.valueOf(jdk));
      }
      var version = toVersionString(value, field);
      NameValidator.requireValidVersion(version, field);
      return RuntimeCatalog.recipe(key, version);
    }

    public Map<String, Object> toMap() {
      var map = new LinkedHashMap<String, Object>();
      entries.forEach((name, runtime) -> map.put(name, runtime.toMap()));
      return map;
    }

    /** A version written as a number or as text, as text; null when unset. */
    static String toVersionString(Object val, String field) {
      return switch (val) {
        case null -> null;
        case Integer n -> String.valueOf(n);
        case Double d -> d % 1 == 0 ? String.valueOf(d.intValue()) : String.valueOf(d);
        case String s when !s.isBlank() -> s;
        default -> throw new IllegalArgumentException(field + " must be a version such as 24.");
      };
    }
  }

  /**
   * A source repository to clone into {@code ~/workspace/<path>}.
   *
   * @param forge {@code github} for a GitHub host that is not {@code github.com} (a GitHub
   *     Enterprise host), so the forge CLI is logged in for it; null otherwise
   */
  public record Repo(String url, String path, String branch, String forge) {

    /** The one forge a repo may be marked as: a GitHub host that is not {@code github.com}. */
    public static final String GITHUB = "github";

    private static final Pattern SCP_URL = Pattern.compile("^[^@/]+@([^:/]+):(.+)$");
    private static final Pattern SSH_URL =
        Pattern.compile("^ssh://(?:[^@/]+@)?([^:/]+)(?::\\d+)?/(.+)$");

    public Repo {
      if (forge != null && !forge.equals(GITHUB)) {
        throw new IllegalArgumentException(
            "repos[].forge must be '" + GITHUB + "' when set, got: " + forge);
      }
    }

    public Repo(String url, String path, String branch) {
      this(url, path, branch, null);
    }

    /** The path a repo is cloned to when none is named: its URL's last part, without .git. */
    public static String pathOf(String url) {
      var name = url.substring(url.lastIndexOf('/') + 1);
      return name.endsWith(".git") ? name.substring(0, name.length() - 4) : name;
    }

    static Repo fromMap(Map<String, Object> map) {
      Fields.only(map, "repos[]", List.of("url", "path", "branch", "forge"));
      var url = Fields.text(map, "url", "repos[].url");
      if (url == null) {
        throw new IllegalArgumentException("repos[].url is required: the repository to clone.");
      }
      requireHttps(url);
      NameValidator.requireValidGitUrl(url, "repos[].url");
      var path = Fields.text(map, "path", "repos[].path");
      if (path == null) {
        throw new IllegalArgumentException(
            "repos[].path is required: where it is cloned under the workspace.");
      }
      NameValidator.requireSafePath(path, "repos[].path");
      var branch = Fields.text(map, "branch", "repos[].branch");
      if (branch != null) {
        NameValidator.requireValidGitRef(branch, "repos[].branch");
      }
      return new Repo(url, path, branch, Fields.text(map, "forge", "repos[].forge"));
    }

    /**
     * Refuses a repository that is not cloned over https: sail clones with the box's forge token,
     * and a container holds no private key to clone over ssh with.
     */
    private static void requireHttps(String url) {
      if (url.startsWith("https://")) {
        return;
      }
      var https = httpsForm(url);
      throw new IllegalArgumentException(
          "repos[].url '"
              + url
              + "' is not an https URL: sail clones over https with the box's forge token."
              + (https == null ? " Use the repository's https URL." : " Use " + https + "."));
    }

    /** The https URL an ssh-style {@code url} names, or null when it names none. */
    private static String httpsForm(String url) {
      var scp = SCP_URL.matcher(url);
      if (scp.matches()) {
        return "https://" + scp.group(1) + "/" + scp.group(2);
      }
      var ssh = SSH_URL.matcher(url);
      return ssh.matches() ? "https://" + ssh.group(1) + "/" + ssh.group(2) : null;
    }

    public Map<String, Object> toMap() {
      var map = new LinkedHashMap<String, Object>();
      map.put("url", url);
      map.put("path", path);
      if (branch != null) map.put("branch", branch);
      if (forge != null) map.put("forge", forge);
      return map;
    }
  }

  public record Service(
      String image,
      List<Integer> ports,
      Map<String, String> environment,
      String command,
      List<String> volumes) {
    /** The service named {@code name} as {@code services.<name>} declares it, checked whole. */
    static Service fromMap(String name, Map<String, Object> map) {
      NameValidator.requireValidServiceName(name);
      var field = "services." + name;
      Fields.only(map, field, List.of("image", "ports", "environment", "command", "volumes"));
      var image = Fields.text(map, "image", field + ".image");
      if (Strings.isBlank(image)) {
        throw new IllegalArgumentException(field + ".image is required: the image it runs.");
      }
      return new Service(
          image,
          Fields.integerList(map, "ports", field + ".ports"),
          Fields.textMap(map, "environment", field + ".environment"),
          Fields.text(map, "command", field + ".command"),
          Fields.textList(map, "volumes", field + ".volumes"));
    }

    public Map<String, Object> toMap() {
      var map = new LinkedHashMap<String, Object>();
      map.put("image", image);
      if (ports != null) map.put("ports", ports);
      if (environment != null) map.put("environment", new LinkedHashMap<>(environment));
      if (command != null) map.put("command", command);
      if (volumes != null) map.put("volumes", volumes);
      return map;
    }
  }

  /**
   * An app the project runs in its container as the dev user, from its working directory.
   *
   * @param workdir relative to the workspace, {@code .} for the workspace itself; null for the
   *     first repo's path
   * @param port the port it listens on, which the portal forwards and opens; null for none
   * @param env what it adds to its environment, by name; empty for nothing
   */
  public record Process(String command, String workdir, Integer port, Map<String, String> env) {

    /** The lowest port a process may claim: below it a port needs root. */
    public static final int MIN_PORT = 1024;

    /** The highest port there is. */
    public static final int MAX_PORT = 65535;

    /** The workdir that is the workspace itself. */
    public static final String WORKSPACE = ".";

    private static final Pattern ENV_NAME = Pattern.compile("[A-Za-z_][A-Za-z0-9_]*");

    public Process {
      env = env == null ? Map.of() : Collections.unmodifiableMap(new LinkedHashMap<>(env));
    }

    /** The process named {@code name} as {@code processes.<name>} declares it, checked whole. */
    @SuppressWarnings("unchecked")
    static Process fromMap(String name, Map<String, Object> map) {
      NameValidator.requireValidProcessName(name);
      var field = "processes." + name;
      Fields.only(map, field, List.of("command", "workdir", "port", "env"));
      if (!(map.get("command") instanceof String command) || command.isBlank()) {
        throw new IllegalArgumentException(
            field + ".command is required: the command that starts it.");
      }
      var workdir = map.get("workdir");
      if (workdir != null && !(workdir instanceof String)) {
        throw new IllegalArgumentException(field + ".workdir must be text when set.");
      }
      if (workdir != null && !inWorkspace((String) workdir).isEmpty()) {
        NameValidator.requireSafePath(inWorkspace((String) workdir), field + ".workdir");
      }
      var port = map.get("port");
      if (port != null
          && (!(port instanceof Integer number) || number < MIN_PORT || number > MAX_PORT)) {
        throw new IllegalArgumentException(
            field
                + ".port must be a whole number from "
                + MIN_PORT
                + " to "
                + MAX_PORT
                + ", got: "
                + port);
      }
      var env = new LinkedHashMap<String, String>();
      var envRaw = map.get("env");
      if (envRaw != null && !(envRaw instanceof Map<?, ?>)) {
        throw new IllegalArgumentException(field + ".env must be a map of names to values.");
      }
      if (envRaw != null) {
        for (var entry : ((Map<Object, Object>) envRaw).entrySet()) {
          if (!(entry.getKey() instanceof String key) || !ENV_NAME.matcher(key).matches()) {
            throw new IllegalArgumentException(
                field
                    + ".env has the name '"
                    + entry.getKey()
                    + "'; a name is letters, digits and _, not starting with a digit.");
          }
          if (entry.getValue() == null
              || entry.getValue() instanceof Map
              || entry.getValue() instanceof List) {
            throw new IllegalArgumentException(field + ".env." + key + " must be a single value.");
          }
          env.put(key, String.valueOf(entry.getValue()));
        }
      }
      return new Process(command, (String) workdir, (Integer) port, env);
    }

    /**
     * The path {@code workdir} names under the workspace, without the {@code ./} it may start with;
     * empty for the workspace itself.
     */
    public static String inWorkspace(String workdir) {
      var path = workdir.replaceFirst("^(\\./)+", "");
      return WORKSPACE.equals(path) ? "" : path;
    }

    public Map<String, Object> toMap() {
      var map = new LinkedHashMap<String, Object>();
      if (command != null) map.put("command", command);
      if (workdir != null) map.put("workdir", workdir);
      if (port != null) map.put("port", port);
      if (!env.isEmpty()) map.put("env", new LinkedHashMap<>(env));
      return map;
    }
  }

  /** How the project's agents work: the harness, its branches and what it installs. */
  public record Agent(
      String type,
      boolean autoBranch,
      String branchPrefix,
      List<String> install,
      Map<String, String> config) {

    /**
     * The branch prefix a definition means when it names none: what {@code project create} writes.
     */
    public static final String DEFAULT_BRANCH_PREFIX = "agent/";

    private static final boolean DEFAULT_AUTO_BRANCH = true;

    /**
     * The agent section {@code project create} writes for {@code type}: branches under {@link
     * #DEFAULT_BRANCH_PREFIX}, the values a definition that leaves out {@code auto_branch} or
     * {@code branch_prefix} also means.
     */
    public static Agent created(String type, List<String> install) {
      return new Agent(type, DEFAULT_AUTO_BRANCH, DEFAULT_BRANCH_PREFIX, install, null);
    }

    static Agent fromMap(Map<String, Object> map, List<String> ignored) {
      var active = stripRetired(map, RETIRED_AGENT_KEYS, "agent.", ignored);
      Fields.only(
          active, "agent", List.of("type", "auto_branch", "branch_prefix", "install", "config"));
      return new Agent(
          Fields.text(map, "type", "agent.type"),
          Fields.bool(map, "auto_branch", "agent.auto_branch", DEFAULT_AUTO_BRANCH),
          Objects.requireNonNullElse(
              Fields.text(map, "branch_prefix", "agent.branch_prefix"), DEFAULT_BRANCH_PREFIX),
          Fields.textList(map, "install", "agent.install"),
          Fields.textMap(map, "config", "agent.config"));
    }

    /** The harnesses the project installs: {@code install}, else {@code type}. */
    public List<String> installs() {
      if (install != null && !install.isEmpty()) {
        return install.stream().distinct().toList();
      }
      return type != null ? List.of(type) : List.of();
    }

    public Map<String, Object> toMap() {
      var map = new LinkedHashMap<String, Object>();
      map.put("type", type);
      map.put("auto_branch", autoBranch);
      if (branchPrefix != null) map.put("branch_prefix", branchPrefix);
      if (install != null) map.put("install", new ArrayList<>(install));
      if (config != null) map.put("config", new LinkedHashMap<>(config));
      return map;
    }
  }

  /** This definition with {@code runtimes} as its runtimes section. */
  public ProjectDefinition withRuntimes(Runtimes runtimes) {
    return new ProjectDefinition(
        name, description, resources, image, packages, runtimes, repos, services, processes, agent);
  }

  /** This definition with {@code services} as its services section. */
  public ProjectDefinition withServices(Map<String, Service> services) {
    return new ProjectDefinition(
        name, description, resources, image, packages, runtimes, repos, services, processes, agent);
  }

  /** This definition with {@code repos} as its repos section. */
  public ProjectDefinition withRepos(List<Repo> repos) {
    return new ProjectDefinition(
        name, description, resources, image, packages, runtimes, repos, services, processes, agent);
  }

  /** This definition under the name {@code name}, every section as it is. */
  public ProjectDefinition withName(String name) {
    return new ProjectDefinition(
        name, description, resources, image, packages, runtimes, repos, services, processes, agent);
  }

  /** This definition with {@code resources} as its resources section. */
  public ProjectDefinition withResources(Resources resources) {
    return new ProjectDefinition(
        name, description, resources, image, packages, runtimes, repos, services, processes, agent);
  }

  /** Returns absolute repo paths inside the container for the configured repos. */
  public List<String> repoPaths() {
    var base = "/home/" + USER + "/workspace";
    if (repos != null && !repos.isEmpty()) {
      return repos.stream().map(r -> base + "/" + r.path()).toList();
    }
    return List.of(base);
  }

  /** A size as a definition holds it: {@code 4} and {@code "4 GB"} are {@code "4GB"}. */
  public static String normalizeSize(Object val) {
    var s = String.valueOf(val).strip().replaceAll("\\s+", "");
    if (s.matches("^\\d+$")) {
      return s + "GB";
    }
    return s;
  }
}
