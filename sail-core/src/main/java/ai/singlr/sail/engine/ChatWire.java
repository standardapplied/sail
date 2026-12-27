/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static ai.singlr.sail.engine.ChatItem.CONTENT_CODE_POINTS;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import java.lang.reflect.RecordComponent;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.stream.Collectors;

/**
 * An entry of a chat's log as the log keeps it and a client reads it: a {@link ChatItem} the
 * harness said, or one Sail itself logs ({@link Own}). Its kind is the snake case of its type's
 * name, which a client reads as its {@link #TYPE}, and each of its fields is there by its
 * snake-case name, read off the record as it is, so a field the vocabulary adds or reshapes is on
 * the wire with no code here. A record nested in an entry is a map of its fields the same way, with
 * its own {@link #TYPE} when it is one of a sealed set's alternatives (a call's detail); an enum is
 * its name in lower case. Read through the records' components, which the native image holds for
 * every type an entry is made of ({@code reflect-config.json}, held whole by {@code
 * ChatWireReflectionTest}).
 */
public final class ChatWire {

  /**
   * The key a client reads an item's type by, and a nested record's when it is one of a sealed
   * set's: never one of their fields' names ({@code kind} is a call's).
   */
  public static final String TYPE = "type";

  /** What a person decides on a request their agent made, by the name a client sends. */
  public enum Decision {
    ALLOW,
    ALLOW_ALWAYS,
    DENY,
    ANSWER;

    /** Lower-case wire name of this decision. */
    public String wire() {
      return name().toLowerCase(Locale.ROOT);
    }

    /**
     * The decision a client names {@code name}.
     *
     * @throws IllegalArgumentException for any other name
     */
    public static Decision named(String name) {
      for (var decision : values()) {
        if (decision.wire().equals(name)) {
          return decision;
        }
      }
      throw new IllegalArgumentException("decision is allow, allow_always, deny or answer.");
    }
  }

  /**
   * A person's answer to one of a request's questions, named by its exact text: labels from its own
   * choices ({@code chosen}), or the person's {@code own} words, never both.
   */
  public record Answer(String question, List<String> chosen, String own) {
    public Answer {
      Objects.requireNonNull(question, "question");
      chosen = List.copyOf(chosen);
      if (chosen.isEmpty() == (own == null)) {
        throw new IllegalArgumentException(
            "An answer to a question is the labels chosen or the person's own words, not both.");
      }
      if (own != null) {
        words(Strings.requireNonBlank(own, "own"));
      }
    }
  }

  /** Maximum UTF-16 length of {@code edited_text} carried with an approval reply. */
  public static final int MAX_EDITED_TEXT_CHARS = 16_000;

  /**
   * What a person answers a request with: the {@code decision}, the words a denial carries ({@code
   * message}, null for none), the answers to a question's questions, and optional {@code
   * editedText} overriding the proposed text on a {@code post_message} approval.
   */
  public record Reply(Decision decision, String message, List<Answer> answers, String editedText) {
    public Reply {
      Objects.requireNonNull(decision, "decision");
      answers = List.copyOf(answers);
      if (message != null && decision != Decision.DENY) {
        throw new IllegalArgumentException("Only a denial carries words: message goes with deny.");
      }
      if (answers.isEmpty() == (decision == Decision.ANSWER)) {
        throw new IllegalArgumentException(
            "answers go with answer alone, which names each question it answers.");
      }
      if (message != null && words(message).isBlank()) {
        throw new IllegalArgumentException(
            "message is the person's own words; leave it out to say none.");
      }
      if (editedText != null) {
        if (decision != Decision.ALLOW && decision != Decision.ALLOW_ALWAYS) {
          throw new IllegalArgumentException("edited_text goes with allow or allow_always alone.");
        }
        if (editedText.isBlank()) {
          throw new IllegalArgumentException("edited_text must not be blank.");
        }
        if (editedText.indexOf('\0') >= 0) {
          throw new IllegalArgumentException("edited_text must not contain NUL characters.");
        }
        if (editedText.length() > MAX_EDITED_TEXT_CHARS) {
          throw new IllegalArgumentException(
              "edited_text exceeds " + MAX_EDITED_TEXT_CHARS + " characters.");
        }
      }
    }

    public Reply(Decision decision, String message, List<Answer> answers) {
      this(decision, message, answers, null);
    }
  }

  /** What Sail itself logs in a chat, beside what the harness said: no harness says these. */
  public sealed interface Own {}

  /**
   * What the person said, {@code text}, under the id their client made for it ({@code clientId},
   * null for none), so a client knows its own send; {@code queued} when it was said while a turn
   * was open, or behind a message still waiting, so it waits for the turn's end. One not queued is
   * handed at once, and opens its turn. {@code attachments} are the paths of what it carries, in
   * its chat's own drops folder, null when it carries nothing, so such a message says no such
   * field: the log holds paths, never a file's bytes.
   */
  public record Message(String text, boolean queued, String clientId, List<String> attachments)
      implements Own {

    public Message {
      attachments = attachments == null || attachments.isEmpty() ? null : List.copyOf(attachments);
    }

    /** What the message logged as {@code fields} carries: none when it says none. */
    public static List<String> attachments(Map<String, Object> fields) {
      return fields.get("attachments") instanceof List<?> paths
          ? paths.stream().map(String.class::cast).toList()
          : List.of();
    }
  }

  /**
   * The person's message logged as {@code message} was handed to the agent after it was said,
   * waiting for a turn's end or for a process to take it again: its turn opens here.
   */
  public record Delivered(long message) implements Own {}

  /** What Sail tells the person of the chat, in its own {@code words}. */
  public record Told(String words) implements Own {}

  /**
   * The person {@code by} answered the agent's request {@code request} with {@code decision}: a
   * denial's own words ({@code message}, null for none), or a question's {@code answers} (null for
   * none). Logged before the agent is told, and never with the request's input or suggestions.
   */
  public record Answered(
      String request, Decision decision, String message, List<Answer> answers, String by)
      implements Own {
    public Answered {
      answers = answers == null || answers.isEmpty() ? null : List.copyOf(answers);
    }
  }

  /**
   * The person {@code by} put the chat in {@code mode}, asked of its process as {@code request},
   * or, with no process to ask (null), kept as the mode the next one starts in.
   */
  public record ModeSet(String mode, String request, String by) implements Own {}

  /**
   * The person {@code by} chose {@code model} for the chat, one its harness listed, asked of its
   * process as {@code request}, or, with no process to ask (null), kept as the model the next one
   * starts on.
   */
  public record ModelSet(String model, String request, String by) implements Own {}

  private ChatWire() {}

  /**
   * {@code clientId}, the id a client made for a message it sends, as a send takes it.
   *
   * @throws IllegalArgumentException unless it is a UUID in lower case
   */
  public static String clientId(String clientId) {
    try {
      return Ids.requireUuid(clientId);
    } catch (IllegalArgumentException malformed) {
      throw new IllegalArgumentException(
          "client_id is the id the client made for this message: a UUID in lower case.", malformed);
    }
  }

  /**
   * {@code words}, a person's own, within the bound of what an answer holds.
   *
   * @throws IllegalArgumentException past {@link ChatItem#CONTENT_CODE_POINTS}
   */
  private static String words(String words) {
    if (words.codePointCount(0, words.length()) > CONTENT_CODE_POINTS) {
      throw new IllegalArgumentException(
          "Your words are past the "
              + CONTENT_CODE_POINTS
              + " characters an answer holds; say it shorter.");
    }
    return words;
  }

  /** The kind an entry of {@code type}, a {@link ChatItem} or one of Sail's {@link Own}, is. */
  public static String kind(Class<? extends Record> type) {
    return snake(type.getSimpleName());
  }

  /**
   * Plain-words {@code question} and allowed {@code options} (wire names of {@link Decision}) for a
   * {@link ChatItem.Request}.
   */
  public record Prompt(String question, List<String> options) {
    public Prompt {
      Objects.requireNonNull(question, "question");
      options = List.copyOf(options);
    }
  }

  /** Maps a {@link ChatItem.Request} to its plain-words question and allowed decision options. */
  public static Prompt prompt(ChatItem.Request request) {
    Objects.requireNonNull(request, "request");
    return switch (request) {
      case ChatItem.Permission permission ->
          new Prompt(
              Objects.requireNonNullElse(permission.words(), ""),
              permission.always().isEmpty()
                  ? List.of(Decision.ALLOW.wire(), Decision.DENY.wire())
                  : List.of(
                      Decision.ALLOW.wire(), Decision.ALLOW_ALWAYS.wire(), Decision.DENY.wire()));
      case ChatItem.Question question ->
          new Prompt(
              question.questions().stream()
                  .map(ChatItem.Asked::question)
                  .collect(Collectors.joining("\n")),
              List.of(Decision.ANSWER.wire()));
      case ChatItem.Plan plan ->
          new Prompt(
              Objects.requireNonNullElse(plan.plan(), ""),
              List.of(Decision.ALLOW.wire(), Decision.DENY.wire()));
    };
  }

  /**
   * The wire object of {@code request}: its {@link #TYPE} followed by its own {@link #fields}, as a
   * chat reader is given for that item.
   */
  public static Map<String, Object> requestObject(ChatItem.Request request) {
    Objects.requireNonNull(request, "request");
    Record entry =
        switch (request) {
          case ChatItem.Permission permission -> permission;
          case ChatItem.Question question -> question;
          case ChatItem.Plan plan -> plan;
        };
    var map = new LinkedHashMap<String, Object>();
    map.put(TYPE, kind(entry.getClass()));
    map.putAll(fields(entry));
    return map;
  }

  /**
   * The wire fields of {@code reply}: {@code decision}, plus {@code message}, {@code answers}, or
   * {@code edited_text} only when present, matching {@link Answered}. Encoded directly without
   * reflection so native images never depend on reflective record-component metadata for {@link
   * Reply}.
   */
  public static Map<String, Object> replyFields(Reply reply) {
    Objects.requireNonNull(reply, "reply");
    var map = new LinkedHashMap<String, Object>();
    map.put("decision", reply.decision().wire());
    if (reply.message() != null) {
      map.put("message", reply.message());
    }
    if (!reply.answers().isEmpty()) {
      map.put("answers", reply.answers().stream().map(ChatWire::answerFields).toList());
    }
    if (reply.editedText() != null) {
      map.put("edited_text", reply.editedText());
    }
    return map;
  }

  private static Map<String, Object> answerFields(Answer answer) {
    var map = new LinkedHashMap<String, Object>();
    map.put("question", answer.question());
    map.put("chosen", answer.chosen());
    if (answer.own() != null) {
      map.put("own", answer.own());
    }
    return map;
  }

  /**
   * What {@code entry}, a {@link ChatItem} or one of Sail's {@link Own}, says: each of its fields
   * by its wire name; a null one left out.
   */
  public static Map<String, Object> fields(Record entry) {
    return fieldsOf(entry);
  }

  private static Map<String, Object> fieldsOf(Record record) {
    var fields = new LinkedHashMap<String, Object>();
    for (var component : record.getClass().getRecordComponents()) {
      var value = encoded(valueOf(record, component));
      if (value != null) {
        fields.put(snake(component.getName()), value);
      }
    }
    return fields;
  }

  private static Object encoded(Object value) {
    return switch (value) {
      case null -> null;
      case Enum<?> named -> named.name().toLowerCase(Locale.ROOT);
      case List<?> list -> list.stream().map(ChatWire::encoded).toList();
      case Record record -> nested(record);
      case String text -> text;
      case Number number -> number;
      case Boolean bool -> bool;
      default -> value.toString();
    };
  }

  /** A record within an item: its fields, after its kind when it is one of a sealed set's. */
  private static Map<String, Object> nested(Record record) {
    var type = record.getClass();
    var sealed = Arrays.stream(type.getInterfaces()).anyMatch(Class::isSealed);
    var map = new LinkedHashMap<String, Object>();
    if (sealed) {
      map.put(TYPE, snake(type.getSimpleName()));
    }
    map.putAll(fieldsOf(record));
    return map;
  }

  private static Object valueOf(Record record, RecordComponent component) {
    try {
      return component.getAccessor().invoke(record);
    } catch (ReflectiveOperationException unread) {
      throw new IllegalStateException(
          "A chat item's " + component.getName() + " could not be read.", unread);
    }
  }

  private static String snake(String name) {
    var snake = new StringBuilder();
    for (var index = 0; index < name.length(); index++) {
      var ch = name.charAt(index);
      if (Character.isUpperCase(ch) && index > 0) {
        snake.append('_');
      }
      snake.append(Character.toLowerCase(ch));
    }
    return snake.toString();
  }
}
