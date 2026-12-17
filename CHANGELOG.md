# Changelog

All notable changes to this project are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to the version number in `AppScope/app.json5`.

## [1.0.1] — 2026-12-18

First public snapshot of the HarmonyOS NEXT port of funePLAY (`funeplayer`).

### Added

- **App shell & rendering**
  - Stage-model UIAbility entry (`entryability/`) hosting a single ArkUI root page with a per-frame render loop.
  - Custom canvas-drawn UI with a page stack, touch/gesture layers and 60/120 Hz idle pacing.
  - Own text layout engine: bidi, line breaking, grapheme clusters, glyph runs, font coverage tables and pinyin-initial indexing.
- **Home & Quickplay**
  - Large-type Zune-style home menu: Music, Playlists, History, Pictures, Settings.
  - Quickplay side panel with now playing, pins, history and new items.
- **Library**
  - Albums, artists, playlists, songs, genres and folders; search, favorites, recent history.
  - Recursive folder import through the system file picker.
  - `.m3u` / `.m3u8` playlist import and parsing.
  - ID3 / FLAC metadata reading.
- **Now Playing**
  - Cover-flow and split layouts, blurred-cover backdrop, queue sheet, volume HUD and custom status bar.
  - Synchronized lyrics view with offset editing.
- **Motion & transitions**
  - Ported page-move curves, Now Playing morph, press bounce, inertia scrolling and edge gestures.
  - In-app motion parity self-check covering curves, envelopes, page transitions and scrolling.
- **Screensaver / MV**
  - 15 text-and-cover scenes with glyph-level arrangement, collision solving, scene transitions and a shared MV stage (cover wall / pixel grid / large lyrics).
- **Artist pages**
  - Artist portrait backdrop from four artwork sources with credits, per-source switches and caching.
  - Album glow tiles, letter index and artist ring navigation.
- **Lyrics**
  - Local lyrics: embedded ID3v2 USLT, FLAC VORBIS_COMMENT, MP4 `©lyr`, and sidecar `.lrc`.
  - Online lyrics: LRCLIB and NetEase lookup with source ordering and a local cache.
  - Per-track lyrics offset persistence.
- **Settings & sound**
  - Persistent Sound, Library, Display, Output and Power settings; playback prefs (play-through, resume) and sleep timer.
  - 10-band EQ engine with presets, APO import/export, and EQ applied to the audio stream.
- **Playback**
  - Playback through the HarmonyOS system player (`AVPlayer`) with a background playback service.
- **Online services (experimental)**
  - Artist artwork lookup, ListenBrainz scrobbling module; Last.fm pending credentials.
- **Project docs**
  - English and Chinese README, architecture notes, build guide, roadmap, development log, contributing guide, issue and PR templates.

### Known limitations

- The upstream funeOS audio engine (USB DAC direct output, DSD over DoP, APE / DSF / DFF / CUE decoding, exclusive sample-rate, full DSP chain) is not yet ported.
- Lock-screen / media-island media session (AVSession) is not implemented yet.
- Last.fm scrobbling requires a private API key and is not wired up.
- The Android launcher side of funePLAY (app list, "set as home") is out of scope for this port.