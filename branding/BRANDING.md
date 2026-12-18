# AppScope — Branding

<img src="wordmark-light.png" alt="AppScope" width="380">

AppScope is an internal tool owned by **Platform Engineering** (a placeholder; set your own organization name).

## Names

| Use | Text |
|---|---|
| Product name | **AppScope** (first mention); **AppScope** after that |
| App bundle | `AppScope.app`, shown as "AppScope" |
| Command | `appscope` |
| Owner line | Platform Engineering |
| Tagline | Process inspector for macOS |

The built-in defaults live in one place: `Sources/AppScopeKit/Version.swift` (`AppScope.defaultProductName`, `.defaultOrganization`, `.preferencesDomain`). To change them on a running install without rebuilding, see [Changing the branding](#changing-the-branding). The CLI, the app, exports and evidence manifests all use the result.

## Changing the branding

No rebuild needed. Change it in the app (**Settings › Branding** and **Settings › Appearance**), with `appscope config`, or for every Mac with MDM. The app picks up changes within 2 seconds, including ones made from Terminal.

| Setting | `appscope config` | Preferences key | Default |
|---|---|---|---|
| Product name | `brand.name` | `BrandProductName` | AppScope |
| Owner line | `brand.org` | `BrandOrganization` | Platform Engineering |
| Brand bar label | `brand.label` (`none` hides it) | `BrandLabel` | Internal tool |
| Brand color | `brand.color` | `BrandPrimaryColor` | `#1E3A5F` |
| Accent color | `brand.accent` | `BrandAccentColor` | `#E8590C` |
| Logo image | `brand.logo` (PNG, PDF, JPEG, SVG) | `BrandLogoPath` | built-in mark |
| Appearance | `appearance` (`system`, `light`, `dark`) | `Appearance` | system |

```bash
appscope config                               # every setting and where it comes from
appscope config brand.name "Acme AppScope"
appscope config brand.color "#1A5276"
appscope config appearance dark
appscope config brand.color --reset          # one back to default
appscope config --reset-branding              # all back to the built-in defaults
```

The product name and owner line also go into exports, evidence manifests and the CLI's help, so a rebrand carries through to everything AppScope produces. Text on the brand bar switches between white and black automatically so it stays readable on light brand colors.

**For every Mac (MDM):** deploy a configuration profile with a Custom Settings / Application & Custom Settings payload for the preferences domain `com.example.appscope` (`AppScope.preferencesDomain`, still a placeholder) containing any of the keys above. Managed values win, show as "Set by your organization" in the app, and can't be changed with `appscope config`.

```xml
<key>BrandProductName</key>   <string>Acme AppScope</string>
<key>BrandOrganization</key>  <string>Acme Platform Engineering</string>
<key>BrandLabel</key>         <string>Internal tool</string>
<key>BrandPrimaryColor</key>  <string>#1E3A5F</string>
<key>BrandAccentColor</key>   <string>#E8590C</string>
<key>Appearance</key>         <string>system</string>
<key>CapturesDirectory</key>  <string>/Users/Shared/AppScope/Captures</string>
```

The app icon (Dock, Finder) is fixed at build time: change it with `make-brand.swift` and `make brand`.

## The mark

<img src="icon-1024.png" alt="App icon" width="128"> <img src="glyph-512.png" alt="Mark" width="128">

A magnifying lens over a list of process rows, one row in accent orange: *look inside a running app*. The orange row is the same "selected" signal as the app's orange tab underline.

| File | Use |
|---|---|
| `AppIcon.icns`, `AppIcon.iconset/` | The app icon (built into `AppScope.app` by `make app`) |
| `icon-1024.png`, `icon.svg` | The icon for documents and slides |
| `glyph.svg` | The mark alone, white, for brand-blue backgrounds (the app's brand bar) |
| `glyph-mono.svg` | The mark alone, brand blue, for white backgrounds |
| `wordmark-dark.svg/.png` | Mark + name on a brand-blue card with the red rule |
| `wordmark-light.svg/.png` | Mark + name for white backgrounds (README, documents) |

All of it is drawn by `make-brand.swift` from one set of shapes; run `make brand` after changing it. The app draws the same mark in code (`BrandMark` in `Sources/AppScopeApp/Theme.swift`); keep the two in step.

**Do:** keep clear space around the mark of at least the height of one process row; use it at 16 px or larger.
**Don't:** recolor it (other than white or brand blue for the lines), rotate it, stretch it, add effects, or put it on busy backgrounds.

## Colors

| Token | Hex | Used for |
|---|---|---|
| brand blue | `#1E3A5F` | Brand bar, wordmark, icon tile |
| Icon gradient | `#1A5CC8` → `#072A6B` | Icon tile only |
| accent orange | `#E8590C` | Brand bar rule, selected tab, the mark's selected row. An accent only, never for text. |
| OK / warn / fail | `#3FB950` / `#D29922` / `#F85149` | Check results and log levels |

The rest of the app uses standard macOS colors, so it follows light and dark mode and data stays readable. brand blue on a dark background has too little contrast for text or links.

## Type

Helvetica Neue (Helvetica, then Arial as fallbacks) for the brand bar, footer and wordmark: **AppScope** in bold. The app's own interface uses the system font (SF Pro), and SF Mono for paths, PIDs and log lines.

## Third-party logos

**Not used.** The AppScope mark is original. Don't combine it with, or reshape it to resemble, another organization's logo. If your organization wants its own logo in the app, set it with `brand.logo` and keep it separate from the AppScope mark.

## Before wider release

- [ ] Owning organization name (`AppScope.organization`)
- [ ] Bundle identifier and preferences domain (`com.example.appscope` is a placeholder)
- [ ] Software release approval and licence text for your organization
- [ ] Whether exported evidence needs an organizational header or marking
- [ ] Review of the AppScope mark and name
