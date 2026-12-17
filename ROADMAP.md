# Roadmap

This is a living document for the HarmonyOS NEXT port of funePLAY. Priorities are listed in rough order; items may move as device testing reveals what matters most.

## Now — v1.1 (in progress)

- [ ] Lock-screen / media-island media session (AVSession) with playback controls.
- [ ] Finish ListenBrainz scrobbling end-to-end validation with a real account.
- [ ] Last.fm scrobbling — blocked on obtaining an application API key.
- [ ] Finish the custom audio pipeline: remaining funeOS DSP features (crossfeed, tube, width post-processing).
- [ ] Stability and visual parity fixes from real-device reports.

## Next — v1.2

- [ ] USB DAC output support.
- [ ] Exclusive sample-rate output.
- [ ] Custom audio pipeline performance tuning on low-memory devices.

## Later

- [ ] DSD over DoP, APE / DSF / DFF decoding, CUE sheet support.
- [ ] Additional lyric and artwork providers.
- [ ] Localisation polish (currently English and Simplified Chinese UI strings follow the system language).

## Out of scope

- The Android launcher side of funePLAY (app list, "set as home", lockscreen replacement). This project is the music player, not a home-screen replacement.
- Bundling proprietary upstream audio libraries that cannot be redistributed under GPL-3.0-or-later.

## Help wanted

Contributions are welcome, especially:

- Bug reports with device model + HarmonyOS version + screenshots (see the issue templates).
- Testing on different HarmonyOS NEXT phones and tablets.
- Audio pipeline work (AudioRenderer / DSP / USB Audio).
- Translations and documentation fixes.

If you want to take on one of the unchecked items, please open an issue or comment on an existing one so work does not overlap.