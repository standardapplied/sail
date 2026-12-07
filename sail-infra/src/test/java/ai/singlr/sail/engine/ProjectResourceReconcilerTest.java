/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.engine.ProjectResourceReconciler.Change;
import ai.singlr.sail.engine.ProjectResourceReconciler.Sized;
import ai.singlr.sail.store.ProjectStore;
import java.io.IOException;
import java.util.Arrays;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.CountDownLatch;
import org.junit.jupiter.api.Test;

class ProjectResourceReconcilerTest {

  private static final String BUILT_AT = "name: acme\nresources:\n  cpu: 2\n  memory: 8GB\n";
  private static final ProjectDefinition WAS = acme(2, "8GB", "50GB");
  private static final ProjectDefinition NOW = acme(4, "16GB", "100GB");

  private static final List<Change> EVERY_CHANGE =
      List.of(
          new Change("disk", "50GB", "100GB"),
          new Change("cpu", "2", "4"),
          new Change("memory", "8GB", "16GB"));

  private static ProjectDefinition acme(int cpu, String memory, String disk) {
    return TestDefinitions.yaml(
        "name: acme\nresources:\n  cpu: " + cpu + "\n  memory: " + memory + "\n  disk: " + disk);
  }

  @Test
  void theTemplateEveryWorkspaceAndTheProjectsOwnContainerAreSizedWithNoRestart() throws Exception {
    var box =
        new SizedInstances()
            .template("acme", WAS, "2", "8GB", "50GB")
            .workspace("acme", "fix", "Running", "2", "8GB", "50GB")
            .workspace("acme", "uday", "Stopped", "2", "8GB", "50GB")
            .own("acme", "Running", "2", "8GB", "50GB");

    var sized = box.reconciler().reconcile(NOW);

    assertEquals(
        List.of(
            new Sized("acme--tmpl", false, EVERY_CHANGE, List.of(), false),
            new Sized("acme-fix", true, EVERY_CHANGE, List.of(), false),
            new Sized("acme-uday", false, EVERY_CHANGE, List.of(), false),
            new Sized("acme", true, EVERY_CHANGE, List.of(), false)),
        sized);
    assertEquals(
        List.of(
            "incus config device override acme--tmpl root size=100GB",
            "incus config set acme--tmpl limits.cpu=4 limits.memory=16GB",
            "incus config set acme--tmpl user.sail.template.inputs="
                + ProjectProvisioner.inputs(NOW, Optional.empty()),
            "incus config device override acme-fix root size=100GB",
            "incus config set acme-fix limits.cpu=4 limits.memory=16GB",
            "incus config device override acme-uday root size=100GB",
            "incus config set acme-uday limits.cpu=4 limits.memory=16GB",
            "incus config device override acme root size=100GB",
            "incus config set acme limits.cpu=4 limits.memory=16GB"),
        box.writes());
  }

  @Test
  void aProjectWithNoContainerOfItsOwnIsSizedInItsWorkspaces() throws Exception {
    var box = new SizedInstances().workspace("acme", "fix", "Running", "2", "8GB", "100GB");

    var sized = box.reconciler().reconcile(NOW);

    assertEquals(
        List.of(
            new Sized(
                "acme-fix",
                true,
                List.of(new Change("cpu", "2", "4"), new Change("memory", "8GB", "16GB")),
                List.of(),
                false)),
        sized);
    assertEquals(
        List.of("incus config set acme-fix limits.cpu=4 limits.memory=16GB"), box.writes());
  }

  @Test
  void aContainerAlreadyAtTheSizeIsLeftUntouched() throws Exception {
    var box =
        new SizedInstances()
            .template("acme", NOW, "4", "16GB", "100GB")
            .workspace("acme", "fix", "Running", "4", "16 gb", "100GB");

    var sized = box.reconciler().reconcile(NOW);

    assertEquals(
        List.of(
            new Sized("acme--tmpl", false, List.of(), List.of(), false),
            new Sized("acme-fix", true, List.of(), List.of(), false)),
        sized);
    assertEquals(List.of(), box.writes());
  }

  @Test
  void aFrozenContainerIsLiveAndALimitNeverSetReadsUnset() throws Exception {
    var box = new SizedInstances().own("acme", "Frozen", null, null, "100GB");

    var sized = box.reconciler().reconcile(NOW);

    assertEquals(
        List.of(
            new Sized(
                "acme",
                true,
                List.of(new Change("cpu", "unset", "4"), new Change("memory", "unset", "16GB")),
                List.of(),
                false)),
        sized);
  }

  @Test
  void aContainerWithNoDiskQuotaOfItsOwnKeepsNone() throws Exception {
    var box = new SizedInstances().own("acme", "Running", "4", "16GB", "");

    var sized = box.reconciler().reconcile(NOW);

    assertEquals(List.of(new Sized("acme", true, List.of(), List.of(), false)), sized);
    assertEquals(List.of(), box.writes());
  }

  @Test
  void aContainerThatFailsIsRefusedByItselfAndTheRestAreStillSized() throws Exception {
    var box =
        new SizedInstances()
            .workspace("acme", "fix", "Running", "2", "8GB", "100GB")
            .workspace("acme", "uday", "Running", "2", "8GB", "100GB");
    box.incus().onFail("incus config set acme-fix", "Error: cgroup write failed");

    var sized = box.reconciler().reconcile(NOW);

    var limits = List.of(new Change("cpu", "2", "4"), new Change("memory", "8GB", "16GB"));
    assertEquals(
        List.of(
            new Sized(
                "acme-fix",
                true,
                List.of(),
                List.of(
                    "Failed to set resource limits for container 'acme-fix': Error: cgroup write"
                        + " failed"),
                false),
            new Sized("acme-uday", true, limits, List.of(), false)),
        sized);
  }

  @Test
  void aDiskTheBackendWillNotShrinkIsRefusedAndTheLimitsStillApply() throws Exception {
    var box = new SizedInstances().workspace("acme", "fix", "Running", "2", "8GB", "200GB");
    box.incus()
        .onFail(
            "incus config device override acme-fix",
            "Error: Failed to update device \"root\": size is less than current used or reserved"
                + " space");

    var sized = box.reconciler().reconcile(NOW);

    assertEquals(
        List.of(
            new Sized(
                "acme-fix",
                true,
                List.of(new Change("cpu", "2", "4"), new Change("memory", "8GB", "16GB")),
                List.of(
                    "Failed to set disk quota for container 'acme-fix': Error: Failed to update"
                        + " device \"root\": size is less than current used or reserved space"),
                false)),
        sized);
  }

  @Test
  void aTemplateBuiltFromADefinitionThatDiffersInMoreThanItsSizeStaysStale() throws Exception {
    var described = TestDefinitions.yaml(BUILT_AT + "  disk: 50GB\ndescription: before\n");
    var box = new SizedInstances().template("acme", described, "2", "8GB", "50GB");

    var sized = box.reconciler().reconcile(NOW);

    assertEquals(List.of(new Sized("acme--tmpl", false, EVERY_CHANGE, List.of(), true)), sized);
    assertEquals(
        List.of(
            "incus config device override acme--tmpl root size=100GB",
            "incus config set acme--tmpl limits.cpu=4 limits.memory=16GB"),
        box.writes());
  }

  @Test
  void aTemplateSizedByHandSinceItsBuildStaysStale() throws Exception {
    var held =
        List.of(
            Arrays.asList("3", "8GB", "50GB"),
            Arrays.asList("0-1", "8GB", "50GB"),
            Arrays.asList(null, "8GB", "50GB"),
            Arrays.asList("2", null, "50GB"),
            Arrays.asList("2", "8GB", ""));
    for (var size : held) {
      var box = new SizedInstances().template("acme", WAS, size.get(0), size.get(1), size.get(2));

      var sized = box.reconciler().reconcile(NOW);

      assertEquals(true, sized.getFirst().staleTemplate(), "holding " + size);
      assertEquals(List.of(), sized.getFirst().refused(), "holding " + size);
      assertEquals(
          List.of(),
          box.writes().stream().filter(c -> c.contains(WorkspaceTemplate.INPUTS_KEY)).toList());
    }
  }

  @Test
  void aTemplateThatRefusedAnyOfItsSizeIsNotRecordedAsBuiltForIt() throws Exception {
    var box = new SizedInstances().template("acme", WAS, "2", "8GB", "50GB");
    box.incus().onFail("incus config device override acme--tmpl", "Error: no space");

    var sized = box.reconciler().reconcile(NOW);

    assertEquals(
        List.of(
            new Sized(
                "acme--tmpl",
                false,
                List.of(new Change("cpu", "2", "4"), new Change("memory", "8GB", "16GB")),
                List.of("Failed to set disk quota for container 'acme--tmpl': Error: no space"),
                true)),
        sized);
    assertEquals(
        List.of(
            "incus config device override acme--tmpl root size=100GB",
            "incus config set acme--tmpl limits.cpu=4 limits.memory=16GB"),
        box.writes());
  }

  @Test
  void aTemplateWhoseRecordCannotBeWrittenSaysSoAndStaysStale() throws Exception {
    var box = new SizedInstances().template("acme", WAS, "2", "8GB", "50GB");
    box.incus().onFail("incus config set acme--tmpl user.sail.template.inputs", "Error: locked");

    var sized = box.reconciler().reconcile(NOW);

    assertEquals(
        List.of(
            "Failed to record acme--tmpl as built for its new size, so it stays stale: Error:"
                + " locked"),
        sized.getFirst().refused());
    assertEquals(true, sized.getFirst().staleTemplate());
  }

  @Test
  void aContainerAnotherChangeHoldsIsRefusedAsBusyAndNeverWritten() throws Exception {
    var box =
        new SizedInstances()
            .template("acme", WAS, "2", "8GB", "50GB")
            .workspace("acme", "fix", "Running", "2", "8GB", "100GB");
    var taken = new CountDownLatch(1);
    var release = new CountDownLatch(1);
    var building =
        Thread.ofVirtual()
            .start(
                () -> {
                  try (var held = ContainerConfig.hold(SailPaths.locksDir(), "acme--tmpl")) {
                    taken.countDown();
                    release.await();
                  } catch (IOException | InterruptedException e) {
                    throw new IllegalStateException(e);
                  }
                });
    taken.await();
    var clock = new long[] {0};

    List<Sized> sized;
    try {
      sized =
          new ProjectResourceReconciler(
                  box.incus(),
                  box.incus(),
                  () -> clock[0] += ProjectResourceReconciler.BUSY_WAIT.toNanos())
              .reconcile(NOW);
    } finally {
      release.countDown();
      building.join();
    }

    assertEquals(
        new Sized(
            "acme--tmpl", false, List.of(), List.of("another change of it is under way"), false),
        sized.getFirst());
    assertEquals(
        List.of("incus config set acme-fix limits.cpu=4 limits.memory=16GB"), box.writes());
  }

  @Test
  void aDryRunTakesNoLockSoItSaysWhatItWouldChangeOfAContainerAnotherChangeHolds()
      throws Exception {
    var box = new SizedInstances().workspace("acme", "fix", "Running", "2", "8GB", "100GB");
    var taken = new CountDownLatch(1);
    var release = new CountDownLatch(1);
    var changing =
        Thread.ofVirtual()
            .start(
                () -> {
                  try (var held = ContainerConfig.hold(SailPaths.locksDir(), "acme-fix")) {
                    taken.countDown();
                    release.await();
                  } catch (IOException | InterruptedException e) {
                    throw new IllegalStateException(e);
                  }
                });
    taken.await();
    var clock = new long[] {0};

    List<Sized> sized;
    try {
      sized =
          new ProjectResourceReconciler(
                  box.incus(),
                  new ShellExecutor(true),
                  () -> clock[0] += ProjectResourceReconciler.BUSY_WAIT.toNanos())
              .reconcile(NOW);
    } finally {
      release.countDown();
      changing.join();
    }

    assertEquals(
        List.of(new Change("cpu", "2", "4"), new Change("memory", "8GB", "16GB")),
        sized.getFirst().applied());
    assertEquals(List.of(), box.writes());
  }

  @Test
  void aContainerNoLongerTheProjectsOnceItsLockIsHeldIsPassedOver() throws Exception {
    var box = new SizedInstances().workspace("acme", "fix", "Running", "2", "8GB", "100GB");
    box.incus()
        .onOk(
            "incus list ^acme-fix$",
            "[{\"name\":\"acme-fix\",\"type\":\"container\",\"status\":\"Running\",\"config\":"
                + "{\"user.sail.project\":\"beta\",\"user.sail.workspace\":\"fix\"}}]");

    assertEquals(List.of(), box.reconciler().reconcile(NOW));
    assertEquals(List.of(), box.writes());
  }

  @Test
  void aRunningContainerThatCannotBeReadAgainIsRefusedAsRunningAndNeverWritten() throws Exception {
    var box = new SizedInstances().workspace("acme", "fix", "Running", "2", "8GB", "100GB");
    box.incus().onFail("incus list ^acme-fix$", "Error: daemon went away");

    assertEquals(
        List.of(
            new Sized(
                "acme-fix",
                true,
                List.of(),
                List.of("incus list failed: Error: daemon went away"),
                false)),
        box.reconciler().reconcile(NOW));
    assertEquals(List.of(), box.writes());
  }

  @Test
  void aContainerGoneSinceItWasListedIsPassedOver() throws Exception {
    var box = new SizedInstances().workspace("acme", "fix", "Running", "2", "8GB", "100GB");
    box.incus().onOk("incus list ^acme-fix$", "[]");

    assertEquals(List.of(), box.reconciler().reconcile(NOW));
    assertEquals(List.of(), box.writes());
  }

  @Test
  void anotherProjectsWorkspaceACopyAndAnInstanceOfAnotherNameAreNeverSized() throws Exception {
    var box =
        new SizedInstances()
            .workspace("beta", "fix", "Running", "2", "8GB", "50GB")
            .listed(
                "acme-copy",
                "Running",
                "\"user.sail.project\":\"acme\",\"user.sail.workspace\":\"fix\"",
                "2",
                "8GB",
                "50GB")
            .own("acme-fix", "Running", "2", "8GB", "50GB")
            .listed("acme", "virtual-machine", "Running", "", "2", "8GB", "50GB");

    assertEquals(List.of(), box.reconciler().reconcile(NOW));
    assertEquals(List.of("incus list --format json"), box.incus().invocations());
  }

  @Test
  void aProjectNamedAsAnotherProjectsWorkspaceOrTemplateNeverSizesIt() throws Exception {
    var box =
        new SizedInstances()
            .template("acme", WAS, "2", "8GB", "50GB")
            .workspace("acme", "fix", "Running", "2", "8GB", "50GB");
    var sized = "\nresources:\n  cpu: 4\n  memory: 16GB\n  disk: 100GB\n";

    assertEquals(
        List.of(), box.reconciler().reconcile(TestDefinitions.yaml("name: acme-fix" + sized)));
    assertEquals(
        List.of(), box.reconciler().reconcile(TestDefinitions.yaml("name: acme--tmpl" + sized)));
    assertEquals(List.of(), box.writes());
  }

  @Test
  void aDefinitionWithNoResourcesSizesNothing() throws Exception {
    var box = new SizedInstances().own("acme", "Running", "2", "8GB", "50GB");

    assertEquals(List.of(), box.reconciler().reconcile(TestDefinitions.yaml("name: acme\n")));
    assertEquals(List.of(), box.writes());
  }

  @Test
  void aCatalogIsReconciledProjectByProjectNamingWhatMovedAndWhatRefused() {
    var box =
        new SizedInstances()
            .own("acme", "Running", "2", "8GB", "100GB")
            .workspace("acme", "fix", "Running", "4", "16GB", "200GB")
            .own("static", "Running", "4", "16GB", "100GB");
    box.incus().onFail("incus config device override acme-fix", "Error: no space");
    var sizedAsNow = "resources:\n  cpu: 4\n  memory: 16GB\n  disk: 100GB\n";

    var outcome =
        box.reconciler()
            .reconcileCatalog(
                List.of(
                    row("acme", "name: acme\n" + sizedAsNow),
                    row("static", "name: static\n" + sizedAsNow),
                    row("ghost", "name: ghost\n" + sizedAsNow),
                    row("unsized", "name: unsized\n"),
                    row("unread", "name: [\n")));

    assertEquals(List.of("acme"), outcome.resized());
    assertEquals(
        List.of("acme-fix — Failed to set disk quota for container 'acme-fix': Error: no space"),
        outcome.refused());
    assertEquals(
        1, box.incus().invocations().stream().filter("incus list --format json"::equals).count());
  }

  @Test
  void aCatalogOnABoxWhoseIncusCannotBeReadIsLeftQuietly() {
    var incus = new ScriptedShellExecutor().onFail("incus list", "permission denied");

    var outcome =
        new ProjectResourceReconciler(incus, incus, System::nanoTime)
            .reconcileCatalog(List.of(row("acme", "name: acme\nresources:\n  cpu: 4\n")));

    assertEquals(new ProjectResourceReconciler.FleetOutcome(List.of(), List.of()), outcome);
  }

  private static ProjectStore.ProjectRow row(String name, String definition) {
    return new ProjectStore.ProjectRow(
        name, definition, "uday", DateTimeUtils.now(), "uday", DateTimeUtils.now());
  }
}
