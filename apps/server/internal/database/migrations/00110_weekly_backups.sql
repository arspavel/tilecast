-- +goose Up

-- LSR signage: a backup every week, and none kept longer than a month. Stored
-- settings win over the registry defaults, so existing installations are
-- changed here once; Studio can change them again afterwards.
UPDATE organization_runtime_settings SET
    settings = settings
        || jsonb_build_object('backups.schedule_enabled', TRUE, 'backups.schedule_frequency', 'weekly')
        || CASE WHEN COALESCE((settings->>'backups.retention_max_age_days')::numeric, 90) > 30
                THEN jsonb_build_object('backups.retention_max_age_days', 30)
                ELSE '{}'::jsonb END,
    revision = revision + 1,
    updated_at = now();

-- +goose Down

-- The previous values are not kept; there is nothing to restore.
SELECT 1;
