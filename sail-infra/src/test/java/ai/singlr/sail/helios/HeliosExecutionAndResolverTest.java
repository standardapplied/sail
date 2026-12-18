/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.helios;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.commands.HeliosSelfTestCommand;
import ai.singlr.sail.engine.ContainerExec;
import com.standardapplied.helios.core.model.CancellationToken;
import com.standardapplied.helios.core.model.Response;
import com.standardapplied.helios.core.tool.SessionContext;
import com.standardapplied.helios.session.execution.ExecutionRequest;
import com.standardapplied.helios.session.execution.Runtime;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import picocli.CommandLine;

final class HeliosExecutionAndResolverTest {

  @Test
  void modelResolverPricingAndCloakFollowHelios323AndFourWayMatrix() {
    var providers = HeliosModelResolver.availableProviders();
    assertTrue(providers.containsAll(List.of("anthropic", "gemini", "openai")), "" + providers);

    assertEquals(
        new HeliosModelResolver.ModelSpec("anthropic", "claude-opus-5-5"),
        HeliosModelResolver.parse("claude-opus-5-5"));
    assertEquals(
        new HeliosModelResolver.ModelSpec("gemini", "gemini-4-neon"),
        HeliosModelResolver.parse("gemini:gemini-4-neon"));
    assertEquals(
        new HeliosModelResolver.ModelSpec("openai", "gpt-6.1-sol"),
        HeliosModelResolver.parse("gpt-6.1-sol"));
    assertThrows(IllegalArgumentException.class, () -> HeliosModelResolver.parse("unknown-model"));

    assertTrue(HeliosModelResolver.isFrontierModel("claude-opus-5-5"));
    assertTrue(HeliosModelResolver.isFrontierModel("claude-mythos-5-2"));
    assertTrue(HeliosModelResolver.isFrontierModel("gpt-6-astra"));
    assertTrue(HeliosModelResolver.isFrontierModel("gemini-4-neon"));
    assertFalse(HeliosModelResolver.isFrontierModel("claude-haiku-5-5"));
    assertFalse(HeliosModelResolver.isFrontierModel("gemini-3.8-flash"));
    assertFalse(HeliosModelResolver.isFrontierModel("gpt-5.4-mini"));

    assertTrue(
        HeliosPricing.DEFAULT
                .cost("anthropic:claude-opus-5-5", Response.Usage.of(1000, 500))
                .microUsd()
            > 0L);
    assertTrue(
        HeliosPricing.DEFAULT.cost("gemini-4-neon", Response.Usage.of(1000, 500)).microUsd() > 0L);
    assertTrue(
        HeliosPricing.DEFAULT.cost("unknown-custom", Response.Usage.of(1000, 500)).microUsd() > 0L);
    assertEquals(0L, HeliosPricing.DEFAULT.cost("claude-opus-5-5", null).microUsd());

    var resolver =
        new HeliosModelResolver(
            Map.of(
                    "SAIL_ANTHROPIC_API_KEY",
                    "sk-ant-test-key-0123456789abcdef",
                    "OPENAI_API_KEY",
                    "sk-openai-other-key-0123456789abcd",
                    "SAIL_ANTHROPIC_BASE_URL",
                    "http://127.0.0.1:18080")
                ::get);
    var resolved = resolver.resolve("anthropic:claude-opus-5-5");
    assertTrue(resolved.frontier());
    assertTrue(resolved.secretRegistry().leaks("sk-ant-test-key-0123456789abcdef"));
    assertTrue(resolved.secretRegistry().leaks("sk-openai-other-key-0123456789abcd"));
    resolved.model().close();

    var emptyResolver = new HeliosModelResolver(key -> null);
    assertThrows(IllegalStateException.class, () -> emptyResolver.resolve("openai:gpt-6.1-sol"));

    assertFalse(HeliosCloak.isEnabled(false, null));
    assertTrue(HeliosCloak.isEnabled(false, true));
    assertTrue(HeliosCloak.isEnabled(true, null));
    assertFalse(HeliosCloak.isEnabled(true, false));
  }

  @Test
  void incusExecutionProviderRunsScriptsScrubsKeysInjectsSocketAndKillsProcessTrees() {
    assertThrows(
        IllegalArgumentException.class,
        () -> new IncusExecutionProvider("acme--tmpl", "/var/lib/sail/co/s-1.sock"));

    var sanitized =
        IncusExecutionProvider.sanitizeEnv(
            Map.of(
                "SAFE_FLAG", "1",
                "ANTHROPIC_API_KEY", "sk-secret",
                "OPENAI_API_KEY", "sk-secret-2",
                "GEMINI_API_KEY", "ai-secret"),
            "/var/lib/sail/co/s-1.sock");
    assertEquals("1", sanitized.get("SAFE_FLAG"));
    assertEquals("/var/lib/sail/co/s-1.sock", sanitized.get("SAIL_COMPANY_SOCKET"));
    assertNull(sanitized.get("ANTHROPIC_API_KEY"));
    assertNull(sanitized.get("OPENAI_API_KEY"));
    assertNull(sanitized.get("GEMINI_API_KEY"));

    var capturedCwd = new AtomicReference<String>();
    var capturedEnv = new AtomicReference<Map<String, String>>();
    var localProvider =
        new IncusExecutionProvider(
            "acme-main",
            "/var/lib/sail/co/s-1.sock",
            (cwd, env, inner) -> {
              capturedCwd.set(cwd);
              capturedEnv.set(env);
              return inner;
            });
    var ctx = SessionContext.forTesting("sess-1");

    var bashRes =
        localProvider.execute(
            ctx,
            ExecutionRequest.newBuilder()
                .withRuntime(Runtime.BASH)
                .withScript("cat")
                .withStdin("piped-stdin")
                .build(),
            new CancellationToken());
    assertEquals(0, bashRes.exitCode());
    assertEquals("piped-stdin", bashRes.stdout());
    assertEquals(ContainerExec.DEV_WORKSPACE, capturedCwd.get());
    assertEquals("/var/lib/sail/co/s-1.sock", capturedEnv.get().get("SAIL_COMPANY_SOCKET"));

    var unsupported =
        localProvider.execute(
            ctx,
            ExecutionRequest.newBuilder().withRuntime(Runtime.SQL).withScript("SELECT 1").build(),
            new CancellationToken());
    assertTrue(unsupported.exitCode() != 0);

    var cancelledToken = new CancellationToken();
    cancelledToken.cancel("user stopped");
    var cancelled =
        localProvider.execute(
            ctx,
            ExecutionRequest.newBuilder().withRuntime(Runtime.BASH).withScript("echo hi").build(),
            cancelledToken);
    assertTrue(cancelled.exitCode() != 0);

    var timedOut =
        localProvider.execute(
            ctx,
            ExecutionRequest.newBuilder()
                .withRuntime(Runtime.BASH)
                .withScript("sleep 10 & wait")
                .withTimeout(Duration.ofMillis(120))
                .build(),
            new CancellationToken());
    assertTrue(timedOut.timedOut());
  }

  @Test
  void heliosSelfTestAndHiddenCliCommandSucceed() throws Exception {
    var out = new ByteArrayOutputStream();
    HeliosSelfTest.run(new PrintStream(out, true, StandardCharsets.UTF_8));
    var text = out.toString(StandardCharsets.UTF_8);
    assertTrue(text.contains("helios-providers: ok"), text);
    assertTrue(text.contains("helios-cloak-store: ok"), text);
    assertTrue(text.contains("helios-selftest: ok"), text);

    var exit = new CommandLine(new HeliosSelfTestCommand()).execute();
    assertEquals(0, exit);
  }
}
