import type { MetadataRoute } from "next";
import { siteOrigin } from "./seo";

export default async function robots(): Promise<MetadataRoute.Robots> {
  return {
    rules: { userAgent: "*", allow: "/" },
    sitemap: `${await siteOrigin()}/sitemap.xml`,
  };
}
