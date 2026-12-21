/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.pty.PtyMessage;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Encodes and decodes {@link PtyMessage.SessionInfo} for the {@code pty.sessions} runner RPC. */
final class PtySessionCodec {

  private PtySessionCodec() {}

  static Map<String, Object> encode(PtyMessage.SessionInfo info) {
    var map = new LinkedHashMap<String, Object>();
    map.put("name", info.name());
    map.put("instance_id", info.instanceId());
    map.put("live", info.live());
    map.put("attached", info.attached());
    map.put("writer_fde", info.writerFde());
    map.put("room", info.room());
    map.put("command", info.command());
    map.put("project", info.project());
    map.put("workspace", info.workspace());
    map.put("opener", info.opener());
    map.put("created_at_ms", info.createdAtMillis());
    map.put("ended_reason", info.endedReason());
    var agent = info.agent();
    map.put(
        "agent",
        Map.of(
            "harness", agent.harness(),
            "mode", agent.mode(),
            "inside", agent.inside(),
            "sign_in", agent.signIn()));
    var program = info.program();
    map.put("program", Map.of("argv0", program.argv0(), "argv1", program.argv1()));
    var attn = info.attention();
    map.put(
        "attention",
        Map.of(
            "kind", attn.kind(),
            "why", attn.why(),
            "title", attn.title(),
            "body", attn.body(),
            "at_ms", attn.atMillis()));
    return map;
  }

  @SuppressWarnings("unchecked")
  static List<PtyMessage.SessionInfo> decodeList(Map<String, Object> res) {
    if (!(res.get("sessions") instanceof List<?> rawList)) {
      return List.of();
    }
    var out = new ArrayList<PtyMessage.SessionInfo>(rawList.size());
    for (var elem : rawList) {
      if (elem instanceof Map<?, ?> rawMap) {
        out.add(decodeOne((Map<String, Object>) rawMap));
      }
    }
    return out;
  }

  private static PtyMessage.SessionInfo decodeOne(Map<String, Object> m) {
    var cmd = new ArrayList<String>();
    if (m.get("command") instanceof List<?> rawCmd) {
      for (var c : rawCmd) {
        if (c instanceof String s) {
          cmd.add(s);
        }
      }
    }
    var agent = PtyMessage.Agent.NONE;
    if (m.get("agent") instanceof Map<?, ?> am) {
      agent =
          new PtyMessage.Agent(
              str(am, "harness"),
              str(am, "mode"),
              Boolean.TRUE.equals(am.get("inside")),
              Boolean.TRUE.equals(am.get("sign_in")));
    }
    var program = PtyMessage.Program.NONE;
    if (m.get("program") instanceof Map<?, ?> pm) {
      program = new PtyMessage.Program(str(pm, "argv0"), str(pm, "argv1"));
    }
    var attention = PtyMessage.Attention.NONE;
    if (m.get("attention") instanceof Map<?, ?> atm) {
      attention =
          new PtyMessage.Attention(
              str(atm, "kind"),
              str(atm, "why"),
              str(atm, "title"),
              str(atm, "body"),
              longVal(atm.get("at_ms")));
    }
    return new PtyMessage.SessionInfo(
        str(m, "name"),
        str(m, "instance_id"),
        Boolean.TRUE.equals(m.get("live")),
        intVal(m.get("attached")),
        str(m, "writer_fde"),
        str(m, "room"),
        cmd,
        str(m, "project"),
        str(m, "workspace"),
        str(m, "opener"),
        longVal(m.get("created_at_ms")),
        str(m, "ended_reason"),
        agent,
        program,
        attention);
  }

  private static String str(Map<?, ?> map, String key) {
    return map.get(key) instanceof String s ? s : "";
  }

  private static int intVal(Object raw) {
    return raw instanceof Number n ? n.intValue() : 0;
  }

  private static long longVal(Object raw) {
    return raw instanceof Number n ? n.longValue() : 0L;
  }
}
