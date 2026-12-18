/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.helios;

import com.standardapplied.helios.core.common.CostCalculator;
import com.standardapplied.helios.core.common.CostEstimate;
import com.standardapplied.helios.core.model.Response;
import java.util.Locale;
import java.util.Map;

/**
 * Conservative default {@link CostCalculator} covering Helios 3.2.3 Anthropic, Gemini, and OpenAI
 * models so budget caps ({@code SessionLimits.maxBudgetMicroUsd}) always enforce non-zero spend and
 * {@code thread_turns.cost_usd} / {@code traces.db} record accurate micro-USD estimates.
 */
public final class HeliosPricing implements CostCalculator {

  /** Shared conservative default cost calculator for Helios Native sessions. */
  public static final HeliosPricing DEFAULT = new HeliosPricing();

  private static final Pricing FALLBACK_PRICING = Pricing.ofUsdPerMillion(5.0, 25.0);

  private static final Map<String, Pricing> EXACT_OR_PREFIX_PRICING =
      Map.ofEntries(
          Map.entry("claude-fable", Pricing.ofUsdPerMillion(15.0, 75.0)),
          Map.entry("claude-mythos", Pricing.ofUsdPerMillion(15.0, 75.0)),
          Map.entry("claude-opus", Pricing.ofUsdPerMillion(15.0, 75.0)),
          Map.entry("claude-sonnet", Pricing.ofUsdPerMillion(3.0, 15.0)),
          Map.entry("claude-haiku", Pricing.ofUsdPerMillion(0.8, 4.0)),
          Map.entry("gpt-6-astra", Pricing.ofUsdPerMillion(10.0, 40.0)),
          Map.entry("gpt-6", Pricing.ofUsdPerMillion(5.0, 20.0)),
          Map.entry("gpt-5.4-mini", Pricing.ofUsdPerMillion(0.4, 1.6)),
          Map.entry("gpt-5", Pricing.ofUsdPerMillion(2.5, 10.0)),
          Map.entry("gemini-4-neon", Pricing.ofUsdPerMillion(3.5, 14.0)),
          Map.entry("gemini-4-carbon", Pricing.ofUsdPerMillion(2.5, 10.0)),
          Map.entry("gemini-4-argon", Pricing.ofUsdPerMillion(2.5, 10.0)),
          Map.entry("gemini-4-hydrogen", Pricing.ofUsdPerMillion(0.3, 1.2)),
          Map.entry("gemini-3.8-flash", Pricing.ofUsdPerMillion(0.25, 1.0)));

  private HeliosPricing() {}

  @Override
  public CostEstimate cost(String modelId, Response.Usage usage) {
    if (usage == null || !usage.reportsTokens()) {
      return CostEstimate.zero();
    }
    return pricingFor(modelId).cost(usage);
  }

  /** Returns the matched {@link Pricing} rate for {@code modelId}, falling back conservatively. */
  public static Pricing pricingFor(String modelId) {
    if (modelId == null || modelId.isBlank()) {
      return FALLBACK_PRICING;
    }
    var normalized = modelId.trim().toLowerCase(Locale.ROOT);
    var colon = normalized.indexOf(':');
    if (colon >= 0 && colon + 1 < normalized.length()) {
      normalized = normalized.substring(colon + 1);
    }
    Pricing matched = null;
    var bestLen = -1;
    for (var entry : EXACT_OR_PREFIX_PRICING.entrySet()) {
      var prefix = entry.getKey();
      if (normalized.startsWith(prefix) && prefix.length() > bestLen) {
        matched = entry.getValue();
        bestLen = prefix.length();
      }
    }
    return matched == null ? FALLBACK_PRICING : matched;
  }
}
