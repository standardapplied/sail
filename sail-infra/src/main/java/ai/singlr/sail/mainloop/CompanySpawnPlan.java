/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.VisibleCompanyAgents;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;

/**
 * Batch {@code spawn_plan} action helper for {@link SailCompanyActions}: validates all planned
 * child threads up front, submits a single Inbox approval carrying {@code approval.spawn_plan} when
 * policy requires human sign-off (K3b), and reserves spawn slots atomically on execution.
 */
final class CompanySpawnPlan {

  /** Validated child-thread entry inside a {@code spawn_plan} request. */
  record Entry(String channelId, String title, String prompt, String agent, String runtime) {}

  private CompanySpawnPlan() {}

  static Map<String, Object> execute(
      CompanyStores stores,
      CompanyActionScope scope,
      SailCompanyActions host,
      Map<String, Object> args) {
    if (scope.spawnDepth() >= ThreadSpawner.MAX_SPAWN_DEPTH) {
      return CompanyReadActions.error(
          "Maximum spawn depth ("
              + ThreadSpawner.MAX_SPAWN_DEPTH
              + ") reached; cannot spawn deeper.");
    }
    var rawThreads = args.get("threads");
    if (!(rawThreads instanceof List<?> list) || list.isEmpty()) {
      return CompanyReadActions.error("threads must be a non-empty list of child thread specs.");
    }
    var entries = new ArrayList<Entry>(list.size());
    var canonicalList = new ArrayList<Map<String, Object>>(list.size());
    var approvalEntries = new ArrayList<Map<String, Object>>(list.size());
    var anyCrossChannel = false;
    for (var item : list) {
      if (!(item instanceof Map<?, ?> rawMap)) {
        return CompanyReadActions.error("Each entry in threads must be an object.");
      }
      var spec = toStringKeyMap(rawMap);
      var channelId = CompanyReadActions.stringArg(spec, "channel_id", scope.channelId());
      var title = MessagingLimits.requireTitle(CompanyReadActions.requireString(spec, "title"));
      var prompt = MessagingLimits.requireText(CompanyReadActions.requireString(spec, "prompt"));
      var agent = CompanyReadActions.stringArg(spec, "agent", null);
      var runtime = CompanyReadActions.stringArg(spec, "runtime", null);
      var crossChannel = !channelId.equals(scope.channelId());
      if (crossChannel && !scope.crossChannelAllowed()) {
        return CompanyReadActions.error("Channel not found or not accessible: " + channelId);
      }
      if (!CompanyReadActions.isChannelMember(stores, scope.actingPersonId(), channelId)) {
        return CompanyReadActions.error("Channel not found or not accessible: " + channelId);
      }
      if (crossChannel) {
        anyCrossChannel = true;
      }
      agent = resolveAgent(stores, scope, channelId, agent);
      entries.add(new Entry(channelId, title, prompt, agent, runtime));
      canonicalList.add(
          SailCompanyActions.spawnCanonicalArgs(channelId, title, prompt, agent, runtime));
      var channelName =
          CompanyApprovalPayloads.channelName(stores, scope.actingPersonId(), channelId);
      approvalEntries.add(
          CompanyApprovalPayloads.spawnPlanEntry(channelId, channelName, title, agent));
    }
    if (host.remainingSpawnSlots() < entries.size()) {
      return CompanyReadActions.error(
          "Per-run spawn cap (" + scope.maxChildrenPerRun() + ") reached.");
    }
    var canonicalArgs = new LinkedHashMap<String, Object>();
    canonicalArgs.put("threads", List.copyOf(canonicalList));
    if (host.needsSpawnApproval(anyCrossChannel)) {
      var approvalKey = SailCompanyActions.approvalKey("spawn_plan", canonicalArgs);
      if (!host.consumeApprovedKey(approvalKey)) {
        var count = entries.size();
        var summary = "Approve spawning " + count + " child thread" + (count == 1 ? "" : "s") + "?";
        var approval = CompanyApprovalPayloads.spawnPlan(scope, approvalEntries);
        return host.gateWithInboxApproval(
            approvalKey, "spawn_plan", summary, canonicalArgs, approval);
      }
    }
    return host.spawnBatch(entries);
  }

  /**
   * Resolves an optional requested agent (offered harness or visible enabled Company Agent) to its
   * canonical id with harness-first precedence matching {@code ChannelAgents}, zero-oracle refusal
   * for paused/invisible routines, and strict home-channel confinement when {@code
   * !scope.crossChannelAllowed()}.
   */
  static String resolveAgent(
      CompanyStores stores, CompanyActionScope scope, String channelId, String requestedAgent) {
    if (requestedAgent == null) {
      return null;
    }
    var members = stores.channels().members(scope.actingPersonId(), channelId).value();
    var offeredHarnesses =
        members.stream()
            .filter(m -> m.kind() == ChannelStore.MemberKind.AGENT)
            .map(ChannelStore.Member::id)
            .collect(Collectors.toSet());
    if (Harnesses.names().contains(requestedAgent)) {
      if (!offeredHarnesses.isEmpty() && !offeredHarnesses.contains(requestedAgent)) {
        throw new IllegalArgumentException(
            "Agent '" + requestedAgent + "' is not offered in channel " + channelId + ".");
      }
      return requestedAgent;
    }
    var found =
        VisibleCompanyAgents.findVisibleRead(
                stores.channels().db(), scope.actingPersonId(), requestedAgent)
            .orElse(null);
    if (found == null
        || !found.enabled()
        || (!scope.crossChannelAllowed() && !scope.channelId().equals(found.channelId()))) {
      throw new IllegalArgumentException("Unknown agent: " + requestedAgent);
    }
    return found.id();
  }

  private static Map<String, Object> toStringKeyMap(Map<?, ?> raw) {
    var out = new LinkedHashMap<String, Object>(raw.size());
    raw.forEach(
        (k, v) -> {
          if (k instanceof String key) {
            out.put(key, v);
          }
        });
    return out;
  }
}
