import { api } from "./links";

export async function getStars(): Promise<number | null> {
  try {
    const res = await fetch(api, { next: { revalidate: 120 }, signal: AbortSignal.timeout(4000) });
    if (!res.ok) return null;
    const { stargazers_count } = await res.json();
    return Number.isInteger(stargazers_count) && stargazers_count >= 0 ? stargazers_count : null;
  } catch {
    return null;
  }
}
