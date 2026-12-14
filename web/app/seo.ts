import type { Metadata } from "next";
import { headers } from "next/headers";

export const paths = ["/", "/setup", "/developer", "/privacy", "/terms"] as const;

export async function siteOrigin() {
  const configured = process.env.SITE_URL || process.env.VERCEL_PROJECT_PRODUCTION_URL;
  if (configured) {
    const url = new URL(configured.includes("://") ? configured : `https://${configured}`);
    if (!/^https?:$/.test(url.protocol) || url.pathname !== "/" || url.search || url.hash || url.username || url.password) {
      throw new Error("SITE_URL must be the public HTTP(S) origin of the website");
    }
    return url.origin;
  }

  // Keep local previews usable before the public domain is configured.
  const request = await headers();
  const host = request.get("host");
  if (!host || !/^(?:[a-z0-9.-]+|\[[a-f0-9:]+\])(?::\d+)?$/i.test(host)) {
    throw new Error("Invalid website host");
  }
  const local = /^(localhost|127\.0\.0\.1|\[::1\])(:|$)/i.test(host);
  return new URL(`${local ? "http" : "https"}://${host}`).origin;
}

export async function pageMetadata(path: typeof paths[number], title: string, description: string): Promise<Metadata> {
  const origin = await siteOrigin();
  const url = new URL(path, origin).href;
  const image = {
    url: `${origin}/brok-bot.png`,
    width: 1200,
    height: 630,
    alt: "Brok Bot — Your AI team, on your Mac. A pixel-art bot on a retro Mac.",
  };
  return {
    title,
    description,
    alternates: { canonical: url },
    openGraph: { type: "website", siteName: "Brok Bot", url, title, description, images: [image] },
    twitter: { card: "summary_large_image", title, description, images: [image] },
  };
}
