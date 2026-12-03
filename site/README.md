# Project page

The GenieTerm 2.0 product page is static HTML, CSS, and JavaScript published from `site/` to GitHub Pages.

The workspace and port-forwarding views use sample host and project data. The port panel is rendered by the app’s native `ForwardEditor`.

## Preview

```sh
python3 -m http.server 58764 --bind 127.0.0.1 --directory site
```

## Verification

```sh
npm run site:verify
```

`scripts/verify-site.mjs` serves `site/` locally and runs Playwright across desktop (`1440×1100`), narrow (`768×1024`), mobile (`390×844`), and compact (`320×740`) viewports, checking appearance toggles, view tabs, horizontal overflow, no-JavaScript fallbacks, and GitHub release asset hydration. Screenshots are saved to `artifacts/site-qa/`.
