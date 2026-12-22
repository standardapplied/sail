/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.push;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.ApnsConfig;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.DeviceStore;
import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;
import java.time.InstantSource;
import java.util.Objects;
import java.util.Set;

/**
 * Pure-JDK HTTP/2 Apple Push Notification service (APNs) client using ES256 JWT authentication.
 * Selects production ({@value #PRODUCTION_ORIGIN}) vs sandbox ({@value #SANDBOX_ORIGIN}) per
 * device, always pins {@code apns-topic} to the server-configured bundle identifier (never trusting
 * client-supplied topic strings on a team-wide {@code .p8} key), retries once on {@code 403
 * ExpiredProviderToken}, and classifies {@code 410 Unregistered} / {@code 400 BadDeviceToken} /
 * {@code 400 Unregistered} as {@link Outcome#INVALID_TOKEN} so stale tokens are dropped immediately
 * from {@link DeviceStore}.
 */
public final class ApnsClient implements PushSender, AutoCloseable {

  public static final String PRODUCTION_ORIGIN = "https://api.push.apple.com";
  public static final String SANDBOX_ORIGIN = "https://api.sandbox.push.apple.com";

  private static final Duration CONNECT_TIMEOUT = Duration.ofSeconds(5);
  private static final Duration REQUEST_TIMEOUT = Duration.ofSeconds(10);
  private static final Set<String> GONE_REASONS = Set.of("BadDeviceToken", "Unregistered");

  private final ApnsJwtSigner signer;
  private final String topic;
  private final String productionOrigin;
  private final String sandboxOrigin;
  private final HttpClient http;

  public ApnsClient(ApnsJwtSigner signer, String topic) {
    this(
        signer,
        topic,
        PRODUCTION_ORIGIN,
        SANDBOX_ORIGIN,
        HttpClient.newBuilder()
            .version(HttpClient.Version.HTTP_2)
            .connectTimeout(CONNECT_TIMEOUT)
            .build());
  }

  ApnsClient(
      ApnsJwtSigner signer,
      String topic,
      String productionOrigin,
      String sandboxOrigin,
      HttpClient http) {
    this.signer = Objects.requireNonNull(signer, "signer");
    ApnsConfig.requireValidTopic(topic);
    this.topic = topic.strip();
    this.productionOrigin = stripTrailingSlash(Objects.requireNonNull(productionOrigin));
    this.sandboxOrigin = stripTrailingSlash(Objects.requireNonNull(sandboxOrigin));
    this.http = Objects.requireNonNull(http, "http");
  }

  /** Creates a live APNs client from a configured {@link ApnsConfig}. */
  public static ApnsClient fromConfig(ApnsConfig config, InstantSource clock) throws IOException {
    Objects.requireNonNull(config, "config");
    if (!config.isConfigured()) {
      throw new IllegalArgumentException("APNs configuration is incomplete.");
    }
    var signer =
        ApnsJwtSigner.fromPemFile(
            config.keyId(), config.teamId(), Path.of(config.keyPath()), clock);
    return new ApnsClient(signer, config.topic());
  }

  @Override
  public Outcome send(DeviceStore.Device device, Message message) {
    var body = YamlUtil.dumpJson(message.payload()).getBytes(StandardCharsets.UTF_8);
    var jwt = signer.token();
    var response = postOnce(device, message, body, jwt);
    if (response == null) {
      return Outcome.FAILED;
    }
    if (response.statusCode() == 403 && "ExpiredProviderToken".equals(reasonOf(response.body()))) {
      signer.invalidateIfMatches(jwt);
      response = postOnce(device, message, body, signer.token());
      if (response == null) {
        return Outcome.FAILED;
      }
    }
    return classify(response);
  }

  private HttpResponse<String> postOnce(
      DeviceStore.Device device, Message message, byte[] bodyBytes, String jwt) {
    var origin =
        DeviceStore.ENV_DEVELOPMENT.equals(device.environment()) ? sandboxOrigin : productionOrigin;
    try {
      var request =
          HttpRequest.newBuilder(URI.create(origin + "/3/device/" + device.token()))
              .timeout(REQUEST_TIMEOUT)
              .header("authorization", "bearer " + jwt)
              .header("apns-topic", topic)
              .header("apns-push-type", message.pushType())
              .header("apns-priority", Integer.toString(message.priority()))
              .header("apns-collapse-id", message.collapseId())
              .header("content-type", "application/json")
              .POST(HttpRequest.BodyPublishers.ofByteArray(bodyBytes))
              .build();
      return http.send(request, HttpResponse.BodyHandlers.ofString(StandardCharsets.UTF_8));
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      return null;
    } catch (IOException | IllegalArgumentException e) {
      System.err.println("  [apns] send failed: " + e.getMessage());
      return null;
    }
  }

  private static Outcome classify(HttpResponse<String> response) {
    var status = response.statusCode();
    if (status == 200) {
      return Outcome.DELIVERED;
    }
    var reason = reasonOf(response.body());
    if (status == 410 || (status == 400 && reason != null && GONE_REASONS.contains(reason))) {
      return Outcome.INVALID_TOKEN;
    }
    System.err.println("  [apns] HTTP " + status + (reason != null ? " (" + reason + ")" : ""));
    return Outcome.FAILED;
  }

  private static String reasonOf(String body) {
    if (Strings.isBlank(body)) {
      return null;
    }
    try {
      var parsed = YamlUtil.parseMap(body);
      return parsed.get("reason") instanceof String r ? r : null;
    } catch (RuntimeException ignored) {
      return null;
    }
  }

  private static String stripTrailingSlash(String origin) {
    var trimmed = origin.strip();
    while (trimmed.endsWith("/")) {
      trimmed = trimmed.substring(0, trimmed.length() - 1);
    }
    return trimmed;
  }

  @Override
  public void close() {
    http.shutdown();
    try {
      if (!http.awaitTermination(Duration.ofSeconds(2))) {
        http.shutdownNow();
      }
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      http.shutdownNow();
    }
  }
}
