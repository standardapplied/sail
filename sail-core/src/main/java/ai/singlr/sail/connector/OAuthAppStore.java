/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.OAuthAppConfig;
import ai.singlr.sail.connector.ConnectorTypes.OAuthAppSummary;
import ai.singlr.sail.connector.ConnectorTypes.UpsertOAuthApp;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Persistent box-wide OAuth application registry ({@code connector_oauth_apps}) configured once per
 * Sail box by an admin for {@code google_workspace} and {@code microsoft_365}. Client secrets are
 * AES-256-GCM encrypted at rest via {@link IntegrationSecrets} and never returned in summaries.
 */
public final class OAuthAppStore {

  private static final String SECRET_KEY = "client_secret";

  private static final String COLS =
      """
      a.provider, a.client_id, a.client_secret_enc, a.tenant_id, a.redirect_base_url,
      a.updated_by, a.updated_at,
      COALESCE(
          (SELECT COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)
             FROM fdes f WHERE f.id = a.updated_by),
          (SELECT COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)
             FROM fdes f WHERE f.handle = a.updated_by))""";

  private final Sqlite db;
  private final IntegrationSecrets secrets;
  private final InstantSource clock;

  public OAuthAppStore(Sqlite db, IntegrationSecrets secrets, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.secrets = Objects.requireNonNull(secrets, "secrets");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** Lists configured OAuth apps (safe views only, never exposing client secrets). */
  public Positioned<List<OAuthAppSummary>> listPositioned() {
    return db.read(
        () -> {
          var pos = StreamLog.position(db);
          var list =
              db.query(
                  "SELECT " + COLS + " FROM connector_oauth_apps a ORDER BY a.provider ASC",
                  this::mapSummary);
          return new Positioned<>(list, pos);
        });
  }

  /** Host-only internal lookup returning decrypted client secret when configured. */
  public Optional<OAuthAppConfig> findConfig(ConnectorProviderKind provider) {
    requireOAuthProvider(provider);
    return db.read(
        () ->
            db.queryOne(
                "SELECT " + COLS + " FROM connector_oauth_apps a WHERE a.provider = ?1",
                this::mapConfig,
                provider.wire()));
  }

  /** Creates or updates an OAuth app registration, preserving an existing secret when omitted. */
  public Positioned<OAuthAppSummary> upsertPositioned(
      String actorId, ConnectorProviderKind provider, UpsertOAuthApp spec) {
    Strings.requireNonBlank(actorId, "Actor id");
    requireOAuthProvider(provider);
    Objects.requireNonNull(spec, "spec");
    var clientId = Strings.requireNonBlank(spec.clientId(), "client_id");
    ConnectorValidator.requireNoControlChars(clientId, "client_id");
    var tenantId =
        provider == ConnectorProviderKind.MICROSOFT_365
            ? ConnectorValidator.validateTenantId(spec.tenantId())
            : null;
    if (provider != ConnectorProviderKind.MICROSOFT_365 && !Strings.isBlank(spec.tenantId())) {
      throw FieldsRefused.of(
          "tenant_id",
          "tenant_id is only supported for microsoft_365.",
          "Remove tenant_id; it is only used for microsoft_365.");
    }
    var redirectBase = ConnectorValidator.validateRedirectBaseUrl(spec.redirectBaseUrl());
    if (spec.clientSecret() != null && !spec.clientSecret().isEmpty()) {
      ConnectorValidator.requireNoControlChars(spec.clientSecret(), "client_secret");
    }
    var now = clock.instant();
    return db.transaction(
        () -> {
          var existingEnc =
              db.queryOne(
                      "SELECT client_secret_enc FROM connector_oauth_apps WHERE provider = ?1",
                      row -> row.bytes(0),
                      provider.wire())
                  .orElse(null);
          byte[] nextEnc;
          if (spec.clearClientSecret()) {
            nextEnc = null;
          } else if (spec.clientSecret() != null && !spec.clientSecret().isBlank()) {
            nextEnc = secrets.encrypt(Map.of(SECRET_KEY, spec.clientSecret().trim()));
          } else {
            nextEnc = existingEnc;
          }
          db.execute(
              """
              INSERT INTO connector_oauth_apps (
                  provider, client_id, client_secret_enc, tenant_id, redirect_base_url,
                  updated_by, updated_at)
              VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
              ON CONFLICT(provider) DO UPDATE SET
                  client_id = excluded.client_id,
                  client_secret_enc = excluded.client_secret_enc,
                  tenant_id = excluded.tenant_id,
                  redirect_base_url = excluded.redirect_base_url,
                  updated_by = excluded.updated_by,
                  updated_at = excluded.updated_at""",
              provider.wire(),
              clientId,
              nextEnc,
              tenantId,
              redirectBase,
              actorId,
              now);
          StreamLog.foundationChanged(
              db, StreamLog.Audience.company(), "connector_oauth_app", provider.wire(), now);
          var saved =
              db.queryOne(
                      "SELECT " + COLS + " FROM connector_oauth_apps a WHERE a.provider = ?1",
                      this::mapSummary,
                      provider.wire())
                  .orElseThrow();
          return new Positioned<>(saved, StreamLog.position(db));
        });
  }

  /** Deletes a configured OAuth app registration. */
  public long deletePositioned(ConnectorProviderKind provider) {
    requireOAuthProvider(provider);
    var now = clock.instant();
    return db.transaction(
        () -> {
          var exists =
              db.queryOne(
                      "SELECT 1 FROM connector_oauth_apps WHERE provider = ?1",
                      row -> 1,
                      provider.wire())
                  .isPresent();
          if (!exists) {
            throw MessagingNotFoundException.oauthApp();
          }
          db.execute("DELETE FROM connector_oauth_apps WHERE provider = ?1", provider.wire());
          StreamLog.foundationChanged(
              db, StreamLog.Audience.company(), "connector_oauth_app", provider.wire(), now);
          return StreamLog.position(db);
        });
  }

  private static void requireOAuthProvider(ConnectorProviderKind provider) {
    if (provider == null || !provider.isOAuth()) {
      throw new IllegalArgumentException(
          "OAuth app config is only supported for google_workspace and microsoft_365.");
    }
  }

  private OAuthAppSummary mapSummary(Sqlite.Row row) {
    var enc = row.bytes(2);
    return new OAuthAppSummary(
        ConnectorProviderKind.of(row.text(0)).orElseThrow(),
        row.text(1),
        enc != null && enc.length > 0,
        row.text(3),
        row.text(4),
        row.text(5),
        row.text(7),
        row.instant(6));
  }

  private OAuthAppConfig mapConfig(Sqlite.Row row) {
    var enc = row.bytes(2);
    String secret = null;
    if (enc != null && enc.length > 0) {
      var map = secrets.decrypt(enc);
      secret = map.get(SECRET_KEY);
    }
    return new OAuthAppConfig(
        ConnectorProviderKind.of(row.text(0)).orElseThrow(),
        row.text(1),
        secret,
        row.text(3),
        row.text(4));
  }
}
