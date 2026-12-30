# EBOOT Studio - PSP Game Icon Editor

<img width="200" alt="icon_256" src="https://github.com/user-attachments/assets/a71ee610-52f5-45a0-9be4-3af3ae733727" />

An app for macOS and Windows for customizing the artwork of PSP games (`EBOOT.PBP` files, ISOs, and CSOs) and converting PlayStation 1 disc images into PSP `EBOOT.PBP` files.

EBOOT Studio is a GUI wrapper around two existing projects — [pop-fe](https://github.com/sahlberg/pop-fe) and Neill Corlett's `unecm` — with their conversion logic ported to Swift so everything runs natively, no external tools required.

The code for EBOOT Studio was written by Astra 6.3 & Fable 5.2. If you are not comfortable with AI-written code, this is not a project for you.

<img width="500" alt="Screenshot 2026-12-18 at 12 16 46 PM" src="https://github.com/user-attachments/assets/10077a1e-74ff-4654-b330-961a192f646d" />

## Features

<img width="452"  alt="Screenshot 2026-12-20 at 10 25 21 PM" src="https://github.com/user-attachments/assets/ab3f8e3d-2802-4319-ad88-0d97fe3f1aff" />

- **Edit an existing PBP, ISO, or CSO**
  - Replace the game icon (`ICON0.PNG`), background (`PIC1.PNG`), or info panel (`PIC0.PNG`). The editor rotates, resizes, and center-crops images to fit the original artwork. Empty slots use 144 × 80, 480 × 272, and 310 × 180 pixels respectively.
  - Add, replace, or remove the animated icon (`ICON1.PMF`). Use an MP4, MOV, GIF, or a ready-made 144 × 80 PMF. Use the built in video editor to customize your video icon.
  - Add, replace, or remove the music (`SND0.AT3`). Use a WAV, MP3, M4A, the sound from a video, or a ready-made AT3.
  - Rename the title shown on the PSP (`PARAM.SFO`) and export the existing images, video, and music.
  ISO edits use a clone when the file system supports it. On other volumes, allow enough free space for a full copy. CSOs stay compressed, with only the changed blocks recompressed.

<img width="352" alt="Screenshot 2026-12-20 at 10 24 58 PM" src="https://github.com/user-attachments/assets/53473fab-2b6d-449c-a8d6-95aae888cce2" />

<img width="352"  alt="Screenshot 2026-12-20 at 10 25 28 PM" src="https://github.com/user-attachments/assets/5b15fdc3-f1d1-4129-857a-a1c9ecc15594" />




- **Convert PSX → PSP** — turn a PS1 disc rip into a ready-to-use `EBOOT.PBP`:
  - BIN/CUE, CloneCD (CCD/IMG/SUB), plain ISO/IMG, and ECM-compressed images
  - For a multi-track rip, select the CUE and all its BIN files together. The converter follows the CUE's file order, track positions, and gaps. Without a CUE, split images are joined as one track in filename order.
  - CUE support covers raw 2352-byte MODE1 and MODE2 data, AUDIO tracks, INDEX 00/01, and PREGAP. The converter flags missing files and unsupported layouts.
  - With one data track followed by audio tracks, **Include ATRAC3 for CD audio** adds encoded tracks alongside the raw sectors. Turn it off for raw audio only. Games and firmware can differ in CD audio playback.
  - Multi-disc games (up to 5 discs in one EBOOT)
  - Leave **Auto ID** blank to read the disc ID from `SYSTEM.CNF` during conversion, including after ECM decompression. A manual ID takes precedence. If detection fails, the converter uses its original placeholder ID.
  - A matching CloneCD `.sub` can supply Q positions. The converter checks the file against the disc’s sector count, including CUE pregaps. It accepts 96-byte CloneCD, 16-byte PQ, and 12-byte Q records. Only differences from ordinary track timing use space in the PSP header. Invalid or oversized tables stop conversion.
  - **Apply matching POPS profiles automatically** is on by default. The app looks up playback settings offline for each disc and embeds matches in the EBOOT. It checks the original disc ID first and uses a manually entered ID for lookup only if detection fails. Unmatched discs keep the default settings.
  - To override a match, add a 140-byte or 272-byte `.pspconfig` file to that disc. A selected file takes precedence even when automatic matching is off. POPS profiles and SUB files serve different purposes.
  - After conversion, look for **POPS profile embedded** in the editor. For multiple discs, hover over the count for details. The indicator reports what the file contains. Actual playback depends on firmware and the disc version.
  - Optional swap of the POPS launch splash for the classic PlayStation boot screen


## Download

**[EBOOT Studio 1.3](https://github.com/beckerd/EBOOT-Studio/releases/tag/v1.3)** is available for Windows and macOS.

| Download | Requirements | Getting started |
| --- | --- | --- |
| [Windows ZIP](https://github.com/beckerd/EBOOT-Studio/releases/download/v1.3/EBOOT-Studio-1.3-Windows.zip) | 64-bit Windows 10 or 11 on Intel or AMD | Right-click the ZIP, choose **Extract All**, and open `EBOOT Studio.exe`. The EXE includes the engine, media tools, and runtime. |
| [Mac ZIP](https://github.com/beckerd/EBOOT-Studio/releases/download/v1.3/EBOOT-Studio-1.3-macOS.zip) | macOS 26.5 or later on Apple Silicon or Intel | Unzip and move `EBOOT Studio.app` to Applications. |

The Mac app is signed and notarized. The Windows app is unsigned, so Windows may show a SmartScreen warning. Check your ZIP against the [SHA-256 checksums](https://github.com/beckerd/EBOOT-Studio/releases/download/v1.3/SHA256SUMS.txt) before opening it.

Keep your original game files until you’ve checked the saved copies on your PSP.

## Usage

1. Launch the app and drop your disc files (or an `EBOOT.PBP`, PSP ISO, or CSO) anywhere on the window.
2. For conversions, set the title, leave the disc ID on automatic or enter it manually, pick an opening screen, and hit **Convert…**.
3. Copy the resulting `EBOOT.PBP` to your PSP at `PSP/GAME/<anything>/EBOOT.PBP`. Edited ISOs and CSOs go in the `ISO` folder as usual.

Games converted this way run under POPS, Sony's official PS1 emulator, on a PSP with custom firmware.

## Building

The file formats, the converter, and the audio encoder are in `Shared` and written in Swift. Both apps use them. `Mac` has the SwiftUI app and `Windows` has the [Avalonia](https://avaloniaui.net) app, written in C#.

### macOS

Open `Mac/EBOOT Studio.xcodeproj` in Xcode and build the *EBOOT Studio* target. No package dependencies. The project has no development team configured — select your own team under *Signing & Capabilities* (or leave it empty and sign to run locally).

To run the regression tests, select the *EBOOT Studio Tests* scheme and choose **Product → Test**, or run the following command from the repository root.

```sh
xcodebuild test -project 'Mac/EBOOT Studio.xcodeproj' -scheme 'EBOOT Studio Tests' -destination 'platform=macOS'
```

Tests use temporary files and synthetic disc images. They cover interrupted saves, conflicting edits, discard prompts, low disk space, PBP offsets, CUE track layout, disc ID detection, POPS profiles, SUB position overrides, audio encoding, preview decoding, trimming, and cropping.

### Windows

Install [Swift 6.4](https://www.swift.org/install/windows/), the [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0), and [PowerShell 7](https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-windows). The instructions for Swift include Visual Studio's C++ tools, which are also needed. Then run the following command from the repository root.

```powershell
pwsh scripts/build-windows.ps1
```

The script builds the engine and app, downloads and verifies FFmpeg, and tests the packaged app. It writes `build/windows/EBOOT Studio.exe` and a ZIP containing just that EXE. Copy the EXE anywhere to run it.

On first launch, the app unpacks its native libraries, engine, media tools, and licenses into the current user's temporary folder under `%TEMP%\.net` and `%TEMP%\EBOOT Studio`. Later launches reuse those files. Select **Licenses** on the welcome screen to read the bundled notices.

To run the engine's own tests on Windows, use `swift test --package-path Shared --build-system native`.

### POPS profiles

The offline profile index is included in the project. To regenerate it, download the [pinned pop-fe source archive](https://codeload.github.com/sahlberg/pop-fe/tar.gz/3b84838a753282b495def6e4ba8f6d73e2aa06c9) and pass its local path to `python3 scripts/build-pops-profiles.py`. The script verifies the archive and indexes only unambiguous disc mappings. It does not run upstream code.

## Legal

This project contains no game content. Use it only with backups of discs you own.

The bundled popstation template blobs (`Resources/_*.bin`) originate from the pop-fe project. "PlayStation" and "PSP" are trademarks of Sony Interactive Entertainment; this project is not affiliated with or endorsed by Sony.

## Credits

- [pop-fe](https://github.com/sahlberg/pop-fe) by Ronnie Sahlberg (LGPL-2.1) — the PSX→PSP converter, CUE/CCD parsing, and template blobs are ported from it
- [POPS profiles](https://github.com/sahlberg/pop-fe/tree/3b84838a753282b495def6e4ba8f6d73e2aa06c9/pspconfigs) from pop-fe and the PSP community, including Webardo and The_Ho. See the [source and modification notice](Shared/Sources/EBOOTCore/Resources/POPS-Notice.txt).
- `unecm.c` by Neill Corlett (GPLv2) — the ECM decoder is a Swift port
- The PSP homebrew community's documentation of the PBP and PSAR formats
- [FFmpeg](https://ffmpeg.org) (LGPL-2.1+) — the ATRAC3 encoder is written against its decoder, and the format's tables come from it
- [PPSSPP standalone ATRAC decoder](https://github.com/hrydgard/ppsspp/tree/e125f0007aa663a98cbe64de060fff2869d41044/ext/at3_standalone) — the editor uses the bundled FFmpeg-based ATRAC3 and ATRAC3plus decoders for music previews. See the [source and modification notice](Shared/Sources/EBOOTCore/Resources/ATRAC-Notice.txt) and [LGPL](Shared/Sources/EBOOTCore/Resources/LGPL-2.1.txt).
- [FFmpeg](https://ffmpeg.org) with [x264](https://www.videolan.org/developers/x264.html) (GPL-3.0 build by [gyan.dev](https://www.gyan.dev/ffmpeg/builds/)) — the Windows app comes with these programs to read videos and sound and to encode animated icons. macOS does this itself.
- [Avalonia](https://github.com/AvaloniaUI/Avalonia) and [Fluent UI System Icons](https://github.com/microsoft/fluentui-system-icons) (MIT) — the interface and symbols of the Windows app
- [zlib](https://zlib.net) — compression on Windows
- [atracdenc](https://github.com/dcherednik/atracdenc), [vgmstream](https://github.com/vgmstream/vgmstream), [pspautotests](https://github.com/hrydgard/pspautotests), and [PPSSPP](https://github.com/hrydgard/ppsspp) — what is known about the AT3 file around the sound comes from their sources and hardware tests
- [pspbuild](https://github.com/ItsNoHax/pspbuild), [PSX2PSP-Reborn](https://github.com/hkmodd/PSX2PSP-Reborn), and [psp-game-preview-crop](https://github.com/robvagin/psp-game-preview-crop) (MIT) — their notes on the PMF container were the starting point for the animated icon writer, which was then matched byte for byte against a retail game's icon

## License

GPL-2.0 — see [LICENSE](LICENSE). Portions derived from LGPL-2.1 code are redistributed under GPLv2 as permitted by section 3 of the LGPL.
