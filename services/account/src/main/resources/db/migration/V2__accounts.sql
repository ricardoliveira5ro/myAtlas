CREATE TABLE accounts (
    id                  UUID PRIMARY KEY,
    email_normalized    TEXT UNIQUE,
    password_hash       TEXT,
    handle              TEXT NOT NULL,
    handle_normalized   TEXT NOT NULL UNIQUE,
    status              TEXT NOT NULL,
    email_verified_at   TIMESTAMPTZ,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    deletion_started_at TIMESTAMPTZ,
    CONSTRAINT accounts_status_check CHECK (status IN ('PENDING_VERIFICATION', 'ACTIVE', 'DELETION_PENDING', 'DELETED')),
    CONSTRAINT accounts_credentials_present_check CHECK (status = 'DELETED' OR (email_normalized IS NOT NULL AND password_hash IS NOT NULL))
);

CREATE TABLE account_tokens (
    id          UUID PRIMARY KEY,
    account_id  UUID NOT NULL REFERENCES accounts (id),
    purpose     TEXT NOT NULL,
    token_hash  BYTEA NOT NULL UNIQUE,
    expires_at  TIMESTAMPTZ NOT NULL,
    consumed_at TIMESTAMPTZ,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT account_tokens_purpose_check CHECK (purpose IN ('VERIFY_EMAIL', 'RESET_PASSWORD')),
    CONSTRAINT account_tokens_hash_length_check CHECK (octet_length(token_hash) = 32)
);

CREATE INDEX account_tokens_account_id_idx ON account_tokens (account_id);

CREATE TABLE refresh_sessions (
    id              UUID PRIMARY KEY,
    account_id      UUID NOT NULL REFERENCES accounts (id),
    family_id       UUID NOT NULL,
    token_hash      BYTEA NOT NULL UNIQUE,
    expires_at      TIMESTAMPTZ NOT NULL,
    revoked_at      TIMESTAMPTZ,
    rotated_from_id UUID REFERENCES refresh_sessions (id),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    last_used_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT refresh_sessions_hash_length_check CHECK (octet_length(token_hash) = 32)
);

CREATE INDEX refresh_sessions_account_id_idx ON refresh_sessions (account_id);
CREATE INDEX refresh_sessions_family_id_idx ON refresh_sessions (family_id);

CREATE TABLE handle_history (
    id                    UUID PRIMARY KEY,
    account_id            UUID NOT NULL REFERENCES accounts (id),
    old_handle_normalized TEXT NOT NULL UNIQUE,
    new_handle_normalized TEXT NOT NULL,
    changed_at            TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX handle_history_account_id_idx ON handle_history (account_id);

CREATE TABLE deletion_jobs (
    id              UUID PRIMARY KEY,
    account_id      UUID NOT NULL REFERENCES accounts (id),
    target_service  TEXT NOT NULL,
    attempt_count   INTEGER NOT NULL DEFAULT 0,
    next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    completed_at    TIMESTAMPTZ,
    last_error_code TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT deletion_jobs_account_target_unique UNIQUE (account_id, target_service),
    CONSTRAINT deletion_jobs_attempt_count_check CHECK (attempt_count >= 0)
);

CREATE INDEX deletion_jobs_pending_idx ON deletion_jobs (next_attempt_at) WHERE completed_at IS NULL;
