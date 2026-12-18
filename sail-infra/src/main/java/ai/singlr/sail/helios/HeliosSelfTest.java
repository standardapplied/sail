/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.helios;

import com.standardapplied.helios.core.common.CostEstimate;
import com.standardapplied.helios.core.common.SecretRegistry;
import com.standardapplied.helios.core.fault.FaultTolerance;
import com.standardapplied.helios.core.model.CloseableIterator;
import com.standardapplied.helios.core.model.FinishReason;
import com.standardapplied.helios.core.model.Message;
import com.standardapplied.helios.core.model.Model;
import com.standardapplied.helios.core.model.ModelChunk;
import com.standardapplied.helios.core.model.ModelConfig;
import com.standardapplied.helios.core.model.ModelProvider;
import com.standardapplied.helios.core.model.Response;
import com.standardapplied.helios.core.tool.Tool;
import com.standardapplied.helios.session.AgentSession;
import com.standardapplied.helios.session.ResultMessage;
import com.standardapplied.helios.session.SessionOptions;
import com.standardapplied.helios.session.TurnMeter;
import com.standardapplied.helios.session.UserMessage;
import java.io.IOException;
import java.io.PrintStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Comparator;
import java.util.List;
import java.util.Objects;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Self-contained native-image verification exercising Helios 3.2.3 classpath {@code ServiceLoader}
 * discovery (Anthropic, Gemini, OpenAI), reversible {@code Cloak} PII redaction, {@code
 * ColdTraceSessionStore} GZIP JSONL persistence & Jackson 3 / sealed {@code ResultMessage}
 * round-trip resumption, {@code SecretRegistry}, and {@code FaultTolerance}.
 */
public final class HeliosSelfTest {

  private static final List<String> REQUIRED_PROVIDERS = List.of("anthropic", "gemini", "openai");

  private HeliosSelfTest() {}

  /** Runs all Helios native checks and writes {@code helios-selftest: ok} lines on success. */
  public static void run(PrintStream out) throws Exception {
    Objects.requireNonNull(out, "out");
    verifyProviders();
    out.println("helios-providers: ok");

    verifyCloakAndResumption();
    out.println("helios-cloak-store: ok");

    verifyFaultToleranceAndSecrets();
    out.println("helios-selftest: ok");
  }

  private static void verifyProviders() {
    var discovered = HeliosModelResolver.availableProviders();
    for (var expected : REQUIRED_PROVIDERS) {
      if (!discovered.contains(expected)) {
        throw new IllegalStateException(
            "Missing Helios ModelProvider '" + expected + "' (found " + discovered + ")");
      }
    }
    var dummyConfig = ModelConfig.of("sk-selftest-placeholder-0123456789");
    instantiateAndClose("anthropic", "claude-opus-5-5", dummyConfig);
    instantiateAndClose("gemini", "gemini-4-neon", dummyConfig);
    instantiateAndClose("openai", "gpt-6.1-sol", dummyConfig);
  }

  private static void instantiateAndClose(String providerName, String modelId, ModelConfig config) {
    var provider = ModelProvider.provider(providerName).orElseThrow();
    try (var model = provider.create(modelId, config)) {
      if (!modelId.equals(model.id())) {
        throw new IllegalStateException(
            "Unexpected model id from " + providerName + ": " + model.id());
      }
    }
  }

  private static void verifyCloakAndResumption() throws Exception {
    var tempDir = Files.createTempDirectory("sail-helios-selftest");
    try {
      var store = ColdTraceSessionStore.underTracesDir(tempDir);
      var seenOutbound = new AtomicReference<String>();
      var cloak = HeliosCloak.forThread(true, null).orElseThrow();
      var sessionId = "selftest-session";

      var firstOptions =
          SessionOptions.newBuilder()
              .withModel(echoModel(seenOutbound))
              .withSessionId(sessionId)
              .withStore(store)
              .withCloak(cloak)
              .withMeter(TurnMeter.standard())
              .build();
      try (var session = AgentSession.open(firstOptions)) {
        var result = session.runBlocking(UserMessage.text("Contact alice@example.com please."));
        if (!(result instanceof ResultMessage.Success success)) {
          throw new IllegalStateException("Expected Success result, got: " + result);
        }
        if (seenOutbound.get() == null || seenOutbound.get().contains("alice@example.com")) {
          throw new IllegalStateException("Cloak failed to redact PII before outbound model call.");
        }
        if (!success.result().contains("alice@example.com")) {
          throw new IllegalStateException("Cloak failed to restore PII on model reply.");
        }
      }

      var reloaded = store.load(sessionId);
      if (reloaded.lastSeq() < 2L || reloaded.history().size() < 2) {
        throw new IllegalStateException(
            "ColdTraceSessionStore failed to reload persisted session: seq=" + reloaded.lastSeq());
      }
    } finally {
      deleteQuietly(tempDir);
    }
  }

  private static void verifyFaultToleranceAndSecrets() throws Exception {
    var secret = "sk-ant-selftest-secret-value-123456";
    var registry = new SecretRegistry();
    registry.register("api_key", secret);
    if (!registry.leaks("leaked " + secret)) {
      throw new IllegalStateException("SecretRegistry failed to detect registered secret.");
    }
    var cost = HeliosPricing.DEFAULT.cost("claude-opus-5-5", Response.Usage.of(1_000, 500));
    if (cost.microUsd() <= 0L) {
      throw new IllegalStateException("HeliosPricing returned non-positive cost: " + cost);
    }
    var ok = FaultTolerance.PASSTHROUGH.execute(() -> CostEstimate.ofMicroUsd(1_000L).microUsd());
    if (ok != 1_000L) {
      throw new IllegalStateException("FaultTolerance execution returned unexpected value: " + ok);
    }
  }

  private static Model echoModel(AtomicReference<String> seenOutbound) {
    return new Model() {
      @Override
      public CloseableIterator<ModelChunk> chatStream(List<Message> messages, List<Tool> tools) {
        var lastUser = messages.getLast().content();
        seenOutbound.set(lastUser);
        var reply = "Echo: " + lastUser;
        var chunks =
            List.<ModelChunk>of(
                new ModelChunk.TextDelta(reply),
                ModelChunk.MessageStop.of(
                    Response.newBuilder()
                        .withContent(reply)
                        .withFinishReason(FinishReason.STOP)
                        .withUsage(Response.Usage.of(10, 5))
                        .build()));
        var it = chunks.iterator();
        return new CloseableIterator<>() {
          @Override
          public boolean hasNext() {
            return it.hasNext();
          }

          @Override
          public ModelChunk next() {
            return it.next();
          }

          @Override
          public void close() {}
        };
      }

      @Override
      public String id() {
        return "selftest-echo";
      }

      @Override
      public String provider() {
        return "selftest";
      }
    };
  }

  private static void deleteQuietly(Path root) {
    try (var walk = Files.walk(root)) {
      for (var path : walk.sorted(Comparator.reverseOrder()).toList()) {
        Files.deleteIfExists(path);
      }
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }
}
