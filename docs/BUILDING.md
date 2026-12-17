# Building and running

This guide covers building the app from source with DevEco Studio and installing it on a HarmonyOS NEXT phone.

## Requirements

- **DevEco Studio** with the **HarmonyOS SDK 26.0.0** (HarmonyOS 6/7 SDK). The project targets `compatibleSdkVersion: 26.0.0`, `targetSdkVersion: 26.0.0`, `runtimeOS: HarmonyOS`.
- A HarmonyOS NEXT device or DevEco Studio emulator running **HarmonyOS 7 / API 26** (older API levels are rejected at install time because of the compatible SDK version).
- A Huawei developer account for automatic signing on a real device (DevEco Studio can sign in and generate a debug signature for you).

No prebuilt HAP is published in the repository; you build it yourself.

## Open in DevEco Studio

1. Clone the repository and open the project root folder in DevEco Studio.
2. Wait for the project sync to finish (DevEco Studio resolves hvigor and the module dependencies).
3. **Signing:** `File → Project Structure → Signing Configs`, sign in with your Huawei ID, and tick **Automatically generate signature** (or configure your own keystore). DevEco Studio writes the signing config locally; it must not be committed. The `build-profile.json5` product references `signingConfig: 'default'`, which the automatic signing dialog fills in.
4. Connect your phone (USB debugging enabled) or start an emulator.
5. `Build → Build Hap(s)/APP(s) → Build Hap(s)`.
6. Run the `entry` module (the green ▶ button) or install the HAP manually (below).

The build output is written to `entry/build/default/outputs/default/` — the installable file is `entry-default-signed.hap`.

## Command line (optional)

If you have DevEco Studio's `hvigorw` and `hdc` on your PATH, you can build and install without the IDE GUI:

```bash
# build the debug HAP (from the project root)
hvigorw assembleHap --mode module -p product=default -p buildMode=debug --no-daemon

# check the connected device
hdc list targets

# install (replace the HAP path if your output folder differs)
hdc install -r entry/build/default/outputs/default/entry-default-signed.hap

# launch from the shell (optional; you can also tap the "Zune Player" icon)
hdc shell aa start -a EntryAbility -b com.player.zune
```

## Project configuration notes

- **Bundle name:** `com.player.zune`
- **Entry ability:** `EntryAbility` (plus `LiveSelfTestAbility`, used for background-playback self-tests)
- **Device type:** `phone`
- **Native module:** `entry/src/main/cpp/CMakeLists.txt` builds the `audioprobe` NAPI module for `arm64-v8a` and `x86_64`. It is built automatically as part of the HAP.
- **Permissions:** INTERNET, KEEP_BACKGROUND_RUNNING, FILE_ACCESS_PERSIST, READ_IMAGEVIDEO / WRITE_IMAGEVIDEO. They are requested at runtime where needed (file picker, gallery picker).

## Sample audio

The app includes four short synthetic tones under `entry/src/main/resources/rawfile/tracks/` (generated with FFmpeg) so you can try playback on a fresh install without a music library. To try your own music, use the library's **Select music** / **Add folder** actions.

## Troubleshooting

- **`compatibleSdkVersion` error / cannot install:** the device must run HarmonyOS 7 (API 26). Update the device or use the API 26 emulator image.
- **Signing error:** re-open `Project Structure → Signing Configs` and re-run automatic signing. Do not commit the generated `.sign/` folder or certificates.
- **`hdc` shows `unauthorized`:** accept the USB debugging prompt on the phone and re-plug the cable.
- **Clean build after SDK changes:** `Build → Clean Project`, then rebuild.

If you hit a build issue not covered here, please open an issue with your DevEco Studio version, SDK version and the exact error message.