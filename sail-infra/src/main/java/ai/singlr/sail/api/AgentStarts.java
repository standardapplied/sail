/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.SessionLogin;
import ai.singlr.sail.engine.WorkspaceOwner;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.LoginStore;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Function;

/**
 * Whether an agent starts in a workspace, and with whose login: the one decision a terminal Create
 * of an agent and the route that says what can start in a workspace both make, each in the same
 * words and codes.
 */
final class AgentStarts {

  private AgentStarts() {}

  /**
   * Whose workspace {@code found} is for an agent start: its labelled person while they are active
   * here by the id its label stores; on a node ({@code keeper} its own person, null elsewhere) the
   * node's person for one no one is labelled for; null for one labelled for anyone else, so a node
   * never lends its person a workspace labelled for someone it does not know.
   */
  static String person(
      BoxInstances.Instance found, Function<String, WorkspaceOwner> owners, String keeper) {
    var labelled = found.key(BoxInstances.OWNER_KEY).filter(Strings::isNotBlank).isPresent();
    return Workspaces.ownerOf(found, owners).orElse(labelled ? null : keeper);
  }

  /**
   * Why an agent does not start in workspace {@code workspace}, {@code person}'s (null for no
   * one's), for {@code asker}: empty when it is the asker's own.
   */
  static Optional<ApiException> notTheirs(String workspace, String person, String asker) {
    if (person != null && person.equals(asker)) {
      return Optional.empty();
    }
    return Optional.of(
        new ApiException(
            ErrorCode.NOT_YOUR_WORKSPACE,
            person == null
                ? workspace + " is no one's workspace, so no agent starts in it."
                : workspace
                    + " is "
                    + person
                    + "'s workspace, so an agent starts in it only as "
                    + person
                    + ", with "
                    + person
                    + "'s login.",
            Remedy.of("Start the agent in a workspace of your own.")));
  }

  /**
   * Why a harness a workspace offers does not start ({@code why}), and the few words a list row
   * says of it ({@code unavailable}), declared beside the refusal it shortens: every refusal an
   * offer carries has both.
   */
  record OfferRefusal(ApiException why, String unavailable) {
    OfferRefusal {
      Objects.requireNonNull(why, "why");
      Objects.requireNonNull(unavailable, "unavailable");
    }
  }

  /**
   * Why {@code harness} does not start in a workspace of {@code config}'s project, "Not installed
   * in" it in a row's few words: empty when the project's agent installation lists it.
   */
  static Optional<OfferRefusal> notInstalled(ProjectDefinition config, Harness harness) {
    var installs =
        Optional.ofNullable(config.agent())
            .map(ProjectDefinition.Agent::installs)
            .orElse(List.of());
    if (installs.contains(harness.yamlName())) {
      return Optional.empty();
    }
    var project = config.name();
    var why =
        new ApiException(
            ErrorCode.HARNESS_NOT_INSTALLED,
            harness.displayName()
                + " is not installed in "
                + project
                + "'s workspaces; its agent installation lists "
                + (installs.isEmpty()
                    ? "none"
                    : String.join(
                        ", ",
                        installs.stream().map(Harnesses::of).map(Harness::displayName).toList()))
                + ".",
            Remedy.of(
                "An admin adds "
                    + harness.yamlName()
                    + " to "
                    + project
                    + "'s agent install list and builds its template again."));
    return Optional.of(new OfferRefusal(why, "Not installed in " + project));
  }

  /**
   * Why {@code harness}, which its project installs, does not start in a workspace that does not
   * hold it, one made from a template built before the project installed it: "Not in this
   * workspace" in a row's few words, the words a session's start says there ({@link
   * SessionLogin#notInstalled}).
   */
  static OfferRefusal notInWorkspace(Harness harness) {
    return new OfferRefusal(
        new ApiException(
            ErrorCode.HARNESS_NOT_INSTALLED,
            SessionLogin.notInstalled(harness.displayName()),
            Remedy.of(SessionLogin.START_ELSEWHERE)),
        "Not in this workspace");
  }

  /**
   * The default login of {@code person}, of FDE id {@code fdeId}, for {@code harness}, which an
   * agent session of it in workspace {@code workspace} starts signed in with.
   *
   * @throws ApiException {@link ErrorCode#LOGIN_NOT_STORED} with the remedy that stores one, or
   *     that makes one of their logins the default
   */
  static LoginStore.Login login(
      FdeStore fdes, String fdeId, String person, Harness harness, String workspace) {
    var cannot = "a " + harness.displayName() + " session cannot start in " + workspace;
    var stored = fdeId == null ? null : fdes.logins().defaultFor(fdeId, harness).orElse(null);
    if (stored != null) {
      return stored;
    }
    var others =
        fdeId == null
            ? List.<LoginStore.Row>of()
            : fdes.logins().list(fdeId).stream()
                .filter(row -> row.harness().equals(harness.yamlName()))
                .toList();
    throw others.isEmpty()
        ? noneStored(harness, person, cannot)
        : noDefault(harness, person, cannot, others);
  }

  private static ApiException noneStored(Harness harness, String owner, String cannot) {
    return new ApiException(
        ErrorCode.LOGIN_NOT_STORED,
        "No "
            + harness.displayName()
            + " login stored for "
            + (Strings.isBlank(owner) ? "this box's person" : owner)
            + ", so "
            + cannot
            + ".",
        howToStore(harness));
  }

  private static ApiException noDefault(
      Harness harness, String owner, String cannot, List<LoginStore.Row> others) {
    return new ApiException(
        ErrorCode.LOGIN_NOT_STORED,
        owner
            + " has no default "
            + harness.displayName()
            + " login, so "
            + cannot
            + "; stored: "
            + String.join(", ", others.stream().map(LoginStore.Row::name).toList())
            + ".",
        Remedy.of(
            "Choose one: ",
            Remedy.sail("agent login use", harness.yamlName(), others.getFirst().name()),
            "."));
  }

  private static Remedy howToStore(Harness harness) {
    return Remedy.of(
        harness.loginKinds().getFirst().howToMake(),
        ", then ",
        Remedy.sail("agent login", harness.yamlName()),
        ".");
  }
}
