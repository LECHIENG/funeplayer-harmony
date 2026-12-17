# Contributing

Thanks for your interest in the HarmonyOS NEXT port of funePLAY! This project is a community port; contributions of all sizes are welcome.

## Reporting bugs

Open an issue using the **Bug report** template and include:

- Device model and HarmonyOS NEXT version (Settings → About phone).
- App version (from `AppScope/app.json5` or the launcher).
- Clear steps to reproduce, what you expected, and what happened.
- Screenshots or a screen recording when the issue is visual.
- Logs if you can capture them (`hdc shell hilog | Select-String zune` or similar).

Please search existing issues first — visual parity reports can be grouped per screen.

## Suggesting features

Use the **Feature request** template. Keep in mind the boundaries of this port:

- Visual and behavioural parity with upstream funePLAY is the goal; new features should be discussed against what upstream does.
- The Android launcher side (app list, "set as home") is out of scope.
- Dependencies must be GPL-3.0-or-later compatible.

## Development setup

See [docs/BUILDING.md](docs/BUILDING.md) for SDK requirements, signing, building and installing.

A good workflow:

1. Fork the repository and create a topic branch from `main`.
2. Build and install on a real device or emulator; check the screen you touched in both light and dark system appearance where relevant.
3. Test the screens adjacent to your change (transitions, back gesture, rotation if applicable).
4. Open a pull request using the PR template; link the issue it fixes.

## Code guidelines

- **ArkTS only** for app code, no new third-party UI frameworks. Keep the canvas-rendered look.
- Prefer touching the existing modules (`kit/*`) over adding parallel implementations; list which files you changed in the PR.
- Match the style of the surrounding code (2-space indentation, single quotes, semicolons as in the file).
- Do not commit build outputs, signing material, `.sign/`, `local.properties`, `*.hap`/`*.app`, or personal paths.
- Preserve the GPL-3.0-or-later headers and the notices in `NOTICE`.

## Commit messages

Short imperative summary, for example:

```
fix(nowplaying): restore depth on split layout after rotation
feat(saver): add glyph collision guard for narrow titles
```

## License

By contributing, you agree that your contributions are licensed under the GNU General Public License v3.0 or later (see [LICENSE](LICENSE)).