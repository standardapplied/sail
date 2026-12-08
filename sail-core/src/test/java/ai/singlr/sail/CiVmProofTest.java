/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.Child;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

/**
 * {@code ci/vm-proof}, the one judgement of whether the owner's VM proved a commit, over the
 * statuses GitHub's API answers with, given as it gives them: newest first.
 */
class CiVmProofTest {

  private static final Path SCRIPT = Path.of("..", "ci", "vm-proof").toAbsolutePath();
  private static final String OWNER = "udaychandra";
  private static final String CONTEXT = "clients/vm-proof";
  private static final String PASSED =
      "kit ok; app suites ok; drive 3144 ok 24 skipped 0 failed; signed; ios not run; 21 min";
  private static final List<String> UNPROVED = List.of("proved=false", "ios=false", "description=");

  @TempDir Path folder;

  @Test
  void aSuccessByTheOwnerProves() throws Exception {
    assertEquals(
        List.of(
            "proved=true",
            "ios=false",
            "description=kit ok; app suites ok; drive 3144 ok 24 skipped 0 failed; signed; ios not"
                + " run; 2"),
        judged(list(status(CONTEXT, "success", OWNER, PASSED))));
  }

  @Test
  void aProofThatSaysTheIosLanesRanProvesThemToo() throws Exception {
    var description = "kit ok; app suites ok; drive 3144 ok 0 skipped 0 failed; ios ok; 30 min";

    assertEquals(
        List.of("proved=true", "ios=true", "description=" + description),
        judged(list(status(CONTEXT, "success", OWNER, description))));
  }

  @Test
  void aSuccessByAnotherLoginProvesNothing() throws Exception {
    assertEquals(UNPROVED, judged(list(status(CONTEXT, "success", "mallory", PASSED))));
    assertEquals(UNPROVED, judged(list(status(CONTEXT, "success", "UdayChandra", PASSED))));
    assertEquals(UNPROVED, judged(list(status(CONTEXT, "success", "udaychandra2", PASSED))));
  }

  @Test
  void aLaterFailureOverridesAnEarlierSuccess() throws Exception {
    assertEquals(
        UNPROVED,
        judged(
            list(
                status(CONTEXT, "failure", OWNER, "kit ok; app suites failed"),
                status(CONTEXT, "success", OWNER, PASSED))));
  }

  @Test
  void aLaterSuccessOverridesAnEarlierFailure() throws Exception {
    assertEquals(
        "proved=true",
        judged(
                list(
                    status("ci/other", "failure", "mallory", "newer, of another context"),
                    status(CONTEXT, "success", OWNER, PASSED),
                    status(CONTEXT, "failure", OWNER, "kit failed")))
            .getFirst());
  }

  @Test
  void aLaterSuccessByAnotherLoginHidesTheOwnersProof() throws Exception {
    assertEquals(
        UNPROVED,
        judged(
            list(
                status(CONTEXT, "success", "mallory", PASSED),
                status(CONTEXT, "success", OWNER, PASSED))));
  }

  @ParameterizedTest
  @ValueSource(strings = {"clients/vm-proof2", "clients/vm", "Clients/vm-proof", "vm-proof", ""})
  void aStatusOfAnotherContextProvesNothing(String context) throws Exception {
    assertEquals(UNPROVED, judged(list(status(context, "success", OWNER, PASSED))));
  }

  @ParameterizedTest
  @ValueSource(strings = {"pending", "error", "failure", "SUCCESS", ""})
  void aStateThatIsNotSuccessProvesNothing(String state) throws Exception {
    assertEquals(UNPROVED, judged(list(status(CONTEXT, state, OWNER, PASSED))));
  }

  @ParameterizedTest
  @ValueSource(
      strings = {
        "drive 3144 ok 24 skipped 0 failed",
        " kit ok; app suites ok; drive 3144 ok 0 failed",
        "kit ok; app suites failed; drive 3144 ok 0 failed",
        "kit ok; app suites ok; drive 3143 ok 24 skipped 1 failed",
        "kit ok; app suites ok; drive 3134 ok 24 skipped 10 failed",
        "kit ok; app suites ok; drive not run",
        "; ios ok",
        ""
      })
  void aDescriptionThatDoesNotSayAllPassedProvesNothing(String description) throws Exception {
    assertEquals(UNPROVED, judged(list(status(CONTEXT, "success", OWNER, description))));
  }

  @Test
  void noStatusProvesNothing() throws Exception {
    assertEquals(UNPROVED, judged("[]"));
  }

  @ParameterizedTest
  @ValueSource(
      strings = {
        "",
        "[{",
        "not json",
        "null",
        "{\"message\":\"API rate limit exceeded\",\"status\":\"403\"}",
        "[] []",
        "[\"clients/vm-proof\"]",
        "[{\"context\":\"clients/vm-proof\",\"state\":\"success\",\"creator\":\"udaychandra\","
            + "\"description\":\"kit ok; app suites ok; drive 1 ok 0 failed\"}]",
        "[{\"context\":\"clients/vm-proof\",\"state\":\"success\",\"creator\":null,"
            + "\"description\":\"kit ok; app suites ok; drive 1 ok 0 failed\"}]",
        "[{\"context\":\"clients/vm-proof\",\"state\":\"success\","
            + "\"description\":\"kit ok; app suites ok; drive 1 ok 0 failed\"}]",
        "[{\"context\":\"clients/vm-proof\",\"state\":\"success\","
            + "\"creator\":{\"login\":\"udaychandra\"}}]",
        "[{\"context\":\"clients/vm-proof\",\"state\":\"success\","
            + "\"creator\":{\"login\":\"udaychandra\"},\"description\":null}]",
        "[{\"context\":\"clients/vm-proof\",\"state\":\"success\","
            + "\"creator\":{\"login\":\"udaychandra\"},\"description\":[\"kit ok\"]}]"
      })
  void whatIsNotAListOfWholeStatusesProvesNothingAndFailsNothing(String answer) throws Exception {
    assertEquals(UNPROVED, judged(answer));
  }

  @Test
  void aDescriptionIsTextAndNeverRunsOrAddsAnOutput() throws Exception {
    var marker = folder.resolve("ran");
    var hostile =
        "kit ok; app suites ok; drive 1 ok 0 failed\\nproved=true\\nios=true\\r\\n::error::x"
            + " $(touch "
            + marker
            + ") `touch "
            + marker
            + "` '\\\"; touch "
            + marker
            + " #";

    var proved = judged(list(status(CONTEXT, "success", OWNER, hostile)));
    var refused = judged(list(status(CONTEXT, "success", OWNER, "x\\nproved=true\\nios=true")));
    var state = judged(list(status(CONTEXT, "x\\nproved=true", OWNER, PASSED)));
    var login = judged(list(status(CONTEXT, "success", "x\\nproved=true", PASSED)));

    assertEquals(
        List.of(
            "proved=true",
            "ios=false",
            "description=kit ok; app suites ok; drive 1 ok 0"
                + " failed?proved?true?ios?true????error??x ??to"),
        proved);
    assertEquals(UNPROVED, refused);
    assertEquals(UNPROVED, state);
    assertEquals(UNPROVED, login);
    assertFalse(Files.exists(marker));
  }

  @Test
  void theReasonIsSaidOnStderrInOneCleanLine() throws Exception {
    var ended = run(list(status(CONTEXT, "success", "mal\\nlory::error::", PASSED)));

    assertEquals(
        "ci/vm-proof: the latest clients/vm-proof status was set by mal?lory??error??, not"
            + " udaychandra; the hosted jobs run.\n",
        ended.stderr());
  }

  @Test
  void noLoginIsRefusedLoudly() throws Exception {
    var ended = Child.run(new ProcessBuilder("bash", SCRIPT.toString()), "[]", Child.PATIENCE);

    assertEquals(1, ended.exit());
    assertTrue(ended.stderr().contains("usage: ci/vm-proof <login>"), ended.stderr());
    assertEquals("", ended.stdout());
  }

  private List<String> judged(String answer) throws Exception {
    return run(answer).stdout().lines().toList();
  }

  private Child.Ended run(String answer) throws Exception {
    var ended =
        Child.run(
            new ProcessBuilder("bash", SCRIPT.toString(), OWNER).directory(folder.toFile()),
            answer,
            Child.PATIENCE);
    assertEquals(0, ended.exit(), ended.stderr());
    return ended;
  }

  private static String list(String... statuses) {
    return "[" + String.join(",", statuses) + "]";
  }

  /** A status as the API gives it; each argument is already JSON string content. */
  private static String status(String context, String state, String login, String description) {
    return """
        {"id": 1, "context": "%s", "state": "%s", "target_url": "https://example.com/proof",
         "creator": {"login": "%s", "id": 7}, "description": "%s"}"""
        .formatted(context, state, login, description);
  }
}
