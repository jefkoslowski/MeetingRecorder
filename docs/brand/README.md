# Meeting Recorder brand

Meeting Recorder records a meeting on your Mac and keeps it there. The mark is the app icon: seven waveform bars inside a ring, on an indigo squircle.

## Files

| File | Use |
| --- | --- |
| `icon.svg` | The app icon: a white waveform and a ring on an indigo gradient squircle. Drawn from `App/Resources/AppIcon.icon`. |
| `wordmark-light.svg`, `wordmark-dark.svg` | "Meeting", the icon's waveform, "Recorder", for light and dark backgrounds. |
| `logo-light.svg`, `logo-dark.svg` | Icon and wordmark side by side, with 22 units between them. |
| `social.svg` | The 1280×640 master of the repository's social preview. Export it to PNG when uploading. |

All text in these files is converted to outlines, so no font is needed to render them. `scripts/brand/make_brand.py` redraws every file (it needs `fonttools` and the two font files named in the script).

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
