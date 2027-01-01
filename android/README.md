# Console Android — 3D renderer lab alpha

Independent Android host for the portable superdream emulator interface, using mGBA 0.10.5. No ROM, proprietary game artwork, game-specific reconstruction, or Nintendo models are supplied. This branch adds an experimental OpenGL ES 3 backend and local GLB model viewer while retaining Classic. **It is not the game-specific enhanced 3D version yet.** It uses a different Android application ID so the working Classic alpha can remain installed.

## Install and use

1. Download the Android build artifact from the `Build Android 3D Lab APK` GitHub Actions run and extract `Console-Android-3D-Lab.apk`.
2. Open the APK on an Android 8.0+ ARM64 device (or an x86-64 emulator), approve installation from that source if prompted, and launch Console 3D Lab. OpenGL ES 3 is needed for the lab, but not the Classic view.
3. Choose Library → Import ROM. Supply an unzipped, legally obtained `.gba`, `.gbc`, or `.gb` cartridge; it is copied into private app storage. No internet access is required at runtime.
4. Tap the speed menu for up to 4× speed. Audio is muted during fast-forward. Open the options menu for GBA cheat groups and raw battery save transfer. Save in-game as usual; a separate resume state is written on pause and periodically. Cheats are disabled on a fresh cartridge boot; entered text remains stored locally.
5. Open the options menu and choose **3D graphics lab / Open GLB** to view an original shaded mesh scene or load a local static binary glTF 2.0 model. Drag to orbit the camera. With a cartridge running, **Live 3D display (experimental)** places the actual emulator framebuffer on a textured 3D display; it is not a replacement of the game's scene. Return to Classic at any time. A renderer error automatically returns live play to Classic.

This is a debug-signed personal build. Subsequent CI builds may use another debug signing key unless a stable private signing setup is configured. Export your battery save before uninstalling or reinstalling. This first alpha is not an official superdream Android release and still needs device testing.

## Rebuild / relink (including mGBA and LGPL blip_buf)

Requires JDK 17, Gradle 8.9, Android SDK platform 35, build tools 35.0.0, NDK 28.2.13676358 and SDK CMake 3.22.1. Set `ANDROID_HOME` or `ANDROID_SDK_ROOT` to the SDK installation. From the repository root:

```sh
sh ios/Tools/mgba.sh
echo '91d6fbd32abcbdf030d58d3f562de25ebbc9d56040d513ff8e5c19bee9dacf14  .local/core.tgz' | sha256sum -c -
gradle -p android --no-daemon :app:testDebugUnitTest :app:assembleDebug
```

CMake builds the extracted mGBA source as a static, position-independent library for each ABI and links it into `libconsole.so` with the open JNI host. To modify or replace mGBA or blip_buf, edit the extracted `.local/mgba-0.10.5` sources (or replace them with a compatible implementation), remove `android/app/.cxx` and `android/app/build`, then repeat the Gradle command. The debug APK can be signed/installed under your own key; no proprietary build objects are needed. The matching dependency archive, host/driver source, license notices and these instructions accompany the APK artifact. See the repository licensing and dependency rebuild guides for details.

## Rendering milestones

The reusable Android renderer now supports indexed meshes, normal-based lighting, depth testing, node transforms, camera orbit, embedded PNG/JPEG base-color textures and a thread-safe live framebuffer mailbox. GLB input is limited to static uncompressed triangle meshes, with geometry and texture budgets and offset validation. Skinning, morph targets, Draco compression, animation, translucent materials, and native `.prismpack` content are not supported by this milestone. GL objects are handled on the graphics thread; the emulator core remains owned by the display thread. An emulated frame number accompanies each submitted framebuffer, and the newest frame replaces stale pending presentation data.

The next stage is a portable read-only state adapter and a validated enhancement-pack loader for user-authorized content, followed by rigged animation, scene composition and game-state synchronization. The desktop/iOS Swift/Metal renderer and its game-specific integration are not compatible simply by importing their files. Do not ship copyrighted game artwork, music, or reconstructed levels. A supported, authorized integration and its data must be validated separately. Classic remains available and the cartridge file is never modified. The Android host and newly authored geometry/renderer code use the repository's MIT terms; the bundled mGBA dependency has separate notices.
