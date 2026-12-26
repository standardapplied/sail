/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.config.YamlUtil;
import java.io.ByteArrayInputStream;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class WidgetStateStoreTest {

  private Sqlite db;
  private StreamLog streamLog;
  private List<StreamLog.Event> emitted;
  private FdeStore fdes;
  private ChannelStore channels;
  private ThreadStore threads;
  private ArtifactStore artifacts;
  private WidgetStateStore widgets;
  private String ada;
  private String bob;
  private String outsider;
  private String channelId;
  private String threadId;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    emitted = new ArrayList<>();
    StreamLog.Listener listener = (event, audience) -> emitted.add(event);
    db.streamListener(listener);
    var clock = InstantSource.fixed(Instant.parse("2026-12-26T00:00:00Z"));
    streamLog = new StreamLog(db, listener);
    fdes = new FdeStore(db);
    channels = new ChannelStore(db, streamLog);
    threads = new ThreadStore(db, streamLog);
    artifacts = new ArtifactStore(db, new BlobStore(db), streamLog, clock);
    widgets = new WidgetStateStore(db, artifacts, streamLog, clock);
    ada = fdes.add("ada", "Ada", "ada@example.com", "admin").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    outsider = fdes.add("eve", "Eve", "eve@example.com", "member").id();
    channelId = channels.createChannel(ada, "c-w", "widgets").value().id();
    channels.addMember(ada, channelId, bob);
    threadId =
        threads
            .createThread(
                ada, channelId, "t-w", "Calc", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value()
            .id();
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void widgetPublishUpdateStateMergePatchConflictVisibilityAndCascade() {
    // Non-HTML MIME rejected for widget kind.
    assertThrows(
        IllegalArgumentException.class,
        () ->
            artifacts.publish(
                new ArtifactStore.PublishRequest(
                    "Bad",
                    ArtifactKinds.Kind.WIDGET,
                    "application/pdf",
                    "bad.pdf",
                    ArtifactKinds.Scope.THREAD,
                    channelId,
                    threadId,
                    ada,
                    ada,
                    null,
                    null,
                    Map.of()),
                bytes("<p>not pdf</p>")));

    // Oversized (> 2 MiB) widget rejected.
    var oversized = new byte[(int) ArtifactStore.MAX_WIDGET_BYTES + 1];
    assertThrows(
        ArtifactStore.TooLargeException.class,
        () ->
            artifacts.publish(
                new ArtifactStore.PublishRequest(
                    "Huge",
                    ArtifactKinds.Kind.WIDGET,
                    "text/html",
                    "huge.html",
                    ArtifactKinds.Scope.THREAD,
                    channelId,
                    threadId,
                    ada,
                    ada,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream(oversized)));

    // Publish valid widget.
    var widget =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Pricing Calc",
                    ArtifactKinds.Kind.WIDGET,
                    "text/html",
                    "calc.html",
                    ArtifactKinds.Scope.THREAD,
                    channelId,
                    threadId,
                    ada,
                    ada,
                    "calc.html",
                    null,
                    Map.of()),
                bytes("<!doctype html><html><body>v1</body></html>"))
            .value();
    assertEquals(ArtifactKinds.Kind.WIDGET, widget.kind());
    assertEquals("text/html; charset=utf-8", widget.mimeType());

    // Default state before first write is version 0, empty map.
    var initial = widgets.get(bob, widget.id()).value();
    assertEquals(0L, initial.version());
    assertEquals(Map.of(), initial.state());

    // Outsider cannot read or write state (404).
    assertThrows(MessagingNotFoundException.class, () -> widgets.get(outsider, widget.id()));
    assertThrows(
        MessagingNotFoundException.class,
        () -> widgets.put(outsider, widget.id(), null, Map.of("x", 1), null));

    // Replace state with optimistic version 0 -> version 1 + WIDGET_STATE_CHANGED event.
    emitted.clear();
    var v1 =
        widgets
            .put(
                bob,
                widget.id(),
                0L,
                Map.of("seats", 10, "nested", Map.of("a", 1, "b", 2), "keep", true),
                null)
            .value();
    assertEquals(1L, v1.version());
    assertEquals(bob, v1.updatedBy());
    assertEquals(1, emitted.size());
    assertEquals(StreamLog.EventType.WIDGET_STATE_CHANGED, emitted.getFirst().type());
    var eventPayload = YamlUtil.parseMap(emitted.getFirst().payload());
    @SuppressWarnings("unchecked")
    var obj = (Map<String, Object>) eventPayload.get("object");
    assertEquals(widget.id(), obj.get("artifact_id"));
    assertEquals(threadId, obj.get("thread_id"));
    assertEquals(channelId, obj.get("channel_id"));

    // RFC 7396 merge patch: update nested.a, delete nested.b, add list.
    var patch = new LinkedHashMap<String, Object>();
    var nestedPatch = new LinkedHashMap<String, Object>();
    nestedPatch.put("a", 99);
    nestedPatch.put("b", null);
    patch.put("nested", nestedPatch);
    patch.put("tags", List.of("q1", "enterprise"));
    var v2 = widgets.put(ada, widget.id(), 1L, null, patch).value();
    assertEquals(2L, v2.version());
    assertEquals(10, v2.state().get("seats"));
    @SuppressWarnings("unchecked")
    var nested = (Map<String, Object>) v2.state().get("nested");
    assertEquals(Map.of("a", 99), nested);
    assertEquals(List.of("q1", "enterprise"), v2.state().get("tags"));

    // Optimistic version conflict returns current version & state.
    var conflict =
        assertThrows(
            WidgetStateStore.VersionConflictException.class,
            () -> widgets.put(bob, widget.id(), 1L, Map.of("seats", 50), null));
    assertEquals(2L, conflict.current().version());
    assertEquals(10, conflict.current().state().get("seats"));

    // Update widget HTML bundle in place preserves widget_states by default.
    var updated =
        artifacts
            .updateWidgetContent(
                ada,
                widget.id(),
                "Pricing Calc v2",
                "calc.html",
                "text/html",
                "calc.html",
                bytes("<!doctype html><html><body>v2</body></html>"),
                true)
            .value();
    assertEquals("Pricing Calc v2", updated.title());
    assertFalse(updated.contentHash().equals(widget.contentHash()));
    assertEquals(2L, widgets.get(ada, widget.id()).value().version());

    // initializeOrReset(resetIfPresent=false) preserves state; true resets and increments version.
    assertEquals(
        2L,
        widgets.initializeOrReset(ada, widget.id(), Map.of("fresh", 1), false).value().version());
    var reset = widgets.initializeOrReset(ada, widget.id(), Map.of("fresh", 1), true).value();
    assertEquals(3L, reset.version());
    assertEquals(Map.of("fresh", 1), reset.state());

    // State > 1 MiB and non-finite numbers rejected.
    var hugeString = "x".repeat(WidgetStateStore.MAX_STATE_BYTES + 10);
    assertThrows(
        WidgetStateStore.StateTooLargeException.class,
        () -> widgets.put(ada, widget.id(), null, Map.of("blob", hugeString), null));
    assertThrows(
        IllegalArgumentException.class,
        () -> widgets.put(ada, widget.id(), null, Map.of("bad", Double.POSITIVE_INFINITY), null));
    assertThrows(
        IllegalArgumentException.class,
        () -> widgets.put(ada, widget.id(), null, Map.of("bad", Float.NaN), null));

    // In-place update keeps FTS5 index synchronized (old title gone, new title matches).
    artifacts.updateWidgetContent(
        ada,
        widget.id(),
        "Quarterly Forecast Zeta",
        "zeta-forecast.html",
        "text/html",
        null,
        bytes("<p>zeta</p>"),
        true);
    var oldFts =
        artifacts.list(
            ada, new ArtifactStore.Filter(null, null, null, null, null, "Pricing", 10, null));
    assertEquals(0, oldFts.value().artifacts().size());
    var newFts =
        artifacts.list(
            ada, new ArtifactStore.Filter(null, null, null, null, null, "Zeta", 10, null));
    assertEquals(1, newFts.value().artifacts().size());

    // Pre-check rejects unauthorized updateWidgetContent before ingesting bytes into BlobStore.
    var blobsBefore = db.queryOne("SELECT COUNT(*) FROM blobs", r -> r.integer(0)).orElseThrow();
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            artifacts.updateWidgetContent(
                outsider,
                widget.id(),
                null,
                "evil.html",
                "text/html",
                null,
                bytes("<p>never-stored-blob-payload</p>"),
                false));
    var blobsAfter = db.queryOne("SELECT COUNT(*) FROM blobs", r -> r.integer(0)).orElseThrow();
    assertEquals(blobsBefore, blobsAfter);

    // Non-widget artifact rejected for state routes and in-place widget update.
    var doc =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Note",
                    ArtifactKinds.Kind.DOC,
                    "text/plain",
                    "note.txt",
                    ArtifactKinds.Scope.THREAD,
                    channelId,
                    threadId,
                    ada,
                    ada,
                    null,
                    null,
                    Map.of()),
                bytes("hello"))
            .value();
    assertThrows(IllegalArgumentException.class, () -> widgets.get(ada, doc.id()));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            artifacts.updateWidgetContent(
                ada, doc.id(), null, "doc.html", "text/html", null, bytes("<p/>"), true));

    // Company-scoped widget redacts channel_id and thread_id on WIDGET_STATE_CHANGED.
    var compWidget =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Company Widget",
                    ArtifactKinds.Kind.WIDGET,
                    "text/html",
                    "comp.html",
                    ArtifactKinds.Scope.COMPANY,
                    channelId,
                    threadId,
                    ada,
                    ada,
                    null,
                    null,
                    Map.of()),
                bytes("<p>company</p>"))
            .value();
    emitted.clear();
    widgets.put(outsider, compWidget.id(), null, Map.of("ok", true), null);
    var compObj = (Map<?, ?>) YamlUtil.parseMap(emitted.getFirst().payload()).get("object");
    assertNull(compObj.get("channel_id"));
    assertNull(compObj.get("thread_id"));

    // Deleting widget cascades widget_states.
    artifacts.delete(ada, widget.id(), true);
    assertEquals(
        0L,
        db.queryOne(
                "SELECT COUNT(*) FROM widget_states WHERE artifact_id = ?1",
                r -> r.integer(0),
                widget.id())
            .orElseThrow());
  }

  private static ByteArrayInputStream bytes(String text) {
    return new ByteArrayInputStream(text.getBytes(StandardCharsets.UTF_8));
  }
}
