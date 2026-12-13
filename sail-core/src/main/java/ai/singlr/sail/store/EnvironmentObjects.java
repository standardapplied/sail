/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.webauthn.Hashes;
import java.nio.charset.StandardCharsets;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.function.Function;
import java.util.regex.Pattern;

/**
 * A channel's Environment as the wire says it ({@code WIRE.md} 4j): the same bytes for every
 * member, its people by id ({@code sail} for one the roster no longer holds), its tag and the
 * fingerprint of what a channel was last told.
 */
public final class EnvironmentObjects {

  /** The author id of what no person on the roster did. */
  static final String SAIL = "sail";

  /** The harnesses that chat, in Sail's order: what a channel set up installs, and offers. */
  static final List<String> CHATTING =
      Harnesses.all().stream()
          .filter(harness -> harness.chat().isPresent())
          .map(Harness::yamlName)
          .toList();

  /** The user part of an address: a scheme, then anything up to an {@code @} before its host. */
  private static final Pattern USER_INFO =
      Pattern.compile("([a-zA-Z][a-zA-Z0-9+.-]*://)[^/@\\s]+@");

  private EnvironmentObjects() {}

  /**
   * Channel {@code channelId}'s Environment: project {@code project}'s catalogued {@code row} and
   * its {@code definition} (null while it has none it can read, so not set up), what the box knows
   * beside it ({@code facts}), its people's ids as {@code ids} finds them by handle.
   */
  static Map<String, Object> environment(
      String channelId,
      String project,
      ProjectStore.ProjectRow row,
      ProjectDefinition definition,
      EnvironmentStore.Facts facts,
      Function<Set<String>, Map<String, String>> ids) {
    var map = new LinkedHashMap<String, Object>();
    map.put("channel_id", channelId);
    map.put("set_up", definition != null);
    map.put("repositories", repositories(definition));
    if (definition == null) {
      map.put("agents_found", List.of());
      map.put("tag", tagOf(null));
      return map;
    }
    var template = facts.template(project, definition);
    var people = ids.apply(handles(row, template.orElse(null)));
    if (definition.resources() != null) {
      map.put("computer", computer(definition.resources(), facts.sizing(project)));
    }
    template.ifPresent(known -> map.put("template", template(known, people)));
    map.put("agents_found", offeredBy(definition));
    if (row.updatedAt() != null) {
      var changed = new LinkedHashMap<String, Object>();
      changed.put("by", idOf(row.updatedBy(), people));
      changed.put("at", DateTimeUtils.format(row.updatedAt()));
      map.put("changed", changed);
    }
    map.put("tag", tagOf(definition));
    return map;
  }

  /**
   * The tag of an environment's definition, {@code null} while it has none: what a writer names to
   * change only what it read. It covers what a change writes, the repositories and the size, so a
   * template's build or a change of another section does not make a reader's tag stale.
   */
  public static String tagOf(ProjectDefinition definition) {
    if (definition == null) {
      return Revisions.shortHash("unset");
    }
    var written = new LinkedHashMap<String, Object>();
    written.put("repositories", repositories(definition));
    written.put("computer", definition.resources() == null ? null : definition.resources().toMap());
    return Revisions.shortHash(YamlUtil.dumpJson(written));
  }

  /**
   * The chat-capable harnesses {@code definition} installs, in the order it names them: what the
   * channel whose Environment it is offers. A definition with no agent offers none.
   */
  static List<String> offeredBy(ProjectDefinition definition) {
    if (definition == null || definition.agent() == null) {
      return List.of();
    }
    return definition.agent().installs().stream().filter(CHATTING::contains).toList();
  }

  /** What a channel was told, as its stored fingerprint: a SHA-256 of the object's JSON. */
  static String fingerprint(Map<String, Object> environment) {
    return HexFormat.of()
        .formatHex(Hashes.sha256(YamlUtil.dumpJson(environment).getBytes(StandardCharsets.UTF_8)));
  }

  private static List<Map<String, Object>> repositories(ProjectDefinition definition) {
    if (definition == null || definition.repos() == null) {
      return List.of();
    }
    return definition.repos().stream()
        .map(
            repo -> {
              var map = new LinkedHashMap<String, Object>();
              map.put("url", withoutUserInfo(repo.url()));
              map.put("path", repo.path());
              return (Map<String, Object>) map;
            })
        .toList();
  }

  /**
   * The size and where a change of it stands, the same for every member: pending while it is
   * applied, then how many workspaces kept their old size ({@code kept_old_size}), never whose.
   */
  private static Map<String, Object> computer(
      ProjectDefinition.Resources resources, Optional<EnvironmentStore.Sizing> sizing) {
    var map = new LinkedHashMap<String, Object>(resources.toMap());
    sizing.ifPresent(
        known -> {
          if (known.pending()) {
            map.put("pending", true);
          }
          if (!known.failed().isEmpty()) {
            map.put("kept_old_size", known.failed().size());
          }
        });
    return map;
  }

  /**
   * {@code environment} with what {@code reader} is told of it alone ({@code may}: whether they may
   * change it or set it up, as {@code Access} decides it for them) and, by name, the workspaces of
   * theirs that kept their old size ({@code mine}), each with why.
   */
  static Map<String, Object> personal(
      Map<String, Object> environment,
      boolean change,
      boolean setUp,
      List<EnvironmentStore.Unsized> mine) {
    var map = new LinkedHashMap<String, Object>(environment);
    var may = new LinkedHashMap<String, Object>();
    may.put("change", change);
    may.put("set_up", setUp);
    map.put("may", may);
    if (!mine.isEmpty() && map.get("computer") instanceof Map<?, ?> shared) {
      @SuppressWarnings("unchecked")
      var computer = new LinkedHashMap<String, Object>((Map<String, Object>) shared);
      computer.put(
          "failed",
          mine.stream()
              .map(
                  unsized -> {
                    var failed = new LinkedHashMap<String, Object>();
                    failed.put("workspace", unsized.workspace());
                    failed.put("reason", withoutUserInfo(unsized.reason()));
                    return (Map<String, Object>) failed;
                  })
              .toList());
      map.put("computer", computer);
    }
    return map;
  }

  /**
   * {@code text} with the user part of every address in it taken out ({@code https://user:token@}
   * becomes {@code https://}): what a member is shown of a repository's address, or of a build's
   * words that name one, never carries a credential.
   */
  static String withoutUserInfo(String text) {
    return text == null ? null : USER_INFO.matcher(text).replaceAll("$1");
  }

  @SuppressWarnings("unchecked")
  private static Object withoutUserInfo(Object value) {
    return switch (value) {
      case String text -> withoutUserInfo(text);
      case Map<?, ?> map -> {
        var scrubbed = new LinkedHashMap<String, Object>();
        ((Map<String, Object>) map)
            .forEach((key, item) -> scrubbed.put(key, withoutUserInfo(item)));
        yield scrubbed;
      }
      case List<?> list -> list.stream().map(EnvironmentObjects::withoutUserInfo).toList();
      case null, default -> value;
    };
  }

  private static Map<String, Object> template(
      EnvironmentStore.Template template, Map<String, String> ids) {
    var map = new LinkedHashMap<String, Object>();
    map.put("state", template.state().wire());
    if (template.version() != null) {
      map.put("version", template.version());
    }
    map.put("stale", template.stale());
    if (template.savedBy() != null) {
      map.put("saved_by", idOf(template.savedBy(), ids));
      map.put("saved_at", DateTimeUtils.format(template.savedAt()));
      map.put("note", template.note());
    }
    if (template.editing() != null) {
      var editing = new LinkedHashMap<String, Object>();
      editing.put("by", idOf(template.editing().by(), ids));
      editing.put("since", DateTimeUtils.format(template.editing().since()));
      map.put("editing", editing);
    }
    if (template.build() != null) {
      var build = template.build();
      var told = new LinkedHashMap<String, Object>();
      told.put("by", idOf(build.by(), ids));
      told.put("started_at", DateTimeUtils.format(build.startedAt()));
      told.put("step", build.step());
      told.put("steps", build.steps());
      told.put("step_names", build.stepNames());
      if (build.endedAt() != null) {
        told.put("ended_at", DateTimeUtils.format(build.endedAt()));
      }
      if (build.reason() != null) {
        told.put("reason", withoutUserInfo(build.reason()));
      }
      if (build.remedy() != null) {
        told.put("remedy", withoutUserInfo((Object) build.remedy()));
      }
      map.put("build", told);
    }
    return map;
  }

  private static Set<String> handles(
      ProjectStore.ProjectRow row, EnvironmentStore.Template template) {
    var handles = new LinkedHashSet<String>();
    if (row.updatedBy() != null) {
      handles.add(row.updatedBy());
    }
    if (template != null) {
      if (template.savedBy() != null) {
        handles.add(template.savedBy());
      }
      if (template.editing() != null) {
        handles.add(template.editing().by());
      }
      if (template.build() != null) {
        handles.add(template.build().by());
      }
    }
    return handles;
  }

  private static String idOf(String handle, Map<String, String> ids) {
    return handle == null ? SAIL : ids.getOrDefault(handle, SAIL);
  }
}
