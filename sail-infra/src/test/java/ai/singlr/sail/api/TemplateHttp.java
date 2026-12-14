/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.ProjectStore;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CopyOnWriteArrayList;

/**
 * A live server whose channel {@code app} has an Environment and a template a recording box holds
 * ({@link FakeTemplates}), for tests of the template's routes over HTTP: admins Ada and Erin,
 * member Bob and viewer Vic in the channel, admin Dan outside it; an executor the test holds; and a
 * terminal door whose host records each ticket asked and lists the sessions the test gives it.
 */
final class TemplateHttp implements AutoCloseable {

  static final Instant AT = Instant.parse("2026-12-12T10:00:00Z");
  static final Duration WAIT = Duration.ofSeconds(10);

  final ManualClock clock = new ManualClock(AT, Duration.ofDays(1));
  final TurnTestExecutor executor = new TurnTestExecutor();
  final FakeTemplates box = new FakeTemplates(clock);

  /** Each ticket the terminal host was asked: credential, action, target and workspace. */
  final List<List<String>> tickets = new CopyOnWriteArrayList<>();

  /** The sessions the terminal host lists. */
  final List<PtyMessage.SessionInfo> sessions = new CopyOnWriteArrayList<>();

  final MessagingServerFixture fixture;
  final MessagingServerFixture.Caller ada;
  final MessagingServerFixture.Caller erin;
  final MessagingServerFixture.Caller bob;
  final MessagingServerFixture.Caller vic;
  final MessagingServerFixture.Caller dan;
  final String channel;
  private final List<Environments> made = new ArrayList<>();

  /**
   * A server whose template of {@code app} is at {@code version} (null for one never built), read
   * already, with a terminal door when {@code door}.
   */
  TemplateHttp(String version, boolean door) throws IOException {
    var host =
        new TerminalTickets.Host() {
          @Override
          public PtyMessage ticket(
              String credential, PtyMessage.TicketAction action, String target, String workspace) {
            tickets.add(List.of(credential, action.name(), target, workspace));
            return new PtyMessage.Ticket("t-1");
          }

          @Override
          public PtyMessage sessions(String credential) {
            return new PtyMessage.Sessions(List.copyOf(sessions), null);
          }
        };
    var network =
        new SailApiServer.PrivateNetwork(
            Optional.empty(),
            door
                ? Optional.of(new TerminalTickets(host, new InetSocketAddress("127.0.0.1", 7900)))
                : Optional.empty());
    fixture =
        MessagingServerFixture.start(
            clock,
            network,
            stores -> {
              made.add(
                  new Environments(
                      stores,
                      new EnvironmentTemplates(box.reader()),
                      new EnvironmentSizes(definition -> List.of()),
                      box,
                      executor,
                      id -> {}));
              return made.getFirst();
            });
    ada = fixture.addPerson("ada", "Ada", "admin");
    erin = fixture.addPerson("erin", "Erin", "admin");
    bob = fixture.addPerson("bob", "Bob", "member");
    vic = fixture.addPerson("vic", "Vic", "viewer");
    dan = fixture.addPerson("dan", "Dan", "admin");
    Acting.as(
        "ada",
        () ->
            new ProjectStore(fixture.db())
                .upsert(
                    TestDefinitions.yaml(
                        """
                        name: app
                        resources:
                          cpu: 4
                          memory: 8GB
                          disk: 50GB
                        """)));
    channel = channelOf("app");
    fixture.link(channel, "app");
    var roles = new RoleRule(SyncConfig::unset, fixture.stores().fdes());
    box.acting = handle -> roles.principal(RoleRule.Credential.person(handle, Actor.Lane.API));
    box.hold(fixture.stores().environments().definition("app").orElseThrow(), version);
    made.getFirst().pass();
  }

  /** Makes channel {@code name}, Ada's, with Erin, Bob and Vic its members: answers its id. */
  String channelOf(String name) {
    var stores = fixture.stores();
    var made = stores.channels().createChannel(ada.id(), "c-" + name, name).value().id();
    for (var member : List.of(erin, bob, vic)) {
      stores.channels().addMember(ada.id(), made, member.id());
    }
    return made;
  }

  /** {@code who} posts {@code body} (null for none) to {@code verb} of {@code app}'s template. */
  HttpResponse<String> post(
      MessagingServerFixture.Caller who, String verb, Map<String, Object> body) throws Exception {
    return fixture.send("POST", path(channel, verb), who.token(), body);
  }

  static String path(String channel, String verb) {
    return "/v1/channels/" + channel + "/environment/template" + verb;
  }

  /** {@code who} opens an edit of {@code app}'s template and the box opens it. */
  void opened(MessagingServerFixture.Caller who) throws Exception {
    post(who, ":edit", null);
    executor.quiesce();
  }

  /** The template in the answer {@code response} carries. */
  @SuppressWarnings("unchecked")
  static Map<String, Object> templateOf(HttpResponse<String> response) {
    return (Map<String, Object>) YamlUtil.parseMap(response.body()).get("template");
  }

  /** The status, code and message {@code response} refuses with. */
  static List<Object> refusal(HttpResponse<String> response) {
    var error = (Map<?, ?>) YamlUtil.parseMap(response.body()).get("error");
    return List.of(response.statusCode(), error.get("code"), error.get("message"));
  }

  @Override
  public void close() {
    fixture.close();
    executor.close();
  }
}
