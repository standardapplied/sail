/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.helios;

import ai.singlr.sail.common.Strings;
import com.standardapplied.helios.core.common.SecretRegistry;
import com.standardapplied.helios.core.model.Model;
import com.standardapplied.helios.core.model.ModelConfig;
import com.standardapplied.helios.core.model.ModelProvider;
import java.time.Duration;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.function.Function;

/**
 * Resolves Helios {@link Model} instances across Anthropic, Gemini, and OpenAI providers using
 * host-only API keys (never forwarded into containers), registers resolved keys into {@link
 * SecretRegistry} for redaction, and classifies frontier models for FreeHand-lite harness tuning.
 */
public final class HeliosModelResolver {

  /** Default connect timeout for provider HTTP calls. */
  public static final Duration DEFAULT_CONNECT_TIMEOUT = Duration.ofSeconds(15);

  /** Default response timeout for provider HTTP calls. */
  public static final Duration DEFAULT_RESPONSE_TIMEOUT = Duration.ofMinutes(5);

  private static final Map<String, List<String>> PROVIDER_ENV_KEYS =
      Map.of(
          "anthropic", List.of("SAIL_ANTHROPIC_API_KEY", "ANTHROPIC_API_KEY"),
          "gemini", List.of("SAIL_GEMINI_API_KEY", "GEMINI_API_KEY", "GOOGLE_API_KEY"),
          "openai", List.of("SAIL_OPENAI_API_KEY", "OPENAI_API_KEY"));

  private static final Map<String, String> PROVIDER_BASE_URL_KEYS =
      Map.of(
          "anthropic", "SAIL_ANTHROPIC_BASE_URL",
          "gemini", "SAIL_GEMINI_BASE_URL",
          "openai", "SAIL_OPENAI_BASE_URL");

  /** Parsed provider/model specification (e.g. {@code anthropic:claude-opus-5-5}). */
  public record ModelSpec(String provider, String modelId) {
    public String canonical() {
      return provider + ":" + modelId;
    }
  }

  /** Resolved model paired with its host-only {@link SecretRegistry}. */
  public record ResolvedModel(
      ModelSpec spec, Model model, SecretRegistry secretRegistry, boolean frontier) {}

  private final Function<String, String> envLookup;

  public HeliosModelResolver() {
    this(System::getenv);
  }

  public HeliosModelResolver(Function<String, String> envLookup) {
    this.envLookup = Objects.requireNonNull(envLookup, "envLookup");
  }

  /** Returns the names of all {@link ModelProvider} implementations discovered on the classpath. */
  public static List<String> availableProviders() {
    return ModelProvider.providers().stream().map(ModelProvider::name).sorted().toList();
  }

  /**
   * Parses a model spec of the form {@code provider:modelId} or infers the provider from known
   * model prefixes ({@code claude-*}, {@code gemini-*}, {@code gpt-*}, {@code o1*}, {@code o3*},
   * {@code o4*}).
   */
  public static ModelSpec parse(String rawSpec) {
    var trimmed = Strings.requireNonBlank(rawSpec, "model").trim();
    var colon = trimmed.indexOf(':');
    if (colon > 0 && colon < trimmed.length() - 1) {
      var provider = trimmed.substring(0, colon).trim().toLowerCase(Locale.ROOT);
      var modelId = trimmed.substring(colon + 1).trim();
      if (modelId.isEmpty()) {
        throw new IllegalArgumentException("Model id must not be blank in: " + rawSpec);
      }
      return new ModelSpec(provider, modelId);
    }
    var lower = trimmed.toLowerCase(Locale.ROOT);
    if (lower.startsWith("claude")) {
      return new ModelSpec("anthropic", trimmed);
    }
    if (lower.startsWith("gemini")) {
      return new ModelSpec("gemini", trimmed);
    }
    if (lower.startsWith("gpt")
        || lower.startsWith("o1")
        || lower.startsWith("o3")
        || lower.startsWith("o4")) {
      return new ModelSpec("openai", trimmed);
    }
    throw new IllegalArgumentException(
        "Model spec must use '<provider>:<model-id>' or a known claude/gemini/gpt prefix: "
            + rawSpec);
  }

  /**
   * Classifies whether {@code modelId} is a frontier reasoning model that benefits from Sail's
   * FreeHand-lite preset ({@code Execute} + {@code TurnMeter} + {@code ToolOutputSpillover}).
   */
  public static boolean isFrontierModel(String modelId) {
    if (Strings.isBlank(modelId)) {
      return false;
    }
    var lower = modelId.trim().toLowerCase(Locale.ROOT);
    return lower.contains("opus")
        || lower.contains("fable")
        || lower.contains("mythos")
        || lower.startsWith("gpt-6")
        || (lower.startsWith("gpt-5") && !lower.contains("mini"))
        || lower.startsWith("gemini-4-neon")
        || lower.startsWith("gemini-4-carbon")
        || lower.startsWith("gemini-4-argon");
  }

  /**
   * Resolves a live {@link Model} for {@code rawSpec} using host environment API keys and registers
   * the key in a fresh {@link SecretRegistry} so it is redacted from tool output and logs.
   */
  public ResolvedModel resolve(String rawSpec) {
    return resolve(rawSpec, null);
  }

  /**
   * Resolves a live {@link Model} for {@code rawSpec} with an optional explicit {@code
   * baseUrlOverride} (useful for proxies or loopback tests).
   */
  public ResolvedModel resolve(String rawSpec, String baseUrlOverride) {
    var spec = parse(rawSpec);
    var provider =
        ModelProvider.provider(spec.provider())
            .orElseThrow(
                () ->
                    new IllegalArgumentException(
                        "Unsupported Helios provider '"
                            + spec.provider()
                            + "'. Available: "
                            + availableProviders()));
    var apiKey = resolveApiKey(spec.provider());
    var baseUrl = resolveBaseUrl(spec.provider(), baseUrlOverride);
    var configBuilder =
        ModelConfig.newBuilder()
            .withApiKey(apiKey)
            .withConnectTimeout(DEFAULT_CONNECT_TIMEOUT)
            .withResponseTimeout(DEFAULT_RESPONSE_TIMEOUT);
    if (!Strings.isBlank(baseUrl)) {
      configBuilder.withBaseUrl(baseUrl.trim());
    }
    var registry = buildSecretRegistry(spec.provider(), apiKey);
    var model = provider.create(spec.modelId(), configBuilder.build());
    return new ResolvedModel(spec, model, registry, isFrontierModel(spec.modelId()));
  }

  private SecretRegistry buildSecretRegistry(String activeProvider, String activeApiKey) {
    var registry = new SecretRegistry();
    registerSafely(registry, activeProvider + "_api_key", activeApiKey);
    for (var entry : PROVIDER_ENV_KEYS.entrySet()) {
      for (var envVar : entry.getValue()) {
        var value = envLookup.apply(envVar);
        if (!Strings.isBlank(value)) {
          registerSafely(registry, envVar.toLowerCase(Locale.ROOT), value.trim());
        }
      }
    }
    return registry;
  }

  private static void registerSafely(SecretRegistry registry, String name, String secret) {
    if (secret == null || secret.length() < SecretRegistry.MIN_SECRET_LENGTH) {
      return;
    }
    try {
      registry.register(name, secret);
    } catch (IllegalArgumentException ignored) {
      var unused = ignored;
    }
  }

  private String resolveApiKey(String provider) {
    var envVars = PROVIDER_ENV_KEYS.get(provider);
    if (envVars != null) {
      for (var key : envVars) {
        var value = envLookup.apply(key);
        if (!Strings.isBlank(value)) {
          return value.trim();
        }
      }
    }
    throw new IllegalStateException(
        "Missing host API key for Helios provider '"
            + provider
            + "'. Set one of "
            + (envVars == null ? List.of() : envVars)
            + " on the Sail server host.");
  }

  private String resolveBaseUrl(String provider, String override) {
    if (!Strings.isBlank(override)) {
      return override;
    }
    var envKey = PROVIDER_BASE_URL_KEYS.get(provider);
    return envKey == null ? null : envLookup.apply(envKey);
  }
}
