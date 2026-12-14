/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.access;

import static ai.singlr.sail.access.AccessTest.Outcome.ADMIN_ONLY;
import static ai.singlr.sail.access.AccessTest.Outcome.ALLOWED;
import static ai.singlr.sail.access.AccessTest.Outcome.LANE;
import static ai.singlr.sail.access.AccessTest.Outcome.OWNED;
import static ai.singlr.sail.access.AccessTest.Outcome.OWN_WORK;
import static ai.singlr.sail.access.AccessTest.Outcome.READ_ONLY;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Actors;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import java.util.ArrayList;
import java.util.EnumSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.TimeUnit;
import java.util.function.Function;
import java.util.stream.Collectors;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.MethodSource;

/**
 * A1, A4 and A12: every action, asked by every kind of principal on every lane a person or an agent
 * comes in by, inside and outside its scope, on work it owns and work it does not, gets today's
 * answer, and every refusal names its fix. {@link Actors#OWNER} owns the {@code own} resource of
 * each row and {@link Actors#OTHER} the {@code others} one; both are filed under {@code acme}.
 */
class AccessTest {

  private static final String READ_ONLY_FIX = "Ask an admin for a member or admin credential.";
  private static final String LANE_FIX = "Only an operator lane (CLI or API token) may do this.";
  private static final String PASSKEYS_LANE_FIX = "Only their person may.";
  private static final String DRAFT_IT =
      "An agent acts only on the work sail launched it for; draft a follow-up spec for anything"
          + " else.";
  private static final String FROM_OUTSIDE =
      "Do it from outside the container: with sail on the host, or in Mast.";

  private static final Resource SPEC_ADA = Resources.spec("auth", "acme", "ada", "ada");
  private static final Resource SPEC_BOB = Resources.spec("auth", "acme", "bob", "bob");
  private static final Resource UNASSIGNED_ADA = Resources.spec("auth", "acme", null, "ada");
  private static final Resource UNASSIGNED_BOB = Resources.spec("auth", "acme", null, "bob");
  private static final Resource LOBBY = Resources.conversation("lobby", "acme", List.of("ada"));
  private static final Resource DEN = Resources.conversation("den", "acme", List.of("bob"));
  private static final Resource REVIEW_ADA = Resources.review("rev-1", "acme", "auth", "ada");
  private static final Resource REVIEW_BOB = Resources.review("rev-1", "acme", "auth", "bob");
  private static final Resource RUN_ADA =
      Resources.run(Actors.RUN, "acme", "ada", "auth", "ada", spec -> Optional.of("ada"));
  private static final Resource RUN_BOB =
      Resources.run(Actors.OTHER_RUN, "acme", "bob", "auth", "bob", spec -> Optional.of("bob"));
  private static final Resource PROJECT_ADA = Resources.project("acme", "ada");
  private static final Resource PROJECT_BOB = Resources.project("acme", "bob");
  private static final Resource BOX_ADA = Resources.box("ada");
  private static final Resource BOX_BOB = Resources.box("bob");
  private static final Resource PEOPLE = Resources.people();

  private static final Refusal SPEC_NOT_OWNER =
      refusal(
          Refusal.Kind.NOT_OWNER,
          "Spec 'auth' is assigned to 'bob', not you.",
          "Ask bob to make this change, or have an admin do it.");
  private static final Refusal SPEC_NOT_DISPATCHER =
      refusal(
          Refusal.Kind.NOT_OWNER,
          "Spec 'auth' is assigned to 'bob', not you.",
          "Ask bob to dispatch it, or have an admin reassign it before dispatching.");
  private static final Refusal RUN_NOT_OWNER =
      refusal(
          Refusal.Kind.NOT_OWNER,
          "Run " + Actors.OTHER_RUN + " belongs to spec 'auth', owned by 'bob', not you.",
          "Only bob or an admin may access this run.");

  /** What a column answers, on the resource its row's owner owns and on the other's. */
  enum Outcome {
    /** Allowed on both. */
    ALLOWED,
    /** Allowed on its own resource, refused on the other's with the row's refusal. */
    OWNED,
    /** Allowed on its own work, refused on the other's as outside its work. */
    OWN_WORK,
    /** Refused on both: read-only. */
    READ_ONLY,
    /** Refused on both with the row's admin-only refusal. */
    ADMIN_ONLY,
    /** Refused on both: the agent's lane may never. */
    LANE
  }

  /**
   * One action's expected answers, a column each in {@link Policy.Column} order up to the room
   * agent, then the in-container credential of a viewer, a member and an admin: {@code act} is how
   * its refusals word it, {@code refusal} its admin-only refusal or its refusal of the other's
   * resource, {@code outsideWork} an agent's refusal of work not its own, and {@code fromOutside}
   * the fix the in-container credential is refused it with.
   */
  record Expected(
      Action action,
      Resource own,
      Resource others,
      String act,
      List<Outcome> outcomes,
      Refusal refusal,
      Function<Actor, Refusal> outsideWork,
      String fromOutside) {

    /** An action the in-container credential is told to take outside it, naming no command. */
    Expected(
        Action action,
        Resource own,
        Resource others,
        String act,
        List<Outcome> outcomes,
        Refusal refusal,
        Function<Actor, Refusal> outsideWork) {
      this(action, own, others, act, outcomes, refusal, outsideWork, FROM_OUTSIDE);
    }
  }

  record Case(String name, Actor actor, Action action, Resource resource, Decision expected) {
    @Override
    public String toString() {
      return name;
    }
  }

  private static final List<Expected> EXPECTED =
      List.of(
          new Expected(
              Action.READ,
              SPEC_ADA,
              SPEC_BOB,
              "read specs",
              List.of(ALLOWED, ALLOWED, ALLOWED, ALLOWED, ALLOWED, ALLOWED, ALLOWED, ALLOWED),
              null,
              null),
          new Expected(
              Action.READ_DEFINITION,
              PROJECT_ADA,
              PROJECT_BOB,
              "read a project's definition, which holds its services' secrets",
              List.of(READ_ONLY, ALLOWED, ALLOWED, ALLOWED, READ_ONLY, READ_ONLY, ALLOWED, ALLOWED),
              null,
              null),
          new Expected(
              Action.POST,
              LOBBY,
              DEN,
              "post in rooms",
              List.of(READ_ONLY, ALLOWED, ALLOWED, OWN_WORK, OWN_WORK, READ_ONLY, ALLOWED, ALLOWED),
              null,
              actor ->
                  refusal(
                      Refusal.Kind.NOT_OWNER,
                      "'" + actor.handle() + "' may post only in its own work, not in 'den'.",
                      DRAFT_IT)),
          new Expected(
              Action.CREATE,
              SPEC_ADA,
              SPEC_BOB,
              "create specs",
              List.of(READ_ONLY, ALLOWED, ALLOWED, ALLOWED, READ_ONLY, READ_ONLY, ALLOWED, ALLOWED),
              null,
              null),
          new Expected(
              Action.CHANGE,
              SPEC_ADA,
              SPEC_BOB,
              "change specs",
              List.of(READ_ONLY, OWNED, ALLOWED, OWNED, READ_ONLY, READ_ONLY, OWNED, ALLOWED),
              SPEC_NOT_OWNER,
              null),
          new Expected(
              Action.CLAIM,
              UNASSIGNED_ADA,
              UNASSIGNED_BOB,
              "claim specs",
              List.of(READ_ONLY, ALLOWED, ALLOWED, LANE, READ_ONLY, READ_ONLY, ALLOWED, ALLOWED),
              null,
              null),
          new Expected(
              Action.ASSIGN,
              SPEC_BOB,
              SPEC_BOB,
              "assign specs",
              List.of(
                  READ_ONLY,
                  ADMIN_ONLY,
                  ALLOWED,
                  ADMIN_ONLY,
                  READ_ONLY,
                  READ_ONLY,
                  ADMIN_ONLY,
                  LANE),
              refusal(
                  Refusal.Kind.ADMIN_ONLY,
                  "Reassigning spec 'auth' moves work between FDEs and is an admin-only action"
                      + " (currently 'bob').",
                  "Ask an admin to reassign it. You may grab a spec only while it is unassigned."),
              null,
              "Do it from outside the container: with sail on the host, or in Mast."),
          new Expected(
              Action.APPROVE,
              REVIEW_ADA,
              REVIEW_BOB,
              "approve reviews",
              List.of(READ_ONLY, OWNED, ALLOWED, LANE, READ_ONLY, READ_ONLY, LANE, LANE),
              refusal(
                  Refusal.Kind.NOT_OWNER,
                  "Review rev-1 is for spec 'auth', owned by 'bob', not you.",
                  "Only bob or an admin may approve or dismiss it."),
              null),
          new Expected(
              Action.DISPATCH,
              SPEC_ADA,
              SPEC_BOB,
              "dispatch specs",
              List.of(READ_ONLY, OWNED, ALLOWED, LANE, READ_ONLY, READ_ONLY, LANE, LANE),
              SPEC_NOT_DISPATCHER,
              null),
          new Expected(
              Action.OPERATE_RUN,
              RUN_ADA,
              RUN_BOB,
              "stop or attach to runs or read their logs",
              List.of(READ_ONLY, OWNED, ALLOWED, LANE, READ_ONLY, READ_ONLY, LANE, LANE),
              RUN_NOT_OWNER,
              null),
          new Expected(
              Action.NARRATE,
              RUN_ADA,
              RUN_BOB,
              "narrate runs",
              List.of(READ_ONLY, OWNED, ALLOWED, OWN_WORK, OWN_WORK, READ_ONLY, LANE, LANE),
              RUN_NOT_OWNER,
              actor ->
                  refusal(
                      Refusal.Kind.NOT_OWNER,
                      "'"
                          + actor.handle()
                          + "' may narrate only its own work, not run '"
                          + Actors.OTHER_RUN
                          + "'.",
                      "An agent acts only on the work sail launched it for.")),
          new Expected(
              Action.SHARE,
              PROJECT_ADA,
              PROJECT_BOB,
              "share files and skills in projects",
              List.of(READ_ONLY, ALLOWED, ALLOWED, LANE, READ_ONLY, READ_ONLY, LANE, LANE),
              null,
              null,
              "Do it from outside the container: 'sail project skills add --container <folder> -p"
                  + " acme' or 'sail project skills rm <skill> -p acme' on the host, or Mast."),
          new Expected(
              Action.SERVE,
              PROJECT_ADA,
              PROJECT_BOB,
              "start or stop a project's processes",
              List.of(READ_ONLY, ALLOWED, ALLOWED, ALLOWED, READ_ONLY, READ_ONLY, ALLOWED, ALLOWED),
              null,
              null),
          new Expected(
              Action.RESTORE,
              PROJECT_ADA,
              PROJECT_BOB,
              "restore or delete snapshots",
              List.of(READ_ONLY, ALLOWED, ALLOWED, LANE, READ_ONLY, READ_ONLY, LANE, LANE),
              null,
              null),
          new Expected(
              Action.CONFIGURE,
              PROJECT_ADA,
              PROJECT_BOB,
              "configure projects",
              List.of(READ_ONLY, ALLOWED, ALLOWED, LANE, READ_ONLY, READ_ONLY, LANE, LANE),
              null,
              null),
          new Expected(
              Action.PRUNE,
              SPEC_ADA,
              SPEC_BOB,
              "prune specs",
              List.of(READ_ONLY, OWNED, ALLOWED, LANE, READ_ONLY, READ_ONLY, LANE, LANE),
              SPEC_NOT_OWNER,
              null),
          new Expected(
              Action.PURGE,
              PROJECT_BOB,
              PROJECT_BOB,
              "purge projects",
              List.of(
                  READ_ONLY,
                  ADMIN_ONLY,
                  ALLOWED,
                  ADMIN_ONLY,
                  READ_ONLY,
                  READ_ONLY,
                  ADMIN_ONLY,
                  LANE),
              new Refusal(
                  Refusal.Kind.ADMIN_ONLY,
                  "Only an admin may erase the name of project 'acme' everywhere, as purging or"
                      + " renaming it does.",
                  "Ask an admin to do it."),
              null),
          new Expected(
              Action.MANAGE_PEOPLE,
              PEOPLE,
              PEOPLE,
              "manage people",
              List.of(
                  READ_ONLY,
                  ADMIN_ONLY,
                  ALLOWED,
                  ADMIN_ONLY,
                  READ_ONLY,
                  READ_ONLY,
                  ADMIN_ONLY,
                  LANE),
              refusal(
                  Refusal.Kind.ADMIN_ONLY,
                  "Only an admin may manage people.",
                  "Ask an admin to do it."),
              null),
          new Expected(
              Action.KEEP_LOGINS,
              PEOPLE,
              PEOPLE,
              "keep harness logins and git tokens",
              List.of(ALLOWED, ALLOWED, ALLOWED, LANE, LANE, LANE, LANE, LANE),
              null,
              null,
              "Do it from outside the container: 'sail agent login <harness>' or 'sail git login"
                  + " <host>' on the host, or Mast."),
          new Expected(
              Action.KEEP_PASSKEYS,
              PEOPLE,
              PEOPLE,
              "keep passkeys",
              List.of(ALLOWED, ALLOWED, ALLOWED, LANE, LANE, LANE, LANE, LANE),
              null,
              null,
              "Do it from outside the container: with sail on the host, or in Mast."),
          new Expected(
              Action.KEEP_PREFERENCES,
              PEOPLE,
              PEOPLE,
              "keep preferences",
              List.of(ALLOWED, ALLOWED, ALLOWED, LANE, LANE, LANE, LANE, LANE),
              null,
              null,
              "Do it from outside the container: with sail on the host, or in Mast."),
          new Expected(
              Action.OPERATE_BOX,
              BOX_ADA,
              BOX_BOB,
              "operate boxes",
              List.of(OWNED, OWNED, ALLOWED, LANE, LANE, LANE, LANE, LANE),
              refusal(
                  Refusal.Kind.NOT_OWNER,
                  "Box 'bob' belongs to 'bob', not you.",
                  "Ask bob to operate it, or have an admin do it."),
              null));

  /** The principals of each column, on every lane its kind comes in by. */
  private static final List<List<Actor>> COLUMNS =
      List.of(
          List.of(Actors.VIEWER, Actors.VIEWER_SYNC),
          List.of(Actors.OWNER_API, Actors.OWNER_CLI, Actors.OWNER_SYNC),
          List.of(Actors.ADMIN, Actors.ADMIN_SYNC),
          List.of(Actors.AGENT),
          List.of(Actors.ROOM),
          List.of(Actors.VIEWER_IN_CONTAINER),
          List.of(Actors.OWNER_IN_CONTAINER),
          List.of(Actors.ADMIN_IN_CONTAINER));

  private static final Map<String, ProjectScope> SCOPES =
      Map.of(
          "every project", ProjectScope.all(),
          "acme granted", ProjectScope.of(List.of("acme")),
          "only beta", ProjectScope.of(List.of("beta")));

  static Stream<Case> matrix() {
    var cases = new ArrayList<Case>();
    for (var row : EXPECTED) {
      for (var column = 0; column < COLUMNS.size(); column++) {
        for (var principal : COLUMNS.get(column)) {
          for (var scope : SCOPES.entrySet()) {
            var actor = principal.withScope(scope.getValue());
            var outcome = row.outcomes().get(column);
            add(cases, row, actor, scope.getKey(), "own", row.own(), outcome);
            add(cases, row, actor, scope.getKey(), "others'", row.others(), outcome);
          }
        }
      }
      for (var sail : List.of(Actors.MAIN, Actors.SYSTEM)) {
        for (var resource : List.of(row.own(), row.others())) {
          var actor = sail.withScope(ProjectScope.of(List.of()));
          cases.add(
              new Case(
                  row.action() + " by " + sail.lane() + " seeing nothing",
                  actor,
                  row.action(),
                  resource,
                  new Decision.Allowed()));
        }
      }
    }
    return cases.stream();
  }

  @ParameterizedTest(name = "{0}")
  @MethodSource("matrix")
  void everyActionGetsTodaysAnswerFromEveryPrincipal(Case c) {
    assertEquals(c.expected(), Access.decide(c.actor(), c.action(), c.resource()));
  }

  @Test
  void everyRefusalNamesItsFix() {
    var principals =
        List.of(
            Actors.ADMIN,
            Actors.OWNER_API,
            Actors.OTHER_API,
            Actors.VIEWER,
            Actors.MACHINE,
            Actors.AGENT,
            Actors.OTHERS_AGENT,
            Actors.ROOM,
            Actors.OWNER_SYNC,
            Actors.VIEWER_SYNC,
            Actors.VIEWER_IN_CONTAINER,
            Actors.OWNER_IN_CONTAINER,
            Actors.ADMIN_IN_CONTAINER,
            new Actor(Actors.AGENT_HANDLE, Role.VIEWER, Actor.Lane.AGENT, Actors.OWNER));
    var kinds = EnumSet.noneOf(Refusal.Kind.class);
    for (var row : EXPECTED) {
      for (var principal : principals) {
        for (var resource : List.of(row.own(), row.others())) {
          if (Access.decide(principal, row.action(), resource)
              instanceof Decision.Refused(var refusal)) {
            kinds.add(refusal.kind());
            assertFalse(Strings.isBlank(refusal.message()), row.action() + " " + principal);
            assertFalse(refusal.fix().isEmpty(), row.action() + " " + principal);
          }
        }
      }
    }
    assertEquals(
        EnumSet.of(
            Refusal.Kind.READ_ONLY,
            Refusal.Kind.ADMIN_ONLY,
            Refusal.Kind.LANE_FORBIDDEN,
            Refusal.Kind.NOT_OWNER),
        kinds);
  }

  @Test
  void aSpecBornInARoomTakesThatRoomsOwnersToBeCreatedOrClaimed() {
    var inDen = Resources.bornIn(Resources.spec("brief", "acme", null, "ada"), DEN);
    var seated = "'den' belongs to bob: only bob or an admin may start work there, not you.";

    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER, seated, "Ask bob to create it there, or have an admin do it."),
        Access.decide(Actors.OWNER_API, Action.CREATE, inDen));
    assertEquals(
        refused(Refusal.Kind.ADMIN_ONLY, seated, "Ask an admin to assign it to you."),
        Access.decide(Actors.OWNER_API, Action.CLAIM, inDen));
    assertEquals(new Decision.Allowed(), Access.decide(Actors.OWNER_API, Action.CHANGE, inDen));
    assertEquals(new Decision.Allowed(), Access.decide(Actors.ADMIN, Action.CLAIM, inDen));
    assertEquals(new Decision.Allowed(), Access.decide(Actors.OTHER_API, Action.CLAIM, inDen));
    assertEquals(
        new Decision.Allowed(),
        Access.decide(Actors.OWNER_API, Action.CREATE, Resources.bornIn(inDen, LOBBY)));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "No one owns 'den' yet, so only an admin may start work there.",
            "Have an admin create or assign the spec."),
        Access.decide(
            Actors.OWNER_API,
            Action.CREATE,
            Resources.bornIn(inDen, Resources.conversation("den", "acme", List.of()))));
  }

  @Test
  void anAssignedSpecIsDispatchedByItsAssigneeOrAnAdminWhereverItWasBorn() {
    var inDen = Resources.bornIn(Resources.spec("brief", "acme", "ada", "ada"), DEN);
    var dispatched = Resources.spec("auth", "acme", "ada", "bob");

    assertEquals(new Decision.Allowed(), Access.decide(Actors.OWNER_API, Action.DISPATCH, inDen));
    assertEquals(
        new Decision.Allowed(), Access.decide(Actors.OWNER_API, Action.DISPATCH, dispatched));
    assertEquals(new Decision.Allowed(), Access.decide(Actors.ADMIN, Action.DISPATCH, dispatched));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Spec 'auth' is assigned to 'ada', not you.",
            "Ask ada to dispatch it, or have an admin reassign it before dispatching."),
        Access.decide(Actors.OTHER_API, Action.DISPATCH, dispatched));
  }

  @Test
  void whatNoOneHereCanOwnIsSailsAndAnAdminsToWriteAndRefusedByItsFactForEveryoneElse() {
    var fact = Refusal.noConversation("ghost");

    for (var overrules : List.of(Actors.SYSTEM, Actors.MAIN, Actors.ADMIN)) {
      assertEquals(Optional.empty(), Access.unowned(overrules, fact));
    }
    for (var bound : List.of(Actors.OWNER_API, Actors.AGENT, Actors.ROOM, Actors.VIEWER)) {
      assertEquals(Optional.of(fact), Access.unowned(bound, fact));
    }
  }

  @Test
  void aDecisionWithinTheAudienceIsEveryStepButTheAudience() {
    var outside = Actors.OTHER_API.withScope(ProjectScope.of(List.of("beta")));

    assertEquals(new Decision.NotFound(), Access.decide(outside, Action.CHANGE, SPEC_BOB));
    assertEquals(Optional.empty(), Access.withinAudience(outside, Action.CHANGE, SPEC_BOB));
    assertEquals(
        Optional.of(
            refusal(
                Refusal.Kind.NOT_OWNER,
                "Spec 'auth' is assigned to 'ada', not you.",
                "Ask ada to make this change, or have an admin do it.")),
        Access.withinAudience(outside, Action.CHANGE, SPEC_ADA));
    assertEquals(Optional.empty(), Access.withinAudience(Actor.system(), Action.PURGE, SPEC_ADA));
  }

  @Test
  void resolvingAConflictIsAChangeOfItAtAllSaidAsResolvingIt() {
    assertEquals(
        Optional.of(
            refusal(
                Refusal.Kind.READ_ONLY,
                "Your credential is read-only and cannot resolve conflicts.",
                READ_ONLY_FIX)),
        Access.atAll(Actors.VIEWER, Action.CHANGE, Resource.Kind.CONFLICT));
    assertEquals(
        Optional.empty(), Access.atAll(Actors.OTHER_API, Action.CHANGE, Resource.Kind.CONFLICT));
  }

  @Test
  void seatingAgentsInARoomIsSaidAsManagingItsMembership() {
    assertEquals(
        refused(
            Refusal.Kind.READ_ONLY,
            "Your credential is read-only and cannot manage room membership.",
            READ_ONLY_FIX),
        Access.decide(Actors.VIEWER, Action.DISPATCH, LOBBY));
    assertEquals(
        refused(
            Refusal.Kind.LANE_FORBIDDEN,
            "Agent principals cannot manage room membership.",
            LANE_FIX),
        Access.decide(Actors.AGENT, Action.DISPATCH, LOBBY));
  }

  @Test
  void aRunsSpecIsNoRoomSoItsOwnerDispatchesWorkOnIt() {
    assertEquals(
        new Decision.Allowed(),
        Access.decide(
            new Actor("eng", Role.MEMBER, Actor.Lane.API),
            Action.DISPATCH,
            Resources.launched("r1", "acme", "s1", "eng")));
  }

  @Test
  void anUnassignedSpecIsItsCreatorsAndNamesThem() {
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Spec 'auth' is unassigned; only bob or an admin may change it.",
            "Have an admin change it, or claim it first with --assignee <you>."),
        Access.decide(Actors.OWNER_API, Action.CHANGE, UNASSIGNED_BOB));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Spec 'auth' is unassigned; only its creator or an admin may change it.",
            "Have an admin change it, or claim it first with --assignee <you>."),
        Access.decide(Actors.OWNER_API, Action.CHANGE, Resources.spec("auth", "acme", "", null)));
    assertEquals(
        refused(
            Refusal.Kind.ADMIN_ONLY,
            "Reassigning spec 'auth' moves work between FDEs and is an admin-only action.",
            "Ask an admin to reassign it. You may grab a spec only while it is unassigned."),
        Access.decide(Actors.OWNER_API, Action.ASSIGN, UNASSIGNED_ADA));
  }

  @Test
  void aRunNamesTheWorkItDoesAndTheFdesItWorksFor() {
    var adHoc = Resources.run("r-1", "acme", "bob", null, "bob", spec -> Optional.empty());
    var nobodys = Resources.run("r-1", "acme", null, null, null, spec -> Optional.empty());
    var shared = Resources.run("r-1", "acme", "bob", "auth", "bob", spec -> Optional.of("cy"));
    var unowned = Resources.run("r-1", "acme", null, "auth", null, spec -> Optional.empty());
    var launched = Resources.launched("r-1", "acme", "auth", "bob");

    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Run r-1 is an ad-hoc session launched by 'bob', not you.",
            "Only bob or an admin may access this run."),
        Access.decide(Actors.OWNER_API, Action.OPERATE_RUN, adHoc));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Run r-1 names no spec and no one it acts for.",
            "Only an admin may access this run."),
        Access.decide(Actors.OWNER_API, Action.OPERATE_RUN, nobodys));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Run r-1 belongs to spec 'auth', owned by 'bob' and 'cy', not you.",
            "Only bob or cy or an admin may access this run."),
        Access.decide(Actors.OWNER_API, Action.OPERATE_RUN, shared));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Run r-1 belongs to spec 'auth', which has no owner.",
            "Only its owner or an admin may access this run."),
        Access.decide(Actors.OWNER_API, Action.OPERATE_RUN, unowned));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Run r-1 belongs to spec 'auth', owned by 'bob', not you.",
            "Only bob or an admin may access this run."),
        Access.decide(Actors.OWNER_API, Action.CHANGE, launched));
    assertEquals(new Decision.Allowed(), Access.decide(Actors.OTHER_API, Action.CHANGE, launched));
    assertEquals(List.of("bob"), Resources.launched("r-1", "acme", null, "bob").owners());
  }

  @Test
  void theAudienceAFilterReadsIsTheOneDecideReads() {
    var acme = ProjectScope.of(List.of("acme"));

    assertEquals(acme, Access.audience(Actors.VIEWER.withScope(acme)));
    assertEquals(ProjectScope.all(), Access.audience(Actors.SYSTEM.withScope(acme)));
    assertEquals(
        ProjectScope.all(), Access.audience(Actors.MAIN.withScope(ProjectScope.of(List.of()))));
  }

  @Test
  void aReviewOfASpecNoOneOwnsIsAnAdminsToApprove() {
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Review rev-1 is for spec 'auth', which has no owner.",
            "Only the spec's owner or an admin may approve or dismiss it."),
        Access.decide(
            Actors.OWNER_API, Action.APPROVE, Resources.review("rev-1", "acme", "auth", null)));
  }

  @Test
  void aRoomsSettingsAreItsOwnersAndARoomNoOneOwnsIsAnAdmins() {
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Room 'lobby' belongs to 'bob', not you.",
            "Ask bob to change it, or have an admin do it."),
        Access.decide(Actors.OWNER_API, Action.CHANGE, Resources.room("lobby", "acme", "bob")));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Room 'lobby' has no owner, so only an admin may change it.",
            "Have an admin change it."),
        Access.decide(Actors.OWNER_API, Action.CHANGE, Resources.room("lobby", "acme", null)));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Room 'lobby' belongs to 'bob' or 'cy', not you.",
            "Ask bob or cy to change it, or have an admin do it."),
        Access.decide(
            Actors.OWNER_API,
            Action.CHANGE,
            Resources.conversation("lobby", "acme", List.of("bob", "cy"))));
  }

  @Test
  void aRoomAgentPostsOnlyInItsOwnRoomWhoeverOwnsTheOthers() {
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'" + Actors.ROOM_HANDLE + "' may post only in its own work, not in 'den'.",
            DRAFT_IT),
        Access.decide(
            Actors.ROOM,
            Action.POST,
            Resources.conversation("den", "acme", List.of("bob", "ada"))));
    assertEquals(
        new Decision.Allowed(),
        Access.decide(Actors.ROOM, Action.POST, Resources.conversation("lobby", "acme", List.of())),
        "its own room, whoever owns it");
  }

  /** Whether a spec is an agent's work asks nothing of the room it converses in, so finds none. */
  @Test
  void whetherASpecIsAnAgentsWorkFindsNoRoom() {
    var build =
        Actor.agentPrincipal(Actors.AGENT_HANDLE, Actors.OWNER)
            .withWork(
                new Actor.Work(
                    "acme",
                    "auth",
                    () -> {
                      throw new AssertionError("a decision about a spec found the work's room");
                    }));

    assertEquals(
        new Decision.Allowed(),
        Access.decide(build, Action.CHANGE, Resources.spec("auth", "acme", null, "ada")));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'" + Actors.AGENT_HANDLE + "' may change only its own work, not spec 'other'.",
            DRAFT_IT),
        Access.decide(build, Action.CHANGE, Resources.spec("other", "acme", null, "ada")));
  }

  @Test
  void anAgentNarratesOnlyItsOwnRunNotTheOtherRunsOfItsPerson() {
    var sibling =
        Actor.agentPrincipal("claude/" + Actors.OTHER_RUN, Actors.OWNER)
            .withWork(Actor.Work.of("acme", "auth", "lobby"));

    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'claude/"
                + Actors.OTHER_RUN
                + "' may narrate only its own work, not run '"
                + Actors.RUN
                + "'.",
            "An agent acts only on the work sail launched it for."),
        Access.decide(sibling, Action.NARRATE, RUN_ADA));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'claude/"
                + Actors.OTHER_RUN
                + "' may change only its own work, not run '"
                + Actors.RUN
                + "'.",
            DRAFT_IT),
        Access.decide(sibling, Action.CHANGE, RUN_ADA));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'claude/" + Actors.OTHER_RUN + "' may narrate only its own work, not room 'lobby'.",
            "An agent acts only on the work sail launched it for."),
        Access.decide(sibling, Action.NARRATE, LOBBY),
        "an agent narrates its run alone, not the conversation it works in");
  }

  /**
   * An agent's own work, by kind: its project; the spec it works, a spec it made, and for an ad-hoc
   * run any spec of its project; its spec's conversation by the spec's id or its room's, a
   * conversation of a spec it made, and for an ad-hoc run any of its project. It files a spec only
   * under its project, born in no other room or in its own, and creates no room. Nothing else is.
   */
  @Test
  void anAgentsOwnWorkIsItsProjectItsSpecItsRoomAndWhatItMade() {
    var build = Actors.AGENT;
    var adHoc =
        Actor.agentPrincipal(Actors.AGENT_HANDLE, Actors.OWNER)
            .withWork(Actor.Work.of("acme", null, null));
    var drafted =
        Resources.madeBy(Resources.spec("draft", "acme", null, "ada"), Actors.AGENT_HANDLE);
    var other = Resources.spec("other", "acme", null, "ada");
    var fresh = Resources.spec("new", "acme", null, null);

    for (var allowed :
        List.of(
            Access.decide(build, Action.SERVE, PROJECT_ADA),
            Access.decide(build, Action.READ_DEFINITION, PROJECT_ADA),
            Access.decide(build, Action.CHANGE, Resources.spec("auth", "acme", null, "ada")),
            Access.decide(build, Action.CHANGE, drafted),
            Access.decide(build, Action.POST, Resources.conversation("auth", "acme", List.of())),
            Access.decide(build, Action.POST, LOBBY),
            Access.decide(
                build,
                Action.POST,
                Resources.madeBy(
                    Resources.conversation("draft", "acme", List.of()), Actors.AGENT_HANDLE)),
            Access.decide(build, Action.CREATE, fresh),
            Access.decide(build, Action.CREATE, Resources.bornIn(fresh, LOBBY)),
            Access.decide(adHoc, Action.CHANGE, other),
            Access.decide(adHoc, Action.POST, DEN))) {
      assertEquals(new Decision.Allowed(), allowed);
    }
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'" + Actors.AGENT_HANDLE + "' may change only its own work, not spec 'other'.",
            DRAFT_IT),
        Access.decide(build, Action.CHANGE, other));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'" + Actors.AGENT_HANDLE + "' may change only its own work, not spec 'draft'.",
            DRAFT_IT),
        Access.decide(build, Action.CHANGE, Resources.madeBy(drafted, "claude/someone-else")),
        "a spec another run made");
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'" + Actors.AGENT_HANDLE + "' may post only in its own work, not in 'den'.",
            DRAFT_IT),
        Access.decide(
            build,
            Action.POST,
            Resources.madeBy(Resources.conversation("den", "acme", List.of()), "claude/other")));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'" + Actors.AGENT_HANDLE + "' may create only its own work, not spec 'new'.",
            DRAFT_IT),
        Access.decide(build, Action.CREATE, Resources.bornIn(fresh, DEN)),
        "born in a room not its own");
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'" + Actors.AGENT_HANDLE + "' may create only its own work, not spec 'new'.",
            DRAFT_IT),
        Access.decide(adHoc, Action.CREATE, Resources.spec("new", "beta", null, null)),
        "filed under another project");
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'" + Actors.AGENT_HANDLE + "' may create only its own work, not room 'lobby'.",
            DRAFT_IT),
        Access.decide(adHoc, Action.CREATE, LOBBY),
        "no room is an agent's to create");
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'" + Actors.AGENT_HANDLE + "' may create only its own work, not project 'acme'.",
            DRAFT_IT),
        Access.decide(adHoc, Action.CREATE, PROJECT_ADA),
        "nor a project");
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'"
                + Actors.AGENT_HANDLE
                + "' may start or stop only its own work, not project 'beta'.",
            DRAFT_IT),
        Access.decide(build, Action.SERVE, Resources.project("beta", "ada")));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'" + Actors.AGENT_HANDLE + "' may change only its own work, not spec 'other'.",
            DRAFT_IT),
        Access.decide(adHoc, Action.CHANGE, Resources.spec("other", "beta", null, "ada")),
        "an ad-hoc run's spec of another project");
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'" + Actors.AGENT_HANDLE + "' may change only its own work, not review 'rev-1'.",
            DRAFT_IT),
        Access.decide(
            new Actor(Actors.AGENT_HANDLE, Role.ADMIN, Actor.Lane.AGENT, Actors.OWNER)
                .withWork(Actor.Work.of("acme", "auth", "lobby")),
            Action.CHANGE,
            REVIEW_ADA),
        "nothing but its project, specs, conversations and run is an agent's work");
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "'" + Actors.AGENT_HANDLE + "' may change only its own work, not spec 'auth'.",
            DRAFT_IT),
        Access.decide(
            Actor.agentPrincipal(Actors.AGENT_HANDLE, Actors.OWNER), Action.CHANGE, SPEC_ADA),
        "an agent of no known work has none");
  }

  /**
   * A lane narrowed to its own work refuses after the role step and before the owner step: a
   * viewer's agent hears it is read-only, and an agent inside its work still answers to whose the
   * work is.
   */
  @Test
  void anAgentsOwnWorkIsAskedBetweenItsRoleAndWhoseTheWorkIs() {
    var viewersAgent =
        new Actor(Actors.AGENT_HANDLE, Role.VIEWER, Actor.Lane.AGENT, Actors.OWNER)
            .withWork(Actor.Work.of("acme", "auth", "lobby"));

    assertEquals(
        refused(
            Refusal.Kind.READ_ONLY,
            "Your credential is read-only and cannot change specs.",
            READ_ONLY_FIX),
        Access.decide(viewersAgent, Action.CHANGE, Resources.spec("other", "acme", null, "ada")));
    assertEquals(
        new Decision.Refused(SPEC_NOT_OWNER), Access.decide(Actors.AGENT, Action.CHANGE, SPEC_BOB));
    assertEquals(
        Optional.of(
            new Refusal(
                Refusal.Kind.NOT_OWNER,
                "'"
                    + Actors.AGENT_HANDLE
                    + "' resolves no conflicts: an agent acts only on its own work.",
                "Ask the FDE the agent works for to resolve it.")),
        Access.atAll(Actors.AGENT, Action.CHANGE, Resource.Kind.CONFLICT),
        "no agent resolves a conflict");
  }

  @Test
  void aWorkAgentIsCappedByItsRoleExceptOnItsOwnRun() {
    var demoted = new Actor(Actors.AGENT_HANDLE, Role.VIEWER, Actor.Lane.AGENT, Actors.OWNER);

    assertEquals(
        refused(
            Refusal.Kind.READ_ONLY,
            "Your credential is read-only and cannot post in rooms.",
            READ_ONLY_FIX),
        Access.decide(demoted, Action.POST, LOBBY));
    assertEquals(
        refused(
            Refusal.Kind.READ_ONLY,
            "Your credential is read-only and cannot dispatch specs.",
            READ_ONLY_FIX),
        Access.decide(demoted, Action.DISPATCH, SPEC_ADA));
    assertEquals(new Decision.Allowed(), Access.decide(demoted, Action.NARRATE, RUN_ADA));
  }

  @Test
  void whetherAnActorMayEverTakeAnActionIsItsRoleAndLaneAlone() {
    var unplaced = Actors.OTHER_API.withScope(ProjectScope.of(List.of()));

    assertEquals(
        Optional.empty(),
        Access.atAll(unplaced, Action.PRUNE, Resource.Kind.SPEC),
        "no one resource is asked of, so neither its audience nor its owners");
    assertEquals(
        Optional.empty(), Access.atAll(Actor.system(), Action.PURGE, Resource.Kind.PROJECT));
    assertEquals(
        refusedAtAll(
            Refusal.Kind.NOT_OWNER,
            "'" + Actors.ROOM_HANDLE + "' acts only on its own work, and no room of it is named.",
            DRAFT_IT),
        Access.atAll(Actors.ROOM, Action.POST, Resource.Kind.ROOM),
        "a lane's grant on its own work alone has no work in hand to be its own");
    assertEquals(
        refusedAtAll(
            Refusal.Kind.READ_ONLY,
            "Your credential is read-only and cannot prune specs.",
            READ_ONLY_FIX),
        Access.atAll(Actors.VIEWER, Action.PRUNE, Resource.Kind.SPEC));
    assertEquals(
        Optional.of(
            new Refusal(
                Refusal.Kind.ADMIN_ONLY,
                "Pruning by policy or a whole project is admin-only.",
                "Ask an admin to do it.")),
        Access.atAll(Actors.OWNER_API, Action.PURGE, Resource.Kind.PROJECT));
    assertEquals(
        refusedAtAll(
            Refusal.Kind.ADMIN_ONLY, "Only an admin may assign specs.", "Ask an admin to do it."),
        Access.atAll(Actors.OWNER_API, Action.ASSIGN, Resource.Kind.SPEC));
    assertEquals(
        refusedAtAll(Refusal.Kind.LANE_FORBIDDEN, "Agent principals cannot prune specs.", LANE_FIX),
        Access.atAll(Actors.AGENT, Action.PRUNE, Resource.Kind.SPEC));
  }

  /**
   * The in-container credential is its person's role narrowed by its lane, refused after the role
   * step, so a member's reassignment is admin-only and an admin's names the lane; a refusal of the
   * lane names the door outside the container that takes it.
   */
  @Test
  void theInContainerCredentialIsRefusedTheHumanGatesNamingTheDoorOutside() {
    assertEquals(
        refused(
            Refusal.Kind.LANE_FORBIDDEN,
            "The credential in a project container cannot approve specs.",
            "Do it from outside the container: with sail on the host, or in Mast."),
        Access.decide(Actors.OWNER_IN_CONTAINER, Action.APPROVE, SPEC_ADA));
    assertEquals(
        Optional.of(
            new Refusal(
                Refusal.Kind.LANE_FORBIDDEN,
                "The credential in a project container cannot approve specs.",
                "Do it from outside the container: with sail on the host, or in Mast.")),
        Access.atAll(Actors.ADMIN_IN_CONTAINER, Action.APPROVE, Resource.Kind.SPEC));
    assertEquals(
        refused(
            Refusal.Kind.ADMIN_ONLY,
            "Reassigning spec 'auth' moves work between FDEs and is an admin-only action"
                + " (currently 'bob').",
            "Ask an admin to reassign it. You may grab a spec only while it is unassigned."),
        Access.decide(Actors.OWNER_IN_CONTAINER, Action.ASSIGN, SPEC_BOB));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Spec 'auth' is assigned to 'bob', not you.",
            "Ask bob to make this change, or have an admin do it."),
        Access.decide(Actors.OWNER_IN_CONTAINER, Action.CHANGE, SPEC_BOB),
        "the role column says whose the work is");
  }

  /**
   * Every person keeps their own logins, a viewer too, and doing so writes no row, so a viewer
   * stays read-only; no agent and no credential in a container keeps any, and the container's
   * refusal names the door outside it.
   */
  @Test
  void everyPersonKeepsTheirOwnLoginsAndNoAgentOrContainerCredentialDoes() {
    for (var person : List.of(Actors.VIEWER, Actors.OWNER_API, Actors.OWNER_CLI, Actors.ADMIN)) {
      assertEquals(
          Optional.empty(), Access.atAll(person, Action.KEEP_LOGINS, Resource.Kind.PEOPLE));
    }
    assertFalse(Access.mayWrite(Actors.VIEWER), "keeping logins writes no row");
    for (var agent : List.of(Actors.AGENT, Actors.ROOM)) {
      assertEquals(
          refusedAtAll(
              Refusal.Kind.LANE_FORBIDDEN,
              "Agent principals cannot keep harness logins and git tokens.",
              LANE_FIX),
          Access.atAll(agent, Action.KEEP_LOGINS, Resource.Kind.PEOPLE));
    }
    assertEquals(
        Optional.of(
            new Refusal(
                Refusal.Kind.LANE_FORBIDDEN,
                "The credential in a project container cannot keep harness logins and git"
                    + " tokens.",
                Remedy.of(
                    "Do it from outside the container: 'sail agent login <harness>' or 'sail git"
                        + " login <host>' on the host, or Mast."))),
        Access.atAll(Actors.ADMIN_IN_CONTAINER, Action.KEEP_LOGINS, Resource.Kind.PEOPLE));
  }

  /**
   * Every person keeps their own passkeys, a viewer too, and doing so writes no synced row, so a
   * viewer stays read-only; no agent and no credential in a container keeps any.
   */
  @Test
  void everyPersonKeepsTheirOwnPasskeysAndNoAgentOrContainerCredentialDoes() {
    for (var person : List.of(Actors.VIEWER, Actors.OWNER_API, Actors.OWNER_CLI, Actors.ADMIN)) {
      assertEquals(
          Optional.empty(), Access.atAll(person, Action.KEEP_PASSKEYS, Resource.Kind.PEOPLE));
    }
    assertFalse(Access.mayWrite(Actors.VIEWER), "keeping passkeys writes no synced row");
    for (var agent : List.of(Actors.AGENT, Actors.ROOM)) {
      assertEquals(
          refusedAtAll(
              Refusal.Kind.LANE_FORBIDDEN,
              "Agent principals cannot keep passkeys.",
              PASSKEYS_LANE_FIX),
          Access.atAll(agent, Action.KEEP_PASSKEYS, Resource.Kind.PEOPLE));
    }
    assertEquals(
        Optional.of(
            new Refusal(
                Refusal.Kind.LANE_FORBIDDEN,
                "The credential in a project container cannot keep passkeys.",
                Remedy.of("Do it from outside the container: with sail on the host, or in Mast."))),
        Access.atAll(Actors.ADMIN_IN_CONTAINER, Action.KEEP_PASSKEYS, Resource.Kind.PEOPLE));
  }

  /**
   * I5: every person keeps their own preferences, a viewer too, writing no synced row, so a viewer
   * stays read-only; no agent and no credential in a container keeps any.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void everyPersonKeepsTheirOwnPreferencesAndNoAgentOrContainerCredentialDoes() {
    for (var person : List.of(Actors.VIEWER, Actors.OWNER_API, Actors.OWNER_CLI, Actors.ADMIN)) {
      assertEquals(
          Optional.empty(), Access.atAll(person, Action.KEEP_PREFERENCES, Resource.Kind.PEOPLE));
    }
    assertFalse(Access.mayWrite(Actors.VIEWER), "keeping preferences writes no synced row");
    for (var agent : List.of(Actors.AGENT, Actors.ROOM)) {
      assertEquals(
          refusedAtAll(
              Refusal.Kind.LANE_FORBIDDEN, "Agent principals cannot keep preferences.", LANE_FIX),
          Access.atAll(agent, Action.KEEP_PREFERENCES, Resource.Kind.PEOPLE));
    }
    assertEquals(
        Optional.of(
            new Refusal(
                Refusal.Kind.LANE_FORBIDDEN,
                "The credential in a project container cannot keep preferences.",
                Remedy.of("Do it from outside the container: with sail on the host, or in Mast."))),
        Access.atAll(Actors.ADMIN_IN_CONTAINER, Action.KEEP_PREFERENCES, Resource.Kind.PEOPLE));
  }

  private static Decision refused(Refusal.Kind kind, String message, Remedy fix) {
    return new Decision.Refused(new Refusal(kind, message, fix));
  }

  @Test
  void aMachineCredentialActsForNoFdeSoOwnsNothing() {
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Spec 'auth' is assigned to 'ada', not you.",
            "Ask ada to make this change, or have an admin do it."),
        Access.decide(Actors.MACHINE, Action.CHANGE, SPEC_ADA));
    assertEquals(new Decision.Allowed(), Access.decide(Actors.MACHINE, Action.CREATE, SPEC_ADA));
  }

  @Test
  void aBoxAndThePeopleAreFiledUnderNoProjectSoNoScopeHidesThem() {
    var unplaced = Actors.OWNER_API.withScope(ProjectScope.of(List.of()));

    assertEquals(new Decision.Allowed(), Access.decide(unplaced, Action.OPERATE_BOX, BOX_ADA));
    assertEquals(
        refused(
            Refusal.Kind.ADMIN_ONLY, "Only an admin may manage people.", "Ask an admin to do it."),
        Access.decide(unplaced, Action.MANAGE_PEOPLE, PEOPLE));
  }

  /**
   * R10: a workspace is entered (a terminal opened in it; made, started, stopped or deleted) by its
   * owner or an admin; a viewer and every agent never; one with no owner by an admin alone.
   */
  @Test
  void aWorkspaceIsEnteredByItsOwnerOrAnAdminAlone() {
    var adas = Resources.workspace("try", "acme", "ada");
    var nobodys = Resources.workspace("try", "acme", " ");

    assertEquals(
        new Decision.Allowed(), Access.decide(Actors.OWNER_API, Action.ENTER_WORKSPACE, adas));
    assertEquals(new Decision.Allowed(), Access.decide(Actors.ADMIN, Action.ENTER_WORKSPACE, adas));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Workspace 'try' belongs to 'ada', not you.",
            "Ask ada to enter it, or have an admin do it."),
        Access.decide(Actors.OTHER_API, Action.ENTER_WORKSPACE, adas));
    assertEquals(
        Refusal.Kind.READ_ONLY,
        ((Decision.Refused) Access.decide(Actors.VIEWER, Action.ENTER_WORKSPACE, adas))
            .refusal()
            .kind());
    for (var agent : List.of(Actors.AGENT, Actors.ROOM, Actors.OWNER_IN_CONTAINER)) {
      assertTrue(
          Access.decide(agent, Action.ENTER_WORKSPACE, adas) instanceof Decision.Refused,
          agent.toString());
    }
    assertEquals(
        new Decision.Allowed(), Access.decide(Actors.ADMIN, Action.ENTER_WORKSPACE, nobodys));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Workspace 'try' has no owner, so only an admin may enter it.",
            "Have an admin enter it."),
        Access.decide(Actors.OWNER_API, Action.ENTER_WORKSPACE, nobodys));
  }

  /**
   * Use a workspace (its terminals and files) is its owner's alone: an admin no more than another
   * member, refused naming the owner; one no one owns, no one's; Sail itself as ever.
   */
  @Test
  void aWorkspacesTerminalsAndFilesAreItsOwnersAloneAnAdminsNoMore() {
    var adas = Resources.workspace("try", "acme", Actors.OWNER);
    var nobodys = Resources.workspace("try", "acme", " ");
    var notAdas =
        refused(
            Refusal.Kind.NOT_OWNER,
            "Workspace 'try' belongs to 'ada', not you.",
            "Ask ada to enter it.");

    assertEquals(
        new Decision.Allowed(), Access.decide(Actors.OWNER_API, Action.USE_WORKSPACE, adas));
    assertEquals(new Decision.Allowed(), Access.decide(Actors.SYSTEM, Action.USE_WORKSPACE, adas));
    assertEquals(notAdas, Access.decide(Actors.ADMIN, Action.USE_WORKSPACE, adas));
    assertEquals(notAdas, Access.decide(Actors.OTHER_API, Action.USE_WORKSPACE, adas));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Workspace 'try' has no owner, so no one may enter it.",
            "Create a workspace of your own; an admin may delete this one."),
        Access.decide(Actors.ADMIN, Action.USE_WORKSPACE, nobodys));
    for (var refusedAlways :
        List.of(Actors.VIEWER, Actors.AGENT, Actors.ROOM, Actors.OWNER_IN_CONTAINER)) {
      assertTrue(
          Access.decide(refusedAlways, Action.USE_WORKSPACE, adas) instanceof Decision.Refused,
          refusedAlways.toString());
    }
  }

  @Test
  void aBoxNamingNoFdeIsNoOnesSoAnAdminsAlone() {
    var unnamed = Resources.box(" ");

    assertEquals(Resources.box(null), unnamed);
    assertEquals(new Decision.Allowed(), Access.decide(Actors.ADMIN, Action.OPERATE_BOX, unnamed));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "This box has no owner, so only an admin may operate it.",
            "Have an admin operate it."),
        Access.decide(Actors.VIEWER, Action.OPERATE_BOX, unnamed));
  }

  @Test
  void aRoleMayWriteWhenItsColumnAllowsAnythingButReadingAndOperatingItsBox() {
    assertEquals(
        Map.of(Role.VIEWER, false, Role.MEMBER, true, Role.ADMIN, true),
        Stream.of(Role.values())
            .collect(
                Collectors.toMap(
                    Function.identity(),
                    role -> Access.mayWrite(new Actor(Actors.OWNER, role, Actor.Lane.SYNC)))));
    assertFalse(Access.mayWrite(Actors.ROOM), "a room agent's role is a viewer's");
    assertTrue(Access.mayWrite(Actors.AGENT));
  }

  @Test
  void aPrincipalIsShownItsRoleItsLaneAndWhatItsRolesColumnGrants() {
    assertEquals(
        new Whoami("admin", "api", List.of("read", "write", "admin", "build")),
        Whoami.of(Actors.ADMIN));
    assertEquals(
        new Whoami("admin", "sync", List.of("read", "write", "admin", "build")),
        Whoami.of(Actors.ADMIN_SYNC));
    assertEquals(
        new Whoami("member", "cli", List.of("read", "write")), Whoami.of(Actors.OWNER_CLI));
    assertEquals(new Whoami("viewer", "api", List.of("read")), Whoami.of(Actors.VIEWER));
    assertEquals(new Whoami("viewer", "room", List.of("read")), Whoami.of(Actors.ROOM));
    assertEquals(new Whoami("member", "agent", List.of("read", "write")), Whoami.of(Actors.AGENT));
    assertEquals(
        new Whoami("admin", "container", List.of("read", "write", "admin")),
        Whoami.of(Actors.ADMIN_IN_CONTAINER));
    assertThrows(NullPointerException.class, () -> new Whoami(null, "api", List.of()));
    assertThrows(NullPointerException.class, () -> new Whoami("viewer", null, List.of()));
  }

  @Test
  void whoamiSaysBuildExactlyWhenTheTemplateBuildIsAllowed() {
    var cast = new ArrayList<>(List.of(Actors.AGENT, Actors.ROOM, Actors.MAIN, Actors.SYSTEM));
    for (var role : Role.values()) {
      for (var lane : Actor.Lane.values()) {
        cast.add(new Actor(Actors.OWNER, role, lane));
      }
    }
    for (var actor : cast) {
      assertEquals(
          Access.decide(actor, Action.BUILD_TEMPLATE, Resources.project("acme", Actors.OTHER))
              instanceof Decision.Allowed,
          Whoami.of(actor).capabilities().contains("build"),
          actor.toString());
    }
  }

  /**
   * Rule 5: a member of a channel reaches its Environment's project, and a workspace of it,
   * whatever their scope; the role and ownership still decide, and nothing reached otherwise
   * widens.
   */
  @Test
  void aChannelsMemberReachesItsProjectWhateverTheirScopeAndNothingElseWidens() {
    var scoped = Actors.OWNER_API.withScope(ProjectScope.of(List.of("beta")));
    var project = Resources.project("acme", Actors.OTHER);
    var workspace = Resources.workspace("t-1a2b3c4d", "acme", Actors.OWNER);

    assertEquals(new Decision.NotFound(), Access.decide(scoped, Action.READ, project));
    assertEquals(new Decision.NotFound(), Access.decide(scoped, Action.ENTER_WORKSPACE, workspace));
    assertEquals(
        new Decision.Allowed(),
        Access.decide(scoped, Action.READ, Resources.throughChannel(project)));
    assertEquals(
        new Decision.Allowed(),
        Access.decide(scoped, Action.ENTER_WORKSPACE, Resources.throughChannel(workspace)));
    assertEquals(
        Decision.Refused.class,
        Access.decide(
                Actors.VIEWER.withScope(ProjectScope.of(List.of("beta"))),
                Action.ENTER_WORKSPACE,
                Resources.throughChannel(workspace))
            .getClass());
    assertEquals(
        Decision.Refused.class,
        Access.decide(
                Actors.OTHER_API.withScope(ProjectScope.of(List.of("beta"))),
                Action.ENTER_WORKSPACE,
                Resources.throughChannel(workspace))
            .getClass());
    assertEquals(
        "Only a project or its workspace is reached through a channel, not SPEC auth",
        assertThrows(
                IllegalArgumentException.class,
                () -> Resources.throughChannel(Resources.spec("auth", "acme", "ada", "ada")))
            .getMessage());
  }

  @Test
  void aRowOfNoKnownProjectIsOnlyAnUnrestrictedScopes() {
    var placeless = Resources.spec("auth", null, "ada", "ada");

    assertEquals(
        new Decision.NotFound(),
        Access.decide(
            Actors.ADMIN.withScope(ProjectScope.of(List.of("acme"))), Action.READ, placeless));
    assertEquals(new Decision.Allowed(), Access.decide(Actors.VIEWER, Action.READ, placeless));
  }

  /**
   * Reading a spec's measures is the own-work rule: a person reads them as the spec, an agent those
   * of its own work in its work's project alone, a spec moved out of that project included, and the
   * credential in a container none.
   */
  @Test
  void anAgentReadsTheMeasuresOfItsOwnWorkAloneAndThePersonInAContainerNone() {
    var moved = Resources.spec("auth", "beta", "ada", "ada");

    assertEquals(
        new Decision.Allowed(), Access.decide(Actors.VIEWER, Action.READ_MEASURES, SPEC_ADA));
    assertEquals(
        new Decision.Allowed(), Access.decide(Actors.AGENT, Action.READ_MEASURES, SPEC_ADA));
    assertEquals(
        Access.decide(Actors.AGENT, Action.POST, moved) instanceof Decision.Refused,
        Access.decide(Actors.AGENT, Action.READ_MEASURES, moved) instanceof Decision.Refused,
        "a spec moved out of its work's project is no more its own to read than to post in");
    assertTrue(
        Access.decide(Actors.AGENT, Action.READ_MEASURES, moved) instanceof Decision.Refused);
    assertTrue(
        Access.decide(
                Actors.AGENT, Action.READ_MEASURES, Resources.spec("theirs", "acme", "bob", "bob"))
            instanceof Decision.Refused);
    assertTrue(
        Access.decide(Actors.OWNER_IN_CONTAINER, Action.READ_MEASURES, SPEC_ADA)
            instanceof Decision.Refused);
    assertFalse(Access.mayWrite(Actors.VIEWER), "reading measures writes nothing");
  }

  /**
   * An agent's own run is the run its principal names: no other run, and nothing else of its id.
   */
  @Test
  void anAgentsOwnRunIsTheRunItsPrincipalNamesAndNothingElse() {
    assertTrue(Access.ownRun(Actors.AGENT, RUN_ADA));
    assertFalse(Access.ownRun(Actors.AGENT, RUN_BOB));
    assertFalse(Access.ownRun(Actors.AGENT, Resources.spec(Actors.RUN, "acme", "ada", "ada")));
    assertFalse(Access.ownRun(Actors.OWNER_API, RUN_ADA), "a person narrates no run of its own");
  }

  @Test
  void aResourceNamesEachOwnerOnceAndNeverBlank() {
    var resource =
        new Resource(
            Resource.Kind.SPEC,
            "auth",
            "acme",
            List.of("ada", " ", "ada", "bob"),
            null,
            null,
            null,
            null,
            false);

    assertEquals(List.of("ada", "bob"), resource.owners());
    assertThrows(
        NullPointerException.class,
        () -> new Resource(null, "auth", "acme", List.of(), null, null, null, null, false));
    assertEquals(
        "Only a spec or its conversation is made by a principal, not RUN r-1",
        assertThrows(
                IllegalArgumentException.class,
                () -> Resources.madeBy(Resources.launched("r-1", "acme", "auth", "ada"), "x"))
            .getMessage());
    assertEquals(null, Resources.madeBy(SPEC_ADA, null).madeBy());
    assertEquals(
        "Only a spec is born in a room, not RUN r-1",
        assertThrows(
                IllegalArgumentException.class,
                () -> Resources.bornIn(Resources.launched("r-1", "acme", "auth", "ada"), DEN))
            .getMessage());
    assertThrows(NullPointerException.class, () -> new Decision.Refused(null));
    assertEquals(
        "A refusal names its fix: no.",
        assertThrows(
                IllegalArgumentException.class,
                () -> new Decision.Refused(new Refusal(Refusal.Kind.NOT_OWNER, "no.", Remedy.NONE)))
            .getMessage());
  }

  @Test
  void theOwnershipStepOfARunSpeaksTheTextsClientsSee() {
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Run r1 belongs to spec 'auth', owned by 'ada' and 'carol', not you.",
            "Only ada or carol or an admin may access this run."),
        Access.decide(
            Actors.OTHER_API,
            Action.OPERATE_RUN,
            Resources.run("r1", "acme", Actors.OWNER, "auth", null, spec -> Optional.of("carol"))));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Run r1 is an ad-hoc session launched by 'ada', not you.",
            "Only ada or an admin may access this run."),
        Access.decide(
            Actors.OTHER_API,
            Action.OPERATE_RUN,
            Resources.run("r1", "acme", Actors.OWNER, null, null, spec -> Optional.empty())));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Run r1 belongs to spec 'auth', which has no owner.",
            "Only its owner or an admin may access this run."),
        Access.decide(
            Actors.OTHER_API,
            Action.OPERATE_RUN,
            Resources.run("r1", "acme", null, "auth", null, spec -> Optional.empty())));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Run r1 names no spec and no one it acts for.",
            "Only an admin may access this run."),
        Access.decide(
            Actors.OTHER_API,
            Action.OPERATE_RUN,
            Resources.run("r1", "acme", null, null, null, spec -> Optional.empty())));
  }

  private static void add(
      List<Case> cases,
      Expected row,
      Actor actor,
      String scope,
      String whose,
      Resource resource,
      Outcome outcome) {
    var name =
        row.action()
            + " by "
            + actor.role()
            + " on "
            + actor.lane()
            + " ("
            + scope
            + ") on "
            + whose
            + " "
            + resource.kind();
    var hidden = resource.kind().filed() && !actor.scope().admits(resource.project());
    var expected =
        hidden ? new Decision.NotFound() : expected(row, actor, resource == row.own(), outcome);
    cases.add(new Case(name, actor, row.action(), resource, expected));
  }

  private static Decision expected(Expected row, Actor actor, boolean own, Outcome outcome) {
    return switch (outcome) {
      case ALLOWED -> new Decision.Allowed();
      case OWNED -> own ? new Decision.Allowed() : new Decision.Refused(row.refusal());
      case OWN_WORK ->
          own ? new Decision.Allowed() : new Decision.Refused(row.outsideWork().apply(actor));
      case READ_ONLY ->
          refused(
              Refusal.Kind.READ_ONLY,
              "Your credential is read-only and cannot " + row.act() + ".",
              READ_ONLY_FIX);
      case ADMIN_ONLY -> new Decision.Refused(row.refusal());
      case LANE ->
          actor.lane() == Actor.Lane.CONTAINER
              ? new Decision.Refused(
                  new Refusal(
                      Refusal.Kind.LANE_FORBIDDEN,
                      "The credential in a project container cannot " + row.act() + ".",
                      row.fromOutside()))
              : refused(
                  Refusal.Kind.LANE_FORBIDDEN,
                  "Agent principals cannot " + row.act() + ".",
                  row.action() == Action.KEEP_PASSKEYS ? PASSKEYS_LANE_FIX : LANE_FIX);
    };
  }

  @Test
  void attendeeReturnsOnlyHumanOperatorLanesWithNonBlankHandles() {
    assertEquals(Optional.of(Actors.OWNER), Access.attendee(Actors.OWNER_API));
    assertEquals(
        Optional.of(Actors.OWNER),
        Access.attendee(new Actor(Actors.OWNER, Role.MEMBER, Actor.Lane.CLI)));
    assertEquals(Optional.empty(), Access.attendee(new Actor("   ", Role.MEMBER, Actor.Lane.API)));
    assertEquals(Optional.empty(), Access.attendee(Actors.AGENT));
    assertEquals(Optional.empty(), Access.attendee(Actors.OWNER_IN_CONTAINER));
    assertEquals(Optional.empty(), Access.attendee(Actor.system()));
  }

  @Test
  void accessRefusedExposesReasonAndRemedyFromItsRefusal() {
    var r = refusal(Refusal.Kind.ADMIN_ONLY, "Only an admin.", "Ask an admin.");
    var ex = new AccessRefused(r);
    assertEquals(r, ex.refusal());
    assertEquals("Only an admin.", ex.reason());
    assertEquals(Remedy.of("Ask an admin."), ex.remedy());
  }

  @Test
  void agentApproveSpecAndOrphanReviewRefusalsCarryExpectedWording() {
    assertEquals(
        refused(
            Refusal.Kind.LANE_FORBIDDEN,
            "An agent creates only drafts and never sets a status.",
            "Omit --status; its person promotes it on the board."),
        Access.decide(Actors.AGENT, Action.APPROVE, SPEC_ADA));
    assertEquals(
        refused(
            Refusal.Kind.NOT_OWNER,
            "Review rev-orphan names no spec, so it has no owner.",
            "Only an admin may approve or dismiss it."),
        Access.decide(
            Actors.OTHER_API, Action.APPROVE, Resources.review("rev-orphan", "acme", null, null)));
  }

  private static Refusal refusal(Refusal.Kind kind, String message, String fix) {
    return new Refusal(kind, message, fix);
  }

  private static Optional<Refusal> refusedAtAll(Refusal.Kind kind, String message, String fix) {
    return Optional.of(refusal(kind, message, fix));
  }

  private static Decision refused(Refusal.Kind kind, String message, String fix) {
    return new Decision.Refused(refusal(kind, message, fix));
  }
}
