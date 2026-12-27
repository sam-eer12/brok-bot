import { api, release } from "./links";

const archives = [
  "Brok-Bot-macOS-arm64.dmg",
  "Brok-Bot-macOS-arm64.zip",
  "Brok-Bot-macOS-universal.zip",
];

type ReleaseAsset = { name: string; state: string; size: number };

export async function latestRelease(): Promise<{ version: string; download: string }> {
  try {
    const response = await fetch(`${api}/releases/latest`, {
      next: { revalidate: 300 },
      signal: AbortSignal.timeout(4000),
    });
    if (response.ok) {
      const { tag_name, assets } = await response.json();
      if (typeof tag_name === "string" && tag_name.trim()) {
        const archive = archives.find(name => Array.isArray(assets) && assets.some(
          (asset: ReleaseAsset) => asset.name === name && asset.state === "uploaded" && asset.size > 0,
        ));
        return { version: tag_name, download: archive ? `${release}/download/${archive}` : release };
      }
    }
  } catch {
    // Do not block the download on a GitHub timeout.
  }
  return { version: "Latest release", download: release };
}
