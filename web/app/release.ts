import { api } from "./links";

// Both links still resolve through GitHub if the public API is unavailable.
export async function latestVersion(): Promise<string> {
  try {
    const response = await fetch(`${api}/releases/latest`, {
      next: { revalidate: 300 },
      signal: AbortSignal.timeout(4000),
    });
    if (response.ok) {
      const { tag_name } = await response.json();
      if (typeof tag_name === "string" && tag_name.trim()) return tag_name;
    }
  } catch {
    // Do not block the download on a GitHub timeout.
  }
  return "Latest release";
}
