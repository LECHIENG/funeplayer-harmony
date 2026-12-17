# Architecture

This document gives a map of how the HarmonyOS NEXT port is put together. It is written for contributors who want to find the right file quickly.

## Big picture

```
entryability/EntryAbility  ──▶  pages/Index.ets  (root page + per-frame loop)
                                     │
        ┌────────────────────────────┼─────────────────────────────┐
        ▼                            ▼                             ▼
   UI & rendering             State & data                   Platform I/O
   kit/home, kit/np,          kit/library, kit/play,         kit/api, kit/play/Audio,
   kit/screens, kit/overlay,  settings/, eq/, lyrics/,       online/, live/
   kit/quickplay, kit/saver,  kit/play/PlayStore,
   kit/motion, kit/text       kit/play/SoundStore
```

The app is a single ArkUI page (`pages/Index.ets`) that owns a frame loop. Almost everything visible is drawn on ArkUI `Canvas` surfaces by renderers in `kit/*`; the framework handles windowing, lifecycle, input delivery and platform services.

## Rendering and layout

- **`pages/Index.ets`** — page host and frame loop: advances animations, drives the active screen painters, routes touch events, syncs settings and schedules redraws.
- **`kit/np/`** — Now Playing: model, layout, paint, input, lyrics drawing and transitions.
- **`kit/screens/`** — library and system screens: `music/` (hub, album, artist, lists, search, now playing, queue, settings, overlays), `eq/`, `saver/` and `host/`.
- **`kit/home/`**, **`kit/quickplay/`**, **`kit/overlay/`** — home shell, Quickplay side panel and overlays (menus, dialogs, HUDs).
- **`kit/text/`** + **`gen/`** — text engine: bidi, line breaking, grapheme clusters, glyph runs and drawing; generated glyph tables, font coverage and metrics for the bundled fonts.
- **`kit/art/`** — cover-art loading, decoding and caching.

UI coordinates and font metrics follow the upstream funePLAY layout so the same px values reproduce the same look on HarmonyOS.

## Motion and input

- **`kit/motion/`** — `Curves.ets`, `PageMove.ets`, `VariantMotion.ets`, `Motion.ets`, overlay frames. `MotionParity.ets` runs a built-in self-check of curve endpoints and envelopes at startup.
- **`kit/touch/`** — gesture recognition and touch routing (tap, long-press, drag, fling, edge gestures).
- **`kit/scrub/`** — scrubber/seek interactions.

## State, storage and settings

- **`settings/`** — `SettingsModel.ets` describes settings rows and navigation; `Look.ets` holds display/look preferences; `RangeAdjust.ets` handles slider-style adjustments.
- **`kit/library/`** — `LocalLibrary.ets` (library store), `Meta.ets` (ID3/FLAC metadata), `Picker.ets` (system file picker bridge), `FolderScan.ets` (recursive folder import), `M3u.ets` (playlist import), `LocalLyrics.ets`, `Store.ets`, `QueueView.ets`.
- **`lyrics/`** — `LyricsOffsetStore.ets` persists per-track lyrics offsets.
- **`eq/`** — `EqEngine.ets` (10-band EQ, presets, APO import/export) and its bridge to the audio path.
- **`settings` / `kit/play` stores** — JSON state files written atomically into the app sandbox (sound settings, playback prefs, queue/position, lyric sources, and so on).

## Playback and audio

- **`kit/play/`** — `Player.ets` / `Engine.ets` orchestrate playback; `Audio.ets` and `SoundOut.ets` talk to system audio; `PcmSink.ets` / `RendererSink.ets` form the PCM output and EQ path; `Cover.ets` exposes current-track artwork; `SoundStore.ets`, `PlayStore.ets` persist state. `Session.ets` is the reserved slot for a media session.
- **`live/`** — `LiveSessionService.ets` is the background playback service (continuous playback while the app is in the background).
- **`entry/src/main/cpp/`** — `audioprobe` NAPI module used to inspect audio device capabilities from ArkTS.

## Online services

- **`online/Http.ets`** — small HTTP helper.
- **`online/Lrclib.ets`**, **`LyricSources.ets`**, **`LyricCache.ets`** — LRCLIB and NetEase lyrics providers, ordered chain, cache.
- **`online/ArtistPhoto.ets`** — artist artwork from multiple sources with credits and per-source switches.
- **`online/Scrobble.ets`** — ListenBrainz / Last.fm scrobbling (WIP).

Network access is optional: with no network the app falls back to local metadata and embedded/sidecar lyrics.

## Screensaver / MV

- **`kit/saver/`** — `SaverSpecs.ets` (scene table), `Saver.ets` (scene scheduler), `SaverGround.ets` (ground/meta phases), `SaverWords.ets` (word feed), `SaverLay.ets` (tile slots), `mv/` (shared MV stage: clock, plan, pose, exposure, FX).
- **`stack/StackSaver.ets`** — saver screens stacked over the page content.

The same MV stage is borrowed by the artist page when the lyrics style is set to MV.

## Design conventions

- Files speak the upstream vocabulary (screen names, settings groups) so behaviour can be compared one-to-one with funePLAY.
- Rendering code avoids per-frame allocations where practical; hot paths keep scratch buffers in module scope.
- No dependency on third-party UI kits; all platform access goes through `kit/api/` and the `online/` helpers.