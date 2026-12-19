/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.config.YamlUtil;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * The sidecar a session keeps beside its ring: everything a successor host needs that the master
 * descriptor cannot carry — its {@link PtySession.Origin}, working directory, geometry, who held
 * the keyboard, the child's pid, when it was born and under which host. Rewritten whole on every
 * change of a field it holds (small and rare, never on the byte path), by temp-and-rename so a
 * crash mid-write leaves the previous file rather than half of one; owner-only like the ring.
 */
public record SessionMeta(
    PtySession.Origin origin,
    String cwd,
    int cols,
    int rows,
    String writerFde,
    long writerId,
    long childPid,
    long createdAt,
    String hostVersion,
    boolean everAttached,
    String lastCwd,
    PtyMessage.Program lastProgram,
    PtyMessage.Attention lastAttention) {

  private static final int VERSION = 1;

  public SessionMeta {
    lastCwd = Objects.toString(lastCwd, "");
    lastProgram = Objects.requireNonNullElse(lastProgram, PtyMessage.Program.NONE);
    lastAttention = Objects.requireNonNullElse(lastAttention, PtyMessage.Attention.NONE);
  }

  public SessionMeta(
      PtySession.Origin origin,
      String cwd,
      int cols,
      int rows,
      String writerFde,
      long writerId,
      long childPid,
      long createdAt,
      String hostVersion,
      boolean everAttached,
      String lastCwd,
      PtyMessage.Program lastProgram) {
    this(
        origin,
        cwd,
        cols,
        rows,
        writerFde,
        writerId,
        childPid,
        createdAt,
        hostVersion,
        everAttached,
        lastCwd,
        lastProgram,
        PtyMessage.Attention.NONE);
  }

  public SessionMeta(
      PtySession.Origin origin,
      String cwd,
      int cols,
      int rows,
      String writerFde,
      long writerId,
      long childPid,
      long createdAt,
      String hostVersion,
      boolean everAttached,
      String lastCwd) {
    this(
        origin,
        cwd,
        cols,
        rows,
        writerFde,
        writerId,
        childPid,
        createdAt,
        hostVersion,
        everAttached,
        lastCwd,
        PtyMessage.Program.NONE,
        PtyMessage.Attention.NONE);
  }

  public SessionMeta(
      PtySession.Origin origin,
      String cwd,
      int cols,
      int rows,
      String writerFde,
      long writerId,
      long childPid,
      long createdAt,
      String hostVersion,
      boolean everAttached) {
    this(
        origin,
        cwd,
        cols,
        rows,
        writerFde,
        writerId,
        childPid,
        createdAt,
        hostVersion,
        everAttached,
        "",
        PtyMessage.Program.NONE,
        PtyMessage.Attention.NONE);
  }

  public void write(Path path) throws IOException {
    var map = new LinkedHashMap<String, Object>();
    map.put("version", VERSION);
    map.put("name", origin.name());
    map.put("instance_id", origin.instanceId());
    map.put("owner_fde", origin.ownerFde());
    map.put("project", Objects.toString(origin.project(), ""));
    map.put("room", Objects.toString(origin.room(), ""));
    map.put("workspace", origin.workspace());
    map.put("command", origin.command());
    map.put("agent_harness", origin.agent().harness());
    map.put("agent_mode", origin.agent().mode());
    map.put("agent_inside", origin.agent().inside());
    map.put("agent_sign_in", origin.agent().signIn());
    map.put("cwd", cwd);
    map.put("cols", cols);
    map.put("rows", rows);
    map.put("writer_fde", writerFde);
    map.put("writer_id", writerId);
    map.put("child_pid", childPid);
    map.put("created_at", createdAt);
    map.put("host_version", hostVersion);
    map.put("ever_attached", everAttached);
    if (!lastCwd.isEmpty()) {
      map.put("last_cwd", lastCwd);
    }
    if (!lastProgram.isEmpty()) {
      map.put("last_program_argv0", lastProgram.argv0());
      if (!lastProgram.argv1().isEmpty()) {
        map.put("last_program_argv1", lastProgram.argv1());
      }
    }
    if (!lastAttention.isEmpty()) {
      map.put("last_attention_kind", lastAttention.kind());
      if (!lastAttention.why().isEmpty()) {
        map.put("last_attention_why", lastAttention.why());
      }
      if (!lastAttention.title().isEmpty()) {
        map.put("last_attention_title", lastAttention.title());
      }
      if (!lastAttention.body().isEmpty()) {
        map.put("last_attention_body", lastAttention.body());
      }
      map.put("last_attention_at", lastAttention.atMillis());
    }
    var temp = path.resolveSibling(path.getFileName() + ".tmp");
    Files.deleteIfExists(temp);
    try {
      Files.createFile(
          temp, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")));
    } catch (UnsupportedOperationException notPosix) {
      Files.createFile(temp);
    }
    Files.writeString(temp, YamlUtil.dumpJson(map));
    Files.move(temp, path, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
  }

  /** Reads a sidecar; anything short of a whole, well-formed one is refused with the reason. */
  public static SessionMeta read(Path path) throws IOException {
    var text = Files.readString(path);
    try {
      var map = YamlUtil.parseMapStrict(text);
      var version = number(map, "version");
      if (version != VERSION) {
        throw new IOException("sidecar version " + version + "; this build reads " + VERSION);
      }
      var origin =
          new PtySession.Origin(
              string(map, "name"),
              string(map, "instance_id"),
              string(map, "owner_fde"),
              string(map, "project"),
              string(map, "room"),
              strings(map.get("command")),
              string(map, "workspace"),
              agent(map));
      return new SessionMeta(
          origin,
          string(map, "cwd"),
          (int) number(map, "cols"),
          (int) number(map, "rows"),
          string(map, "writer_fde"),
          number(map, "writer_id"),
          number(map, "child_pid"),
          number(map, "created_at"),
          string(map, "host_version"),
          Boolean.TRUE.equals(map.get("ever_attached")),
          map.get("last_cwd") instanceof String value ? value : "",
          program(map),
          attention(map));
    } catch (IOException e) {
      throw new IOException("Session sidecar " + path + " is unreadable: " + e.getMessage(), e);
    } catch (RuntimeException e) {
      throw new IOException("Session sidecar " + path + " is unreadable: " + e, e);
    }
  }

  /**
   * The harness the session runs: none in a sidecar a host before agents wrote, so the sessions it
   * hands over at an upgrade are kept.
   */
  private static PtyMessage.Agent agent(Map<String, Object> map) {
    return new PtyMessage.Agent(
        map.get("agent_harness") instanceof String harness ? harness : "",
        map.get("agent_mode") instanceof String mode ? mode : "",
        Boolean.TRUE.equals(map.get("agent_inside")),
        Boolean.TRUE.equals(map.get("agent_sign_in")));
  }

  private static PtyMessage.Program program(Map<String, Object> map) {
    var argv0 = map.get("last_program_argv0") instanceof String value ? value : "";
    var argv1 = map.get("last_program_argv1") instanceof String value ? value : "";
    return argv0.isEmpty() && argv1.isEmpty()
        ? PtyMessage.Program.NONE
        : new PtyMessage.Program(argv0, argv1);
  }

  private static PtyMessage.Attention attention(Map<String, Object> map) {
    var kind = map.get("last_attention_kind") instanceof String value ? value : "";
    if (kind.isEmpty()) {
      return PtyMessage.Attention.NONE;
    }
    var why = map.get("last_attention_why") instanceof String value ? value : "";
    var title = map.get("last_attention_title") instanceof String value ? value : "";
    var body = map.get("last_attention_body") instanceof String value ? value : "";
    var at = map.get("last_attention_at") instanceof Number value ? value.longValue() : 0L;
    return new PtyMessage.Attention(kind, why, title, body, at);
  }

  private static String string(Map<String, Object> map, String key) throws IOException {
    if (!(map.get(key) instanceof String value)) {
      throw new IOException("missing field '" + key + "'");
    }
    return value;
  }

  private static long number(Map<String, Object> map, String key) throws IOException {
    if (!(map.get(key) instanceof Number value)) {
      throw new IOException("missing field '" + key + "'");
    }
    return value.longValue();
  }

  private static List<String> strings(Object value) throws IOException {
    if (!(value instanceof List<?> list) || !list.stream().allMatch(String.class::isInstance)) {
      throw new IOException("missing field 'command'");
    }
    return list.stream().map(String.class::cast).toList();
  }
}
