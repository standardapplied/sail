/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static ai.singlr.sail.api.ChatBench.as;
import static ai.singlr.sail.api.ChatBench.line;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.engine.Recorded;
import ai.singlr.sail.engine.SessionLogin;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.ChatStore;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.TreeMap;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * A workspace's chats as its sessions listing says them: each state read from the chat's log alone,
 * as Claude Code 2.1.332's recorded lines drive it through a stand-in process, with no process
 * asked or started by the listing; only the caller's own, an admin's too; open ones and those ended
 * within ten minutes, newest first, at most 200.
 */
class ChatListingTest {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String ASKS = line("02b-relay-stdio", 16);
  private static final String ENDS = line("02b-relay-stdio", 138);
  private static final String ASKS_THEN_STOPPED = line("04a-cancel-request-by-interrupt", 16);
  private static final String WITHDRAWN = line("04a-cancel-request-by-interrupt", 20);
  private static final List<String> STOPPED =
      List.of(
          line("04a-cancel-request-by-interrupt", 21),
          line("04a-cancel-request-by-interrupt", 23),
          line("04a-cancel-request-by-interrupt", 24));
  private static final String KEY_REFUSED_SAYS = line("06a-invalid-key", 5);
  private static final String KEY_REFUSED = line("06a-invalid-key", 6);
  private static final String NOT_LOGGED_IN = line("06c-signed-in-after-start", 4);

  /**
   * What a generated chat's process says, one line at a time: a turn's start, text, a call and its
   * result, a request and its withdrawal, and each way a turn ends: done, stopped, begun by Claude
   * Code itself, failed.
   */
  private static final List<String> SAID =
      List.of(
          INIT,
          line("01-baseline-live-flags", 20),
          line("01-baseline-live-flags", 21),
          line("01-baseline-live-flags", 13),
          line("01-baseline-live-flags", 17),
          ASKS,
          WITHDRAWN,
          ENDS,
          line("04a-cancel-request-by-interrupt", 24),
          line("04b-set-permission-mode-and-background-task", 159),
          KEY_REFUSED);

  @TempDir Path dir;
  private ChatBench bench;
  private ChatTiming timing;
  private ChatListing listing;
  private ChatHost host;

  @BeforeEach
  void setUp() {
    bench = new ChatBench(dir);
    host = bench.host;
    timing =
        new ChatTiming(
            bench.clock::instant,
            window -> {},
            (arrivals, within) -> {},
            Duration.ZERO,
            Duration.ZERO,
            ProcessEnd.Grace.DEFAULT);
    listing = new ChatListing(bench.store, bench.fdes, timing);
  }

  @AfterEach
  void tearDown() {
    if (host != bench.host) {
      host.close();
    }
    bench.close();
  }

  /** L1-L5: each state as the log says it, read with nothing asked of a process. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void eachStateIsReadFromTheLogAloneAsTheRecordedLinesDriveIt() {
    var session = bench.samsChat();
    assertEquals("idle", stateOf(session), "no turn yet");

    bench.send(session, "hi");
    bench.says(INIT);
    assertEquals("working", stateOf(session), "a turn is open");

    bench.says(ASKS);
    assertEquals("needs_you", stateOf(session), "a request nobody answered");

    bench.says(ENDS);
    assertEquals("your_turn", stateOf(session), "the turn ended, its process still held");

    bench.send(session, "again");
    bench.says(INIT, KEY_REFUSED_SAYS, KEY_REFUSED);
    assertEquals("error", stateOf(session), "the turn failed: the key was refused");

    bench.send(session, "and again");
    bench.says(INIT, ENDS);
    assertEquals("your_turn", stateOf(session), "a failed turn is behind a turn that ended");
  }

  /**
   * A turn on the person's own sign-in that found none needs them: only their sign-in mends it, and
   * nothing goes on until they act.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aTurnThatFoundTheSignInMissingNeedsThePerson() {
    var session =
        as("sam", () -> bench.host.open("acme", "try", "claude-code", "default", null, true, true))
            .session();
    bench.send(session, "hi");
    bench.says(INIT, NOT_LOGGED_IN);
    assertEquals("needs_you", stateOf(session));

    bench.send(session, "hi");
    bench.says(INIT, ENDS);
    assertEquals("your_turn", stateOf(session), "signed in, the next turn ended as any does");
  }

  /** L3: a request the harness withdrew leaves the turn working; a stopped turn is your turn. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aWithdrawnRequestNeedsNoOneAndAStoppedTurnIsYourTurn() {
    var session = bench.samsChat();
    bench.send(session, "hi");
    bench.says(INIT, ASKS_THEN_STOPPED);
    assertEquals("needs_you", stateOf(session));

    bench.says(WITHDRAWN);
    assertEquals("working", stateOf(session), "only an open request needs the person");

    bench.says(STOPPED.toArray(String[]::new));
    assertEquals("your_turn", stateOf(session), "stopped by a person, the turn is theirs");
  }

  /**
   * A request the person answered needs them no more: the listing reads it working from the moment
   * {@code answered} is logged, before Claude Code says anything further.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void anAnsweredRequestNeedsThePersonNoMore() {
    var session = bench.samsChat();
    bench.send(session, "hi");
    bench.says(INIT, ASKS);
    assertEquals("needs_you", stateOf(session));

    as(
        "sam",
        () ->
            bench
                .host
                .answers()
                .answer(
                    session, "a871f652-0656-42bf-8cc8-860ad0a34b79", Map.of("decision", "allow")));

    assertEquals("working", stateOf(session), "answered, the turn goes on without the person");
  }

  /**
   * Invariant 1: at every point of every recorded log, fed whole through a chat of its own after
   * one message, whether a turn is open as its items alone say it is what the listing says.
   */
  @Test
  @Timeout(value = 180, unit = TimeUnit.SECONDS)
  void aTurnIsOpenByItsItemsAloneWhenTheListingSaysSoThroughEveryRecordedLog() {
    var recordings = Recorded.recordings();
    assertTrue(recordings.size() > 30, "every recording: " + recordings.keySet());
    for (var recording : recordings.entrySet()) {
      var session = bench.samsChat();
      var trace = new ArrayList<String>(List.of(recording.getKey(), "sent"));
      bench.send(session, "hi");
      sameTurn(session, trace);
      for (var said : recording.getValue()) {
        bench.says(said);
        trace.add(Strings.clip(said, 80));
        sameTurn(session, trace);
      }
    }
  }

  /**
   * Invariant 1: through generated chats, each a seeded run of sends (with no id, a new id or one
   * already taken), recorded lines, stops, exits, a process that stops taking what it is written
   * and restarts, whether a turn is open as the items alone say it is what the listing says after
   * every step, and a send of an id already taken logs nothing. Each chat is ended before the next
   * begins, so a restart starts a process for that chat alone, the one its steps speak through.
   */
  @Test
  @Timeout(value = 300, unit = TimeUnit.SECONDS)
  void aTurnIsOpenByItsItemsAloneWhenTheListingSaysSoThroughGeneratedChats() throws Exception {
    var ran = new TreeMap<String, Integer>();
    for (var seed = 1; seed <= 30; seed++) {
      var random = new Random(seed);
      var session = bench.samsChat();
      var trace = new ArrayList<String>(List.of("seed " + seed));
      var taken = new LinkedHashMap<String, ChatHost.Sent>();
      for (var step = 0; step < 25; step++) {
        var live = bench.store.find(session).orElseThrow().launched();
        var roll = random.nextInt(100);
        if (roll < 25 || !live && roll < 85) {
          var id = roll % 3 == 0 ? null : Ids.newId().toString();
          var again = roll % 5 == 0 && !taken.isEmpty();
          if (again) {
            id = List.copyOf(taken.keySet()).get(random.nextInt(taken.size()));
          }
          var before = bench.kinds(session).size();
          var clientId = id;
          var sent = as("sam", () -> host.send(session, "said " + clientId, clientId, null));
          trace.add((again ? "again " : "send ") + clientId + " " + sent);
          if (again) {
            assertEquals(taken.get(id), sent, String.join("\n", trace));
            assertEquals(before, bench.kinds(session).size(), String.join("\n", trace));
          } else if (id != null) {
            taken.put(id, sent);
          }
        } else if (roll < 85 && live) {
          var said = SAID.get(random.nextInt(SAID.size()));
          bench.processes.latest().says(said);
          trace.add(Strings.clip(said, 80));
        } else if (roll < 90) {
          as("sam", () -> host.answers().interrupt(session));
          trace.add("interrupt");
        } else if (roll < 94 && live) {
          bench.processes.latest().exits(1);
          trace.add("exits");
        } else if (roll < 97 && live) {
          bench.processes.latest().breaksStdin();
          trace.add("stops taking lines");
        } else {
          host.close();
          host = bench.restarted();
          host.reclaim();
          assertTrue(host.deliverWaiting().join(ChatBench.PATIENCE));
          trace.add("restarts");
        }
        ran.merge(
            trace.getLast().startsWith("{") ? "said" : trace.getLast().split(" ")[0],
            1,
            Integer::sum);
        try {
          quiet();
        } catch (AssertionError stuck) {
          throw new AssertionError(String.join("\n", trace), stuck);
        }
        sameTurn(session, trace);
      }
      as(
          "sam",
          () -> {
            host.end(session);
            return null;
          });
      quiet();
      sameTurn(session, trace);
    }
    assertEquals(
        List.of("again", "exits", "interrupt", "restarts", "said", "send", "stops"),
        List.copyOf(ran.keySet()),
        "every kind of step ran: " + ran);
    assertTrue(ran.values().stream().allMatch(count -> count >= 10), "each ten times: " + ran);
  }

  /** Every process started so far has read all it said, and one that ended is done with. */
  private void quiet() {
    var settled = 0;
    while (settled < bench.processes.processes.size()) {
      bench.processes.processes.get(settled).settle();
      settled++;
    }
  }

  /**
   * That whether a turn is open, read from {@code session}'s items alone, is what the listing says:
   * a turn opens at a message not queued, a {@code delivered} or a {@code self_started}, and ends
   * at {@code turn_ended} or {@code interrupted}.
   */
  private void sameTurn(String session, List<String> trace) {
    var open = false;
    for (var item : bench.store.after(session, 0, Integer.MAX_VALUE)) {
      switch (item.kind()) {
        case "message" -> open |= Boolean.FALSE.equals(ChatLog.fields(item).get("queued"));
        case "delivered", "self_started" -> open = true;
        case "turn_ended", "interrupted" -> open = false;
        default -> {}
      }
    }
    var state = stateOf(session);
    assertEquals(
        open,
        state.equals("working") || state.equals("needs_you"),
        state + " after " + bench.kinds(session) + "\n" + String.join("\n", trace));
  }

  /** C12: whether a process holds the chat is never a state: an idle end and a cut are not seen. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void anIdleEndLeavesTheStateAndACutTurnIsYourTurn() {
    var idle = bench.samsChat();
    bench.send(idle, "hi");
    var fake = bench.says(INIT, ENDS);
    bench.clock.advance(ChatLaunch.MAX_IDLE);
    bench.host.sweep();
    ChatBench.over(fake);
    withdrawn(1);
    assertFalse(bench.store.find(idle).orElseThrow().launched(), "no process holds it");
    assertEquals("your_turn", stateOf(idle));

    var cut = bench.samsChat();
    bench.send(cut, "hi");
    bench.says(INIT, ASKS);
    bench.host.close();
    withdrawn(2);
    assertEquals(List.of("your_turn", "your_turn"), List.of(stateOf(idle), stateOf(cut)));
  }

  /** L6: ended, and not live, for ten minutes after its end; then unlisted, still read by id. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void anEndedChatIsListedForTenMinutesThenOnlyReadByItsId() {
    var session = bench.samsChat();
    bench.send(session, "hi");
    bench.says(INIT, ENDS);
    as(
        "sam",
        () -> {
          bench.host.end(session);
          return null;
        });

    bench.clock.advance(ChatListing.ENDED_KEPT);
    var row = only(listed("sam", "try"));
    assertEquals(List.of("ended", false), List.of(row.get("state"), row.get("live")));

    bench.clock.advance(Duration.ofMillis(1));
    assertEquals(List.of(), listed("sam", "try"));
    assertFalse(bench.read(session, 0).items().isEmpty(), "its log is still read by its id");
  }

  /**
   * L7, I2: only the caller's own chats in that workspace of that project, never another person's,
   * an admin's view included.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aChatIsListedToItsOpenerAloneInItsOwnWorkspace() {
    var sams = bench.samsChat();
    var toms =
        as("tom", () -> bench.host.open("acme", "tom", "claude-code", "default", null, true, true))
            .session();
    var tomId = bench.fdes.byHandle("tom").orElseThrow().id();
    var at = Instant.parse("2026-11-27T09:00:00Z");
    bench.store.open(chat("toms-in-try", "acme", tomId, "try", at));
    bench.store.open(chat("sams-elsewhere", "acme", bench.samId, "pier", at));
    bench.store.open(chat("sams-in-beta", "beta", bench.samId, "try", at));

    assertEquals(List.of(sams), names(listed("sam", "try")));
    assertEquals(List.of(toms), names(listed("tom", "tom")));
    assertEquals(List.of("toms-in-try"), names(listed("tom", "try")));
    assertEquals(List.of(), listed("ada", "try"), "an admin lists none of another's chats");
    assertEquals(List.of(), listed("sam", "tom"));
    assertEquals(
        List.of("sams-in-beta"),
        as("sam", () -> listing.of("beta", "try")).stream().map(ChatListing.Row::name).toList(),
        "a workspace of the same name in another project lists its own chats alone");
    for (var lane : List.of(Actor.Lane.AGENT, Actor.Lane.CONTAINER)) {
      assertEquals(
          List.of(),
          Actor.call(new Actor("sam", Role.MEMBER, lane), () -> listing.of("acme", "try")),
          "a credential that acts for no person lists no chat: " + lane);
    }

    bench.store.eraseWorkspace("acme", "try");
    assertEquals(List.of(), listed("sam", "try"), "an erased chat is gone");
  }

  /** I3: newest first, then by id, at most 200; an older one is still read by its id. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void atMostTwoHundredAreListedNewestFirstThenById() {
    var at = Instant.parse("2026-11-27T08:00:00Z");
    var opened = new ArrayList<String>();
    for (var i = 0; i < ChatListing.MOST + 1; i++) {
      var id = "chat-%03d".formatted(i);
      bench.store.open(chat(id, "acme", bench.samId, "try", at.plusSeconds(i)));
      opened.add(id);
    }
    bench.store.open(
        chat("chat-tie", "acme", bench.samId, "try", at.plusSeconds(ChatListing.MOST)));

    var names = names(listed("sam", "try"));

    var expected = new ArrayList<>(List.of("chat-200", "chat-tie"));
    expected.addAll(opened.reversed().subList(1, ChatListing.MOST - 1));
    assertEquals(expected, names);
    assertEquals(ChatListing.MOST, names.size());
    assertEquals(
        "chat-000",
        bench.store.find("chat-000").orElseThrow().id(),
        "the oldest is past the listing, not gone");
  }

  /** I1: terminals and chats are one list, newest first, then by name, whatever the form. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void terminalsAndChatsAreOneListNewestFirstThenByName() {
    var session = bench.samsChat();
    var at = bench.store.find(session).orElseThrow().createdAt();

    var listed =
        new WorkspaceSessionsResponse(
                List.of(
                    terminal("app-older", at.minusSeconds(60)),
                    terminal("zz-tied", at),
                    terminal("00-tied", at)),
                as("sam", () -> listing.of("acme", "try")))
            .toMap();

    assertEquals(
        List.of("00-tied", session, "zz-tied", "app-older"),
        ((List<?>) listed.get("sessions"))
            .stream().map(row -> ((Map<?, ?>) row).get("name")).toList());
  }

  /** The row a client reads: its id as its name, its form, state, opener, agent and start. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aRowSaysItsChatAsTheAppReadsIt() {
    var session = bench.samsChat();

    assertEquals(
        Map.of(
            "name",
            session,
            "form",
            "chat",
            "live",
            true,
            "state",
            "idle",
            "opener",
            "sam",
            "agent",
            Map.of(
                "harness",
                "claude-code",
                "display",
                "Claude Code",
                "mode",
                "default",
                "login",
                "stored",
                "sign_in",
                false),
            "created_at",
            "2026-11-27T09:00:00.000Z"),
        only(listed("sam", "try")));
  }

  /**
   * T1, T2: a chat is titled by the first line of the person's first message, and by nothing after
   * it; one with no message yet has no title.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aChatIsTitledByTheFirstLineOfThePersonsFirstMessageAlone() {
    var session = bench.samsChat();
    assertFalse(only(listed("sam", "try")).containsKey("title"), "no message yet, no title");

    bench.send(session, "Fix the upload limit wording\nIt says 10 MB; the limit is 25 MB.");
    assertEquals("Fix the upload limit wording", only(listed("sam", "try")).get("title"));

    bench.says(INIT, ENDS);
    bench.send(session, "And the error page too");
    assertEquals(
        "Fix the upload limit wording",
        only(listed("sam", "try")).get("title"),
        "a later message is no title");
  }

  /** T3: a first message that waited for its turn titles its chat as one handed at once does. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aQueuedFirstMessageTitlesItsChat() {
    assertEquals("Tidy the welcome page copy", titleOf("Tidy the welcome page copy", true));
  }

  /** T4: one line is the title as it was said. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void oneLineIsItsTitleWhole() {
    assertEquals("Why does PierTest time out on CI?", titleOf("Why does PierTest time out on CI?"));
  }

  /** T5: of many lines, only the first is the title, whichever line break ends it. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void ofManyLinesOnlyTheFirstIsTheTitle() {
    for (var end : List.of("\n", "\r\n", "\r", "\u2028", "\u2029", "\u0085", "\u000B", "\f")) {
      assertEquals(
          "Add the new berths", titleOf("Add the new berths" + end + "at pier 4\nand more"), end);
    }
  }

  /**
   * T6: a first line past {@link ChatListing#TITLE_MOST} code points is cut on the last whole word
   * that fits, or at the bound in code points when one word is longer, never between the two halves
   * of a surrogate pair.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aLongFirstLineIsCutOnAWholeWordWithinTheBound() {
    var eighty = "word ".repeat(15) + "a".repeat(5);
    assertEquals(80, eighty.codePointCount(0, eighty.length()));
    assertEquals(eighty, titleOf(eighty), "eighty code points are whole");
    assertEquals(eighty, titleOf(eighty + " more"), "a word ending at the bound is whole");
    assertEquals(
        "word ".repeat(15).strip(), titleOf(eighty + "b more"), "a word past the bound goes");
    var clef = "\uD834\uDD1E";
    assertEquals(
        clef.repeat(ChatListing.TITLE_MOST),
        titleOf(clef.repeat(ChatListing.TITLE_MOST + 20)),
        "one long word is cut at eighty code points, each pair whole");
    assertEquals(
        "a".repeat(79) + "\uD83D\uDE00",
        titleOf("a".repeat(79) + "\uD83D\uDE00" + "b".repeat(10)),
        "a pair at the bound is kept whole");
  }

  /** T7: a first message of only whitespace or control characters has no title. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void onlyWhitespaceOrControlCharactersIsNoTitle() {
    for (var said :
        List.of(
            " \t\n\r\n\u00A0\u2003 ",
            "\u0007\u001B\u0000",
            "\u0085\u009B ",
            "\u200B\u2060\uFEFF\u200D",
            "\u202E\u2066\u2069")) {
      assertFalse(
          only(listed(said)).containsKey("title"),
          () -> said.codePoints().mapToObj(Integer::toHexString).toList().toString());
    }
  }

  /** T10: a line of only invisible characters is no line with words: the next one is the title. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aLineOfOnlyInvisibleCharactersIsPassedOver() {
    assertEquals("Fix the bug", titleOf("\u200B\nFix the bug"));
    assertEquals("Fix the bug", titleOf("\uFEFF\u200D\u2060\nFix the bug"));
  }

  /**
   * T11: no bidi embedding, override or isolate reaches a title, so none can turn what the app
   * writes after it, balanced or left open, and no cut at the bound leaves one open; the marks and
   * joiners that make words and emoji are kept.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void noBidiEmbeddingOverrideOrIsolateReachesATitle() {
    assertEquals("upload limit", titleOf("\u202Eupload limit"));
    assertEquals("upload limit", titleOf("\u202Eupload limit\u202C"));
    assertEquals(
        "a b c d e f g h i j",
        titleOf("a\u202Ab\u202Bc\u202Cd\u202De\u2066f\u2067g\u2068h\u2069i j"));
    assertEquals(
        "word ".repeat(16).strip(),
        titleOf("\u2067" + "word ".repeat(20) + "\u2069"),
        "an isolate the cut would leave open");
    var kept =
        "\uD83D\uDC69\u200D\uD83D\uDC67 \u2764\uFE0F e\u200Cf \u200Fok \u200Eok"
            + " \uD83C\uDFF4\uDB40\uDC67\uDB40\uDC62\uDB40\uDC73\uDB40\uDC63\uDB40\uDC74\uDB40\uDC7F";
    assertEquals(kept, titleOf(kept), "joiners, selectors, marks and tags are kept");
  }

  /**
   * T12: one word past the bound is cut on the last whole grapheme within it, never inside a family
   * joined by ZWJ or a flag; a single grapheme past the bound is cut at the bound, never to
   * nothing.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void oneLongWordIsCutOnAWholeGrapheme() {
    var family = "\uD83D\uDC69\u200D\uD83D\uDC69\u200D\uD83D\uDC67\u200D\uD83D\uDC66";
    assertEquals(7, family.codePointCount(0, family.length()));
    assertEquals("x" + family.repeat(11), titleOf("x" + family.repeat(12)), "a family whole");
    var flag = "\uD83C\uDDFA\uD83C\uDDF8";
    assertEquals("x" + flag.repeat(39), titleOf("x" + flag.repeat(40)), "a flag whole");
    var zalgo = "e" + "\u0301".repeat(100);
    assertEquals(
        zalgo.substring(0, ChatListing.TITLE_MOST), titleOf(zalgo), "one grapheme past the bound");
  }

  /** T13: only a message is a title: a mode set before the first message is passed over. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aModeSetBeforeTheFirstMessageIsNoTitle() {
    var session = bench.samsChat();
    as("sam", () -> bench.host.answers().mode(session, Map.of("mode", "plan")));
    assertEquals(List.of("mode_set"), bench.kinds(session));

    bench.send(session, "Plan the berths");

    assertEquals("Plan the berths", only(listed("sam", "try")).get("title"));
  }

  /** T14: another chat's message, the person's own or another's, never titles a chat. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void anotherChatsMessageNeverTitlesMine() {
    var untitled = bench.samsChat();
    var at = Instant.parse("2026-11-27T08:00:00Z");
    var tomId = bench.fdes.byHandle("tom").orElseThrow().id();
    for (var other :
        List.of(
            chat("toms", "acme", tomId, "try", at), chat("mine", "acme", bench.samId, "try", at))) {
      bench.store.open(other);
      new ChatLog(bench.store, other.id(), timing, () -> {})
          .log(new ChatWire.Message("Said in " + other.id(), false, null, List.of()));
    }

    var rows = listed("sam", "try");

    assertEquals(List.of(untitled, "mine"), names(rows));
    assertFalse(rows.getFirst().containsKey("title"), rows.getFirst().toString());
    assertEquals("Said in mine", rows.get(1).get("title"));
  }

  /**
   * T9: a title is made from the first {@link ChatListing#TITLE_READ} characters of the message
   * alone, so no listing reads a message's whole 64 KiB.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aTitleIsMadeFromTheMessagesOpeningCharactersAlone() {
    var blank = " ".repeat(ChatListing.TITLE_READ - 4);
    assertEquals("late", titleOf(blank + "late words"));
    assertFalse(only(listed(blank + "    late words")).containsKey("title"));
  }

  /**
   * T8: no control character or line break reaches a title: each, and each run of spaces, is one
   * space, and the first line with words in it is the first line; a NUL ends what SQLite reads.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void noControlCharacterOrLineBreakReachesATitle() {
    assertEquals(
        "Fix the bug [31m in red",
        titleOf(" \n\t\n  Fix\tthe\u0007bug \u001B[31m in\u00A0\u00A0red  \nsecond line"));
    assertEquals("Fix the", titleOf("Fix the\u0000bug"));
  }

  private String titleOf(String said) {
    return titleOf(said, false);
  }

  private String titleOf(String said, boolean queued) {
    return (String) only(listed(said, queued)).get("title");
  }

  private List<Map<String, Object>> listed(String said) {
    return listed(said, false);
  }

  /** Sam's one chat in try whose first message, logged as the host logs one, is {@code said}. */
  private List<Map<String, Object>> listed(String said, boolean queued) {
    var id = "said-" + said.hashCode() + "-" + queued;
    bench.store.open(chat(id, "acme", bench.samId, "try", Instant.parse("2026-11-27T09:00:00Z")));
    new ChatLog(bench.store, id, timing, () -> {})
        .log(new ChatWire.Message(said, queued, null, List.of()));
    var rows = listed("sam", "try");
    bench.store.eraseWorkspace("acme", "try");
    return rows;
  }

  /**
   * Returns once {@code logins} login files were withdrawn from the workspace, each by the end of
   * its process on a thread of its own, so no withdrawal is counted as the listing's; past {@link
   * ChatBench#PATIENCE}, the test fails.
   */
  private void withdrawn(long logins) {
    var deadline = System.nanoTime() + ChatBench.PATIENCE.toNanos();
    while (withdrawals() < logins) {
      if (System.nanoTime() > deadline) {
        throw new AssertionError(logins + " login files were not withdrawn");
      }
      Thread.onSpinWait();
    }
  }

  private long withdrawals() {
    synchronized (bench.incus) {
      return bench.incus.invocations().stream()
          .filter(command -> command.contains(SessionLogin.REMOVE))
          .count();
    }
  }

  private long authCaptures() {
    synchronized (bench.incus) {
      return bench.incus.invocations().stream()
          .filter(command -> command.contains("sail-person-auth-capture"))
          .count();
    }
  }

  /**
   * What the workspace was asked so far besides a login file's withdrawal and best-effort
   * subscription auth capture, each of which runs on a background thread after a turn or process
   * ends.
   */
  private long askedBesidesWithdrawals() {
    synchronized (bench.incus) {
      return bench.incus.invocations().size() - withdrawals() - authCaptures();
    }
  }

  private String stateOf(String session) {
    var starts = bench.processes.starts.size();
    var commands = askedBesidesWithdrawals();
    var row =
        listed("sam", "try").stream()
            .filter(each -> each.get("name").equals(session))
            .findFirst()
            .orElseThrow();
    assertEquals(starts, bench.processes.starts.size(), "the listing starts no process");
    assertEquals(commands, askedBesidesWithdrawals(), "the listing asks no workspace");
    return (String) row.get("state");
  }

  private List<Map<String, Object>> listed(String handle, String workspace) {
    return as(handle, () -> listing.of("acme", workspace)).stream()
        .map(ChatListing.Row::toMap)
        .toList();
  }

  private static List<Object> names(List<Map<String, Object>> rows) {
    return rows.stream().map(row -> row.get("name")).toList();
  }

  private static Map<String, Object> only(List<Map<String, Object>> rows) {
    assertEquals(1, rows.size(), rows.toString());
    return rows.getFirst();
  }

  private static WorkspaceSessionsResponse.Session terminal(String name, Instant at) {
    return new WorkspaceSessionsResponse.Session(
        name,
        true,
        0,
        "",
        "sam",
        List.of(),
        PtyMessage.Agent.NONE,
        at,
        null,
        PtyMessage.Program.NONE,
        PtyMessage.Attention.NONE);
  }

  private static ChatStore.Chat chat(
      String id, String project, String opener, String workspace, Instant at) {
    return new ChatStore.Chat(
        id,
        opener,
        project,
        workspace,
        "claude-code",
        "default",
        false,
        null,
        false,
        false,
        0,
        at,
        null,
        null);
  }
}
