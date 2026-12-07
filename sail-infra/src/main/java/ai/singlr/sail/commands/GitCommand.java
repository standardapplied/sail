/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.api.SailApiClient;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.store.LoginStore;
import java.util.LinkedHashMap;
import java.util.Map;
import picocli.CommandLine;
import picocli.CommandLine.Command;
import picocli.CommandLine.Mixin;
import picocli.CommandLine.Option;
import picocli.CommandLine.Parameters;

/**
 * {@code sail git login}: a git token is a login of {@value LoginStore#GIT} named by its host, kept
 * and served by the login doors; these verbs are {@code sail agent login}'s calls under the name a
 * person looks for. {@code sail git email}: the email a person's workspaces of one project commit
 * with.
 */
@Command(
    name = "git",
    description =
        "Keep the git tokens your workspaces fetch, push and open pull requests with, and the"
            + " email they commit with.",
    mixinStandardHelpOptions = true,
    subcommands = {GitCommand.Login.class, GitCommand.Email.class})
public final class GitCommand implements Runnable {

  @Override
  public void run() {
    CommandLine.usage(this, System.out);
  }

  /** {@code sail git login <host>}: stores a token, read from stdin and echoed nowhere. */
  @Command(
      name = "login",
      description = "Store a git token for a forge host, read from stdin; list or remove tokens.",
      mixinStandardHelpOptions = true,
      subcommands = {Login.ListTokens.class, Login.Remove.class})
  static final class Login implements Runnable {

    @Parameters(index = "0", arity = "0..1", description = "The forge host, e.g. github.com.")
    private String host;

    @Option(names = "--json", description = "Output in JSON format.")
    private boolean json;

    @Mixin private ConnectionOptions connection;

    @Override
    public void run() {
      if (host == null) {
        CommandLine.usage(this, System.out);
        return;
      }
      CliCommand.run(json, this::execute);
    }

    private void execute() throws Exception {
      var named = LoginStore.requireHost(host);
      var value = AgentLoginCommand.read(named + " token", "git token", null);
      AgentLoginCommand.change(
          connection,
          json,
          "Stored",
          client ->
              client.put(
                  "/v1/logins/" + LoginStore.GIT + "/" + named,
                  Map.of("kind", "token", "value", value)));
    }

    /** {@code sail git login list}: your git tokens, or {@code --fde}'s, never a value. */
    @Command(
        name = "list",
        description = "List your git tokens by host, or another person's (--fde, admins).",
        mixinStandardHelpOptions = true)
    static final class ListTokens implements Runnable {

      @Option(names = "--fde", description = "Whose tokens to list (admins).")
      private String fde;

      @Option(names = "--json", description = "Output in JSON format.")
      private boolean json;

      @Mixin private ConnectionOptions connection;

      @Override
      public void run() {
        CliCommand.run(
            json,
            () ->
                AgentLoginCommand.list(
                    connection,
                    fde,
                    json,
                    login -> LoginStore.GIT.equals(login.get("harness")),
                    "git tokens"));
      }
    }

    /** {@code sail git login remove <host>}: yours, or {@code --fde}'s for an admin. */
    @Command(
        name = "remove",
        description = "Remove your git token for a host, or another person's (--fde, admins).",
        mixinStandardHelpOptions = true)
    static final class Remove implements Runnable {

      @Parameters(index = "0", description = "The forge host, e.g. github.com.")
      private String host;

      @Option(names = "--fde", description = "Whose token to remove (admins).")
      private String fde;

      @Option(names = "--json", description = "Output in JSON format.")
      private boolean json;

      @Mixin private ConnectionOptions connection;

      @Override
      public void run() {
        CliCommand.run(
            json,
            () ->
                AgentLoginCommand.change(
                    connection,
                    json,
                    "Removed",
                    client ->
                        client.delete(
                            "/v1/logins/"
                                + LoginStore.GIT
                                + "/"
                                + LoginStore.requireHost(host)
                                + AgentLoginCommand.person(fde))));
      }
    }
  }

  /**
   * {@code sail git email <project> [<email>]}: reads, sets or ({@code --clear}) clears the email
   * the caller's workspaces of one project commit with, where a forge takes only its own domain's.
   */
  @Command(
      name = "email",
      description =
          "Show the email your workspaces of a project commit with, set one for that project, or"
              + " go back to your roster email (--clear).",
      mixinStandardHelpOptions = true)
  static final class Email implements Runnable {

    @Parameters(index = "0", description = "The project.")
    private String project;

    @Parameters(index = "1", arity = "0..1", description = "The email to commit with in it.")
    private String email;

    @Option(names = "--clear", description = "Commit with your roster email in it again.")
    private boolean clear;

    @Option(names = "--json", description = "Output in JSON format.")
    private boolean json;

    @Mixin private ConnectionOptions connection;

    @Override
    public void run() {
      CliCommand.run(json, this::execute);
    }

    private void execute() throws Exception {
      if (clear && email != null) {
        throw new CliCommand.Refused("Give an email or --clear, not both.");
      }
      NameValidator.requireValidProjectName(project);
      if (email != null) {
        NameValidator.requireValidCommitEmail(email);
      }
      var path = "/v1/projects/" + project + "/commit-email";
      var config = connection.resolve();
      try (var client = new SailApiClient(config.serverUrl(), config.token())) {
        var now =
            clear
                ? client.delete(path)
                : email == null ? client.get(path) : client.put(path, Map.of("email", email));
        System.out.println(json ? YamlUtil.dumpJson(new LinkedHashMap<>(now)) : said(now));
      }
    }

    private String said(Map<String, Object> now) {
      if (now.get("email") == null) {
        return "  "
            + project
            + ": no email. The roster holds none for you, and none is set for it.";
      }
      var whose = Boolean.TRUE.equals(now.get("override")) ? "set for it" : "your roster email";
      var line = "  " + project + ": " + now.get("email") + " (" + whose + ")";
      return email == null && !clear
          ? line
          : line + "\n  Your workspaces of " + project + " commit with it from their next start.";
    }
  }
}
