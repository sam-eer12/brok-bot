import assert from "node:assert/strict";

const base = new URL(process.argv[2] || "http://localhost:3000");
const origin = new URL(process.env.SITE_URL || base).origin;
const release = "https://github.com/sam-eer12/brok-bot/releases/latest";
const downloads = [
  "Brok-Bot-macOS-arm64.dmg",
  "Brok-Bot-macOS-arm64.zip",
  "Brok-Bot-macOS-universal.zip",
].map(asset => `${release}/download/${asset}`);
const download = process.env.RELEASE_ASSET && `${release}/download/${process.env.RELEASE_ASSET}`;
const homebrew = [
  "brew tap sam-eer12/brok-bot https://github.com/sam-eer12/brok-bot",
  "brew install --cask sam-eer12/brok-bot/brok-bot",
  "brew upgrade --cask sam-eer12/brok-bot/brok-bot",
];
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

const starsResponse = await fetch(new URL("/api/stars", base));
const { count } = await starsResponse.json();
if (starsResponse.ok) {
  assert.ok(Number.isInteger(count) && count >= 0, "Invalid GitHub star count");
} else {
  assert.equal(starsResponse.status, 503);
  assert.equal(count, null);
  assert.ok(!process.env.RELEASE_TAG, "GitHub star count unavailable in online release check");
}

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
  if (starsResponse.ok && process.env.RELEASE_TAG) {
    assert.ok(html.includes('<span class="sr-only"> stars</span>'), `Missing star count on ${path}`);
  }
  if (path === "/" || path === "/setup") {
    const selected = download || downloads.find(url => html.includes(`href="${url}"`)) || release;
    assert.equal(html.split(`<a class="btn primary" href="${selected}"`).length - 1, path === "/" ? 2 : 1);
    if (process.env.RELEASE_TAG) assert.ok(html.includes(process.env.RELEASE_TAG), "Missing latest tag on " + path);
  }
  if (path === "/") {
    assert.ok(html.includes(`href="${release}" class="release"`), "What’s new");
    assert.ok(html.includes('href="/setup#homebrew"'), "Homebrew setup link");
  }
  if (path === "/setup") {
    for (const command of homebrew) assert.ok(html.includes(command), `Missing ${command}`);
  }
  console.log("Checked", path);
}
