/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.PageToken;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.stream.Collectors;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class MessagingRouterTest {

  private MessagingServerFixture fixture;
  private MessagingServerFixture.Caller ada;
  private MessagingServerFixture.Caller bob;
  private MessagingServerFixture.Caller admin;

  @BeforeEach
  void setUp() throws Exception {
    fixture = MessagingServerFixture.start();
    ada = fixture.addPerson("ada", "Ada Lovelace", "member");
    bob = fixture.addPerson("bob", null, "member");
    admin = fixture.addPerson("boss", "Boss Admin", "admin");
  }

  @AfterEach
  void tearDown() {
    fixture.close();
  }

  @Test
  void mountServesMePreferencesAndUnknownPathsWithoutBreakingApiRouter() throws Exception {
    var me = fixture.send("GET", "/v1/me", ada.token(), null);
    assertEquals(200, me.statusCode());
    assertEquals(
        Optional.of(Long.toString(fixture.stores().streamLog().position())),
        me.headers().firstValue(MessagingViews.SEQ_HEADER));
    var meBody = YamlUtil.parseMap(me.body());
    assertEquals(1, meBody.get("schema_version"));
    assertEquals(
        Map.of("id", ada.id(), "name", "Ada Lovelace", "role", "member"), meBody.get("person"));
    assertEquals(0, meBody.get("inbox_open"));
    assertEquals(List.of(), meBody.get("channels"));

    var getPref = fixture.send("GET", "/v1/me/preferences", ada.token(), null);
    assertEquals(200, getPref.statusCode());
    assertEquals(
        Map.of("schema_version", 1, "session_form", "chat"), YamlUtil.parseMap(getPref.body()));

    var putPref =
        fixture.send("PUT", "/v1/me/preferences", ada.token(), Map.of("session_form", "both"));
    assertEquals(200, putPref.statusCode());
    assertEquals(
        Map.of("schema_version", 1, "session_form", "both"), YamlUtil.parseMap(putPref.body()));

    var apiNotFound = fixture.send("GET", "/v1/nowhere", ada.token(), null);
    var mexico = fixture.send("GET", "/v1/mexico", ada.token(), null);
    var badChannelPath = fixture.send("GET", "/v1/channels/a/b/c", ada.token(), null);
    var badThreadPath = fixture.send("GET", "/v1/threads/a/b/c", ada.token(), null);
    assertEquals(404, apiNotFound.statusCode());
    assertEquals(404, mexico.statusCode());
    assertEquals(apiNotFound.body(), mexico.body());
    assertEquals(apiNotFound.body(), badChannelPath.body());
    assertEquals(apiNotFound.body(), badThreadPath.body());

    var wrongMethod = fixture.send("GET", "/v1/channels", ada.token(), null);
    assertEquals(405, wrongMethod.statusCode());
    assertEquals("method_not_allowed", errorCode(wrongMethod));

    var unauth = fixture.send("GET", "/v1/mexico", null, null);
    assertEquals(401, unauth.statusCode());
    assertEquals(401, fixture.send("GET", "/v1/me", null, null).statusCode());
  }

  @Test
  void happyPathsReplaysConflictsAndSeqHeadersWorkEndToEnd() throws Exception {
    var start = fixture.stores().streamLog().position();
    var createdCh =
        fixture.send("POST", "/v1/channels", ada.token(), Map.of("client_id", "c1", "name", "app"));
    assertEquals(201, createdCh.statusCode());
    var chBody = YamlUtil.parseMap(createdCh.body());
    assertEquals(1, chBody.get("schema_version"));
    var channelId = chBody.get("id").toString();
    assertEquals("app", chBody.get("name"));
    assertEquals(false, chBody.get("agents_paused"));
    assertEquals(false, chBody.get("unread"));

    var replayCh =
        fixture.send("POST", "/v1/channels", ada.token(), Map.of("client_id", "c1", "name", "app"));
    assertEquals(200, replayCh.statusCode());
    assertEquals(createdCh.body(), replayCh.body());

    var conflictChClient =
        fixture.send("POST", "/v1/channels", ada.token(), Map.of("client_id", "c1", "name", "ops"));
    assertEquals(409, conflictChClient.statusCode());
    assertEquals("conflict", errorCode(conflictChClient));

    var conflictChName =
        fixture.send("POST", "/v1/channels", bob.token(), Map.of("client_id", "c2", "name", "app"));
    assertEquals(409, conflictChName.statusCode());
    assertEquals("conflict", errorCode(conflictChName));

    var addBob =
        fixture.send(
            "POST", "/v1/channels/" + channelId + "/members", ada.token(), Map.of("id", bob.id()));
    assertEquals(201, addBob.statusCode());
    var addBobAgain =
        fixture.send(
            "POST", "/v1/channels/" + channelId + "/members", ada.token(), Map.of("id", bob.id()));
    assertEquals(200, addBobAgain.statusCode());
    assertEquals(addBob.body(), addBobAgain.body());

    var members1 = fixture.send("GET", "/v1/channels/" + channelId + "/members", ada.token(), null);
    var members2 = fixture.send("GET", "/v1/channels/" + channelId + "/members", ada.token(), null);
    assertEquals(200, members1.statusCode());
    assertEquals(Long.toString(start + 4L), seq(members1));
    assertEquals(seq(members1), seq(members2), "GET never advances Seq");

    var t1 =
        fixture.send(
            "POST",
            "/v1/channels/" + channelId + "/threads",
            ada.token(),
            Map.of("client_id", "t1", "title", "First", "text", "hello", "visibility", "channel"));
    assertEquals(201, t1.statusCode());
    var t1Body = YamlUtil.parseMap(t1.body());
    var t1Id = t1Body.get("id").toString();
    assertEquals((int) (start + 6L), t1Body.get("activity"));
    assertEquals(Map.of("id", channelId, "unread", false), t1Body.get("channel"));

    var t1Replay =
        fixture.send(
            "POST",
            "/v1/channels/" + channelId + "/threads",
            ada.token(),
            Map.of("client_id", "t1", "title", "First", "text", "hello", "visibility", "channel"));
    assertEquals(200, t1Replay.statusCode());
    assertEquals(t1.body(), t1Replay.body());

    var t1Conflict =
        fixture.send(
            "POST",
            "/v1/channels/" + channelId + "/threads",
            ada.token(),
            Map.of("client_id", "t1", "title", "Other", "text", "hello"));
    assertEquals(409, t1Conflict.statusCode());
    assertEquals("conflict", errorCode(t1Conflict));

    var addPart =
        fixture.send(
            "POST", "/v1/threads/" + t1Id + "/participants", ada.token(), Map.of("id", bob.id()));
    assertEquals(200, addPart.statusCode());

    var ownerConflict =
        fixture.send(
            "DELETE", "/v1/threads/" + t1Id + "/participants/" + ada.id(), bob.token(), null);
    assertEquals(409, ownerConflict.statusCode());

    var rmPart =
        fixture.send(
            "DELETE", "/v1/threads/" + t1Id + "/participants/" + bob.id(), ada.token(), null);
    assertEquals(200, rmPart.statusCode());

    var msg2 =
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/messages",
            ada.token(),
            Map.of("client_id", "m2", "text", "reply", "when", "after_this_step"));
    assertEquals(201, msg2.statusCode());
    var msg2Body = YamlUtil.parseMap(msg2.body());
    assertEquals(Map.of("id", channelId, "unread", false), msg2Body.get("channel"));
    assertEquals(seq(msg2), msg2Body.get("event").toString(), "the cursor of its message.added");
    var msg2Replay =
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/messages",
            ada.token(),
            Map.of("client_id", "m2", "text", "reply", "when", "after_this_step"));
    assertEquals(200, msg2Replay.statusCode());
    assertEquals(msg2.body(), msg2Replay.body());

    var msg2Conflict =
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/messages",
            ada.token(),
            Map.of("client_id", "m2", "text", "reply", "when", "now"));
    assertEquals(409, msg2Conflict.statusCode());

    var t2 =
        fixture.send(
            "POST",
            "/v1/channels/" + channelId + "/threads",
            ada.token(),
            Map.of("client_id", "t2", "text", "second thread"));
    assertEquals(201, t2.statusCode());

    var page1 =
        fixture.send("GET", "/v1/channels/" + channelId + "/threads?limit=1", bob.token(), null);
    assertEquals(200, page1.statusCode());
    var page1Body = YamlUtil.parseMap(page1.body());
    var nextToken = page1Body.get("next").toString();
    var page2 =
        fixture.send(
            "GET",
            "/v1/channels/" + channelId + "/threads?before=" + nextToken + "&limit=1",
            bob.token(),
            null);
    assertEquals(200, page2.statusCode());
    assertFalse(YamlUtil.parseMap(page2.body()).containsKey("next"));
    assertEquals(seq(page1), seq(page2));

    var msgs1 = fixture.send("GET", "/v1/threads/" + t1Id + "/messages?limit=1", bob.token(), null);
    assertEquals(200, msgs1.statusCode());
    assertEquals(seq(page1), seq(msgs1));
    var msgs2 =
        fixture.send(
            "GET", "/v1/threads/" + t1Id + "/messages?before_seq=2&limit=5", bob.token(), null);
    assertEquals(200, msgs2.statusCode());
    @SuppressWarnings("unchecked")
    var msgList = (List<Map<String, Object>>) YamlUtil.parseMap(msgs2.body()).get("messages");
    assertEquals(1, msgList.size());
    assertEquals(1, msgList.getFirst().get("seq"));

    var readThread =
        fixture.send("POST", "/v1/threads/" + t1Id + ":read", bob.token(), Map.of("seq", 1));
    assertEquals(200, readThread.statusCode());
    assertEquals(1, YamlUtil.parseMap(readThread.body()).get("last_read_seq"));
    assertEquals(
        Map.of("id", channelId, "unread", true),
        YamlUtil.parseMap(readThread.body()).get("channel"),
        "the thread's second message is unread still");

    var getThreadBob = fixture.send("GET", "/v1/threads/" + t1Id, bob.token(), null);
    assertEquals(200, getThreadBob.statusCode());
    assertEquals(Long.toString(start + 14L), seq(getThreadBob));
    var getThreadBobBody = YamlUtil.parseMap(getThreadBob.body());
    assertEquals(1, getThreadBobBody.get("schema_version"));
    assertEquals(t1Id, getThreadBobBody.get("id"));
    assertEquals(1, getThreadBobBody.get("last_read_seq"));
    assertEquals((int) (start + 10L), getThreadBobBody.get("activity"));

    var getThreadAda = fixture.send("GET", "/v1/threads/" + t1Id, ada.token(), null);
    assertEquals(200, getThreadAda.statusCode());
    assertEquals(Long.toString(start + 14L), seq(getThreadAda));
    var getThreadAdaBody = YamlUtil.parseMap(getThreadAda.body());
    assertEquals(2, getThreadAdaBody.get("last_read_seq"));
    assertEquals((int) (start + 10L), getThreadAdaBody.get("activity"));

    var postThread = fixture.send("POST", "/v1/threads/" + t1Id, ada.token(), Map.of());
    assertEquals(405, postThread.statusCode());
    assertEquals("method_not_allowed", errorCode(postThread));

    var deleteThread = fixture.send("DELETE", "/v1/threads/" + t1Id, ada.token(), null);
    assertEquals(405, deleteThread.statusCode());
    assertEquals("method_not_allowed", errorCode(deleteThread));

    var readChannel =
        fixture.send("POST", "/v1/channels/" + channelId + ":read", bob.token(), upToNow());
    assertEquals(200, readChannel.statusCode());
    assertEquals(false, YamlUtil.parseMap(readChannel.body()).get("unread"));
    assertEquals((int) (start + 14L), YamlUtil.parseMap(readChannel.body()).get("read_up_to"));

    var meAfter = fixture.send("GET", "/v1/me", bob.token(), null);
    assertEquals(200, meAfter.statusCode());
    assertEquals(Long.toString(start + 16L), seq(meAfter));

    var rmBob =
        fixture.send(
            "DELETE", "/v1/channels/" + channelId + "/members/" + bob.id(), ada.token(), null);
    assertEquals(204, rmBob.statusCode());
    assertEquals("", rmBob.body());

    var rmLast =
        fixture.send(
            "DELETE", "/v1/channels/" + channelId + "/members/" + ada.id(), ada.token(), null);
    assertEquals(409, rmLast.statusCode());
  }

  @Test
  void nonMemberLeftMemberAdminAndRestrictedNonParticipantGetIdenticalNotFound() throws Exception {
    var chId =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/channels",
                        ada.token(),
                        Map.of("client_id", "c1", "name", "app"))
                    .body())
            .get("id")
            .toString();
    fixture.send("POST", "/v1/channels/" + chId + "/members", ada.token(), Map.of("id", bob.id()));
    fixture.send("DELETE", "/v1/channels/" + chId + "/members/" + bob.id(), ada.token(), null);
    var outsider = fixture.addPerson("outsider", "Out", "member");
    var unknownChannel = Ids.newId().toString();
    var unknownThread = Ids.newId().toString();

    var refChannel404 =
        fixture.send("GET", "/v1/channels/" + unknownChannel + "/members", ada.token(), null);
    assertEquals(404, refChannel404.statusCode());
    for (var caller : List.of(outsider, bob, admin)) {
      assertChannel404(refChannel404.body(), chId, caller.token());
    }

    fixture.send(
        "POST", "/v1/channels/" + chId + "/members", ada.token(), Map.of("id", admin.id()));
    var secretId =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/channels/" + chId + "/threads",
                        ada.token(),
                        Map.of("client_id", "s1", "text", "secret", "visibility", "restricted"))
                    .body())
            .get("id")
            .toString();

    var refThread404 =
        fixture.send("GET", "/v1/threads/" + unknownThread + "/messages", ada.token(), null);
    assertEquals(404, refThread404.statusCode());
    for (var caller : List.of(outsider, bob, admin)) {
      assertThread404(refThread404.body(), secretId, caller.token());
    }
  }

  @Test
  void machineTokenWithoutPersonGets403AndBadInputsGetExact422Or400Refusals() throws Exception {
    var machine = fixture.machineToken("ci-bot", "admin");
    var forbidden = fixture.send("GET", "/v1/me", machine, null);
    assertEquals(403, forbidden.statusCode());
    assertEquals("forbidden", errorCode(forbidden));
    assertEquals("This credential acts for no person.", errorMessage(forbidden));
    var noOne = fixture.send("GET", "/v1/channels/any/candidates", machine, null);
    assertEquals(403, noOne.statusCode());
    assertEquals("This credential acts for no person.", errorMessage(noOne));

    var chId =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/channels",
                        ada.token(),
                        Map.of("client_id", "c1", "name", "app"))
                    .body())
            .get("id")
            .toString();
    var threadId =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/channels/" + chId + "/threads",
                        ada.token(),
                        Map.of("client_id", "t1", "text", "hi"))
                    .body())
            .get("id")
            .toString();

    assert422(
        "Unknown field 'repositories'.",
        fixture.send(
            "POST",
            "/v1/channels",
            ada.token(),
            Map.of("client_id", "c2", "name", "ops", "repositories", List.of())));
    assert422(
        "Unknown field 'computer'.",
        fixture.send(
            "POST",
            "/v1/channels",
            ada.token(),
            Map.of("client_id", "c2", "name", "ops", "computer", Map.of())));
    assert422(
        "mentions must be a list of ids.",
        fixture.send(
            "POST",
            "/v1/channels/" + chId + "/threads",
            ada.token(),
            Map.of("client_id", "t2", "text", "hi", "mentions", bob.id())));
    assert422(
        "mentions must be a list of ids.",
        fixture.send(
            "POST",
            "/v1/threads/" + threadId + "/messages",
            ada.token(),
            Map.of("client_id", "m2", "text", "hi", "when", "now", "mentions", List.of(123))));
    assert422(
        "direct must be \"owner\" or \"participants\".",
        fixture.send("PUT", "/v1/threads/" + threadId + "/direct", ada.token(), Map.of()));
    assert422(
        "direct must be \"owner\" or \"participants\".",
        fixture.send(
            "PUT", "/v1/threads/" + threadId + "/direct", ada.token(), Map.of("direct", 123)));
    assert422(
        "direct must be \"owner\" or \"participants\".",
        fixture.send(
            "PUT", "/v1/threads/" + threadId + "/direct", ada.token(), Map.of("direct", "all")));
    assert422(
        "Unknown field 'extra'.",
        fixture.send(
            "PUT",
            "/v1/threads/" + threadId + "/direct",
            ada.token(),
            Map.of("direct", "owner", "extra", 1)));
    assert422(
        "Unknown field 'extra'.",
        fixture.send("POST", "/v1/channels/" + chId + ":read", ada.token(), Map.of("extra", 1)));
    assertEquals(
        200,
        fixture.send("POST", "/v1/channels/" + chId + ":read", ada.token(), null).statusCode(),
        "empty body marks all threads in the channel read up to the current cursor");
    assert422(
        "up_to must be an integer.",
        fixture.send("POST", "/v1/channels/" + chId + ":read", ada.token(), Map.of("up_to", "9")));
    assert422(
        "up_to must be at least 1.",
        fixture.send("POST", "/v1/channels/" + chId + ":read", ada.token(), Map.of("up_to", 0)));
    var stands = fixture.stores().streamLog().position();
    assert422(
        "up_to must be at most " + stands + ", where the stream stands.",
        fixture.send(
            "POST", "/v1/channels/" + chId + ":read", ada.token(), Map.of("up_to", stands + 1)));

    assert422(
        "name must be a string.",
        fixture.send("POST", "/v1/channels", ada.token(), Map.of("client_id", "c2", "name", 123)));
    assert422(
        "client_id is required.",
        fixture.send("POST", "/v1/channels", ada.token(), Map.of("name", "ops")));
    assert422(
        "title must be a string.",
        fixture.send(
            "POST",
            "/v1/channels/" + chId + "/threads",
            ada.token(),
            Map.of("client_id", "t2", "title", 99, "text", "hi")));
    assert422(
        "visibility must be \"channel\" or \"restricted\".",
        fixture.send(
            "POST",
            "/v1/channels/" + chId + "/threads",
            ada.token(),
            Map.of("client_id", "t2", "text", "hi", "visibility", "public")));
    assert422(
        "when must be \"now\" or \"after_this_step\".",
        fixture.send(
            "POST",
            "/v1/threads/" + threadId + "/messages",
            ada.token(),
            Map.of("client_id", "m2", "text", "hi")));
    assert422(
        "when must be \"now\" or \"after_this_step\".",
        fixture.send(
            "POST",
            "/v1/threads/" + threadId + "/messages",
            ada.token(),
            Map.of("client_id", "m2", "text", "hi", "when", 123)));
    assert422(
        "when must be \"now\" or \"after_this_step\".",
        fixture.send(
            "POST",
            "/v1/threads/" + threadId + "/messages",
            ada.token(),
            Map.of("client_id", "m2", "text", "hi", "when", "later")));

    assert422(
        "seq must be an integer.",
        fixture.send("POST", "/v1/threads/" + threadId + ":read", ada.token(), Map.of()));
    assert422(
        "seq must be an integer.",
        fixture.send("POST", "/v1/threads/" + threadId + ":read", ada.token(), Map.of("seq", "1")));
    assert422(
        "seq must be an integer.",
        fixture.send("POST", "/v1/threads/" + threadId + ":read", ada.token(), Map.of("seq", 1.5)));
    assert422(
        "Read seq must be between 1 and 1.",
        fixture.send(
            "POST",
            "/v1/threads/" + threadId + ":read",
            ada.token(),
            Map.of("seq", 3_000_000_000L)));

    assert422(
        "limit must be an integer between 1 and 100.",
        fixture.send("GET", "/v1/channels/" + chId + "/threads?limit=abc", ada.token(), null));
    assert422(
        "Page limit must be between 1 and 100.",
        fixture.send("GET", "/v1/channels/" + chId + "/threads?limit=101", ada.token(), null));
    assert422(
        "Page token must be a valid opaque cursor.",
        fixture.send("GET", "/v1/channels/" + chId + "/threads?before=!!!", ada.token(), null));
    assert422(
        "before_seq must be a positive integer.",
        fixture.send(
            "GET", "/v1/threads/" + threadId + "/messages?before_seq=x", ada.token(), null));
    assert422(
        "before_seq must be at least 1.",
        fixture.send(
            "GET", "/v1/threads/" + threadId + "/messages?before_seq=0", ada.token(), null));

    assertEquals(
        400,
        fixture
            .sendRaw("POST", "/v1/channels", ada.token(), "application/json", "{bad")
            .statusCode());
    assertEquals(
        415, fixture.sendRaw("POST", "/v1/channels", ada.token(), "text/plain", "{}").statusCode());
    assertEquals(
        413,
        fixture
            .sendRaw(
                "POST",
                "/v1/channels",
                ada.token(),
                "application/json",
                "{\"client_id\":\"c\",\"name\":\"" + "a".repeat(70_000) + "\"}")
            .statusCode());
  }

  @Test
  void getMeStatementCountOverHttpIsFixedFrom1To200Channels() throws Exception {
    fixture.send("POST", "/v1/channels", ada.token(), Map.of("client_id", "ch-0", "name", "ch-0"));
    var beforeOne = fixture.db().statements();
    var one = fixture.send("GET", "/v1/me", ada.token(), null);
    var statementsForOne = fixture.db().statements() - beforeOne;
    assertEquals(200, one.statusCode());

    for (var i = 1; i < 200; i++) {
      var res =
          fixture.send(
              "POST",
              "/v1/channels",
              ada.token(),
              Map.of("client_id", "ch-" + i, "name", "ch-" + i));
      assertEquals(201, res.statusCode());
    }

    var before200 = fixture.db().statements();
    var twoHundred = fixture.send("GET", "/v1/me", ada.token(), null);
    var statementsFor200 = fixture.db().statements() - before200;
    assertEquals(200, twoHundred.statusCode());
    assertEquals(statementsForOne, statementsFor200);
    assertTrue(statementsForOne > 0);
  }

  @Test
  void aReadOnlyCredentialReadsAndMarksReadButWritesNothing() throws Exception {
    var channel =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST", "/v1/channels", ada.token(), Map.of("client_id", "c", "name", "ro"))
                    .body())
            .get("id")
            .toString();
    var viewer = fixture.addPerson("vera", "Vera", "viewer");
    fixture.send(
        "POST", "/v1/channels/" + channel + "/members", ada.token(), Map.of("id", viewer.id()));
    var thread =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/channels/" + channel + "/threads",
                        ada.token(),
                        Map.of("client_id", "t", "text", "hello"))
                    .body())
            .get("id")
            .toString();

    assertEquals(200, fixture.send("GET", "/v1/me", viewer.token(), null).statusCode());
    assertEquals(
        200,
        fixture
            .send("GET", "/v1/channels/" + channel + "/board", viewer.token(), null)
            .statusCode());
    assertEquals(
        200,
        fixture
            .send("POST", "/v1/threads/" + thread + ":read", viewer.token(), Map.of("seq", 1))
            .statusCode());
    assertEquals(
        200,
        fixture
            .send("POST", "/v1/channels/" + channel + ":read", viewer.token(), upToNow())
            .statusCode());
    var writes =
        List.of(
            fixture.send(
                "POST", "/v1/channels", viewer.token(), Map.of("client_id", "v", "name", "mine")),
            fixture.send(
                "POST",
                "/v1/channels/" + channel + "/members",
                viewer.token(),
                Map.of("id", ada.id())),
            fixture.send("GET", "/v1/channels/" + channel + "/candidates", viewer.token(), null),
            fixture.send(
                "DELETE", "/v1/channels/" + channel + "/members/" + ada.id(), viewer.token(), null),
            fixture.send(
                "POST",
                "/v1/channels/" + channel + "/threads",
                viewer.token(),
                Map.of("client_id", "v", "text", "hi")),
            fixture.send(
                "POST",
                "/v1/threads/" + thread + "/participants",
                viewer.token(),
                Map.of("id", viewer.id())),
            fixture.send(
                "DELETE",
                "/v1/threads/" + thread + "/participants/" + viewer.id(),
                viewer.token(),
                null),
            fixture.send(
                "POST",
                "/v1/threads/" + thread + "/agents",
                viewer.token(),
                Map.of("id", "claude-code")),
            fixture.send(
                "DELETE", "/v1/threads/" + thread + "/agents/claude-code", viewer.token(), null),
            fixture.send(
                "PUT",
                "/v1/threads/" + thread + "/direct",
                viewer.token(),
                Map.of("direct", "owner")),
            fixture.send(
                "POST",
                "/v1/threads/" + thread + "/messages",
                viewer.token(),
                Map.of("client_id", "v", "text", "hi", "when", "now")),
            fixture.send(
                "POST",
                "/v1/threads/" + thread + "/messages/" + thread + ".1:answer",
                viewer.token(),
                Map.of("client_id", "v-ans", "decision", "allow")),
            fixture.send("PUT", "/v1/threads/" + thread + "/task", viewer.token(), Map.of()),
            fixture.send("DELETE", "/v1/threads/" + thread + "/task", viewer.token(), null),
            fixture.send(
                "POST",
                "/v1/threads/" + thread + "/task:claim",
                viewer.token(),
                Map.of("client_id", "v-cl")),
            fixture.send(
                "POST",
                "/v1/threads/" + thread + "/task:renew",
                viewer.token(),
                Map.of("claim_token", Ids.newId().toString())),
            fixture.send(
                "POST",
                "/v1/threads/" + thread + "/task:release",
                viewer.token(),
                Map.of("claim_token", Ids.newId().toString())));
    for (var refused : writes) {
      assertEquals(403, refused.statusCode(), refused.body());
      assertEquals("read_only_credential", errorCode(refused));
    }
  }

  @Test
  void aBodyWhoseKeysAreNotNamesIsRefusedAsAnyUnknownField() throws Exception {
    for (var body : List.of("{1: \"x\"}", "{null: 1}")) {
      var refused = fixture.sendRaw("POST", "/v1/channels", ada.token(), "application/json", body);
      assertEquals(422, refused.statusCode(), body + " " + refused.body());
    }
  }

  @Test
  void candidatesAreReadByWhoeverMayAddAndNameOnlyWhomTheRosterListsThem() throws Exception {
    var channel =
        "/v1/channels/"
            + YamlUtil.parseMap(
                    fixture
                        .send(
                            "POST",
                            "/v1/channels",
                            ada.token(),
                            Map.of("client_id", "c", "name", "who"))
                        .body())
                .get("id");
    var candidates = channel + "/candidates";

    var listed = fixture.send("GET", candidates, ada.token(), null);
    assertEquals(200, listed.statusCode(), listed.body());
    assertEquals(Long.toString(fixture.stores().streamLog().position()), seq(listed));
    var expected =
        Stream.of(
                Map.<String, Object>of("id", bob.id(), "name", "bob", "handle", "bob"),
                Map.<String, Object>of("id", admin.id(), "name", "Boss Admin", "handle", "boss"))
            .sorted(Comparator.comparing(person -> person.get("id").toString()))
            .toList();
    assertEquals(
        Map.of("schema_version", 1, "candidates", expected), YamlUtil.parseMap(listed.body()));

    var stranger = fixture.send("GET", candidates, bob.token(), null);
    assertEquals(404, stranger.statusCode());
    assertEquals("Channel not found.", errorMessage(stranger));
    assertEquals(
        404, fixture.send("GET", candidates, admin.token(), null).statusCode(), "no admin bypass");
    assertEquals(422, fixture.send("GET", candidates + "?limit=5", ada.token(), null).statusCode());

    fixture.db().execute("UPDATE fdes SET status = 'disabled' WHERE id = ?", admin.id());
    assertEquals(
        Map.of(
            "schema_version",
            1,
            "candidates",
            List.of(Map.of("id", bob.id(), "name", "bob", "handle", "bob"))),
        YamlUtil.parseMap(fixture.send("GET", candidates, ada.token(), null).body()),
        "a disabled person is not listed");
    fixture.db().execute("UPDATE fdes SET status = 'active' WHERE id = ?", admin.id());

    fixture.send("POST", channel + "/members", ada.token(), Map.of("id", bob.id()));
    fixture.fdes().restrict("bob");
    assertEquals(
        Map.of("schema_version", 1, "candidates", List.of()),
        YamlUtil.parseMap(fixture.send("GET", candidates, bob.token(), null).body()),
        "a person scoped to no project is listed no one, as the roster lists them no one");
    fixture.fdes().grant("bob", "apollo");
    assertEquals(
        Map.of(
            "schema_version",
            1,
            "candidates",
            List.of(Map.of("id", admin.id(), "name", "Boss Admin", "handle", "boss"))),
        YamlUtil.parseMap(fixture.send("GET", candidates, bob.token(), null).body()),
        "and then only those who can touch a project they hold");
  }

  @Test
  void onlyAChannelsCreatorRemovesSomeoneElse() throws Exception {
    var channel =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/channels",
                        ada.token(),
                        Map.of("client_id", "c", "name", "own"))
                    .body())
            .get("id")
            .toString();
    var bob = fixture.addPerson("bobby", "Bobby", "member");
    var carol = fixture.addPerson("carol", "Carol", "admin");
    for (var added : List.of(bob, carol)) {
      fixture.send(
          "POST", "/v1/channels/" + channel + "/members", ada.token(), Map.of("id", added.id()));
    }

    var refused =
        fixture.send(
            "DELETE", "/v1/channels/" + channel + "/members/" + bob.id(), carol.token(), null);
    assertEquals(403, refused.statusCode());
    assertEquals("forbidden", errorCode(refused));
    assertEquals(
        "Only the channel's creator removes someone else: a member removes themself.",
        errorMessage(refused));

    assertEquals(
        204,
        fixture
            .send("DELETE", "/v1/channels/" + channel + "/members/" + bob.id(), ada.token(), null)
            .statusCode());
    assertEquals(
        204,
        fixture
            .send(
                "DELETE", "/v1/channels/" + channel + "/members/" + carol.id(), carol.token(), null)
            .statusCode());
  }

  @Test
  void aCallerWithNoCredentialLearnsNothingOfTheTable() throws Exception {
    for (var path : List.of("/v1/me", "/v1/channels", "/v1/channels/nothing/here", "/v1/threads")) {
      var refused = fixture.send("GET", path, null, null);
      assertEquals(401, refused.statusCode(), path);
      assertEquals("missing_bearer_token", errorCode(refused), path);
    }
  }

  @Test
  void theMessagingRoutesAreHeldToTheCallersRate() throws Exception {
    try (var limited =
        MessagingServerFixture.start(new RateLimitGate(new RateLimiter(1, 0d, () -> 0L)))) {
      var grace = limited.addPerson("grace", "Grace", "member");

      assertEquals(200, limited.send("GET", "/v1/me", grace.token(), null).statusCode());
      var second = limited.send("GET", "/v1/me", grace.token(), null);

      assertEquals(429, second.statusCode());
      assertEquals("rate_limited", errorCode(second));
    }
  }

  /**
   * Routes this server cannot answer with 2xx: it has no chat engine, so no thread here has steps
   * or asks. {@code ThreadTurnsTest} and {@code ThreadAsksTest} hold their answers to the cursor on
   * a server that has one.
   */
  private static final String STEPS_DETAIL = "GET /v1/threads/{thread}/steps/{message}";

  private static final String ANSWER_ASK = "POST /v1/threads/{thread}/messages/{message}:answer";

  /**
   * A thread's computer, its start, stop, look and delete, and its terminal and files tickets:
   * their cursors are {@code ThreadComputerTest}'s, {@code ComputerStartsTest}'s, {@code
   * ComputerEndsTest}'s and {@code ThreadFilesTest}'s.
   */
  private static final List<String> COMPUTER =
      List.of(
          "POST /v1/agents/{harness}:sign-in-ticket",
          "POST /v1/agents/{harness}/sign-in",
          "GET /v1/agents/{harness}/sign-in/{id}",
          "POST /v1/agents/{harness}/sign-in/{id}/code",
          "DELETE /v1/agents/{harness}/sign-in/{id}",
          "GET /v1/threads/{thread}/computer",
          "PATCH /v1/threads/{thread}/computer",
          "POST /v1/threads/{thread}/computer:start",
          "POST /v1/threads/{thread}/computer:stop",
          "GET /v1/threads/{thread}/computer/holdings",
          "POST /v1/threads/{thread}/computer:delete",
          "GET /v1/threads/{thread}/terminal/sessions",
          "PATCH /v1/threads/{thread}/terminal/sessions/{session}",
          "POST /v1/threads/{thread}/terminal:ticket",
          "POST /v1/threads/{thread}/files:ticket");

  /**
   * A channel's template's verbs and its terminal ticket, which this server, with no container
   * engine, refuses: their cursors are {@code TemplateRoutesTest}'s and {@code
   * TemplateTicketRouteTest}'s.
   */
  private static final List<String> TEMPLATE =
      List.of(
          "POST /v1/channels/{channel}/environment/template:build",
          "POST /v1/channels/{channel}/environment/template:edit",
          "POST /v1/channels/{channel}/environment/template:save",
          "POST /v1/channels/{channel}/environment/template:discard",
          "POST /v1/channels/{channel}/environment/template:take-over",
          "POST /v1/channels/{channel}/environment/template/terminal:ticket");

  @Test
  void everyRouteAnswersTheCursorItsAnswerIsTrueAtAndACommandSentAgainTheCurrentOne()
      throws Exception {
    fixture.addProject("app", List.of("claude-code", "codex"));
    var asked = new HashSet<String>();
    var channels = "/v1/channels";
    var channel =
        channels
            + "/"
            + positioned(
                    asked,
                    "POST",
                    channels,
                    channels,
                    ada,
                    Map.of("client_id", "c1", "name", "app"))
                .get("id");
    fixture.link(channel.substring(channels.length() + 1), "app");
    var members = channel + "/members";
    var inChannel = "/v1/channels/{channel}";
    positioned(asked, "POST", inChannel + "/members", members, ada, Map.of("id", bob.id()));
    positioned(asked, "GET", "/v1/me", "/v1/me", bob, null);
    positioned(asked, "GET", inChannel + "/members", members, bob, null);
    positioned(asked, "GET", inChannel + "/candidates", channel + "/candidates", bob, null);
    var thread =
        "/v1/threads/"
            + positioned(
                    asked,
                    "POST",
                    inChannel + "/threads",
                    channel + "/threads",
                    ada,
                    Map.of("client_id", "t1", "title", "First", "text", "one"))
                .get("id");
    var inThread = "/v1/threads/{thread}";
    positioned(asked, "GET", inChannel + "/threads", channel + "/threads", bob, null);
    positioned(asked, "GET", "/v1/threads", "/v1/threads?filter=active", bob, null);
    positioned(asked, "GET", inThread, thread, bob, null);
    var post = Map.<String, Object>of("client_id", "m2", "text", "two", "when", "now");
    positioned(asked, "POST", inThread + "/messages", thread + "/messages", ada, post);
    positioned(asked, "GET", inThread + "/messages", thread + "/messages", bob, null);
    positioned(asked, "POST", inThread + ":read", thread + ":read", bob, Map.of("seq", 1));
    positioned(asked, "POST", inChannel + ":read", channel + ":read", bob, upToNow());
    var bobId = Map.<String, Object>of("id", bob.id());
    positioned(asked, "POST", inThread + "/participants", thread + "/participants", ada, bobId);
    var agent = Map.<String, Object>of("id", "claude-code");
    positioned(asked, "POST", inThread + "/agents", thread + "/agents", ada, agent);
    var direct = Map.<String, Object>of("direct", "participants");
    positioned(asked, "PUT", inThread + "/direct", thread + "/direct", ada, direct);
    positioned(asked, "PUT", inThread + "/task", thread + "/task", ada, Map.of());
    positioned(asked, "GET", inChannel + "/board", channel + "/board", bob, null);
    var claimed =
        positioned(
            asked,
            "POST",
            inThread + "/task:claim",
            thread + "/task:claim",
            ada,
            Map.of("client_id", "cl-1"));
    var claimToken = claimed.get("claim_token").toString();
    var renewed =
        fixture.send(
            "POST", thread + "/task:renew", ada.token(), Map.of("claim_token", claimToken));
    assertEquals(200, renewed.statusCode());
    assertEquals(Long.toString(fixture.stores().streamLog().position()), seq(renewed));
    asked.add("POST " + inThread + "/task:renew");
    var beforeRelease = fixture.stores().streamLog().position();
    var released =
        fixture.send(
            "POST", thread + "/task:release", ada.token(), Map.of("claim_token", claimToken));
    assertEquals(200, released.statusCode());
    assertTrue(fixture.stores().streamLog().position() > beforeRelease);
    assertEquals(Long.toString(fixture.stores().streamLog().position()), seq(released));
    asked.add("POST " + inThread + "/task:release");
    positioned(asked, "DELETE", inThread + "/task", thread + "/task", ada, null);
    var stopped = fixture.send("POST", thread + ":interrupt", ada.token(), null);
    assertEquals(200, stopped.statusCode());
    assertEquals(Long.toString(fixture.stores().streamLog().position()), seq(stopped));
    asked.add("POST " + inThread + ":interrupt");
    fixture.send(
        "POST",
        thread + "/messages",
        ada.token(),
        Map.of("client_id", "m3", "text", "Bob?", "when", "now", "mentions", List.of(bob.id())));
    var inbox = positioned(asked, "GET", "/v1/inbox", "/v1/inbox", bob, null);
    var item = "/v1/inbox/" + itemsOf(inbox).getFirst().get("id");
    positioned(
        asked,
        "POST",
        "/v1/inbox/{item}:snooze",
        item + ":snooze",
        bob,
        Map.of("until", "next_reply"));
    var beforeDone = fixture.stores().streamLog().position();
    var done = fixture.send("POST", item + ":done", bob.token(), null);
    assertEquals(200, done.statusCode(), done.body());
    assertTrue(fixture.stores().streamLog().position() > beforeDone);
    assertEquals(Long.toString(fixture.stores().streamLog().position()), seq(done));
    asked.add("POST /v1/inbox/{item}:done");
    var beforeReopen = fixture.stores().streamLog().position();
    var reopened = fixture.send("POST", item + ":reopen", bob.token(), null);
    assertEquals(200, reopened.statusCode(), reopened.body());
    assertTrue(fixture.stores().streamLog().position() > beforeReopen);
    assertEquals(Long.toString(fixture.stores().streamLog().position()), seq(reopened));
    asked.add("POST /v1/inbox/{item}:reopen");
    var threadId = thread.substring("/v1/threads/".length());
    fixture
        .db()
        .execute(
            "INSERT INTO thread_turns"
                + " (thread_id, turn, agent, session, handed_from, handed_to, since)"
                + " VALUES (?1, 1, 'claude-code', 'sess-q', 0, 2, 1)",
            threadId);
    fixture.send(
        "POST",
        thread + "/messages",
        ada.token(),
        Map.of("client_id", "q-msg-1", "text", "Queued work", "when", "after_this_step"));
    positioned(
        asked,
        "POST",
        inThread + "/queue/{agent}:run-now",
        thread + "/queue/claude-code:run-now",
        ada,
        Map.of("client_id", "q-run-1"));
    positioned(
        asked,
        "DELETE",
        inThread + "/queue/{agent}",
        thread + "/queue/claude-code?client_id=q-del-1",
        ada,
        null);
    fixture.db().execute("DELETE FROM thread_turns WHERE thread_id = ?1", threadId);
    positioned(
        asked, "DELETE", inThread + "/agents/{id}", thread + "/agents/claude-code", ada, null);
    positioned(
        asked,
        "DELETE",
        inThread + "/participants/{id}",
        thread + "/participants/" + bob.id(),
        ada,
        null);
    positioned(asked, "POST", inThread + ":done", thread + ":done", ada, null);
    positioned(asked, "POST", inThread + ":reopen", thread + ":reopen", ada, null);
    positioned(asked, "DELETE", inChannel + "/members/{id}", members + "/" + bob.id(), ada, null);
    positioned(asked, "PATCH", inChannel, channel, ada, Map.of("default_agent", "claude-code"));
    fixture.addProject("app2", List.of("claude-code", "codex"));
    positioned(
        asked,
        "PUT",
        inChannel + "/template",
        channel + "/template",
        ada,
        Map.of("template", "app2"));
    positioned(
        asked,
        "PUT",
        inChannel + "/notifications",
        channel + "/notifications",
        ada,
        Map.of("level", "needs_you"));
    positioned(asked, "PUT", inChannel + "/pin", channel + "/pin", ada, Map.of("pinned", true));
    var throwawayChannel =
        "/v1/channels/"
            + YamlUtil.parseMap(
                    fixture
                        .send(
                            "POST",
                            "/v1/channels",
                            ada.token(),
                            Map.of("client_id", "ch-menu-seq", "name", "menu-seq"))
                        .body())
                .get("id");
    fixture.send("POST", throwawayChannel + "/members", ada.token(), Map.of("id", bob.id()));
    var left = fixture.send("POST", throwawayChannel + ":leave", bob.token(), null);
    assertEquals(204, left.statusCode());
    assertEquals(Long.toString(fixture.stores().streamLog().position()), seq(left));
    asked.add("POST " + inChannel + ":leave");
    var archived = fixture.send("POST", throwawayChannel + ":archive", admin.token(), null);
    assertEquals(204, archived.statusCode());
    assertEquals(Long.toString(fixture.stores().streamLog().position()), seq(archived));
    asked.add("POST " + inChannel + ":archive");
    var renamed = fixture.send("PATCH", "/v1/server", admin.token(), Map.of("name", "Acme"));
    assertEquals(200, renamed.statusCode());
    assertEquals(Long.toString(fixture.stores().streamLog().position()), seq(renamed));
    asked.add("PATCH /v1/server");
    var putLogo =
        fixture.sendBytes(
            "PUT",
            "/v1/server/logo",
            admin.token(),
            "image/png",
            ShellGapsApiTest.minimalPng(64, 64),
            Map.of());
    assertEquals(200, putLogo.statusCode());
    assertEquals(
        Optional.of(Long.toString(fixture.stores().streamLog().position())),
        putLogo.headers().firstValue("Seq"));
    asked.add("PUT /v1/server/logo");
    var getLogo = fixture.sendBytes("GET", "/v1/server/logo", ada.token(), null, null, Map.of());
    assertEquals(200, getLogo.statusCode());
    assertEquals(
        Optional.of(Long.toString(fixture.stores().streamLog().position())),
        getLogo.headers().firstValue("Seq"));
    asked.add("GET /v1/server/logo");
    var deleteLogo = fixture.send("DELETE", "/v1/server/logo", admin.token(), null);
    assertEquals(200, deleteLogo.statusCode());
    assertEquals(Long.toString(fixture.stores().streamLog().position()), seq(deleteLogo));
    asked.add("DELETE /v1/server/logo");
    positioned(asked, "GET", "/v1/people", "/v1/people", ada, null);
    positioned(asked, "GET", "/v1/company/agents", "/v1/company/agents", ada, null);
    var seededForAgentGet =
        new ai.singlr.sail.routine.RoutineStore(fixture.stores().db(), fixture.stores().clock())
            .create(
                ada.id(),
                new ai.singlr.sail.routine.RoutineTypes.CreateSpec(
                    "cursor-check-agent",
                    "Cursor Check Agent",
                    "",
                    true,
                    ai.singlr.sail.routine.RoutineTypes.TriggerKind.MANUAL,
                    null,
                    "UTC",
                    channel.substring("/v1/channels/".length()),
                    ada.id(),
                    "claude-code",
                    "Check cursor.",
                    ai.singlr.sail.routine.RoutineTypes.ThreadMode.NEW_THREAD,
                    100L,
                    ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy.AUTO),
                false)
            .value()
            .routine()
            .id();
    positioned(
        asked,
        "GET",
        "/v1/company/agents/{id}",
        "/v1/company/agents/" + seededForAgentGet,
        ada,
        null);
    positioned(asked, "GET", "/v1/tasks", "/v1/tasks", ada, null);
    positioned(asked, "GET", "/v1/running", "/v1/running", ada, null);
    positioned(asked, "GET", "/v1/search", "/v1/search?q=app", ada, null);
    positioned(asked, "GET", "/v1/terminals", "/v1/terminals", ada, null);
    var typingBefore = fixture.stores().streamLog().position();
    var typed = fixture.send("POST", thread + "/typing", ada.token(), Map.of());
    assertEquals(204, typed.statusCode());
    assertEquals(
        typingBefore, fixture.stores().streamLog().position(), "typing writes zero stream events");
    asked.add("POST /v1/threads/{thread}/typing");
    var privateForScope =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        channel + "/threads",
                        ada.token(),
                        Map.of(
                            "client_id",
                            "th-private-scope",
                            "title",
                            "Private scope",
                            "text",
                            "Owner only.",
                            "visibility",
                            "restricted"))
                    .body())
            .get("id")
            .toString();
    positioned(
        asked,
        "PUT",
        "/v1/threads/{thread}/scope",
        "/v1/threads/" + privateForScope + "/scope",
        ada,
        Map.of("cross_channel_scope", true));
    positioned(
        asked,
        "PUT",
        "/v1/threads/{thread}/cloak",
        thread + "/cloak",
        ada,
        Map.of("cloak_override", true));
    positioned(
        asked,
        "PATCH",
        "/v1/threads/{thread}",
        thread,
        ada,
        Map.of("title", "Renamed thread", "client_id", "rename-seq-check"));
    positioned(asked, "GET", "/v1/threads/{thread}/children", thread + "/children", ada, null);

    var noAsk =
        fixture.send(
            "POST",
            thread + "/messages/" + thread.substring("/v1/threads/".length()) + ".1:answer",
            ada.token(),
            Map.of("client_id", "no-ask", "decision", "allow"));
    assertEquals(404, noAsk.statusCode());
    assertEquals("That message is not an agent's ask in this thread.", errorMessage(noAsk));

    var environment = channel + "/environment";
    var read = positioned(asked, "GET", inChannel + "/environment", environment, ada, null);
    var repositories =
        Map.<String, Object>of(
            "repositories",
            List.of(Map.of("url", "https://github.com/acme/app.git", "path", "app")));
    var beforeChange = fixture.stores().streamLog().position();
    var changed =
        fixture.send("PUT", environment, ada.token(), repositories, read.get("tag").toString());
    assertEquals(200, changed.statusCode(), changed.body());
    assertTrue(fixture.stores().streamLog().position() > beforeChange);
    assertEquals(Long.toString(fixture.stores().streamLog().position()), seq(changed));
    var unchanged =
        fixture.send(
            "PUT",
            environment,
            ada.token(),
            repositories,
            YamlUtil.parseMap(changed.body()).get("tag").toString());
    assertEquals(seq(changed), seq(unchanged), "a change that changes nothing writes nothing");
    asked.add("PUT " + inChannel + "/environment");
    asked.add(STEPS_DETAIL);
    asked.add(ANSWER_ASK);
    asked.addAll(COMPUTER);
    asked.addAll(TEMPLATE);
    assertEquals(messagingRoutes(), asked);
  }

  @Test
  void aChannelReadSentLateReadsWhatWasSeenByThenAndNothingAfter() throws Exception {
    var channel =
        "/v1/channels/"
            + YamlUtil.parseMap(
                    fixture
                        .send(
                            "POST",
                            "/v1/channels",
                            ada.token(),
                            Map.of("client_id", "c1", "name", "app"))
                        .body())
                .get("id");
    fixture.send("POST", channel + "/members", ada.token(), Map.of("id", bob.id()));
    var seenThread = startedBy(ada, channel, "t1");
    var seen = fixture.stores().streamLog().position();
    var laterThread = startedBy(ada, channel, "t2");

    var late = fixture.send("POST", channel + ":read", bob.token(), Map.of("up_to", seen));
    assertEquals(200, late.statusCode());
    assertEquals(true, YamlUtil.parseMap(late.body()).get("unread"), "the later thread is unread");
    assertEquals((int) seen, YamlUtil.parseMap(late.body()).get("read_up_to"));
    assertEquals(1, lastReadSeq(bob, seenThread));
    assertEquals(0, lastReadSeq(bob, laterThread));

    var earlier = fixture.send("POST", channel + ":read", bob.token(), Map.of("up_to", seen - 1));
    assertEquals(seq(late), seq(earlier), "behind the mark already held: nothing written");
    assertEquals(late.body(), earlier.body(), "and the channel answered as it is");

    var whole = fixture.send("POST", channel + ":read", bob.token(), upToNow());
    assertEquals(false, YamlUtil.parseMap(whole.body()).get("unread"));
    assertEquals(1, lastReadSeq(bob, laterThread));
  }

  private String startedBy(MessagingServerFixture.Caller caller, String channel, String clientId)
      throws Exception {
    var started =
        fixture.send(
            "POST",
            channel + "/threads",
            caller.token(),
            Map.of("client_id", clientId, "title", clientId, "text", "first"));
    return "/v1/threads/" + YamlUtil.parseMap(started.body()).get("id");
  }

  private Object lastReadSeq(MessagingServerFixture.Caller caller, String thread) throws Exception {
    return YamlUtil.parseMap(fixture.send("GET", thread, caller.token(), null).body())
        .get("last_read_seq");
  }

  private Map<String, Object> upToNow() {
    return Map.of("up_to", fixture.stores().streamLog().position());
  }

  /**
   * Sends the call and holds its answer to the log's position, then a command once more, which
   * writes nothing and answers the position as it stands.
   */
  private Map<String, Object> positioned(
      Set<String> asked,
      String method,
      String pattern,
      String path,
      MessagingServerFixture.Caller caller,
      Map<String, Object> body)
      throws Exception {
    var log = fixture.stores().streamLog();
    var before = log.position();
    var first = fixture.send(method, path, caller.token(), body);
    assertEquals(2, first.statusCode() / 100, method + " " + pattern);
    assertEquals(Long.toString(log.position()), seq(first), method + " " + pattern);
    if (!"GET".equals(method)) {
      assertTrue(log.position() > before, method + " " + pattern + " writes to the stream");
      var again = fixture.send(method, path, caller.token(), body);
      assertEquals(Long.toString(log.position()), seq(again), method + " " + pattern + " again");
      assertEquals(seq(first), seq(again), method + " " + pattern + " again writes nothing");
    }
    asked.add(method + " " + pattern);
    return first.body().isEmpty() ? Map.of() : YamlUtil.parseMap(first.body());
  }

  @Test
  void anInboxIsItsCallersAloneToReadSnoozeAndMarkDoneAndEveryRefusalIsSaid() throws Exception {
    var channel = channelWith("c-inbox", "inbox", bob, admin);
    var thread = startedBy(ada, channel, "t-in");
    fixture.send(
        "POST",
        thread + "/messages",
        ada.token(),
        Map.of(
            "client_id", "m1", "text", "Bob, look.", "when", "now", "mentions", List.of(bob.id())));

    var read = fixture.send("GET", "/v1/inbox", bob.token(), null);
    assertEquals(200, read.statusCode(), read.body());
    assertEquals(Long.toString(fixture.stores().streamLog().position()), seq(read));
    var body = YamlUtil.parseMap(read.body());
    assertEquals(1, body.get("inbox_open"));
    assertFalse(body.containsKey("next"));
    var item = itemsOf(body).getFirst();
    assertEquals("mention", item.get("kind"));
    assertEquals("Bob, look.", item.get("text"));
    assertEquals("t-in", item.get("thread_title"));
    assertEquals(true, item.get("unread"));
    assertEquals(thread.substring("/v1/threads/".length()) + ".2", item.get("message"));
    assertEquals("open", item.get("state"));
    var path = "/v1/inbox/" + item.get("id");

    for (var other : List.of(ada, admin)) {
      assertEquals(
          List.of(),
          itemsOf(YamlUtil.parseMap(fixture.send("GET", "/v1/inbox", other.token(), null).body())));
      var notTheirs = fixture.send("POST", path + ":done", other.token(), null);
      assertEquals(404, notTheirs.statusCode(), "an admin no differently");
      assertEquals("That item is not in your inbox.", errorMessage(notTheirs));
      assertEquals(
          404,
          fixture
              .send("POST", path + ":snooze", other.token(), Map.of("until", "next_reply"))
              .statusCode());
      assertEquals(404, fixture.send("POST", path + ":reopen", other.token(), null).statusCode());
    }

    var snoozed =
        fixture.send(
            "POST", path + ":snooze", bob.token(), Map.of("until", "2026-12-31T09:00:00Z"));
    assertEquals(200, snoozed.statusCode(), snoozed.body());
    var told = YamlUtil.parseMap(snoozed.body());
    assertEquals("snoozed", told.get("state"));
    assertEquals("2026-12-31T09:00:00.000Z", told.get("snoozed_until"));
    assertEquals(0, told.get("inbox_open"));
    assertEquals(
        0,
        YamlUtil.parseMap(fixture.send("GET", "/v1/me", bob.token(), null).body())
            .get("inbox_open"));

    for (var refused :
        List.of(
            fixture.send("POST", path + ":snooze", bob.token(), Map.of("until", "soon")),
            fixture.send("POST", path + ":snooze", bob.token(), Map.of("until", 5)),
            fixture.send("POST", path + ":snooze", bob.token(), Map.of()),
            fixture.send(
                "POST",
                path + ":snooze",
                bob.token(),
                Map.of("until", "next_reply", "why", "busy")),
            fixture.send(
                "POST", path + ":snooze", bob.token(), Map.of("until", "2020-01-01T00:00:00Z")),
            fixture.send("POST", path + ":snooze?x=1", bob.token(), Map.of("until", "next_reply")),
            fixture.send("POST", path + ":done", bob.token(), Map.of("now", true)),
            fixture.send("POST", path + ":done?x=1", bob.token(), null),
            fixture.send("POST", path + ":reopen", bob.token(), Map.of("now", true)),
            fixture.send("POST", path + ":reopen?x=1", bob.token(), null),
            fixture.send("POST", "/v1/inbox/not-an-id:done", bob.token(), null),
            fixture.send("POST", "/v1/inbox/not-an-id:reopen", bob.token(), null),
            fixture.send("GET", "/v1/inbox?state=unknown", bob.token(), null),
            fixture.send("GET", "/v1/inbox?limit=0", bob.token(), null),
            fixture.send("GET", "/v1/inbox?before=nope", bob.token(), null),
            fixture.send(
                "GET",
                "/v1/inbox?before="
                    + PageToken.encodePosition(
                        PageToken.Scope.BOARD,
                        new PageToken.Position(1L, 1L, Ids.newId().toString())),
                bob.token(),
                null),
            fixture.send(
                "GET",
                channel
                    + "/board?before="
                    + PageToken.encodePosition(
                        PageToken.Scope.INBOX,
                        new PageToken.Position(1L, 1L, Ids.newId().toString())),
                bob.token(),
                null),
            fixture.send(
                "POST",
                "/v1/inbox/" + Ids.newId() + ":snooze",
                bob.token(),
                Map.of("until", "2020-01-01T00:00:00Z")),
            fixture.send("GET", "/v1/inbox?after=1", bob.token(), null))) {
      assertEquals(422, refused.statusCode(), refused.body());
      assertEquals("invalid_request", errorCode(refused));
    }
    assertEquals(
        "until must be an instant or \"next_reply\".",
        errorMessage(fixture.send("POST", path + ":snooze", bob.token(), Map.of("until", "soon"))));
    assertEquals(
        "until must be in the future.",
        errorMessage(
            fixture.send(
                "POST", path + ":snooze", bob.token(), Map.of("until", "2020-01-01T00:00:00Z"))));

    var done = fixture.send("POST", path + ":done", bob.token(), null);
    assertEquals(200, done.statusCode(), done.body());
    var doneBody = YamlUtil.parseMap(done.body());
    assertEquals(item.get("id"), doneBody.get("id"));
    assertEquals("done", doneBody.get("state"));
    assertNotNull(doneBody.get("done_at"));
    assertEquals("t-in", doneBody.get("thread_title"));
    assertEquals(true, doneBody.get("unread"));
    assertEquals(0, doneBody.get("inbox_open"));
    var again = fixture.send("POST", path + ":done", bob.token(), null);
    assertEquals(200, again.statusCode(), again.body());
    assertEquals(doneBody, YamlUtil.parseMap(again.body()));
    assertEquals(seq(done), seq(again));

    var activeExplicit = fixture.send("GET", "/v1/inbox?state=active", bob.token(), null);
    assertEquals(200, activeExplicit.statusCode());
    assertEquals(List.of(), itemsOf(YamlUtil.parseMap(activeExplicit.body())));

    var donePage = fixture.send("GET", "/v1/inbox?state=done", bob.token(), null);
    assertEquals(200, donePage.statusCode(), donePage.body());
    var doneItems = itemsOf(YamlUtil.parseMap(donePage.body()));
    assertEquals(1, doneItems.size());
    assertEquals(item.get("id"), doneItems.getFirst().get("id"));
    assertEquals("done", doneItems.getFirst().get("state"));
    assertEquals("t-in", doneItems.getFirst().get("thread_title"));
    assertEquals(true, doneItems.getFirst().get("unread"));

    var reopened = fixture.send("POST", path + ":reopen", bob.token(), null);
    assertEquals(200, reopened.statusCode(), reopened.body());
    var reopenedBody = YamlUtil.parseMap(reopened.body());
    assertEquals("open", reopenedBody.get("state"));
    assertFalse(reopenedBody.containsKey("done_at"));
    assertEquals(1, reopenedBody.get("inbox_open"));
    var reopenedAgain = fixture.send("POST", path + ":reopen", bob.token(), null);
    assertEquals(200, reopenedAgain.statusCode());
    assertEquals(seq(reopened), seq(reopenedAgain));
    fixture.send("POST", path + ":done", bob.token(), null);

    fixture.send(
        "POST",
        thread + "/messages",
        ada.token(),
        Map.of(
            "client_id", "m2", "text", "Bob again.", "when", "now", "mentions", List.of(bob.id())));
    var channelRead = fixture.send("POST", channel + ":read", bob.token(), upToNow());
    assertEquals(
        Long.toString(fixture.stores().streamLog().position()),
        seq(channelRead),
        "a channel's read answers where the stream stands after the mentions it read");
    assertEquals(
        0,
        YamlUtil.parseMap(fixture.send("GET", "/v1/me", bob.token(), null).body())
            .get("inbox_open"));
  }

  @Test
  void aReadOnlyCredentialReadsItsInboxAndWritesNothingAndOneOfNoPersonHasNone() throws Exception {
    var viewer = fixture.addPerson("vera", "Vera", "viewer");
    var channel = channelWith("c-view", "view", viewer);
    var thread = startedBy(ada, channel, "t-view");
    fixture.send(
        "POST",
        thread + "/messages",
        ada.token(),
        Map.of(
            "client_id", "m1", "text", "Vera?", "when", "now", "mentions", List.of(viewer.id())));

    var read = fixture.send("GET", "/v1/inbox", viewer.token(), null);
    assertEquals(200, read.statusCode(), read.body());
    var path = "/v1/inbox/" + itemsOf(YamlUtil.parseMap(read.body())).getFirst().get("id");
    for (var refused :
        List.of(
            fixture.send("POST", path + ":snooze", viewer.token(), Map.of("until", "next_reply")),
            fixture.send("POST", path + ":done", viewer.token(), null),
            fixture.send("POST", path + ":reopen", viewer.token(), null))) {
      assertEquals(403, refused.statusCode(), refused.body());
      assertEquals("read_only_credential", errorCode(refused));
    }

    var machine = fixture.machineToken("ci-bot", "admin");
    var agentless = fixture.send("GET", "/v1/inbox", machine, null);
    assertEquals(403, agentless.statusCode());
    assertEquals("This credential acts for no person.", errorMessage(agentless));
  }

  @Test
  void inboxEventsReachTheirPersonAloneAndAnItemGoneWithItsChannelIsToldOnReplay()
      throws Exception {
    var wait = Duration.ofSeconds(10);
    var channel = channelWith("c-told", "told", bob);
    var thread = startedBy(ada, channel, "t-told");
    try (var adaStream = fixture.openStream("/v1/stream", ada.token());
        var bobStream = fixture.openStream("/v1/stream", bob.token())) {
      adaStream.live(wait);
      bobStream.live(wait);

      fixture.send(
          "POST",
          thread + "/messages",
          ada.token(),
          Map.of("client_id", "m1", "text", "Bob?", "when", "now", "mentions", List.of(bob.id())));

      assertEquals("message.added", bobStream.nextFrame(wait).json().get("type"));
      var added = bobStream.nextFrame(wait);
      assertEquals("inbox.added", added.json().get("type"));
      assertEquals(1, objectOf(added).get("inbox_open"));
      assertEquals("message.added", adaStream.nextFrame(wait).json().get("type"));
      fixture.send(
          "POST",
          thread + "/messages",
          ada.token(),
          Map.of("client_id", "m2", "text", "Nobody.", "when", "now"));
      assertEquals(
          "message.added",
          adaStream.nextFrame(wait).json().get("type"),
          "Ada is told nothing of Bob's inbox");
    }
    var before = fixture.stores().streamLog().position();
    fixture.send("DELETE", channel + "/members/" + bob.id(), ada.token(), null);
    try (var replay = fixture.openStream("/v1/stream?after=" + before, bob.token())) {
      assertEquals("hello", replay.nextFrame(wait).event());
      assertEquals("channel.removed", replay.nextFrame(wait).json().get("type"));
      var gone = replay.nextFrame(wait);
      assertEquals("inbox.removed", gone.json().get("type"));
      assertEquals(0, objectOf(gone).get("inbox_open"));
      var counts = replay.nextFrame(wait);
      assertEquals("counts.changed", counts.json().get("type"));
      assertEquals(0, objectOf(counts).get("unread_threads"));
      assertEquals("live", replay.nextFrame(wait).event());
    }
  }

  @Test
  void serverChangesDeliverServerChangedLiveAndOnReplayAndSkipNoOps() throws Exception {
    var wait = Duration.ofSeconds(10);
    var beforeAll = fixture.stores().streamLog().position();
    try (var adaStream = fixture.openStream("/v1/stream", ada.token());
        var bobStream = fixture.openStream("/v1/stream", bob.token())) {
      adaStream.live(wait);
      bobStream.live(wait);

      // No-op DELETE logo when unset emits nothing
      var noopDel = fixture.send("DELETE", "/v1/server/logo", admin.token(), null);
      assertEquals(200, noopDel.statusCode());
      assertEquals(beforeAll, fixture.stores().streamLog().position());

      // PATCH /v1/server emits server.changed to everyone
      var renamed = fixture.send("PATCH", "/v1/server", admin.token(), Map.of("name", "Stead"));
      assertEquals(200, renamed.statusCode(), renamed.body());
      var adaRename = adaStream.nextFrame(wait);
      var bobRename = bobStream.nextFrame(wait);
      assertEquals("server.changed", adaRename.json().get("type"));
      assertEquals("server.changed", bobRename.json().get("type"));
      @SuppressWarnings("unchecked")
      var serverObj = (Map<String, Object>) objectOf(adaRename).get("server");
      assertEquals("Stead", serverObj.get("name"));
      assertFalse(serverObj.containsKey("logo"));

      // No-op PATCH with same name emits nothing
      var posAfterRename = fixture.stores().streamLog().position();
      assertEquals(
          200,
          fixture.send("PATCH", "/v1/server", admin.token(), Map.of("name", "Stead")).statusCode());
      assertEquals(posAfterRename, fixture.stores().streamLog().position());

      // PUT /v1/server/logo emits server.changed with logo metadata
      var png = ShellGapsApiTest.minimalPng(64, 64);
      var put =
          fixture.sendBytes("PUT", "/v1/server/logo", admin.token(), "image/png", png, Map.of());
      assertEquals(200, put.statusCode());
      var adaLogo = adaStream.nextFrame(wait);
      var bobLogo = bobStream.nextFrame(wait);
      assertEquals("server.changed", adaLogo.json().get("type"));
      assertEquals("server.changed", bobLogo.json().get("type"));
      @SuppressWarnings("unchecked")
      var withLogo = (Map<String, Object>) objectOf(adaLogo).get("server");
      assertEquals("Stead", withLogo.get("name"));
      assertNotNull(withLogo.get("logo"));

      // DELETE /v1/server/logo emits server.changed without logo
      var del = fixture.send("DELETE", "/v1/server/logo", admin.token(), null);
      assertEquals(200, del.statusCode());
      var adaCleared = adaStream.nextFrame(wait);
      var bobCleared = bobStream.nextFrame(wait);
      assertEquals("server.changed", adaCleared.json().get("type"));
      assertEquals("server.changed", bobCleared.json().get("type"));
      @SuppressWarnings("unchecked")
      var withoutLogo = (Map<String, Object>) objectOf(adaCleared).get("server");
      assertFalse(withoutLogo.containsKey("logo"));
    }

    // Replay delivers all 3 server.changed events to any member (even with zero channels!)
    try (var replay = fixture.openStream("/v1/stream?after=" + beforeAll, bob.token())) {
      assertEquals("hello", replay.nextFrame(wait).event());
      assertEquals("server.changed", replay.nextFrame(wait).json().get("type"));
      assertEquals("server.changed", replay.nextFrame(wait).json().get("type"));
      assertEquals("server.changed", replay.nextFrame(wait).json().get("type"));
      assertEquals("live", replay.nextFrame(wait).event());
    }
  }

  private String channelWith(String clientId, String name, MessagingServerFixture.Caller... people)
      throws Exception {
    var channel =
        "/v1/channels/"
            + YamlUtil.parseMap(
                    fixture
                        .send(
                            "POST",
                            "/v1/channels",
                            ada.token(),
                            Map.of("client_id", clientId, "name", name))
                        .body())
                .get("id");
    for (var person : people) {
      fixture.send("POST", channel + "/members", ada.token(), Map.of("id", person.id()));
    }
    return channel;
  }

  @SuppressWarnings("unchecked")
  private static List<Map<String, Object>> itemsOf(Map<String, Object> page) {
    return (List<Map<String, Object>>) page.get("items");
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> objectOf(MessagingServerFixture.SseFrame frame) {
    return (Map<String, Object>) frame.json().get("object");
  }

  private Set<String> messagingRoutes() {
    return fixture.server().tables().stream()
        .filter(MessagingRouter.class::isInstance)
        .flatMap(table -> table.routes().stream())
        .map(route -> route.method() + " " + route.pattern())
        .collect(Collectors.toSet());
  }

  @Test
  void agentsMentionsAndDirectRoutesWorkEndToEndWithExactRefusals() throws Exception {
    fixture.addProject("app", List.of("claude-code", "codex"));
    var chId =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/channels",
                        ada.token(),
                        Map.of("client_id", "c1", "name", "app"))
                    .body())
            .get("id")
            .toString();
    fixture.link(chId, "app");
    fixture.send("POST", "/v1/channels/" + chId + "/members", ada.token(), Map.of("id", bob.id()));

    var membersRes = fixture.send("GET", "/v1/channels/" + chId + "/members", ada.token(), null);
    assertEquals(200, membersRes.statusCode());
    @SuppressWarnings("unchecked")
    var members = (List<Map<String, Object>>) YamlUtil.parseMap(membersRes.body()).get("members");
    var agentMembers = members.stream().filter(m -> "agent".equals(m.get("kind"))).toList();
    assertEquals(
        List.of(
            Map.of(
                "channel_id",
                chId,
                "kind",
                "agent",
                "id",
                "claude-code",
                "name",
                "Claude Code",
                "handle",
                "claude-code",
                "harness",
                "claude-code",
                "asks_first",
                true,
                "left",
                false),
            Map.of(
                "channel_id",
                chId,
                "kind",
                "agent",
                "id",
                "codex",
                "name",
                "Codex CLI",
                "handle",
                "codex",
                "harness",
                "codex",
                "asks_first",
                false,
                "left",
                false)),
        agentMembers);
    assertTrue(
        members.stream()
            .filter(m -> "person".equals(m.get("kind")))
            .noneMatch(m -> m.containsKey("harness")));

    var created =
        fixture.send(
            "POST",
            "/v1/channels/" + chId + "/threads",
            ada.token(),
            Map.of(
                "client_id",
                "t-agent",
                "title",
                "With Agent",
                "text",
                "start",
                "mentions",
                List.of(bob.id(), "claude-code")));
    assertEquals(201, created.statusCode());
    var threadBody = YamlUtil.parseMap(created.body());
    var threadId = threadBody.get("id").toString();
    assertEquals(
        Map.of(
            "id",
            "claude-code",
            "for_person",
            ada.id(),
            "direct",
            "owner",
            "direct_effective",
            "owner"),
        threadBody.get("agent"));

    var posted =
        fixture.send(
            "POST",
            "/v1/threads/" + threadId + "/messages",
            bob.token(),
            Map.of(
                "client_id",
                "m2",
                "text",
                "hey ada",
                "when",
                "now",
                "mentions",
                List.of(ada.id())));
    assertEquals(201, posted.statusCode());
    assertEquals(List.of(ada.id()), YamlUtil.parseMap(posted.body()).get("mentions"));

    var listed = fixture.send("GET", "/v1/threads/" + threadId + "/messages", ada.token(), null);
    assertEquals(200, listed.statusCode());
    @SuppressWarnings("unchecked")
    var msgs = (List<Map<String, Object>>) YamlUtil.parseMap(listed.body()).get("messages");
    assertEquals(List.of(ada.id()), msgs.get(0).get("mentions"));
    assertEquals(List.of(bob.id(), "claude-code"), msgs.get(1).get("mentions"));

    assertMentionFieldError(
        "unknown",
        fixture.send(
            "POST",
            "/v1/threads/" + threadId + "/messages",
            ada.token(),
            Map.of(
                "client_id",
                "m-unk",
                "text",
                "hi",
                "when",
                "now",
                "mentions",
                List.of("fde_ghost"))));
    assertMentionFieldError(
        "duplicate",
        fixture.send(
            "POST",
            "/v1/threads/" + threadId + "/messages",
            ada.token(),
            Map.of(
                "client_id",
                "m-dup",
                "text",
                "hi",
                "when",
                "now",
                "mentions",
                List.of(bob.id(), bob.id()))));
    assertMentionFieldError(
        "not_in_channel",
        fixture.send(
            "POST",
            "/v1/threads/" + threadId + "/messages",
            ada.token(),
            Map.of(
                "client_id",
                "m-not",
                "text",
                "hi",
                "when",
                "now",
                "mentions",
                List.of(admin.id()))));
    var twoAgents =
        fixture.send(
            "POST",
            "/v1/threads/" + threadId + "/messages",
            ada.token(),
            Map.of(
                "client_id",
                "m-two",
                "text",
                "hi",
                "when",
                "now",
                "mentions",
                List.of("claude-code", "codex")));
    assertEquals(201, twoAgents.statusCode());
    var removeCodex =
        fixture.send("DELETE", "/v1/threads/" + threadId + "/agents/codex", ada.token(), null);
    assertEquals(200, removeCodex.statusCode());

    var addSecond =
        fixture.send(
            "POST", "/v1/threads/" + threadId + "/agents", ada.token(), Map.of("id", "codex"));
    assertEquals(200, addSecond.statusCode());
    assertEquals(
        200,
        fixture
            .send("DELETE", "/v1/threads/" + threadId + "/agents/codex", ada.token(), null)
            .statusCode());

    var addNotOffered =
        fixture.send(
            "POST",
            "/v1/threads/" + threadId + "/agents",
            ada.token(),
            Map.of("id", "antigravity"));
    assert422("Agent 'antigravity' is not offered in this channel.", addNotOffered);

    var bobRemove =
        fixture.send(
            "DELETE", "/v1/threads/" + threadId + "/agents/claude-code", bob.token(), null);
    assertEquals(403, bobRemove.statusCode());
    assertEquals("forbidden", errorCode(bobRemove));
    assertEquals("Only the thread's owner takes its agent out.", errorMessage(bobRemove));

    var bobDirect =
        fixture.send(
            "PUT", "/v1/threads/" + threadId + "/direct", bob.token(), Map.of("direct", "owner"));
    assertEquals(403, bobDirect.statusCode());
    assertEquals("forbidden", errorCode(bobDirect));
    assertEquals("Only the thread's owner says who directs its agent.", errorMessage(bobDirect));

    var adaDirect =
        fixture.send(
            "PUT", "/v1/threads/" + threadId + "/direct", ada.token(), Map.of("direct", "owner"));
    assertEquals(200, adaDirect.statusCode());
    assertEquals(
        Map.of(
            "id",
            "claude-code",
            "for_person",
            ada.id(),
            "direct",
            "owner",
            "direct_effective",
            "owner"),
        YamlUtil.parseMap(adaDirect.body()).get("agent"));

    var adaRemove =
        fixture.send(
            "DELETE", "/v1/threads/" + threadId + "/agents/claude-code", ada.token(), null);
    assertEquals(200, adaRemove.statusCode());
    assertFalse(YamlUtil.parseMap(adaRemove.body()).containsKey("agent"));

    var backParticipants =
        fixture.send(
            "PUT",
            "/v1/threads/" + threadId + "/direct",
            ada.token(),
            Map.of("direct", "participants"));
    assertEquals(200, backParticipants.statusCode());
    assertFalse(YamlUtil.parseMap(backParticipants.body()).containsKey("agent"));

    var addCodex =
        fixture.send(
            "POST", "/v1/threads/" + threadId + "/agents", ada.token(), Map.of("id", "codex"));
    assertEquals(200, addCodex.statusCode());
    assertEquals(
        Map.of(
            "id",
            "codex",
            "for_person",
            ada.id(),
            "direct",
            "participants",
            "direct_effective",
            "owner"),
        YamlUtil.parseMap(addCodex.body()).get("agent"));

    var none = new HashMap<String, Object>();
    none.put("client_id", "m-none");
    none.put("text", "nobody");
    none.put("when", "now");
    none.put("mentions", null);
    var noMentions =
        fixture.send("POST", "/v1/threads/" + threadId + "/messages", ada.token(), none);
    assertEquals(201, noMentions.statusCode());
    assertFalse(YamlUtil.parseMap(noMentions.body()).containsKey("mentions"));
    none.put("mentions", List.of());
    var again = fixture.send("POST", "/v1/threads/" + threadId + "/messages", ada.token(), none);
    assertEquals(200, again.statusCode(), "no mentions and an empty list are the same post");
    assertEquals(noMentions.body(), again.body());
  }

  @Test
  void tasksAndBoardRoutesCoverHappyPathsRefusalsLimitValidationAndSeqHeaders() throws Exception {
    var chId =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/channels",
                        ada.token(),
                        Map.of("client_id", "c-t", "name", "board-app"))
                    .body())
            .get("id")
            .toString();
    fixture.send("POST", "/v1/channels/" + chId + "/members", ada.token(), Map.of("id", bob.id()));
    var t1Id =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/channels/" + chId + "/threads",
                        ada.token(),
                        Map.of("client_id", "tt1", "title", "Task One", "text", "first"))
                    .body())
            .get("id")
            .toString();
    var t2Id =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/channels/" + chId + "/threads",
                        ada.token(),
                        Map.of("client_id", "tt2", "title", "Task Two", "text", "second"))
                    .body())
            .get("id")
            .toString();

    var put1 =
        fixture.send(
            "PUT",
            "/v1/threads/" + t1Id + "/task",
            ada.token(),
            Map.of("limit", Map.of("usd", 12.5, "seconds", 3600)));
    assertEquals(201, put1.statusCode());
    assertEquals(Long.toString(fixture.stores().streamLog().position()), seq(put1));
    var put1Again =
        fixture.send(
            "PUT",
            "/v1/threads/" + t1Id + "/task",
            ada.token(),
            Map.of("limit", Map.of("usd", 12.5, "seconds", 3600)));
    assertEquals(200, put1Again.statusCode());

    var put2 =
        fixture.send(
            "PUT",
            "/v1/threads/" + t2Id + "/task",
            ada.token(),
            Map.of("waits_for", List.of(t1Id)));
    assertEquals(201, put2.statusCode());

    var boardPage1 =
        fixture.send("GET", "/v1/channels/" + chId + "/board?limit=1", bob.token(), null);
    assertEquals(200, boardPage1.statusCode());
    assertEquals(Long.toString(fixture.stores().streamLog().position()), seq(boardPage1));
    var boardBody1 = YamlUtil.parseMap(boardPage1.body());
    @SuppressWarnings("unchecked")
    var cards1 = (List<Map<String, Object>>) boardBody1.get("cards");
    assertEquals(1, cards1.size());
    assertEquals(List.of(t1Id), cards1.getFirst().get("blocked_by"));
    var boardNext = boardBody1.get("next").toString();

    var boardPage2 =
        fixture.send(
            "GET",
            "/v1/channels/" + chId + "/board?before=" + boardNext + "&limit=1",
            bob.token(),
            null);
    assertEquals(200, boardPage2.statusCode());
    assertFalse(YamlUtil.parseMap(boardPage2.body()).containsKey("next"));

    var claimed =
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/task:claim",
            bob.token(),
            Map.of("client_id", "cl-bob"));
    assertEquals(201, claimed.statusCode());
    var claimedBody = YamlUtil.parseMap(claimed.body());
    var token = claimedBody.get("claim_token").toString();
    assertFalse(claimedBody.containsKey("claim_lapses_at"), "a person's claim has no bound");

    var retried =
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/task:claim",
            bob.token(),
            Map.of("client_id", "cl-bob"));
    assertEquals(200, retried.statusCode());
    assertEquals(token, YamlUtil.parseMap(retried.body()).get("claim_token"));

    var conflictClaim =
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/task:claim",
            ada.token(),
            Map.of("client_id", "cl-ada"));
    assertEquals(409, conflictClaim.statusCode());
    assertEquals("bob holds this task.", errorMessage(conflictClaim));

    var renewed =
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/task:renew",
            bob.token(),
            Map.of("claim_token", token));
    assertEquals(200, renewed.statusCode());
    var renewedBody = YamlUtil.parseMap(renewed.body());
    assertFalse(renewedBody.containsKey("claim_lapses_at"));
    assertFalse(renewedBody.containsKey("claim_token"));

    var refusedDrop =
        fixture.send(
            "PUT",
            "/v1/threads/" + t1Id + "/task",
            bob.token(),
            Map.of("stage", "dropped", "claim_token", token));
    assertEquals(403, refusedDrop.statusCode());
    assertEquals("forbidden", errorCode(refusedDrop));

    var takenOver =
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/task:claim",
            ada.token(),
            Map.of("client_id", "cl-take", "take_over", true));
    assertEquals(201, takenOver.statusCode());
    var takeToken = YamlUtil.parseMap(takenOver.body()).get("claim_token").toString();

    var released =
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/task:release",
            ada.token(),
            Map.of("claim_token", takeToken));
    assertEquals(200, released.statusCode());

    var removedBlocked = fixture.send("DELETE", "/v1/threads/" + t1Id + "/task", ada.token(), null);
    assertEquals(409, removedBlocked.statusCode());
    assertEquals("Other tasks wait for this one.", errorMessage(removedBlocked));

    var removed2 = fixture.send("DELETE", "/v1/threads/" + t2Id + "/task", ada.token(), null);
    assertEquals(200, removed2.statusCode());
    assertFalse(YamlUtil.parseMap(removed2.body()).containsKey("task"));

    assert422(
        "Unknown field 'extra'.",
        fixture.send("PUT", "/v1/threads/" + t1Id + "/task", ada.token(), Map.of("extra", 1)));
    assert422(
        "stage must be \"ready\", \"in_progress\", \"in_review\", \"done\", or \"dropped\".",
        fixture.send("PUT", "/v1/threads/" + t1Id + "/task", ada.token(), Map.of("stage", "bad")));
    assert422(
        "stage must be \"ready\", \"in_progress\", \"in_review\", \"done\", or \"dropped\".",
        fixture.send("PUT", "/v1/threads/" + t1Id + "/task", ada.token(), Map.of("stage", 42)));
    assert422(
        "waits_for must be a list of thread ids.",
        fixture.send(
            "PUT", "/v1/threads/" + t1Id + "/task", ada.token(), Map.of("waits_for", "x")));
    assert422(
        "waits_for must be a list of thread ids.",
        fixture.send(
            "PUT", "/v1/threads/" + t1Id + "/task", ada.token(), Map.of("waits_for", List.of(1))));
    assert422(
        "limit must be an object with usd and seconds.",
        fixture.send("PUT", "/v1/threads/" + t1Id + "/task", ada.token(), Map.of("limit", 5)));
    assert422(
        "Unknown field 'null'.",
        fixture.sendRaw(
            "PUT",
            "/v1/threads/" + t1Id + "/task",
            ada.token(),
            "application/json",
            "{\"limit\": {null: 1}}"));
    assert422(
        "Unknown field 'extra'.",
        fixture.send(
            "PUT",
            "/v1/threads/" + t1Id + "/task",
            ada.token(),
            Map.of("limit", Map.of("usd", 1, "seconds", 60, "extra", 1))));
    assert422(
        "limit.usd is required.",
        fixture.send(
            "PUT",
            "/v1/threads/" + t1Id + "/task",
            ada.token(),
            Map.of("limit", Map.of("seconds", 60))));
    assert422(
        "limit.usd must be a number.",
        fixture.send(
            "PUT",
            "/v1/threads/" + t1Id + "/task",
            ada.token(),
            Map.of("limit", Map.of("usd", "1.00", "seconds", 60))));
    assert422(
        "limit.usd must be greater than 0.",
        fixture.send(
            "PUT",
            "/v1/threads/" + t1Id + "/task",
            ada.token(),
            Map.of("limit", Map.of("usd", 0, "seconds", 60))));
    assert422(
        "limit.usd must have at most 2 decimal places.",
        fixture.send(
            "PUT",
            "/v1/threads/" + t1Id + "/task",
            ada.token(),
            Map.of("limit", Map.of("usd", 1.234, "seconds", 60))));
    assert422(
        "limit.usd must be at most 100000.",
        fixture.send(
            "PUT",
            "/v1/threads/" + t1Id + "/task",
            ada.token(),
            Map.of("limit", Map.of("usd", 100000.01, "seconds", 60))));
    assertEquals(
        "limit.usd must be a finite number.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    TaskRequest.putTask(Map.of("limit", Map.of("usd", Double.NaN, "seconds", 60))))
            .getMessage());
    assert422(
        "limit.seconds is required.",
        fixture.send(
            "PUT",
            "/v1/threads/" + t1Id + "/task",
            ada.token(),
            Map.of("limit", Map.of("usd", 10))));
    assert422(
        "limit.seconds must be an integer.",
        fixture.send(
            "PUT",
            "/v1/threads/" + t1Id + "/task",
            ada.token(),
            Map.of("limit", Map.of("usd", 10, "seconds", 1.5))));
    assert422(
        "take_over must be a boolean.",
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/task:claim",
            ada.token(),
            Map.of("client_id", "c-bad", "take_over", "yes")));
    assert422(
        "Unknown query parameter 'extra'.",
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/task:claim?extra=1",
            ada.token(),
            Map.of("client_id", "c-q")));
    assert422(
        "Unknown query parameter 'extra'.",
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/task:renew?extra=1",
            ada.token(),
            Map.of("claim_token", Ids.newId().toString())));
    assert422(
        "Unknown query parameter 'extra'.",
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/task:release?extra=1",
            ada.token(),
            Map.of("claim_token", Ids.newId().toString())));
    assert422(
        "Unknown query parameter 'extra'.",
        fixture.send("GET", "/v1/channels/" + chId + "/board?extra=1", ada.token(), null));
    assert422(
        "Unknown field 'extra'.",
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/task:claim",
            ada.token(),
            Map.of("client_id", "c-extra", "extra", 1)));
    assert422(
        "Unknown field 'extra'.",
        fixture.send(
            "POST",
            "/v1/threads/" + t1Id + "/task:renew",
            ada.token(),
            Map.of("claim_token", Ids.newId().toString(), "extra", 1)));
    assert422(
        "Task limit seconds must be between 1 and 2592000.",
        fixture.send(
            "PUT",
            "/v1/threads/" + t1Id + "/task",
            ada.token(),
            Map.of("limit", Map.of("usd", 10, "seconds", 3_000_000_000L))));
  }

  @Test
  void aTaskChangeOverHttpKeepsWhatItDoesNotSendAndAClaimTakesOverOnlyWhenAsked() throws Exception {
    var chId = created("POST", "/v1/channels", Map.of("client_id", "c-k", "name", "keeps-app"));
    var bobId = bob.id();
    fixture.send("POST", "/v1/channels/" + chId + "/members", ada.token(), Map.of("id", bobId));
    var threadsPath = "/v1/channels/" + chId + "/threads";
    var dep = created("POST", threadsPath, Map.of("client_id", "k1", "title", "Dep", "text", "a"));
    var tid =
        created("POST", threadsPath, Map.of("client_id", "k2", "title", "Keeps", "text", "b"));
    fixture.send("PUT", "/v1/threads/" + dep + "/task", ada.token(), Map.of());
    var put =
        fixture.send(
            "PUT",
            "/v1/threads/" + tid + "/task",
            ada.token(),
            Map.of("waits_for", List.of(dep), "limit", Map.of("usd", 100000, "seconds", 60)));
    assertEquals(201, put.statusCode());

    var changed =
        fixture.send("PUT", "/v1/threads/" + tid + "/task", ada.token(), Map.of("needs", bobId));

    assertEquals(200, changed.statusCode());
    @SuppressWarnings("unchecked")
    var task = (Map<String, Object>) YamlUtil.parseMap(changed.body()).get("task");
    assertEquals(List.of(dep), task.get("waits_for"));
    assertEquals(Map.of("usd", 100000.0, "seconds", 60), task.get("limit"));
    assertEquals(bobId, task.get("needs"));

    var claimed =
        fixture.send(
            "POST",
            "/v1/threads/" + dep + "/task:claim",
            bob.token(),
            Map.of("client_id", "c-1", "take_over", false));

    assertEquals(201, claimed.statusCode(), "a claim that says it is no take-over is none");
  }

  @Test
  void anAdminWhoTakesNoPartInARestrictedThreadNeitherSeesNorWritesItsTask() throws Exception {
    var chId = created("POST", "/v1/channels", Map.of("client_id", "c-adm", "name", "adm-board"));
    fixture.send(
        "POST", "/v1/channels/" + chId + "/members", ada.token(), Map.of("id", admin.id()));
    var threadsPath = "/v1/channels/" + chId + "/threads";
    var open = created("POST", threadsPath, Map.of("client_id", "a1", "title", "O", "text", "a"));
    var secret =
        created(
            "POST",
            threadsPath,
            Map.of("client_id", "a2", "title", "S", "text", "b", "visibility", "restricted"));
    fixture.send("PUT", "/v1/threads/" + open + "/task", ada.token(), Map.of());
    fixture.send("PUT", "/v1/threads/" + secret + "/task", ada.token(), Map.of());

    var board = fixture.send("GET", "/v1/channels/" + chId + "/board", admin.token(), null);
    @SuppressWarnings("unchecked")
    var cards = (List<Map<String, Object>>) YamlUtil.parseMap(board.body()).get("cards");
    assertEquals(
        List.of(open),
        cards.stream().map(card -> ((Map<?, ?>) card.get("thread")).get("id")).toList());
    var notFound = fixture.send("GET", "/v1/threads/" + secret, admin.token(), null);
    assertEquals(404, notFound.statusCode());
    var taskPath = "/v1/threads/" + secret + "/task";
    for (var call :
        List.of(
            fixture.send("PUT", taskPath, admin.token(), Map.of("stage", "dropped")),
            fixture.send("DELETE", taskPath, admin.token(), null),
            fixture.send("POST", taskPath + ":claim", admin.token(), Map.of("client_id", "a-c")),
            fixture.send("POST", taskPath + ":renew", admin.token(), Map.of()),
            fixture.send("POST", taskPath + ":release", admin.token(), Map.of()))) {
      assertEquals(404, call.statusCode(), "no admin bypass");
      assertEquals(notFound.body(), call.body());
    }
    @SuppressWarnings("unchecked")
    var task =
        (Map<String, Object>)
            YamlUtil.parseMap(
                    fixture.send("GET", "/v1/threads/" + secret, ada.token(), null).body())
                .get("task");
    assertEquals("ready", task.get("stage"));
    assertFalse(task.containsKey("claimant"));
  }

  @Test
  void aPersonWritesToTheirClaimWithoutItsTokenAndAnyoneElseIsToldWhoHoldsIt() throws Exception {
    var chId = created("POST", "/v1/channels", Map.of("client_id", "c-tl", "name", "tokenless"));
    fixture.send("POST", "/v1/channels/" + chId + "/members", ada.token(), Map.of("id", bob.id()));
    fixture.send(
        "POST", "/v1/channels/" + chId + "/members", ada.token(), Map.of("id", admin.id()));
    var tid =
        created(
            "POST",
            "/v1/channels/" + chId + "/threads",
            Map.of("client_id", "tl", "title", "T", "text", "a"));
    var taskPath = "/v1/threads/" + tid + "/task";
    fixture.send("PUT", taskPath, ada.token(), Map.of());
    var claim = fixture.send("POST", taskPath + ":claim", bob.token(), Map.of("client_id", "tl-1"));
    assertEquals(201, claim.statusCode());

    var renewed = fixture.send("POST", taskPath + ":renew", bob.token(), Map.of());
    assertEquals(200, renewed.statusCode());
    assertFalse(YamlUtil.parseMap(renewed.body()).containsKey("claim_lapses_at"));
    for (var displaced :
        List.of(
            fixture.send("POST", taskPath + ":renew", admin.token(), Map.of()),
            fixture.send("POST", taskPath + ":release", admin.token(), Map.of()),
            fixture.send("PUT", taskPath, admin.token(), Map.of("stage", "done")))) {
      assertEquals(409, displaced.statusCode());
      assertEquals("bob holds this task.", errorMessage(displaced));
    }

    var review = fixture.send("PUT", taskPath, bob.token(), Map.of("stage", "in_review"));
    assertEquals(200, review.statusCode());
    fixture.send("PUT", taskPath, ada.token(), Map.of("stage", "ready"));
    fixture.send("POST", taskPath + ":claim", bob.token(), Map.of("client_id", "tl-2"));
    var released = fixture.send("POST", taskPath + ":release", bob.token(), null);
    assertEquals(200, released.statusCode());
    var again = fixture.send("POST", taskPath + ":release", bob.token(), null);
    assertEquals(409, again.statusCode());
    assertEquals("Nobody holds this task.", errorMessage(again));

    fixture.send("POST", taskPath + ":claim", bob.token(), Map.of("client_id", "tl-3"));
    var takenBack = fixture.send("PUT", taskPath, ada.token(), Map.of("stage", "ready"));
    assertEquals(200, takenBack.statusCode());
    @SuppressWarnings("unchecked")
    var task = (Map<String, Object>) YamlUtil.parseMap(takenBack.body()).get("task");
    assertEquals("ready", task.get("stage"));
    assertFalse(task.containsKey("claimant"));
    var closed = fixture.send("PUT", taskPath, ada.token(), Map.of("stage", "done"));
    assertEquals(200, closed.statusCode());
  }

  private String created(String method, String path, Map<String, Object> body) throws Exception {
    return YamlUtil.parseMap(fixture.send(method, path, ada.token(), body).body())
        .get("id")
        .toString();
  }

  @Test
  void singleThreadReadIncludesPeopleWhenThreadHasTaskAndOmitsOtherwise() throws Exception {
    var channelId =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/channels",
                        ada.token(),
                        Map.of("client_id", "ch-th-people", "name", "th-people"))
                    .body())
            .get("id")
            .toString();
    fixture.send(
        "POST", "/v1/channels/" + channelId + "/members", ada.token(), Map.of("id", bob.id()));
    var threadId =
        YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/channels/" + channelId + "/threads",
                        ada.token(),
                        Map.of("client_id", "th-p-1", "title", "Standalone", "text", "Hello"))
                    .body())
            .get("id")
            .toString();

    var untasked =
        YamlUtil.parseMap(fixture.send("GET", "/v1/threads/" + threadId, ada.token(), null).body());
    assertFalse(untasked.containsKey("people"), "thread without task omits people");

    fixture.send(
        "PUT", "/v1/threads/" + threadId + "/task", ada.token(), Map.of("needs", bob.id()));
    var tasked =
        YamlUtil.parseMap(fixture.send("GET", "/v1/threads/" + threadId, ada.token(), null).body());
    @SuppressWarnings("unchecked")
    var people = (List<Map<String, Object>>) tasked.get("people");
    var expectedPeople =
        List.of(
                Map.<String, Object>of("id", ada.id(), "name", "Ada Lovelace"),
                Map.<String, Object>of("id", bob.id(), "name", "bob"))
            .stream()
            .sorted(java.util.Comparator.comparing(m -> m.get("id").toString()))
            .toList();
    assertEquals(expectedPeople, people);
  }

  private void assertChannel404(String expectedBody, String channelId, String token)
      throws Exception {
    for (var call :
        List.of(
            fixture.send("POST", "/v1/channels/" + channelId + ":read", token, upToNow()),
            fixture.send("GET", "/v1/channels/" + channelId + "/members", token, null),
            fixture.send("GET", "/v1/channels/" + channelId + "/candidates", token, null),
            fixture.send(
                "POST", "/v1/channels/" + channelId + "/members", token, Map.of("id", ada.id())),
            fixture.send(
                "DELETE", "/v1/channels/" + channelId + "/members/" + ada.id(), token, null),
            fixture.send("GET", "/v1/channels/" + channelId + "/threads", token, null),
            fixture.send("GET", "/v1/channels/" + channelId + "/board", token, null),
            fixture.send(
                "POST",
                "/v1/channels/" + channelId + "/threads",
                token,
                Map.of("client_id", "x1", "text", "hi")))) {
      assertEquals(404, call.statusCode());
      assertEquals(expectedBody, call.body());
    }
  }

  private void assertThread404(String expectedBody, String threadId, String token)
      throws Exception {
    for (var call :
        List.of(
            fixture.send("GET", "/v1/threads/" + threadId, token, null),
            fixture.send(
                "POST", "/v1/threads/" + threadId + "/participants", token, Map.of("id", bob.id())),
            fixture.send(
                "DELETE", "/v1/threads/" + threadId + "/participants/" + ada.id(), token, null),
            fixture.send(
                "POST", "/v1/threads/" + threadId + "/agents", token, Map.of("id", "claude-code")),
            fixture.send("DELETE", "/v1/threads/" + threadId + "/agents/claude-code", token, null),
            fixture.send(
                "PUT", "/v1/threads/" + threadId + "/direct", token, Map.of("direct", "owner")),
            fixture.send("PUT", "/v1/threads/" + threadId + "/task", token, Map.of()),
            fixture.send("DELETE", "/v1/threads/" + threadId + "/task", token, null),
            fixture.send(
                "POST",
                "/v1/threads/" + threadId + "/task:claim",
                token,
                Map.of("client_id", "x-c")),
            fixture.send(
                "POST",
                "/v1/threads/" + threadId + "/task:renew",
                token,
                Map.of("claim_token", Ids.newId().toString())),
            fixture.send(
                "POST",
                "/v1/threads/" + threadId + "/task:release",
                token,
                Map.of("claim_token", Ids.newId().toString())),
            fixture.send("POST", "/v1/threads/" + threadId + ":read", token, Map.of("seq", 1)),
            fixture.send("GET", "/v1/threads/" + threadId + "/messages", token, null),
            fixture.send(
                "POST",
                "/v1/threads/" + threadId + "/messages",
                token,
                Map.of("client_id", "m1", "text", "hi", "when", "now")))) {
      assertEquals(404, call.statusCode());
      assertEquals(expectedBody, call.body());
    }
  }

  private static void assert422(String expectedMessage, HttpResponse<String> response) {
    assertEquals(422, response.statusCode(), response.body());
    assertEquals("invalid_request", errorCode(response));
    assertEquals(expectedMessage, errorMessage(response));
  }

  private static void assertMentionFieldError(String why, HttpResponse<String> response) {
    assertEquals(422, response.statusCode(), response.body());
    assertEquals("invalid_request", errorCode(response));
    assertEquals(
        List.of(Map.of("field", "mentions", "message", why)),
        errorMap(response).get("field_errors"));
  }

  private static String seq(HttpResponse<String> response) {
    return response.headers().firstValue(MessagingViews.SEQ_HEADER).orElseThrow();
  }

  private static String errorCode(HttpResponse<String> response) {
    return errorMap(response).get("code").toString();
  }

  private static String errorMessage(HttpResponse<String> response) {
    return errorMap(response).get("message").toString();
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> errorMap(HttpResponse<String> response) {
    return (Map<String, Object>) YamlUtil.parseMap(response.body()).get("error");
  }
}
