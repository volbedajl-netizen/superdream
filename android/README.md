# Console Android — personal-use alpha

Independent Android host for the portable superdream emulator interface, using mGBA 0.10.5. No ROM, proprietary game artwork, game-specific reconstruction, or Nintendo models are supplied. This version is **Classic-only**. It does not yet implement the iOS Metal enhancement renderer or import enhancement packs.

## Install and use

1. Download the Android build artifact from the `Build Android alpha APK` GitHub Actions run and extract `Console-Android-alpha.apk`.
2. Open the APK on an Android 8.0+ ARM64 device (or an x86-64 emulator), approve installation from that source if prompted, and launch Console Android.
3. Choose Library → Import ROM. Supply an unzipped, legally obtained `.gba`, `.gbc`, or `.gb` cartridge; it is copied into private app storage. No internet access is required at runtime.
4. Tap the speed menu for up to 4× speed. Audio is muted during fast-forward. Open the options menu for GBA cheat groups and raw battery save transfer. Save in-game as usual; a separate resume state is written on pause and periodically. Cheats are disabled on a fresh cartridge boot; entered text remains stored locally.

This is a debug-signed personal build. Subsequent CI builds may use another debug signing key unless a stable private signing setup is configured. Export your battery save before uninstalling or reinstalling. This first alpha is not an official superdream Android release and still needs device testing.

## Rebuild / relink (including mGBA and LGPL blip_buf)

Requires JDK 17, Gradle 8.9, Android SDK platform 35, build tools 35.0.0, NDK 28.2.13676358 and SDK CMake 3.22.1. Set `ANDROID_HOME` or `ANDROID_SDK_ROOT` to the SDK installation. From the repository root:

```sh
sh ios/Tools/mgba.sh
echo '91d6fbd32abcbdf030d58d3f562de25ebbc9d56040d513ff8e5c19bee9dacf14  .local/core.tgz' | sha256sum -c -
gradle -p android --no-daemon :app:assembleDebug
```

CMake builds the extracted mGBA source as a static, position-independent library for each ABI and links it into `libconsole.so` with the open JNI host. To modify or replace mGBA or blip_buf, edit the extracted `.local/mgba-0.10.5` sources (or replace them with a compatible implementation), remove `android/app/.cxx` and `android/app/build`, then repeat the Gradle command. The debug APK can be signed/installed under your own key; no proprietary build objects are needed. The matching dependency archive, host/driver source, license notices and these instructions accompany the APK artifact. See the repository licensing and dependency rebuild guides for details.

## Future enhancement stage

The native emulator driver also exposes the existing read-only memory observation interface in `GameRead.h`. The desktop/iOS Swift/Metal renderer is not an Android renderer. A subsequent milestone must port the general renderer and pack-loading infrastructure to Android, then validate state/animation timing against permitted user-provided enhancement content. Start with a small original test scene, Android Vulkan or OpenGL ES, and frame pacing instrumentation; do not ship copyrighted game artwork, music, or reconstructed levels. Rendering must remain optional and never alter the original cartridge file. No 3D compatibility is promised by this alpha.
