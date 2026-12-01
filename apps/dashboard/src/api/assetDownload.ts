/** Media files that can be saved from Studio: uploaded images and videos. */
export function canDownloadAsset(asset: { type: string }) {
  return asset.type === "image" || asset.type === "video";
}

export function assetDownloadUrl(assetId: string) {
  return `/api/v1/assets/${assetId}/download`;
}

/**
 * Saves several files one after another. The server names each download
 * (Content-Disposition), so the original file names are kept. A short pause
 * between files keeps browsers from dropping all but the first.
 */
export async function downloadAssets(assetIds: string[], pauseMillis = 600) {
  for (const [index, assetId] of assetIds.entries()) {
    if (index > 0)
      await new Promise((resolve) => window.setTimeout(resolve, pauseMillis));
    const link = document.createElement("a");
    link.href = assetDownloadUrl(assetId);
    link.download = "";
    link.rel = "noopener";
    document.body.appendChild(link);
    link.click();
    link.remove();
  }
}
