/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.access.Refusal;
import ai.singlr.sail.authority.WriteRefused;
import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.ProjectDefinitionJson;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.ActingAs;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.function.Executable;

@ActingAs(value = Actor.Lane.API, handle = "ada")
class ProjectDefinitionOperationsTest {

  private Sqlite db;
  private ProjectStore projects;
  private ProjectDefinitionOperations operations;
  private ScriptedShellExecutor incus;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    projects = new ProjectStore(db);
    incus = new ScriptedShellExecutor().onFail("incus list", "Error: not authorized");
    operations = new ProjectDefinitionOperations(projects, new BoxInstances(incus));
    Acting.system(() -> projects.upsert(TestDefinitions.yaml("name: acme\nimage: ubuntu/24.04\n")));
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void aDefinitionIsServedWithEachSectionsTag() {
    var read = operations.definition("acme");

    assertEquals("acme", read.name());
    assertEquals(Map.of("name", "acme", "image", "ubuntu/24.04"), read.toMap().get("definition"));
    assertEquals(ProjectStore.tagOf("\"ubuntu/24.04\""), read.tags().get("image"));
    assertEquals(ProjectStore.tagOf(null), read.tags().get("pipeline"));
    assertEquals("sail", read.updatedBy());
  }

  @Test
  void aSectionIsWrittenOverTheTagItWasReadAtAndAStaleOneIsRefused() {
    var tag = operations.definition("acme").tags().get("image");

    var written = operations.writeSection("acme", "image", "debian/12", "\"" + tag + "\"");
    var stale =
        assertThrows(
            ApiException.class, () -> operations.writeSection("acme", "image", "x/1", tag));

    assertEquals("{\"name\": \"acme\", \"image\": \"debian/12\"}", written.document());
    assertEquals(ErrorCode.PRECONDITION_FAILED, stale.failure().errorCode());
    assertEquals("The image section of 'acme' changed since you read it.", stale.getMessage());
    assertEquals("debian/12", projects.findByName("acme").orElseThrow().definition().image());
    assertEquals(
        "x/1",
        read(operations.writeSection("acme", "image", "x/1", "*")).image(),
        "* writes over whatever the section holds");
    var weak = "W/\"" + ProjectStore.tagOf("\"x/1\"") + "\"";
    assertEquals(
        "x/2",
        read(operations.writeSection("acme", "image", "x/2", weak)).image(),
        "a tag a proxy marked weak is the same tag");
  }

  @Test
  void aSectionWithNoTagIsWrittenOverWhateverItHoldsAndNullUnsetsIt() {
    operations.writeSection("acme", "description", "Storefront", null);
    var unset = operations.writeSection("acme", "image", null, "  ");

    assertEquals("Storefront", read(unset).description());
    assertNull(read(unset).image());
  }

  private static ProjectDefinition read(ProjectDefinitionResponse response) {
    return ProjectDefinitionJson.read(response.document());
  }

  /**
   * A name taken is a conflict a client says under the name: the field it names, the sentence the
   * app draws, and a remedy in words.
   */
  @Test
  void aProjectIsCreatedOnceAndAnExistingNameIsAConflictUnderTheName() {
    var created = operations.create(Map.of("name", "beta", "description", "Second"));
    var taken = assertThrows(ApiException.class, () -> operations.create(Map.of("name", "beta")));

    assertEquals("beta", created.name());
    assertEquals(ErrorCode.CONFLICT, taken.failure().errorCode());
    assertEquals("A project named beta already exists.", taken.failure().errorMessage());
    assertEquals("Choose another name, or open beta.", taken.failure().remedy().plain());
    assertEquals(
        List.of(FieldError.of("name", "A project named beta already exists.")),
        taken.failure().fieldErrors());
  }

  /**
   * An invalid name is refused under the name, as a taken one is; two repositories cloned to one
   * path are refused under each row, at the create and at the section's write alike.
   */
  @Test
  void anInvalidNameAndTwoRepositoriesAtOnePathAreRefusedUnderTheirFields() {
    var repos =
        List.of(
            Map.of("url", "https://github.com/acme/app.git", "path", "app"),
            Map.of("url", "https://github.com/acme/web.git", "path", "app"));

    var name = refused(() -> operations.create(Map.of("name", "Bad_Name")));
    var created = refused(() -> operations.create(Map.of("name", "beta", "repos", repos)));
    var written = refused(() -> operations.writeSection("acme", "repos", repos, null));

    assertEquals(ErrorCode.INVALID_REQUEST, name.errorCode());
    assertEquals(
        List.of(
            FieldError.of(
                "name",
                "Invalid project name: 'Bad_Name'. Must match [a-z0-9][a-z0-9-]*, max 63"
                    + " characters.")),
        name.fieldErrors());
    var sentence = "More than one repository is cloned to app: give each its own path.";
    var rows =
        List.of(FieldError.of("repos[0].path", sentence), FieldError.of("repos[1].path", sentence));
    assertEquals(sentence, created.errorMessage());
    assertEquals(rows, created.fieldErrors());
    assertEquals(rows, written.fieldErrors());
    assertTrue(projects.findByName("beta").isEmpty());
    assertNull(projects.findByName("acme").orElseThrow().definition().repos());
  }

  private static Result.Failure<?> refused(Executable call) {
    return ApiException.of(ErrorCode.INVALID_REQUEST, assertThrows(FieldsRefused.class, call))
        .failure();
  }

  @Test
  void aProjectIsNotCreatedUnderTheNameOfAWorkspaceOrTemplateThisBoxHoldsAndIsWhereNoneIsHeld() {
    var held =
        new ScriptedShellExecutor()
            .onOk(
                "incus list",
                "[{\"name\": \"acme-fix\", \"status\": \"Running\", \"config\":"
                    + " {\"user.sail.project\": \"acme\", \"user.sail.workspace\": \"fix\"}},"
                    + " {\"name\": \"acme--tmpl\", \"status\": \"Stopped\", \"config\":"
                    + " {\"user.sail.template.of\": \"acme\"}},"
                    + " {\"name\": \"plain\", \"status\": \"Running\", \"config\": {}}]");
    var onThisBox = new ProjectDefinitionOperations(projects, new BoxInstances(held));

    var workspace =
        assertThrows(ApiException.class, () -> onThisBox.create(Map.of("name", "acme-fix")));

    assertEquals(ErrorCode.CONFLICT, workspace.failure().errorCode());
    assertEquals(
        "Project acme-fix cannot take instance acme-fix: it is workspace fix of project acme.",
        workspace.failure().errorMessage());
    assertEquals(
        List.of(
            FieldError.of(
                "name",
                "Project acme-fix cannot take instance acme-fix: it is workspace fix of project"
                    + " acme.")),
        workspace.failure().fieldErrors());
    assertTrue(projects.findByName("acme-fix").isEmpty());
    assertEquals("plain", onThisBox.create(Map.of("name", "plain")).name());
    assertEquals("acme-fix", operations.create(Map.of("name", "acme-fix")).name());
    assertEquals(List.of("incus list ^acme-fix$ --format json"), incus.invocations());
  }

  @Test
  void aProjectOutsideTheReadersScopeOrNotHeldIsNotFound() {
    var scoped =
        new Actor("mady", Role.MEMBER, Actor.Lane.API).withScope(ProjectScope.of(Set.of("beta")));

    var outside =
        assertThrows(
            ApiException.class, () -> Acting.by(scoped, () -> operations.definition("acme")));
    var missing = assertThrows(ApiException.class, () -> operations.definition("ghost"));
    var unheldToAViewer =
        assertThrows(
            ApiException.class,
            () ->
                Acting.by(
                    new Actor("vic", Role.VIEWER, Actor.Lane.API),
                    () -> operations.definition("ghost")));

    assertEquals(ErrorCode.PROJECT_NOT_IN_CATALOG, outside.failure().errorCode());
    assertEquals(ErrorCode.PROJECT_NOT_IN_CATALOG, missing.failure().errorCode());
    assertEquals(
        ErrorCode.PROJECT_NOT_IN_CATALOG,
        unheldToAViewer.failure().errorCode(),
        "what the catalog does not hold is not there, said before the role");
  }

  @Test
  void aProjectOutsideTheCreatorsScopeIsRefusedByTheScopeRuleNamingTheGrantThatAllowsIt() {
    var scoped =
        new Actor("mady", Role.MEMBER, Actor.Lane.API).withScope(ProjectScope.of(Set.of("beta")));

    var refused =
        assertThrows(
            WriteRefused.class,
            () -> Acting.by(scoped, () -> operations.create(Map.of("name", "gamma"))));

    assertEquals(Refusal.Kind.OUT_OF_SCOPE, refused.refusal().kind());
    assertEquals("Project 'gamma' was not found.", refused.refusal().message());
    assertTrue(projects.findByName("gamma").isEmpty());
  }

  /**
   * Who may write a section is decided before its value is read, so a person who may not write is
   * told only that, never what the definition holds or why the value would not fit it.
   */
  @Test
  void aSectionWriteIsDecidedBeforeItsValueIsChecked() {
    var viewer = new Actor("vic", Role.VIEWER, Actor.Lane.API);
    var repos =
        List.of(
            Map.of("url", "https://github.com/acme/app.git", "path", "app"),
            Map.of("url", "https://github.com/acme/web.git", "path", "app"));

    var refused =
        assertThrows(
            WriteRefused.class,
            () -> Acting.by(viewer, () -> operations.writeSection("acme", "repos", repos, null)));

    assertEquals(Refusal.Kind.READ_ONLY, refused.refusal().kind());
  }

  @Test
  void aReadOnlyCredentialIsNeverHandedADefinition() {
    var viewer = new Actor("vic", Role.VIEWER, Actor.Lane.API);

    var refused =
        assertThrows(
            ApiException.class, () -> Acting.by(viewer, () -> operations.definition("acme")));

    assertEquals(ErrorCode.READ_ONLY_CREDENTIAL, refused.failure().errorCode());
    assertEquals(
        "Your credential is read-only and cannot read a project's definition, which holds its services' secrets.",
        refused.getMessage());
  }

  @Test
  void aSectionThereIsNoneOfOrAValueThatIsNoneIsRefused() {
    assertEquals(
        "'git' is not a section of a project definition. The sections are: description, image,"
            + " resources, runtimes, repos, services, processes, packages, agent, pipeline.",
        assertThrows(
                IllegalArgumentException.class,
                () -> operations.writeSection("acme", "git", Map.of(), null))
            .getMessage());
    assertEquals(
        "resources.cpu must be a whole number.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    operations.writeSection(
                        "acme",
                        "resources",
                        Map.of("cpu", "4", "memory", "8GB", "disk", "50GB"),
                        null))
            .getMessage());
    var before = operations.definition("acme");
    assertEquals(
        "resources.disk must be a size such as 50GB: a whole number, 1 or more, and a unit (MB,"
            + " GB, TB, MiB, GiB, TiB); got '50gigs'.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    operations.writeSection(
                        "acme",
                        "resources",
                        Map.of("cpu", 4, "memory", "8GB", "disk", "50gigs"),
                        null))
            .getMessage());
    assertEquals(
        "resources.cpu must be a whole number of cores from 1 to 1024, such as 4; got 4096.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    operations.writeSection(
                        "acme",
                        "resources",
                        Map.of("cpu", 4096, "memory", "8GB", "disk", "50GB"),
                        null))
            .getMessage());
    assertEquals(before, operations.definition("acme"));
  }
}
