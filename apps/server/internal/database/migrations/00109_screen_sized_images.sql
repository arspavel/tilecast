-- +goose Up

-- Images larger than a 4K panel get a screen-sized "playback" variant: a
-- signage TV's browser drew a full-size print poster as a thin strip.
ALTER TABLE media_jobs DROP CONSTRAINT IF EXISTS media_jobs_kind_check;
ALTER TABLE media_jobs ADD CONSTRAINT media_jobs_kind_check CHECK (kind IN (
    'inspect_asset','generate_image_thumbnail','generate_video_poster','optimize_video',
    'delete_asset_files','clean_expired_uploads','generate_span_video_panel','optimize_image'
));

-- Images already in the library are scaled once after the update.
INSERT INTO media_jobs(id,asset_id,kind,status)
SELECT gen_random_uuid(),a.id,'optimize_image','queued'
FROM assets a
WHERE a.type='image' AND a.deleted_at IS NULL AND a.processing_status='ready'
  AND COALESCE((a.metadata->>'animated')::boolean,FALSE)=FALSE
  AND ((a.width>=a.height AND (a.width>3840 OR a.height>2160))
    OR (a.height>a.width AND (a.width>2160 OR a.height>3840)))
  AND NOT EXISTS(SELECT 1 FROM asset_variants v WHERE v.asset_id=a.id AND v.kind='playback' AND v.deleted_at IS NULL)
ON CONFLICT DO NOTHING;

-- +goose Down

DELETE FROM media_jobs WHERE kind='optimize_image';
ALTER TABLE media_jobs DROP CONSTRAINT IF EXISTS media_jobs_kind_check;
ALTER TABLE media_jobs ADD CONSTRAINT media_jobs_kind_check CHECK (kind IN (
    'inspect_asset','generate_image_thumbnail','generate_video_poster','optimize_video',
    'delete_asset_files','clean_expired_uploads','generate_span_video_panel'
));
