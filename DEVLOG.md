# Development log

A short, public log of how the HarmonyOS NEXT port of funePLAY came together. Entries are grouped by the day the work landed; the private working repository has the full commit-level history.

## 2026-12-09 — Day 1: project bootstrap and the first screens

- Created the HarmonyOS NEXT project (Stage model, ArkTS, SDK 26.0.0) and the `entry` module.
- Started the custom canvas rendering foundation: `Index.ets` frame loop, page host, touch handling.
- Ported the first page-move curves and motion primitives (`kit/motion`).
- Laid down the text engine skeleton: bidi, grapheme clusters, glyph runs and font metrics (`kit/text`, `gen/`).
- Background playback service skeleton (`live/`).

## 2026-12-10 — Library screens and text typography

- Built the library screens: music hub, album, artists, playlists, songs, genres, search.
- Filled in font coverage tables, line-breaking rules and the pinyin initial index used by fast scrolling.

## 2026-12-11 — Now Playing and gestures

- Now Playing layout, cover flow, backdrop, and the gesture/interaction layer.
- Queue view and the shared cover loader.

## 2026-12-12 — Settings, EQ and lyrics foundations

- Added persistent settings models (look / sound / library) and the settings screens.
- Added the 10-band EQ engine and presets, plus lyrics stores (offset persistence and caching).
- Added the first screensaver screen shell (`kit/screens/saver`).

## 2026-12-13 — Screen stack work

- Structural work on the screen stack and shared page containers (`stack/`).

## 2026-12-16 — Screensaver, local library and online services

- Screensaver / MV engine brought to feature parity with the upstream scenes: 90-entry scene table, 15 scenes, glyph-level layout and collision solver, title/lyrics feed, tile slots, cover-pixel MV, full-screen mode and lyrics scene.
- Artist page completed: portrait backdrop, album glow tiles, letter index and artist ring.
- Settings completed: sound block wired to playback, prefs persistence (sound / play state / resume), EQ on the audio stream, playback through-the-queue and restore.
- Local library: recursive folder scanning, `.m3u` / `.m3u8` playlists, embedded and sidecar lyrics.
- Online: LRCLIB lyrics (verified against the live network), NetEase as a second source with source ordering, lyrics cache, artist artwork from four sources, ListenBrainz module.

## 2026-12-17 — Motion parity and final polish for the snapshot

- Ported the remaining motion/gesture edge cases and added in-app motion parity checks.
- Fixed visual metrics (font baselines, text centering) against the upstream reference.

## 2026-12-18 — Public snapshot v1.0.1

- Sanitised the tree for publication: removed internal docs/tooling/signing material, kept app sources and resources.
- Wrote the English and Chinese README, docs, issue templates, and published the first public tag and GitHub Release.

## What's next

See [ROADMAP.md](ROADMAP.md). The immediate next milestone is the AVSession media session, followed by the remaining custom audio pipeline work.