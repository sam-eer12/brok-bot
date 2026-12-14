import type { MetadataRoute } from "next";
import { paths, siteOrigin } from "./seo";

export default async function sitemap(): Promise<MetadataRoute.Sitemap> {
  const origin = await siteOrigin();
  return paths.map(path => ({ url: new URL(path, origin).href }));
}
