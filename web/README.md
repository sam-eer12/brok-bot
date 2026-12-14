# Brok Bot landing page

Run the site from this folder with Node.js 22 or newer.

```sh
npm ci
npm run dev
```

Open http://localhost:3000. For a production check, run `npm run typecheck`, `npm run build`, and `npm start`. Use this folder as the project root on a Next.js host.

## Releases and website deployment

The macOS Release workflow publishes `Brok-Bot-macOS-arm64.dmg`. Keep that asset name stable. The download and release notes links in `app/links.ts` use GitHub’s latest release redirects. The home page and setup guide fetch the current tag from GitHub with a five-minute revalidation interval. If GitHub is unavailable, the label reads “Latest release” and both links still work.

`.github/workflows/website.yml` runs after a successful Release workflow, a manually published release, a push affecting the website on `main`, or a manual run. It checks the latest DMG, builds the production site from `main`, and tests the release links, version, metadata, sitemap, robots file, and thumbnail before requesting deployment.

1. Configure your Next.js host to deploy the `web` directory from `main`. Set `SITE_URL` to the public origin with HTTPS, without a path. The site can also use `VERCEL_PROJECT_PRODUCTION_URL`. With neither set it uses the request host.
2. Add the same `SITE_URL` as a GitHub Actions repository variable to test that domain in CI. The fallback domain ending in `.example` is only used in the test build.
3. To trigger a host rebuild from Actions, store the host’s production HTTPS POST deploy hook as the repository secret `WEB_DEPLOY_HOOK`. The hook must target `main`. Disable duplicate push deployments on the host if you want only checked builds to trigger deployment. If the secret is absent, the workflow runs the checks and skips the hook. The deployed site follows new releases independently.

To check a running server, run `node scripts/check-site.mjs http://localhost:3000`. If you built with a custom domain, supply the same `SITE_URL` when running the check. Set `RELEASE_TAG` to also verify the displayed version.

## Maintenance

- Add new public routes to `app/seo.ts` and the smoke test. Use `pageMetadata` for each route’s canonical URL, title, description, and sharing tags. The 1200 × 630 share image lives at `public/brok-bot.png`.
- The header reads the public GitHub star count at render time with a 10-minute revalidation interval. If GitHub is unreachable during rendering, the browser retries once and keeps a working repository link on failure. No API key is required.
- The product tour uses macOS preview captures in `public/`. Scene descriptions and image names are in `app/tour.tsx`.
- The illustrations use SVG and canvas. They respect the reduced-motion preference.
- The terms, privacy policy and developer profile live at `/terms`, `/privacy` and `/developer`. Review the policy text if the hosting provider, analytics, or app data flows change.
- The footer at `/#download` uses a single canvas for the rotating text and a static SVG edge. The animation stops when the footer is outside the viewport or reduced motion is enabled.
