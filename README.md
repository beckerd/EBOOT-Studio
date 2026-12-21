# EBOOT Studio

<img width="200"  alt="EBOOT Studio" src="https://github.com/user-attachments/assets/dbe63c60-ffb6-4996-b28b-d7d8cc50128f" />



A native macOS app for customizing the artwork of PSP games (`EBOOT.PBP` files, ISOs, and CSOs) and converting PlayStation 1 disc images into PSP `EBOOT.PBP` files.

EBOOT Studio is a GUI wrapper around two existing projects — [pop-fe](https://github.com/sahlberg/pop-fe) and Neill Corlett's `unecm` — with their conversion logic ported to Swift so everything runs natively, no external tools required.

The code for EBOOT Studio was written by Astra 6.3 & Fable 5.2. If you are not comfortable with AI-written code, this is not a project for you.

<img width="500"  alt="Screenshot 2026-08-15 at 6 40 38 PM" src="https://github.com/user-attachments/assets/1faff90e-0f0d-44d4-ad93-a98b8a0a62d7" />

## Features
<img width="500" alt="Screenshot 2026-08-15 at 6 58 19 PM" src="https://github.com/user-attachments/assets/a0faeea8-d848-4a8c-b882-9aa03aff782b" />

- **Edit an existing PBP, ISO, or CSO**
  - Replace the game icon (`ICON0.PNG`), background (`PIC1.PNG`), or info panel (`PIC0.PNG`). The editor rotates, resizes, and center-crops images to fit the original artwork. Empty slots use 144 × 80, 480 × 272, and 310 × 180 pixels respectively.
  - Add, replace, or remove the animated icon (`ICON1.PMF`). Use an MP4, MOV, GIF, or a ready-made 144 × 80 PMF.
  - Use the **Crop** menu for videos and GIFs. **Fill** crops to the icon’s 144 × 80 shape while keeping the original proportions. Pinch, double-click, or use the zoom slider to crop out black bars. Drag the preview to reposition the picture. **Fit** shows the whole frame with padding when needed. **Stretch** changes the proportions to fill the icon.
  - Add, replace, or remove the music (`SND0.AT3`). Use a WAV, MP3, M4A, the sound from a video, or a ready-made AT3.
  - Drag the yellow handles on the filmstrip or waveform to select up to 15 seconds. Drag the selection to move it, or drag the white line to scrub. Click a handle or its **Start** or **End** time, then use the left or right arrow key to move that edge by 0.01 seconds.
  - Press Space to preview, then click **Use Clip**. When a video supplies both the icon and the music, both use the same selection. The app asks before replacing existing music.
  - Click the pencil beside **Animated Icon** or **Music** to reopen a clip you imported in this window. The editor remembers your trim and framing through **Continue Editing**. Keep the original file in place. Closing the window or choosing **Start Over** clears the edit settings.
  - Click the play buttons to preview the actual animated icon and music before saving. Previews loop. Music previews cover the first two minutes of longer tracks. Ready-made PMF and AT3 files are kept as supplied.
  - Rename the title shown on the PSP (`PARAM.SFO`) and export the existing images, video, and music.

  The app warns when the icon and music together exceed about 500 kB, which can prevent playback in the PSP menu. It checks PBP section offsets on open and asks before discarding edits on **Start Over**, window close, or quit.

  Saves and conversions check available space and use a temporary file on the destination disk. Compressed sizes vary, so conversion also checks space as it runs. The app replaces the destination only after writing finishes. If you cancel before replacement, the existing file stays intact. If another window saved the same game, reopen it before overwriting it.

  ISO edits use a clone when the file system supports it. On other volumes, allow enough free space for a full copy. CSOs stay compressed, with only the changed blocks recompressed.


<img width="500" alt="Screenshot 2026-08-15 at 7 18 17 PM" src="https://github.com/user-attachments/assets/41a96921-e70c-4178-a8b3-a616d45cb057" />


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

Grab `EBOOT Studio.app` from the [Releases](../../releases) page. EBOOT Studio 1.1 requires macOS 26.5 or later on Apple Silicon or Intel.

## Usage

1. Launch the app and drop your disc files (or an `EBOOT.PBP`, PSP ISO, or CSO) anywhere on the window.
2. For conversions, set the title, leave the disc ID on automatic or enter it manually, pick an opening screen, and hit **Convert…**.
3. Copy the resulting `EBOOT.PBP` to your PSP at `PSP/GAME/<anything>/EBOOT.PBP`. Edited ISOs and CSOs go in the `ISO` folder as usual.

Games converted this way run under POPS, Sony's official PS1 emulator, on a PSP with custom firmware.

## Building

Open `EBOOT Studio.xcodeproj` in Xcode and build the *EBOOT Studio* target. No package dependencies. The project has no development team configured — select your own team under *Signing & Capabilities* (or leave it empty and sign to run locally).

To run the regression tests, select the *EBOOT Studio Tests* scheme and choose **Product → Test**, or run the following command from the repository root.

```sh
xcodebuild test -project 'EBOOT Studio.xcodeproj' -scheme 'EBOOT Studio Tests' -destination 'platform=macOS'
```

Tests use temporary files and synthetic disc images. They cover interrupted saves, conflicting edits, discard prompts, low disk space, PBP offsets, CUE track layout, disc ID detection, POPS profiles, SUB position overrides, audio encoding, preview decoding, trimming, and cropping.

The offline profile index is included in the project. To regenerate it, download the [pinned pop-fe source archive](https://codeload.github.com/sahlberg/pop-fe/tar.gz/3b84838a753282b495def6e4ba8f6d73e2aa06c9) and pass its local path to `python3 scripts/build-pops-profiles.py`. The script verifies the archive and indexes only unambiguous disc mappings. It does not run upstream code.

## Legal

This project contains no game content. Use it only with backups of discs you own.

The bundled popstation template blobs (`Resources/_*.bin`) originate from the pop-fe project. "PlayStation" and "PSP" are trademarks of Sony Interactive Entertainment; this project is not affiliated with or endorsed by Sony.

## Credits

- [pop-fe](https://github.com/sahlberg/pop-fe) by Ronnie Sahlberg (LGPL-2.1) — the PSX→PSP converter, CUE/CCD parsing, and template blobs are ported from it
- [POPS profiles](https://github.com/sahlberg/pop-fe/tree/3b84838a753282b495def6e4ba8f6d73e2aa06c9/pspconfigs) from pop-fe and the PSP community, including Webardo and The_Ho. See the [source and modification notice](EBOOT%20Studio/Resources/POPS-Notice.txt).
- `unecm.c` by Neill Corlett (GPLv2) — the ECM decoder is a Swift port
- The PSP homebrew community's documentation of the PBP and PSAR formats
- [FFmpeg](https://ffmpeg.org) (LGPL-2.1+) — the ATRAC3 encoder is written against its decoder, and the format's tables come from it
- [PPSSPP standalone ATRAC decoder](https://github.com/hrydgard/ppsspp/tree/e125f0007aa663a98cbe64de060fff2869d41044/ext/at3_standalone) — the editor uses the bundled FFmpeg-based ATRAC3 and ATRAC3plus decoders for music previews. See the [source and modification notice](EBOOT%20Studio/Resources/ATRAC-Notice.txt) and [LGPL](EBOOT%20Studio/Resources/LGPL-2.1.txt).
- [atracdenc](https://github.com/dcherednik/atracdenc), [vgmstream](https://github.com/vgmstream/vgmstream), [pspautotests](https://github.com/hrydgard/pspautotests), and [PPSSPP](https://github.com/hrydgard/ppsspp) — what is known about the AT3 file around the sound comes from their sources and hardware tests
- [pspbuild](https://github.com/ItsNoHax/pspbuild), [PSX2PSP-Reborn](https://github.com/hkmodd/PSX2PSP-Reborn), and [psp-game-preview-crop](https://github.com/robvagin/psp-game-preview-crop) (MIT) — their notes on the PMF container were the starting point for the animated icon writer, which was then matched byte for byte against a retail game's icon

## License

GPL-2.0 — see [LICENSE](LICENSE). Portions derived from LGPL-2.1 code are redistributed under GPLv2 as permitted by section 3 of the LGPL.
