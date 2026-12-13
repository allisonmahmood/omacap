# TURIN

*by Patchy*

Take a screenshot on macOS or Omarchy. Click a window or drag a region and Turin copies it with your last frame, backdrop and shadow. Press `E` in the picker to annotate before copying.

On Omarchy you can also capture a scrolling page or record a demo, trim it, add zooms and export an MP4 or GIF. Everything stays on your computer.

[Install](#install) · [Screenshots](#take-a-screenshot) · [Recordings](#record-your-screen) · [Appearance](#appearance) · [MIT license](LICENSE)

![Turin’s screenshot editor with the Frame panel open and an arrow pointing to a lakeside cabin](docs/images/viewfinder.webp)

The screenshot editor above uses Patchy’s light Viewfinder theme, the Mac default. On Omarchy, Turin follows your desktop theme as you change it. You can [choose your own colours](#appearance) on either platform.

## Install

### macOS

Turin runs on Apple silicon with macOS 15 or later. The Mac app includes screenshots, annotations, text recognition and pins. Scrolling capture and video tools are available on Omarchy.

1. [Build the disk image](docs/verifying.md#on-a-mac) or get the `turin-macos-arm64` artifact from a successful [macOS workflow run](https://github.com/allisonmahmood/turin/actions/workflows/macos.yml) for the revision you want. These are development builds. See [signing and moving the app](docs/verifying.md#signing-and-moving-the-app) before opening one.
2. Quit OmaCap or a previous copy of Turin. Open the disk image, drag **Turin** to **Applications** and launch it.
3. Allow Screen Recording when prompted, then quit and reopen Turin. Press **⌥⇧4** or choose **Capture Screenshot** from the menu bar. Press **Esc** to cancel.

Use **Shortcut** in the menu bar to change the capture key. To update, quit Turin and replace it in Applications. A new ad hoc build may ask for permission again.

### Omarchy

For the version shown here, [build from source](#build-from-source). The **v0.2.2** release still ships as OmaCap. If you already have a clone, update its remote with `git remote set-url origin https://github.com/allisonmahmood/turin.git` or use `git@github.com:allisonmahmood/turin.git` for SSH.

For [releases](https://github.com/allisonmahmood/turin/releases) with a `turin-*.pkg.tar.zst` asset, download the x86_64 package and its matching `SHA256SUMS` to an empty directory. Run these commands there.

```sh
sha256sum --check --ignore-missing SHA256SUMS && sudo pacman -U ./turin-*.pkg.tar.zst
```

Release packages target Omarchy stable on x86_64. Update Omarchy through its normal update menu before installing a new release.

Open **Turin** from your application launcher to take a screenshot; its **Record screen** action runs `turin --record`. To open a recording or screenshot you already have, run `turin /path/to/video.mp4` or `turin /path/to/shot.png`.

Upgrading from OmaCap? Accept pacman's offer to remove the old package. Turin keeps your settings and recent captures. Existing keybindings that run `omacap` keep working.

To update a source build, pull the latest changes and rerun `./scripts/package.sh -si`. For a downloaded package, install the new version with the same steps. Updates are manual. You can subscribe through **Watch > Custom > Releases** on GitHub. Uninstall with `sudo pacman -R turin`.

### Bind keys

Add two bindings to `~/.config/hypr/bindings.lua`, then run `hyprctl reload`. Print stays with Omarchy's own screenshot tool:

```lua
o.bind("SHIFT + PRINT", "Turin screenshot", "turin")
o.bind("ALT + SHIFT + PRINT", "Turin record", "turin --record")
```

Each key toggles. The screenshot key closes an open picker, and the record key stops a recording. Keep "Turin" and "record" in the record binding's description so the countdown can show the stop shortcut.

### Build from source

On x86_64 Omarchy, install Arch’s `base-devel` and `git`, then run the following commands.

```sh
git clone https://github.com/allisonmahmood/turin.git
cd turin
./scripts/package.sh -si
```

This builds the committed checkout and installs its dependencies. Turin targets Hyprland and PipeWire on current Omarchy. Other desktops and distributions are not tested.

## Take a screenshot

![The screenshot editor in Omarchy’s Patchy theme with a curved arrow, a text label and a rectangle around Save trail](docs/images/screenshot.webp)

*The shared editor with the Patchy theme for Omarchy. The trail guide is a generated example.*

On **Mac**, press `⌥⇧4`. On **Omarchy**, run `turin` or use your [screenshot key](#bind-keys). The screen freezes. Drag a region, click a window or click empty space for the whole monitor. Move the pointer to another monitor before selecting to capture it instead.

By default, Turin copies and saves the shot. Hover over the corner preview to edit, copy, pin or drag it into another app. It fades after ten seconds unless you pin it.

- Press `E` before selecting to edit the screenshot before it goes to the clipboard.
- Press `Tab` to cycle through free, square, 4:3 and 16:9 regions. Press `R` to reuse your last area.
- Click a recent shot on the right to reopen it with its annotations. The stack holds the last five shots.
- On Omarchy, press `S` in the picker for a stitched scrolling screenshot.

To edit an existing image on Mac, choose **Open Image…** or **Edit Clipboard Image** from the menu bar. On Omarchy, use `turin shot.png` or `turin --clipboard`. Turin edits a copy.

### Style and annotate

The editor draws over your desktop. `W` moves it into a normal window and back. The look lives in three toolbar popovers:

- **Backdrop**: your desktop wallpaper, Omasnap's slate and gradients, a colour, an image, or off. `B` cycles through them.
- **Frame**: padding, corners and shadow (`Shift+B` toggles the shadow), and the canvas. **Auto** fits the shot plus its padding; **16:9**, **4:3** and **1:1** suit posts.
- **Glass**: the window opaque, light (96%) or a custom opacity, so the backdrop shows through.

On Mac, use `⌘` wherever the tables say `Ctrl`. Press `?` for the shortcuts available in the current view.

| Key | Tool |
| --- | --- |
| V | Select. Drag to move, use a handle to resize, Delete removes. Arrow keys nudge 1 px, or 10 px with Shift. |
| A | Arrow. Press again for pointy, curved and double arrows. |
| L | Line. Hold Shift to snap to 45°. |
| R / E | Rectangle / ellipse. Hold Shift for a square or circle. |
| T | Text on a pill. Press again for plain text; `Shift+T` changes the font. |
| C | Numbered step. Steps renumber when one is deleted. |
| F / H | Pen / highlighter. The highlighter snaps to a line of text. |
| S | Spotlight. |
| D | Redact. Press again to switch between mosaic and solid. |
| X | Cut out a band and close the gap. Hold Ctrl to insert one instead. |
| O | Recognise all text and copy it. |
| 1–8 | Colour of the selected mark and the next one. |

| Key | Output |
| --- | --- |
| Enter | Copy and save |
| Ctrl+C / Ctrl+S | Copy only / save only |
| Ctrl+Shift+S | Save as |
| P | Pin it on screen |
| Ctrl+Z / Ctrl+Shift+Z | Undo / redo |
| Esc | Close; the shot stays in the stack on the right |

Screenshots are saved as `turin-<date>_<time>-<app>.png` in `$OMARCHY_SCREENSHOT_DIR`, or `~/Pictures/Screenshots`. See [Files and settings](#files-and-settings) to change the destination.

## Record your screen

Recording and video editing require Omarchy. The walkthrough below uses the light Viewfinder palette.

### 1. Pick an area

Run `turin --record`, press your record key, or press `V` in the screenshot picker. Drag an area, click a window, or click empty space for the whole monitor. A bar appears beside it: click your microphone, camera and desktop audio, or press `M`, `C` and `D`. Turin remembers them. Press Enter or click **Record**.

![The trail guide selected in record mode with microphone, camera, desktop audio and Record controls below it](docs/images/record.webp)

### 2. Record

A three-second countdown runs over the area, then recording starts. Press your record key again to stop.

![The countdown over the trail guide, with the timer and stop button outside the dashed recording boundary](docs/images/recording.webp)

Nothing of Turin ends up in the file. The recording is cropped to the area as it is captured, and the outline and timer sit outside it, or on another monitor. When you record a whole monitor and have no other, they aren't shown.

The first time you record each monitor, Hyprland's screen-share picker asks what to share. Pick that monitor; Turin remembers it. The area is fixed on the screen, so move a window and the area stays put. Rotated monitors can't be recorded yet.

### 3. Keep, export or edit

When you stop, a card with the first frame appears in the corner. It doesn't take the keyboard until you hover it.

<img src="docs/images/card.webp" alt="The card in the screen's corner after a recording, hovered, with Edit and Export" width="314">

| Key | On the card |
| --- | --- |
| Enter | Export with your last export settings, to your Videos folder |
| E | Edit |
| P | Keep the card on screen |
| X / Esc | Close |

The card fades after 10 seconds unless you hover it, keep it or export. The recording itself is always kept in your Videos folder as `turin-<date>_<time>.mkv`.

### 4. Edit

![The video editor showing the trail guide on a green backdrop with the Frame controls open above the timeline](docs/images/studio.webp)

The editor draws over your desktop like the screenshot editor; `W` moves it into a window and Turin remembers which you prefer. The toolbar holds undo and redo, the look (backdrop, frame, glass, camera), the tools (select, crop, zoom, cut), and export and close.

- **Crop** opens the whole recording. Drag the corners to resize the selection, or drag inside it to move it, then **Confirm crop**. Reopening Crop always shows the full recording, so you can expand an earlier crop.
- **Look**: the backdrop is your wallpaper, an image or a colour; the frame sets padding, corners and shadow; glass shows the backdrop through the recorded window. The camera stays opaque. If you recorded a camera, its popover sets its size, shape, corners and shadow, and you can drag it in the preview. **Blur** softens the room behind you and keeps you sharp, as video calls do; it is worked out on your computer, in the preview and in the export. New recordings keep your last frame and camera settings, the blur included.
- **Trim and cut.** Drag across a lane to select a range, then **Keep range** or **Delete**. `S` splits at the playhead. The cut tool (`C`) splits a track where you click; `V` returns to select. Click a clip and press Delete to remove it. The microphone and speaker buttons mute either track.
- **Zoom.** Press `Z`, or click an empty part of the Zooms lane. Select a zoom and the preview lights the area it zooms to: drag it to aim, and use the wheel or a corner to change the amount. Drag the zoom on the timeline, or its ends, to time it. Touching zooms move straight from one target to the next.

![The zoom target over the lake and cabin, with its duration selected on the Zooms lane](docs/images/zoom.webp)

### 5. Export

Click **Export** or press `E`. Choose MP4 or GIF, the width, frame rate and, for MP4, the quality, then **Choose file and export**. MP4 is H.264 with AAC audio; a GIF is a silent loop of the whole edit. Both are 16:9. Turin shows the file size when it finishes, warns when a GIF is over the 10 MB that GitHub and Discord accept, and remembers your choices for the card.

![The Export popover with format, width, frame rate and quality](docs/images/export.webp)

There is no project file. Export leaves the editor open so you can export again. Closing asks first if you changed anything since the last export. If Turin closes before you export, the next `turin --record` shows the unfinished edit on a card first: **Recover** opens it, **Discard** drops it.

| Action | Key |
| --- | --- |
| Play / pause | Space |
| Step a frame | Left / Right |
| Backdrop, frame, glass, camera | B, F, G, P |
| Crop; confirm it | K; Enter |
| Split at the playhead | S |
| Add a zoom at the playhead | Z |
| Cut / select tool | C / V |
| Delete the selected clip, range or zoom | Delete / Backspace |
| Export | E |
| Window or overlay | W |
| Undo / redo | Ctrl+Z / Ctrl+Shift+Z |
| Back out of a popover, selection or crop, then close | Esc |

### Limits

This version targets short SDR demos on a 16:9 canvas. Zooms are manual, and real camera and microphone synchronisation should be checked with your own devices.

## Files and settings

- **Screenshots** go to `~/Pictures/Screenshots` by default. Turin checks `OMACAP_SCREENSHOT_DIR` first, then `directory` in the config’s `[output]` section, then `OMARCHY_SCREENSHOT_DIR`.
- **Recordings** stay in `~/Videos/`. The card exports there too. In the editor you choose the destination.
- **Settings** live in `~/Library/Application Support/omacap/omacap.conf` on Mac and `~/.config/omacap/omacap.conf` on Linux (under `$XDG_CONFIG_HOME` if set). Turin keeps the original directory name so existing settings still work. See the [screenshot settings](snap/README.md#configuration-optional) for output and palette options. Turin replaces Omasnap’s `[background]` section with the editor’s backdrop controls.
- **Recents, saved looks and backdrop pictures** live beside the settings file on Mac and in `~/.local/state/omacap/` on Linux.

### Appearance

To override the default, add this section to `omacap.conf` and restart Turin. On Mac, quit Turin from the menu bar first.

```ini
[appearance]
theme = dark
```

Choose `light` or `dark` for Patchy’s Viewfinder palettes, `system` to follow Omarchy or macOS, or `custom` for your own colours. Remove the setting to restore the platform default. For a single launch, `TURIN_THEME` takes precedence over the file.

For `custom`, create an `appearance` folder next to `omacap.conf` and save your palette in `appearance/colors.toml`.

```toml
background = "#15130f"
foreground = "#f3eedf"
accent = "#91dd5a"
```

Turin reloads palette edits while running. An optional `appearance/shell.toml` can refine the controls with Omarchy’s `[popups]`, `[controls]` and `[tooltip]` settings. These colours affect the interface only. Your capture backdrop, annotations and exports stay the same.

## Development

Turin uses C++23, Qt 6, CMake and Ninja. Both platforms share the [Omasnap-derived editor](snap/VENDORED.md), previews, annotations and pins.

- **Mac** uses an [Objective-C++ host](macos/), ScreenCaptureKit and Apple Vision. See the [Mac build and test instructions](docs/verifying.md#on-a-mac).
- **Omarchy** uses Hyprland and Tesseract. The video editor lives in `src/` and `qml/`. Python and GStreamer record through the screen-cast portal, and FFmpeg encodes exports. See the [package recipe](packaging/PKGBUILD.in) for dependencies.

See [how Turin fits together](docs/architecture.md) for the capture and recording paths.

On Omarchy, run these commands from the repository root.

```sh
./scripts/build.sh
./build/turin
./scripts/test.sh
```

Tests also need `python-numpy` and `gst-libav`. `test.sh` runs Omasnap's smoke tests offscreen, then the integration suite: synthetic capture on every encoder path, timeline gestures, waveforms, recovery, preview/export consistency, cancellation and audio/video timing. CI builds packages against Omarchy stable and latest Arch on every pull request and every night, runs the tests under Xvfb, then installs each package in a fresh container, opens its editor and exports with it.

No container can record a screen. `./scripts/verify-desktop.sh <package or build/turin>` does that on your desktop without touching your session: it records through the real portal in a hidden nested Hyprland, through display changes, and exports through your display. `./scripts/doctor.sh` checks that the desktop can record and export at all. [Verifying Turin](docs/verifying.md) says which change needs which proof.

The pieces can be run by hand. `scripts/nested-hyprland.sh start <dir>` runs a nested Hyprland in a hidden window and prints the `WAYLAND_DISPLAY` and `HYPRLAND_INSTANCE_SIGNATURE` to use. `scripts/nested-portal.sh start <dir>` adds a private screen-cast portal with a scripted picker, and `tests/record-nested.py <dir>` records through it and checks that no Turin pixel is saved. `tests/picker-nested.sh <dir> build/turin` opens the screenshot picker on a second monitor there and moves the pointer to a third. Give Turin its own `OMACAP_RUNTIME_DIR` and XDG directories there, so it can't reach a running Turin. The headers of these scripts explain the rest.

In T3 Code, import **Build and run** and **Run tests** from **From t3.json** in the project scripts menu. The shared configuration also sets the Turin project icon. Both actions run on demand in the current thread's checkout.

For a per-user install, run `./scripts/install-local.sh` instead of installing the Arch package. It builds Turin and ends by printing the installed version. Its `~/.local/bin/turin` and desktop entry take precedence over the package, so remove them when you switch to the package.

See [Releasing Turin](docs/releasing.md) for preparing a draft release, verifying it on a desktop and publishing it on GitHub.

## License

[MIT](LICENSE). `snap/` is derived from [Omasnap](https://github.com/omacom/omasnap), MIT licensed, © 2026 Tobi Lütke ([its licence](snap/LICENSE)); its bundled fonts keep their OFL licences and its Lucide icons their ISC licence. The model behind the camera's background blur is MediaPipe's selfie segmenter, © Google, under the Apache License 2.0 ([details](models/README.md)). Multimedia dependencies retain their own licenses. Turin is independent and contains no Cap code or assets.
