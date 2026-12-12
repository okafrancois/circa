# Circa website

Vercel serves this directory directly, with no build step. The home page, changelog and release pages share the same local fonts, colors and artwork. The project root on Vercel is `web`. Keep the deployment filter, caching, security headers and nightly redirect in `vercel.json`.

## Home page

- The opening and demo gallery use `assets/opening.css`. The lake fades into the header background beside the title or below it on narrow screens. The three previews link to the live examples below the opening.
- Edit `index.html` for the English copy and the French translations in `data-fr`, `data-fr-label` and `data-fr-alt`. The browser language sets the default. The footer links use `?lang=fr` and `?lang=en`.
- Keep import wording and trademark attribution in `copy/reference.json`. The shared `assets/site.js` loads those strings as plain text over HTTP. Opening the page from disk uses generic import copy.
- `assets/clock.js` reads local time before first paint. Day starts at 07:00, dusk at 18:00 and night at 21:00. The clock resyncs on tab return. The site has no appearance control or location lookup.
- `assets/reflections.js` draws the water and sky only while the scene is visible. The opening reuses the rising half of the coastal path over four seconds. Below the gallery, scrolling projects the scene into the live Home tab. Reduced motion keeps the painting static and disables the moving camera and circular transition. Artwork lives in `assets/bay/`.
- `assets/motion.js` uses the Web Animations API for sidebar springs, the CLI pointer, the example conversation and Peek. The footer plays the matching local SVG signature once. Test the entire path in both directions and with reduced motion enabled.
- `assets/preview-model.js` manages the tabs, history and recently closed tabs for each Space in page memory. `assets/landing.js` renders the demo, including the editable Bézier example. Run `node --test scripts/test_web_preview.mjs` from the repository root.
- A submitted public HTTPS address loads directly in a sandboxed iframe with no referrer. Sites can disallow framing, so keep the separate-tab link available. Searches filter the demo first. Only the explicit web search link sends a query to the search provider. The demo has no URL proxy or profile storage.
- `assets/showcase.js` plays scripted CLI and assistant examples. Use the command syntax from `docs/cli-control-usage.md` and keep the sample output abbreviated. The examples never invoke a shell or a model. Check all three scenarios, replay, provider choices and prompts in both languages. Reduced motion starts playback paused.
- The initial page requests optional stable version metadata from GitHub. Both download buttons link directly to the latest stable `Circa.dmg` and keep working without the API.

## Release pages

Edit `release/notes/` or `scripts/templates/changelog.html` at the repository root. The generator produces the index, version pages and Atom feed. Commit the generated output with the source changes.

```sh
python3 scripts/changelog.py build
python3 scripts/changelog.py check
python3 -m unittest discover -s scripts -p 'test_changelog.py'
```

The native update card links to `/changelog#vX.Y.Z`. Preserve these anchors. Version pages also expose section anchors such as `#faster` for direct links to measurements. Release text stays in its published language. Search runs locally, and channel filters work without JavaScript.
