# Meeting Recorder brand

Meeting Recorder records a meeting on your Mac and keeps it there. The mark is the app icon: seven waveform bars inside a ring, on an indigo squircle.

## Files

| File | Use |
| --- | --- |
| `icon.svg` | The app icon: a white waveform and a ring on an indigo gradient squircle. Drawn from `App/Resources/AppIcon.icon`. |
| `wordmark-light.svg`, `wordmark-dark.svg` | "Meeting", the icon's waveform, "Recorder", for light and dark backgrounds. |
| `logo-light.svg`, `logo-dark.svg` | Icon and wordmark side by side, with 22 units between them. |
| `social.svg` | The 1280×640 master of the repository's social preview. Export it to PNG when uploading. |
| `demo.gif`, `demo.mp4`, `demo-poster.png` | The 20-second demo, 800×600: a recording started from the menu bar, the transcript with speakers and chapters, a click on a line playing from it. The GIF is for the README, the silent H.264 MP4 and its poster for the site. |

All text in the SVG files is converted to outlines, so no font is needed to render them. `scripts/brand/make_brand.py` redraws every SVG file (it needs `fonttools` and the two font files named in the script).

## Colours

| Name | Hex | Use |
| --- | --- | --- |
| Indigo top | `#33385C` | Top of the icon gradient |
| Indigo bottom | `#0D0F24` | Bottom of the icon gradient; the social image runs the same gradient, `#33385C` to `#0D0F24`, top to bottom |
| Ink | `#14162E` | Light wordmark text |
| Paper | `#F4F5FF` | Dark wordmark text |
| Wave, light | `#4A52A0` | The waveform in the light wordmark |
| Wave, dark | `#A9B1FF` | The waveform in the dark wordmark |
| Tagline | `#C9CEFF` | The tagline on the social image |

## Type

Space Grotesk Bold (SIL Open Font License) for the wordmark, as outlines only. Manrope Medium sets the tagline on the social image. The app itself uses the system font.

## Rules

- Use the light files on light backgrounds and the dark files on dark ones. Do not put the light wordmark on a dark background.
- Do not recolour, stretch, rotate or re-letter the icon or the wordmark, and do not set the wordmark in a font.
- The waveform between the words is always the icon's seven bars, in their order.
- Keep clear space around the logo of at least a quarter of the icon's height.
- Tagline: "Record meetings. Keep them on your Mac." It sits under the logo on the social image, in the tagline colour.
- The app name is "Meeting Recorder" in running text.

## The demo

The demo shows the real app over throwaway data, never a screen recording, so nothing personal can be in it.

```sh
scripts/demo/run.sh /tmp/meeting-demo                       # builds the Demo configuration and plays the script (about two minutes)
PATH=$PATH:~/.cargo/bin scripts/demo/assemble.py /tmp/meeting-demo/frames   # writes docs/brand/demo.gif, demo.mp4, demo-poster.png
```

- The Demo configuration compiles `App/Demo` with the `DEMO_MODE` flag. It reads and writes only the scratch folder named by `MEETING_DEMO_DIR` (a scratch Meetings folder and a scratch Application Support, with the speech model linked in read-only), keeps its settings under its own bundle ID, and plays the bench's `call` fixture (piper voices, public domain or CC0) in place of the microphone and the process tap. `scripts/test.sh` builds a Release app and fails if it carries any of that.
- The recording, the saving, the real transcription (the speakers) and the library are the app's own. The window is drawn by the window server from the app itself, on a neutral stage; the stage adds the menu bar and the menu bar item's menu (an `NSMenu` cannot be drawn into an image, so the menu is redrawn from the same titles and state), and the pointer. The chapters are written by the demo script, because the call is under the 3 minutes the chapters step needs and the model that writes them should not run.
- The app takes the focus for the run, so its window draws as it does for a person. Leave the keyboard alone until it ends.
- `assemble.py` cuts the frames to 20 seconds. The GIF is written with [gifski](https://gif.ski) (`cargo install gifski`); when it is over 8 MB the frame rate comes down first, then the width, never the length. The MP4 is H.264 without audio, with its index first, under 1 MB.
