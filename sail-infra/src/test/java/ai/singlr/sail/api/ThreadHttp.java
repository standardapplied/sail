/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.TokenStore;
import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.util.Map;
import java.util.Optional;

/** Live HTTP server and client over a {@link ThreadBench} for route-level tests. */
final class ThreadHttp implements AutoCloseable {

  private final SailApiServer server;
  private final HttpClient client;
  private final String samToken;
  private final String tomToken;
  private final String adaToken;

  ThreadHttp(ThreadBench bench) throws IOException {
    this(bench, SailApiServer.PrivateNetwork.NONE);
  }

  /** Over {@code bench}, a thread's terminal tickets asked of {@code network}'s terminal door. */
  ThreadHttp(ThreadBench bench, SailApiServer.PrivateNetwork network) throws IOException {
    this(bench, network, SailApiServer.Automation.open(bench.stores));
  }

  ThreadHttp(
      ThreadBench bench, SailApiServer.PrivateNetwork network, SailApiServer.Automation automation)
      throws IOException {
    this(bench, network, automation, RunnerRouter.LocalHost.none());
  }

  ThreadHttp(
      ThreadBench bench, SailApiServer.PrivateNetwork network, RunnerRouter.LocalHost localHost)
      throws IOException {
    this(
        bench,
        network == null ? SailApiServer.PrivateNetwork.NONE : network,
        SailApiServer.Automation.open(bench.stores),
        localHost);
  }

  ThreadHttp(
      ThreadBench bench,
      SailApiServer.PrivateNetwork network,
      SailApiServer.Automation automation,
      RunnerRouter.LocalHost localHost)
      throws IOException {
    var tokens = new TokenStore(bench.chat.db);
    this.samToken = tokens.create("tok-sam", "member", bench.samId, null).token();
    this.tomToken = tokens.create("tok-tom", "member", bench.tomId, null).token();
    this.adaToken = tokens.create("tok-ada", "admin", bench.adaId, null).token();
    var ops =
        new TestOperations() {
          @Override
          public ChatHost chats() {
            return bench.chat.host;
          }

          @Override
          public ChatListing chatListing() {
            return new ChatListing(bench.chat.store, bench.chat.fdes, ChatTiming.real());
          }
        };
    this.server =
        new SailApiServer(
            "127.0.0.1",
            0,
            ops,
            TestAuth.sessions(bench.chat.db, "ada"),
            null,
            null,
            new RateLimitGate(),
            network,
            Optional.of(
                SailApiServer.Messaging.of(
                        bench.stores,
                        bench.turns,
                        Environments.withoutEngine(bench.stores),
                        automation)
                    .withLocalHost(localHost)));
    this.server.start();
    this.client = HttpClient.newHttpClient();
  }

  String tokenFor(String handle) {
    return switch (handle) {
      case "sam" -> samToken;
      case "tom" -> tomToken;
      case "ada" -> adaToken;
      default -> throw new IllegalArgumentException("Unknown handle: " + handle);
    };
  }

  HttpResponse<String> send(String method, String path, String token, Map<String, Object> body)
      throws Exception {
    var json = body == null ? null : YamlUtil.dumpJson(body);
    var publisher =
        json == null
            ? HttpRequest.BodyPublishers.noBody()
            : HttpRequest.BodyPublishers.ofString(json);
    var builder =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path))
            .method(method, publisher);
    if (token != null) {
      builder.header("Authorization", "Bearer " + token);
    }
    if (json != null) {
      builder.header("Content-Type", "application/json");
    }
    return client.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }

  MessagingServerFixture.SseStream openStream(String path, String token) throws Exception {
    var builder =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path)).GET();
    if (token != null) {
      builder.header("Authorization", "Bearer " + token);
    }
    var response = client.send(builder.build(), HttpResponse.BodyHandlers.ofInputStream());
    return MessagingServerFixture.SseStream.of(response);
  }

  @Override
  public void close() {
    client.close();
    server.close();
  }
}
