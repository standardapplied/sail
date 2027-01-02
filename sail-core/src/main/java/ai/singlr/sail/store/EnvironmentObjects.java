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
import java.util.Objects;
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
  public static final String SAIL = "sail";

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
      Optional<TemplateEdits.Edit> edit,
      Optional<DefaultCompanyTemplate.Fallback> fallback,
      Function<Set<String>, Map<String, String>> ids) {
    var map = new LinkedHashMap<String, Object>();
    if (channelId != null) {
      map.put("channel_id", channelId);
    }
    map.put("set_up", definition != null);
    map.put("repositories", repositories(definition));
    if (definition == null) {
      DefaultCompanyTemplate.applyFallback(map, fallback, facts);
      map.put("tag", tagOf(null));
      return map;
    }
    var template = facts.template(project, definition);
    var people = ids.apply(handles(row, template.orElse(null)));
    if (definition.resources() != null) {
      map.put("computer", computer(definition.resources(), facts.sizing(project)));
    }
    template.ifPresent(
        known -> map.put("template", template(known, edit, facts.failure(project), people)));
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
   * Renders a first-class named template ({@code /v1/templates*}) reusing the shared repository,
   * computer, template, and personal-overlay structure.
   */
  static Map<String, Object> namedTemplate(
      TemplateStore.Record rec,
      EnvironmentStore.Facts facts,
      Optional<TemplateEdits.Edit> edit,
      boolean mayChange,
      boolean mayTemplate,
      List<EnvironmentStore.Unsized> mine,
      Function<Set<String>, Map<String, String>> ids) {
    return namedTemplate(rec, facts, edit, mayChange, mayTemplate, mine, ids, 0);
  }

  static Map<String, Object> namedTemplate(
      TemplateStore.Record rec,
      EnvironmentStore.Facts facts,
      Optional<TemplateEdits.Edit> edit,
      boolean mayChange,
      boolean mayTemplate,
      List<EnvironmentStore.Unsized> mine,
      Function<Set<String>, Map<String, String>> ids,
      int hiddenChannelCount) {
    var base =
        environment(
            null, rec.slug(), rec.project(), rec.definition(), facts, edit, Optional.empty(), ids);
    var personal =
        personal(base, new May(mayChange, false, mayTemplate), mine, facts.failure(rec.slug()));
    var map = new LinkedHashMap<String, Object>();
    map.put("slug", rec.slug());
    map.put("name", rec.name());
    map.put("description", rec.description());
    map.put("is_default", rec.isDefault());
    map.put("repositories", personal.get("repositories"));
    if (personal.containsKey("computer")) {
      map.put("computer", personal.get("computer"));
    }
    if (personal.containsKey("template")) {
      map.put("template", personal.get("template"));
    }
    map.put("agents_found", personal.get("agents_found"));
    map.put("channels", rec.channelIds());
    if (hiddenChannelCount > 0) {
      map.put("other_channels_count", hiddenChannelCount);
    }
    if (personal.containsKey("changed")) {
      map.put("changed", personal.get("changed"));
    }
    map.put("tag", personal.get("tag"));
    map.put("created_at", DateTimeUtils.format(rec.createdAt()));
    map.put("updated_at", DateTimeUtils.format(rec.updatedAt()));
    var may = new LinkedHashMap<String, Object>();
    may.put("change", mayChange);
    may.put("template", mayTemplate);
    map.put("may", may);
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
   * What a reader may do, as {@code Access} decides it for them: change the Environment, set it up,
   * and build and edit its template.
   */
  record May(boolean change, boolean setUp, boolean template) {}

  /**
   * {@code environment} with what its reader is told of it alone: {@code may}; by name, the
   * workspaces of theirs that kept their old size ({@code mine}), each with why; and, for one who
   * builds and edits the template, why its last verb failed ({@code failure}).
   */
  static Map<String, Object> personal(
      Map<String, Object> environment,
      May allowed,
      List<EnvironmentStore.Unsized> mine,
      Optional<EnvironmentStore.Failure> failure) {
    var map = new LinkedHashMap<String, Object>(environment);
    var may = new LinkedHashMap<String, Object>();
    may.put("change", allowed.change());
    may.put("set_up", allowed.setUp());
    may.put("template", allowed.template());
    map.put("may", may);
    if (allowed.template()
        && failure.isPresent()
        && map.get("template") instanceof Map<?, ?> shared
        && shared.get("failed") instanceof Map<?, ?> said) {
      @SuppressWarnings("unchecked")
      var failed = new LinkedHashMap<String, Object>((Map<String, Object>) said);
      failed.put("reason", withoutUserInfo(failure.get().reason()));
      if (failure.get().remedy() != null) {
        failed.put("remedy", withoutUserInfo((Object) failure.get().remedy()));
      }
      @SuppressWarnings("unchecked")
      var template = new LinkedHashMap<String, Object>((Map<String, Object>) shared);
      template.put("failed", failed);
      map.put("template", template);
    }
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
      EnvironmentStore.Template template,
      Optional<TemplateEdits.Edit> edit,
      Optional<EnvironmentStore.Failure> failure,
      Map<String, String> ids) {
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
    edit.ifPresent(open -> map.put("editing", editing(open, template)));
    failure.ifPresent(
        last -> {
          var failed = new LinkedHashMap<String, Object>();
          failed.put("verb", last.verb());
          failed.put("by", last.by());
          failed.put("at", DateTimeUtils.format(last.at()));
          map.put("failed", failed);
        });
    if (template.build() != null) {
      var build = template.build();
      var told = new LinkedHashMap<String, Object>();
      told.put("by", idOf(build.by(), ids));
      told.put("started_at", DateTimeUtils.format(build.startedAt()));
      told.put("step", build.step());
      told.put("steps", build.steps());
      told.put("step_names", build.stepNames());
      told.put(
          "groups",
          build.groups().stream()
              .map(
                  group -> {
                    var said = new LinkedHashMap<String, Object>();
                    said.put("name", group.name());
                    said.put("first_step", group.firstStep());
                    return (Map<String, Object>) said;
                  })
              .toList());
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

  /**
   * An open edit as the wire says it: an idle one whose template does not run is {@code stopped},
   * with when the server stopped it for being left alone, if it did (rule 18).
   */
  private static Map<String, Object> editing(
      TemplateEdits.Edit edit, EnvironmentStore.Template template) {
    var stopped =
        edit.phase() == TemplateEdits.Phase.OPEN
            && !template.running()
            && template.state() != EnvironmentStore.State.UNAVAILABLE;
    var editing = new LinkedHashMap<String, Object>();
    editing.put("by", Objects.requireNonNullElse(edit.editor(), SAIL));
    editing.put("since", DateTimeUtils.format(edit.since()));
    editing.put("phase", stopped ? "stopped" : edit.phase().wire());
    if (stopped && edit.restedAt() != null) {
      editing.put("left_at", DateTimeUtils.format(edit.restedAt()));
    }
    if (edit.fromEditor() != null || edit.phase() == TemplateEdits.Phase.TAKING_OVER) {
      editing.put("from", Objects.requireNonNullElse(edit.fromEditor(), SAIL));
    }
    return editing;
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
