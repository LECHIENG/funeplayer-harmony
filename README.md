# Zune Player for HarmonyOS NEXT

A native HarmonyOS NEXT (API 26) port of [funeplayer](https://github.com/seilent/funeplayer) — the pixel-faithful launcher and music player for digital audio players, originally written for Android.

This project re-implements the funeplayer UI and interaction model in ArkTS / ArkUI — custom canvas drawing, per-frame animation timing, touch gestures, page stack transitions and a hand-rolled text layout engine — on top of HarmonyOS system services (`@kit.MediaKit`, `@kit.AudioKit`, `@kit.CoreFileKit`).

> Working title. "Zune" is a trademark of Microsoft; this project is an independent, unaffiliated fan port and not endorsed by or affiliated with Microsoft.

## Highlights

- **Pixel-driven UI, rebuilt natively**: custom ArkUI Canvas renderers (`kit/np`, `kit/screens`, `kit/overlay`, `kit/quickplay`) with a page stack, gesture layers and 60/120 Hz idle pacing.
- **Text & typography**: own bidi / line-break / grapheme-cluster / glyph-run engine (`kit/text`, `gen/*`), pinyin initial indexing, font coverage tables.
- **Library**: albums, artists, playlists, songs, genres, search, favorites, recent history, play queue, sleep timer; local scanner with metadata (ID3/FLAC), embedded and sidecar lyrics.
- **Now Playing**: cover-flow / split layouts, blurred cover backdrop, synchronized lyrics with offset editing, queue sheet, volume overlay, status bar.
- **Transitions & screensavers**: ported page move curves, Now Playing morph, screensaver/MV effects (`kit/motion`, `kit/saver`, `kit/np/NpPagePaint`).
- **Online services (work in progress)**: LRCLIB lyrics lookup, artist artwork lookup, ListenBrainz scrobbling; Last.fm pending credentials.
- **Audio**: playback through system `AVPlayer` with background playback service (`live/LiveSessionService`).

### Known limitations / Roadmap

The sound layer is the big open item — the original funeplayer's funeOS engine (USB DAC direct output, DSD over DoP, DSP EQ / crossfeed, exclusive sample-rate, APE/DSF/CUE decoding) is **not yet ported**; playback currently goes through the HarmonyOS system player.

- [ ] Custom audio pipeline (`AudioRenderer` + PCM/DSP) for EQ, crossfeed and other post-processing
- [ ] USB DAC output and exclusive sample-rate
- [ ] DSD / DoP, APE / DSF / DFF / CUE support
- [ ] Folder scanning and `.m3u` playlists
- [ ] Settings persistence
- [ ] Last.fm scrobbling (needs a private app key; ListenBrainz works)

## Repository layout

```
AppScope/                 app-level config (bundle name, icon, label)
entry/src/main/ets/       ArkTS sources
  entryability/           UIAbility entry
  pages/Index.ets         root page / page host
  kit/np/                 Now Playing: model, layout, paint, input, lyrics
  kit/screens/            library screens (music hub, album, artist, lists, settings)
  kit/home/               home shell (Music / Playlists / History / Settings)
  kit/quickplay/          quickplay side panel
  kit/library/            scanner, metadata, local lyrics, store
  kit/play/               player session & queue
  kit/motion/             transitions, curves, page moves
  kit/saver/              screensaver / MV effect drivers
  kit/text/, gen/         text layout engine, glyphs, font coverage, metrics
  kit/api/                interfaces around the platform services
entry/src/main/cpp/       NAPI native probe module (audioprobe)
entry/src/main/resources/ fonts, media, sample tracks, element strings
tools/ is not part of this repository snapshot (internal tooling).
```

## Requirements & build

- **DevEco Studio** with the HarmonyOS 6/7 SDK (compatible/target SDK `26.0.0`, runtimeOS `HarmonyOS`).
- Open the project root in DevEco Studio, configure signing (Project Structure → Signing Configs; `build-profile.json5` references a local `signingConfig: 'default'` that is intentionally not committed), then build the `entry` module HAP.
- Native part: `entry/src/main/cpp/CMakeLists.txt` (arm64-v8a / x86_64).

The app ships four short ffmpeg-generated test tones (`entry/src/main/resources/rawfile/tracks`) so that playback can be demonstrated on a fresh install without a music library.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

This port is based on **funeplayer** and the **funekit** UI kit by [seilent](https://github.com/seilent) (GPL-3.0-or-later). All fonts bundled under `entry/src/main/resources/rawfile/fonts` come from the upstream project (SIL Open Font License family / upstream-licensed assets).