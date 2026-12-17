# Zune Player for HarmonyOS NEXT

**English** | [简体中文](README.zh-CN.md)

![License: GPL-3.0-or-later](https://img.shields.io/badge/license-GPL--3.0--or--later-blue)
![Platform: HarmonyOS NEXT](https://img.shields.io/badge/platform-HarmonyOS%20NEXT%20%C2%B7%20API%2026-0A59F7)
![Language: ArkTS](https://img.shields.io/badge/language-ArkTS-3178C6)
![Status: alpha](https://img.shields.io/badge/status-public%20alpha-orange)

A native HarmonyOS NEXT port of [**funePLAY**](https://github.com/seilent/funePLAY) (formerly `funeplayer`) — the music player and Zune-style desktop UI for Android digital audio players.

This project re-implements the funePLAY interface and interaction model in **ArkTS / ArkUI**: a pixel-driven custom canvas UI, a hand-rolled text layout engine, per-frame animation timing, gesture layers, page-stack transitions, a screensaver / MV effects engine, and the library, playlist, lyrics, settings and EQ screens — wired to HarmonyOS system services (`@kit.MediaKit`, `@kit.AudioKit`, `@kit.CoreFileKit`).

> Working title. "Zune" is a trademark of Microsoft Corporation. This is an independent, unaffiliated fan port and is not endorsed by or affiliated with Microsoft.

## Screenshots

All screenshots are captured from a HarmonyOS NEXT build of the app (1140 × 2442).

| Home (Quickplay peeking on the left) | Quickplay panel | Library |
| :---: | :---: | :---: |
| <img src="docs/screenshots/home.png" width="230" alt="Home screen" /> | <img src="docs/screenshots/quickplay.png" width="230" alt="Quickplay panel" /> | <img src="docs/screenshots/library.png" width="230" alt="Library albums" /> |

## Highlights

- **Pixel-driven UI, rebuilt natively.** Custom ArkUI Canvas renderers (`kit/np`, `kit/screens`, `kit/overlay`, `kit/quickplay`) with a page stack, gesture layers and 60/120 Hz idle pacing.
- **Text & typography engine.** Own bidi / line-break / grapheme-cluster / glyph-run layout (`kit/text`, `gen/*`), pinyin-initial indexing, and bundled font coverage tables.
- **Home & Quickplay.** The large-type Zune-style home menu (music, playlists, history, pictures, settings) and the slide-in Quickplay panel (now playing, pins, history, new).
- **Library.** Albums, artists, playlists, songs, genres, folders, search, favorites, recent history and play queue. Folder import through the system file picker with recursive scanning, `.m3u` / `.m3u8` playlist import, and ID3 / FLAC metadata.
- **Now Playing.** Cover-flow and split layouts, blurred-cover backdrop, synchronized lyrics with offset editing, queue sheet, volume HUD and status bar.
- **Transitions & motion.** Ported page-move curves, Now Playing morph, press bounce, inertia scrolling and edge gestures — verified against the upstream curve behaviour with an in-app motion parity check.
- **Screensaver / MV effects.** 15 text-and-cover scenes with a glyph-level layout/collision solver, cover-pixel visualiser, and a shared MV stage also used by the artist page.
- **Artist pages.** Portrait background (four artwork sources with credits and per-source switches), album glow tiles, letter index, artist ring navigation.
- **Lyrics.** Embedded ID3v2 USLT / FLAC VORBIS_COMMENT / MP4 ©lyr lyrics, sidecar `.lrc` files, LRCLIB and NetEase lookup with source ordering and a local cache; per-track offset persistence.
- **Settings & sound.** Persistent Sound / Library / Display / Output / Power settings, a 10-band EQ engine with presets (APO import/export) and EQ applied to the audio stream; playback prefs (play-through, resume), sleep timer.
- **Audio.** Playback through the HarmonyOS system player (`AVPlayer`) with a background playback service.
- **Online services (experimental).** LRCLIB and NetEase lyrics, artist artwork lookup, ListenBrainz scrobbling; Last.fm is pending app credentials.

## Project status

This is the **first public snapshot (v1.0.1, December 2026)**, published as an alpha for review and contributions. It compiles against HarmonyOS SDK 26.0.0 and runs on a HarmonyOS NEXT phone; the modules listed under *Known limitations* are still work in progress.

### Known limitations / not yet ported

The sound layer is the big open item: the upstream funeOS engine features (USB DAC direct output, DSD over DoP, APE / DSF / DFF / CUE decoding, exclusive sample-rate control and the full funeOS DSP chain) are **not yet ported**. Playback currently goes through the HarmonyOS system player.

- [x] Persistent Settings / Sound / Library / Display preferences
- [x] Folder scanning and `.m3u` / `.m3u8` playlists
- [x] Local lyrics, LRCLIB + NetEase lyrics, lyrics offset, lyrics cache
- [x] 10-band EQ engine, presets and EQ on the audio stream
- [ ] Full custom audio pipeline for the remaining funeOS DSP features (crossfeed, tube, width post-processing still maturing)
- [ ] USB DAC output and exclusive sample rate
- [ ] DSD / DoP, APE / DSF / DFF / CUE support
- [ ] Lock-screen / media-island media session (AVSession)
- [ ] Last.fm scrobbling (needs a private API key; ListenBrainz integration is in progress)
- The Android launcher side of funePLAY (app list, "set as home") is **out of scope** — this port focuses on the music player.

See [ROADMAP.md](ROADMAP.md) for details and [CHANGELOG.md](CHANGELOG.md) / [DEVLOG.md](DEVLOG.md) for what has landed so far.

## Repository layout

```
AppScope/                 app-level config (bundle name, icon, label)
entry/src/main/ets/       ArkTS sources (~207 files)
  entryability/           UIAbility entry
  pages/Index.ets         root page / frame loop / page host
  kit/np/                 Now Playing: model, layout, paint, input, lyrics
  kit/screens/            library screens (music hub, album, artist, lists, search, settings, EQ)
  kit/home/               home shell (Music / Playlists / History / Settings)
  kit/quickplay/          quickplay side panel
  kit/library/            scanner, metadata, folder scan, m3u, local lyrics, store
  kit/play/               player session, queue, sound settings, playback persistence
  kit/motion/             transitions, curves, page moves
  kit/saver/              screensaver / MV effect drivers (incl. mv/)
  kit/text/, gen/         text layout engine, glyphs, font coverage, metrics
  kit/api/ , online/      platform service interfaces; LRCLIB / NetEase / artwork / scrobble
  eq/, lyrics/, settings/ EQ engine, lyric stores, settings persistence
  live/                   background playback service
entry/src/main/cpp/       NAPI native probe module (audioprobe)
entry/src/main/resources/ fonts, media, four ffmpeg-generated sample tracks
docs/                     architecture, building guide, screenshots
.github/                  issue templates, pull request template
```

## Requirements & build

- **DevEco Studio** with the HarmonyOS 6 / 7 SDK (compatible and target SDK `26.0.0`, `runtimeOS: HarmonyOS`).
- Open the project root in DevEco Studio, configure signing (Project Structure → Signing Configs; `build-profile.json5` references a local `signingConfig: 'default'` that is intentionally not committed), then build the `entry` module HAP.
- Native part: `entry/src/main/cpp/CMakeLists.txt` (arm64-v8a / x86_64).

Step-by-step instructions (CLI build, signing, installing with `hdc`) are in [docs/BUILDING.md](docs/BUILDING.md).

The app ships four short ffmpeg-generated sample tones (`entry/src/main/resources/rawfile/tracks/`) so that playback can be demonstrated on a fresh install without a music library.

## Contributing

Issues and pull requests are welcome — bug reports from real HarmonyOS devices are especially valuable. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first.

- Found a bug or a visual difference from funePLAY? Open an issue with the bug report template (device model, HarmonyOS version, steps, screenshot).
- Want to work on one of the roadmap items? Comment on the matching issue before starting.

## Credits & License

- **GPL-3.0-or-later.** See [LICENSE](LICENSE) and [NOTICE](NOTICE).
- Based on **funePLAY** (formerly funeplayer, <https://github.com/seilent/funePLAY>) and the **funekit** UI kit (<https://github.com/seilent/funekit>) by seilent, both GPL-3.0-or-later. This port reproduces the visual design and behaviour in ArkTS/ArkUI and is distributed under the same license.
- Fonts bundled under `entry/src/main/resources/rawfile/fonts` come from the upstream project (SIL Open Font License 1.1 and/or the terms under which upstream distributes them); see [NOTICE](NOTICE).
- "Zune" is a trademark of Microsoft Corporation. This project is not affiliated with or endorsed by Microsoft.