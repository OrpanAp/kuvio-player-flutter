<p align="center">
  <img src="branding/store/icon_512.png" alt="Kuvio app icon" width="112" />
</p>

<h1 align="center">KUVIO</h1>

<p align="center">
  <strong>Your media. Your rhythm. One beautifully tuned player.</strong>
  <br />
  A local-first Flutter music and video player built for thoughtful playback controls, a browsable media library, and a listening experience you can shape.
</p>

<p align="center">
  <img src="branding/store/feature_graphic_1024x500.png" alt="Kuvio media player feature graphic" width="100%" />
</p>

<p align="center">
  <a href="#features">Features</a> ·
  <a href="#supported-media">Supported media</a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="#building-for-android">Build for Android</a> ·
  <a href="#project-map">Project map</a>
</p>

---

## The idea

Kuvio brings the music and videos already on your device into one focused player. It scans accessible shared storage, organises media into useful collections, and pairs a capable playback engine with controls for the details that matter: sound, subtitles, orientation, visual feedback, power use, and where you left off.

The project is built with **Flutter and Dart**, with **media_kit / libmpv** handling playback and Android platform code providing system-level player features.

> **Kuvio is designed around your local media library.** It is not presented as a cloud catalogue or subscription streaming service.

## Features

### A library that organises itself

- Scan accessible device storage, including available shared and removable storage locations.
- Discover supported audio and video files in a background isolate so scanning does not block the UI.
- Group related video files into collections using filename patterns, season and episode information, and natural sorting.
- Organise music by containing folder.
- Browse the library, music collections, or the complete video list.
- Search by title, show, and folder; sort automatically or alphabetically.
- Add individual files with the system file picker.
- Continue watching with saved playback positions for individual videos.

### Playback with room to adjust

- Play audio and video through the media_kit / libmpv playback stack.
- Build a playback queue from a collection or folder.
- Choose audio tracks and embedded subtitle tracks.
- Load an external subtitle file.
- Adjust playback speed, seek, shuffle, and repeat.
- Switch between fit, crop, and stretch picture modes.
- Use portrait, landscape, and fullscreen layouts.
- Use Android picture-in-picture for floating video playback.
- Control playback from the Android notification, lock screen, and supported headset or media buttons.
- Set a sleep timer to stop playback after a chosen interval.

### Shape the sound and the screen

- **10-band equalizer** with presets, individual band controls, and preamp adjustment.
- **Five visualizer styles:** Curve, Bars, Mirror, Dots, and Ring.
- Customisable accent colours, visualizer palettes, and player controls.
- Volume boost up to 300% of the player's normal level. High boost can cause distortion and should be used carefully.
- Gesture controls for seeking, brightness, and volume.
- Optional audio-only mode to stop video decoding while listening.

### Thoughtful power controls

- Balanced, Battery saver, and Performance modes.
- Option to stop video decoding while the app is in the background.
- Visualizer update behaviour adapts to the selected power mode.

## Supported media

Kuvio's library scanner currently recognises these file extensions:

| Audio | Video |
| --- | --- |
| MP3, AAC, FLAC, WAV | MP4, MKV, AVI, MOV |
| OGG, Opus, M4A, WMA | WebM, FLV, WMV, M4V |
|  | TS, M2TS, MTS, 3GP |
|  | MPG, MPEG, OGV, VOB |

Playback compatibility ultimately depends on the media container, codec, libmpv build, and device. A recognised file extension does not guarantee that every file will decode on every device.

Kuvio also includes specialised handling for certain segmented MPEG-TS files.

## Technology

| Area | Implementation |
| --- | --- |
| Application UI | Flutter / Dart |
| Playback engine | media_kit, libmpv, and bundled media libraries |
| Video surface | media_kit_video |
| Android background playback | audio_service |
| File selection | file_picker |
| Runtime permissions | permission_handler |
| Preferences | shared_preferences |
| Resume history | JSON stored in the application support directory |
| Android integration | Kotlin platform channel for system controls and picture-in-picture |

## Getting started

### Requirements

- Flutter SDK with a Dart SDK compatible with the constraint in **pubspec.yaml** (>=3.3.0 <4.0.0).
- Android Studio or an Android SDK installation for Android builds.
- A connected Android device or configured emulator.
- Git.

### 1. Clone the repository

~~~powershell
git clone https://github.com/OrpanAp/kuvio-player-flutter.git
cd kuvio-player-flutter
~~~

### 2. Install dependencies

~~~powershell
flutter pub get
~~~

### 3. Run the app

~~~powershell
flutter devices
flutter run
~~~

On first launch, grant the requested media permissions so Kuvio can discover accessible audio and video files. Notification permission may also be requested for playback controls on supported Android versions.

## Building for Android

### Debug build

~~~powershell
flutter build apk --debug
~~~

### Release builds

This repository includes a Windows PowerShell helper that prepares upload signing and builds both split APKs and an Android App Bundle:

~~~powershell
.\build_release.ps1
~~~

Run it from the repository root. The script uses **keytool** to create an upload keystore when one does not already exist, configures the Android release signing properties, then runs the release builds.

Expected outputs:

- APK output directory: <code>build\app\outputs\flutter-apk\</code>
- Google Play App Bundle: **build\app\outputs\bundle\release\app-release.aab**

**Protect your signing credentials.** The helper creates **android\app\upload-keystore.jks** and **android\key.properties**. Keep secure backups of the keystore and its passwords. Never commit either file or share them publicly. The Android ignore rules exclude these signing files.

For Google Play, use the generated **.aab** and complete the Play Console's current testing, app-content, privacy, and store-listing requirements before requesting production access.

## Project map

The application code is kept in **lib/** and separated by responsibility:

| File | Responsibility |
| --- | --- |
| **main.dart** | App state, playback lifecycle, scanning orchestration, queue, and resume coordination |
| **library.dart** | File discovery, media filename parsing, natural sorting, and collection grouping |
| **ui.dart** | Home shell, library and music views, collection pages, mini-player, and queue |
| **player_page.dart** | Main playback surface, gestures, orientation, fullscreen, and player controls |
| **audio_handler.dart** | Android media session, notification, lock-screen, and headset actions |
| **eq.dart** | Equalizer presets and playback filter configuration |
| **visualizer.dart** | Audio visualizer engine and drawing styles |
| **prefs.dart** | Persistent player, appearance, visualizer, and power preferences |
| **settings_ui.dart** | Appearance, equalizer, and power settings interfaces |
| **resume_store.dart** | Persistent per-video playback positions |
| **system.dart** | Flutter-to-Android system control channel |
| **ts_clean.dart** | Special handling and byte-range serving for selected MPEG-TS files |

Repository-level PowerShell helpers:

- **setup_android.ps1** — prepares Android manifest and native integration pieces.
- **apply_branding.ps1** — applies the Kuvio Android branding assets.
- **build_release.ps1** — prepares release signing and builds APK/AAB outputs.

The **branding/** directory contains Android branding resources and Google Play artwork.

## Android permissions

Depending on the Android version and features used, Kuvio requests permissions for:

- Reading audio and video media from shared storage.
- Notifications for playback controls.
- Foreground media playback and wake-lock behaviour.
- Network access declared by the media/player integration.

Android controls which files an app can access. Kuvio can only scan locations and media that the operating system makes available to it.

## Development status

Kuvio is an evolving project. The repository contains an Android-focused Flutter implementation and platform-specific integrations; the presence of other Flutter platform folders should not be interpreted as a claim that those platforms have been tested or are production-supported.

Feature availability can vary with Android version, device capabilities, media codecs, and permissions. Test on your target devices before distributing a release.

## Contributing

Bug reports, focused improvements, and reproducible device-specific issues are welcome. When reporting a playback problem, include:

- Device model and Android version.
- Kuvio version or commit.
- File extension and, if known, audio/video codec.
- Steps to reproduce and the behaviour you expected.

Do not attach copyrighted media or private files when reporting an issue.

## Learning purpose, license, and ownership

**Kuvio is shared publicly for learning and educational reference only. It is not currently offered as a public product release and is not intended for publication or distribution.**

The repository is available so that people can study the project's structure, implementation, and technologies. Public visibility does **not** make Kuvio open source, grant permission to publish it, or make it available for reuse in another product.

Unless the copyright holder grants prior written permission, you may not:

- Publish, submit, or release Kuvio, or a modified or rebranded version, through Google Play, the Apple App Store, another marketplace, or any other distribution platform.
- Compile, package, distribute, sell, sublicense, host, or commercially exploit Kuvio or binaries derived from it.
- Copy, modify, adapt, translate, or create derivative works from the source code.
- Redistribute, mirror, or republish the source code or substantial portions of it.
- Reuse the Kuvio name, logo, icons, screenshots, or other branding in a way that suggests an official release, endorsement, or affiliation.

All rights in Kuvio's original code, design, and branding remain reserved by the copyright holder. Third-party libraries and assets remain subject to their own licenses; this notice does not override those terms.

See [LICENSE](LICENSE) for the full terms. For permission enquiries, contact the repository owner through [GitHub](https://github.com/OrpanAp).
---

<p align="center">
  <strong>KUVIO</strong><br />
  <sub>Made for the media you already have.</sub>
</p>
