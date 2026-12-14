import assert from "node:assert/strict";

const base = new URL(process.argv[2] || "http://localhost:3000");
const origin = new URL(process.env.SITE_URL || base).origin;
const release = "https://github.com/sam-eer12/brok-bot/releases/latest";
const download = release + "/download/Brok-Bot-macOS-arm64.dmg";
const thumbnail = "/brok-bot.png";

async function request(path) {
  const response = await fetch(new URL(path, base), { headers: { "User-Agent": "Twitterbot" } });
  assert.equal(response.status, 200, path);
  return response;
}

const robots = await (await request("/robots.txt")).text();
assert.ok(robots.includes("Allow: /") && robots.includes(`Sitemap: ${origin}/sitemap.xml`));
const sitemap = await (await request("/sitemap.xml")).text();
const png = Buffer.from(await (await request(thumbnail)).arrayBuffer());
assert.equal(png.toString("ascii", 1, 4), "PNG");
assert.equal(png.readUInt32BE(16), 1200);
assert.equal(png.readUInt32BE(20), 630);

for (const path of ["/", "/setup", "/developer", "/privacy", "/terms"]) {
  const html = await (await request(path)).text();
  assert.ok(sitemap.includes(`<loc>${origin}${path}</loc>`), path);
  assert.ok(html.includes(`rel="canonical" href="${origin}${path}"`), path);
  assert.match(html, /<title>[^<]*Brok Bot/);
  assert.match(html, /name="keywords" content="Brok Bot,/);
  for (const tag of ["og:image", "twitter:image"]) {
    assert.ok(html.includes(`"${tag}" content="${origin}${thumbnail}"`), tag);
  }
  assert.ok(html.includes(`href="${release}"`), "Release notes");
  if (path === "/" || path === "/setup") {
    assert.equal(html.split(`href="${download}"`).length - 1, path === "/" ? 2 : 1);
    if (process.env.RELEASE_TAG) assert.ok(html.includes(process.env.RELEASE_TAG), "Missing latest tag on " + path);
  }
  if (path === "/") assert.ok(html.includes(`href="${release}" class="release"`), "What’s new");
  console.log("Checked", path);
}
