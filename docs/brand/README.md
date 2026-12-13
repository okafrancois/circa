# Circa design rules

Start with the surface you are changing. Use the assets in this checkout. Archived concepts, exported mockups and previous icons are historical material. A new visual direction needs explicit approval.

| Surface | Use | Keep out |
| --- | --- | --- |
| Site, social artwork and repository banners | Grain, rounded headlands, the winding inlet and a single sun or moon | Metallic finishes, glossy glass, hard stripes and extra foreground banks |
| macOS window, sidebar, address field and settings | System type, semantic colors, native focus rings and existing controls | A site-wide blue tint, decorative scenery and marketing fonts |
| App icon, welcome and small interface marks | The approved variant for that size and appearance | A scaled screenshot, a retyped logo or a recolored Dock icon |
| Interactive browser on the site | The same visual hierarchy as the Mac, with independent Space colors | A static screenshot in place of working controls |

## Artwork

- [Day wordmark](../../web/assets/bay/circa.svg) and [night wordmark](../../web/assets/bay/circa-night.svg) use a 370 × 100 view box. Preserve the proportions and lowercase lettering. Leave at least a quarter of the symbol width clear on every side. Use the full lockup at 104 px or wider.
- Use the [standalone mark](../../web/assets/bay/mark.svg) for a monochrome control. For 16–24 px browser icons, use the simplified [day](../../web/assets/favicon.svg) and [night](../../web/assets/favicon-night.svg) drawings. Keep SVG, root PNG, ICO and touch icon exports in sync. Version changed URLs in the homepage and the changelog templates.
- Repository banners use [day](../media/circa-day.jpg) and [night](../media/circa-night.jpg). On social profiles use the symbol for the avatar and keep the sun clear of profile-photo crops. Never publish from a design task alone.

## macOS

Follow the Mac appearance and the system accent. Use AppKit text styles, label, separator and background colors. Check light, dark and increased contrast. System focus, selection and user-chosen Space colors may be blue.

- Start with the [interface mark](../../native/Sources/Orbit/Theme/OrbitInterfaceMark.swift). Small marks inherit their local ink. The welcome mark keeps a warm sun. Day and Night app icons and older saved choices follow the [packaging rules](../../native/OrbitChromium/App/Branding/README.md).
- Offer a one-click skip to a focused new tab. The guided path offers import, first-Space favorites and sync, then an offline AI example. Keep command-line access behind its own consent, even with AI enabled. Restore existing sessions and respect external URLs.
- The first Space is neutral. Switching, editing, reopening and upgrading must preserve custom names, icons, themes and tabs. Never overwrite an existing preference to refresh the brand.
- Localize user-facing strings with `uiText`. Preserve the technical identifiers used for signing, updates, storage and migration.

## Website

[landing.css](../../web/assets/landing.css) owns the sRGB palette and type. Use its semantic variables for text, surfaces, rules and actions. DM Sans is the main face, DM Mono is for technical details, and system type is used for browser controls. Keep the existing editorial samples local to the demo.

| Device time | Sky | Artwork tokens | Signature |
| --- | --- | --- | --- |
| 07:00–17:59 | Day | ink, coast, paper, sun | Day |
| 18:00–20:59 | Dusk | dusk-ink, dusk-canvas, sun | Day |
| 21:00–06:59 | Night | midnight, mist, foam, moon | Night |

[clock.js](../../web/assets/clock.js) sets the sky before first paint and updates the theme color and favicons. Keep the device clock as the only input. Do not add a location lookup, an OS theme override or a theme switch. This rule does not affect Space customization.

- Show the headline and actions immediately. Preserve the [original landscape](../../web/assets/bay/) and its grain. Keep the disc and water aligned with the same crop. The sky change uses 1.8 s and `cubic-bezier(0.36, 0, 0.64, 1)`.
- [reflections.js](../../web/assets/reflections.js) moves the landscape into the live tab. Keep perspective on the art. The title, download button, browser and its controls stay in normal scroll coordinates. Avoid scroll interception, scaling the browser or compensating for scroll with text transforms.
- [motion.js](../../web/assets/motion.js) shows actions in context. Stop offscreen work and respect reduced motion. Keep the preview operable without autoplay. Never replay a demo over someone's edits.
- Keep French and English copy in sync. Label simulations honestly. Describe what a person can do. Performance claims require a reproducible comparative measurement. Keep release history intact.

## Before handoff

1. Run `node --test tools/brand.test.mjs scripts/test_web_preview.mjs` from the root for the website. Follow [web/README.md](../../web/README.md) for generated pages.
2. Check both languages, narrow and desktop widths, all three skies and reduced motion. Scroll slowly in both directions, pause halfway, and check the join with the tab. Try keyboard focus, a URL, a Space edit and a round trip between Spaces.
3. For native edits, run the affected Swift suites plus `LocalizationTests`. The relevant suites include `WelcomeWindowTests`, `NativeSpaceThemeWindowTests` and `AppIconTests`. Follow [AGENTS.md](../../AGENTS.md) for synthetic runs and motion comparisons.
4. Record the affected states and any limits in the local lot note. Keep test captures, working files and private references outside the public tree.
