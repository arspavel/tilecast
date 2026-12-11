package media

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"time"

	"github.com/google/uuid"
)

// Screens get images no larger than a 4K panel. A browser on a signage TV has
// little memory for decoded pictures: a 7000×4000 poster from a print layout
// was drawn as a thin strip at the top of an LG panel, as if it had not
// finished loading. The original stays in the library for Studio and
// downloads; screens receive a "playback" variant scaled to fit.
const (
	DisplayImageLongSide  = 3840
	DisplayImageShortSide = 2160
	DisplayImageMaxBytes  = 8 * 1024 * 1024
)

// ImageNeedsDisplayVariant reports whether an image is larger than a screen
// can show. Portrait images are measured against a portrait panel.
func ImageNeedsDisplayVariant(width, height int, animated bool) bool {
	if animated || width <= 0 || height <= 0 {
		return false
	}
	maxWidth, maxHeight := displayImageBounds(width, height)
	return width > maxWidth || height > maxHeight
}

// ImageNeedsPlaybackVariant also recompresses large still images even when
// their pixel dimensions fit a panel. A small decoded image can still be an
// unusually large or hard to decode file for a TV browser.
func ImageNeedsPlaybackVariant(width, height int, fileSize int64, animated bool) bool {
	return ImageNeedsDisplayVariant(width, height, animated) || (!animated && fileSize > DisplayImageMaxBytes)
}

func displayImageBounds(width, height int) (int, int) {
	if height > width {
		return DisplayImageShortSide, DisplayImageLongSide
	}
	return DisplayImageLongSide, DisplayImageShortSide
}

// optimizeImage writes the scaled "playback" variant and points screens at it.
func (p *WorkerPool) optimizeImage(ctx context.Context, assetID uuid.UUID) error {
	var key, mimeType string
	var width, height int
	var fileSize int64
	var animated bool
	err := p.service.db.QueryRow(ctx, `SELECT v.storage_key,COALESCE(a.detected_mime_type,v.mime_type),COALESCE(a.width,0),COALESCE(a.height,0),v.file_size,COALESCE((a.metadata->>'animated')::boolean,FALSE)
		FROM assets a JOIN asset_variants v ON v.asset_id=a.id AND v.kind='original' AND v.deleted_at IS NULL
		WHERE a.id=$1 AND a.type='image' AND a.deleted_at IS NULL`, assetID).Scan(&key, &mimeType, &width, &height, &fileSize, &animated)
	if err != nil {
		return err
	}
	if !ImageNeedsPlaybackVariant(width, height, fileSize, animated) {
		return nil
	}
	source, err := p.service.storage.Path(key)
	if err != nil {
		return err
	}
	// Photographs stay JPEG; anything that may carry transparency stays PNG.
	extension, outputMIME, quality := ".png", "image/png", []string{}
	if mimeType == "image/jpeg" {
		extension, outputMIME, quality = ".jpg", "image/jpeg", []string{"-q:v", "2"}
	} else {
		quality = []string{"-compression_level", "9"}
	}
	variantID := uuid.New()
	variantKey := VariantKey(assetID, variantID, extension)
	final, err := p.service.storage.Path(variantKey)
	if err != nil {
		return err
	}
	if err = os.MkdirAll(filepath.Dir(final), 0o750); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(final), ".image-*"+extension)
	if err != nil {
		return err
	}
	tmpPath := tmp.Name()
	_ = tmp.Close()
	defer os.Remove(tmpPath)
	committed := false
	defer func() {
		if !committed {
			_ = p.service.storage.Delete(variantKey)
		}
	}()
	maxWidth, maxHeight := displayImageBounds(width, height)
	filter := fmt.Sprintf("scale=w='min(%d,iw)':h='min(%d,ih)':force_original_aspect_ratio=decrease:flags=lanczos", maxWidth, maxHeight)
	args := []string{"-nostdin", "-v", "error", "-protocol_whitelist", "file,pipe", "-i", source, "-frames:v", "1", "-vf", filter, "-map_metadata", "-1"}
	args = append(args, quality...)
	args = append(args, "-y", tmpPath)
	cmdCtx, cancel := context.WithTimeout(ctx, 5*time.Minute)
	defer cancel()
	if output, err := exec.CommandContext(cmdCtx, p.service.cfg.FFmpegPath, args...).CombinedOutput(); err != nil {
		return fmt.Errorf("scale image for screens: %w: %s", err, truncateOutput(output))
	}
	file, err := os.Open(tmpPath)
	if err != nil {
		return err
	}
	scaled, err := InspectImage(file)
	_ = file.Close()
	if err != nil {
		return fmt.Errorf("inspect scaled image: %w", err)
	}
	if err = os.Rename(tmpPath, final); err != nil {
		return err
	}
	size, sum, err := fileHash(final)
	if err != nil {
		return err
	}
	var oldKey string
	_ = p.service.db.QueryRow(ctx, `SELECT storage_key FROM asset_variants WHERE asset_id=$1 AND kind='playback'`, assetID).Scan(&oldKey)
	_, err = p.service.db.Exec(ctx, `INSERT INTO asset_variants(id,asset_id,kind,storage_provider,storage_key,mime_type,file_size,sha256,width,height,player_compatible)VALUES($1,$2,'playback','local',$3,$4,$5,$6,$7,$8,TRUE) ON CONFLICT(asset_id,kind)DO UPDATE SET storage_key=EXCLUDED.storage_key,mime_type=EXCLUDED.mime_type,file_size=EXCLUDED.file_size,sha256=EXCLUDED.sha256,width=EXCLUDED.width,height=EXCLUDED.height,player_compatible=TRUE,deleted_at=NULL`, variantID, assetID, variantKey, outputMIME, size, sum, scaled.Width, scaled.Height)
	if err != nil {
		return err
	}
	committed = true
	if oldKey != "" && oldKey != variantKey {
		_ = p.service.storage.Delete(oldKey)
	}
	// Screens already showing the full-size original switch to the variant.
	if p.service.invalidator != nil {
		if err := p.service.invalidator.AssetChanged(ctx, assetID, "media.image_optimized"); err != nil {
			return fmt.Errorf("invalidate manifests for scaled image: %w", err)
		}
	}
	return nil
}

func truncateOutput(output []byte) string {
	if len(output) > 400 {
		output = output[:400]
	}
	return string(output)
}
