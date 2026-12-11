-- +goose Up

-- Convert oversized still images to the screen-sized playback variant even
-- when their pixel dimensions are below 4K. Keep the original in the library.
INSERT INTO media_jobs(id,asset_id,kind,status)
SELECT gen_random_uuid(),a.id,'optimize_image','queued'
FROM assets a
JOIN asset_variants original ON original.asset_id=a.id
    AND original.kind='original' AND original.deleted_at IS NULL
WHERE a.type='image' AND a.deleted_at IS NULL AND a.processing_status='ready'
  AND COALESCE((a.metadata->>'animated')::boolean,FALSE)=FALSE
  AND (
      original.file_size > 8388608
      OR (a.width>=a.height AND (a.width>3840 OR a.height>2160))
      OR (a.height>a.width AND (a.width>2160 OR a.height>3840))
  )
ON CONFLICT DO NOTHING;

-- +goose Down

-- Existing jobs may have completed; keep the resulting variants and job history.
SELECT 1;
