# Brahma promo

What is needed to make Brahma's announcement film again (vertical, 1080 x 1920, 24 fps, 27.4 seconds, for Instagram), and the Brahma logo.

- `logo/` holds the mark, the lockups, the app icon and the favicon. `build_logo.py` draws all of them.
- `film/` holds the film. The finished file and the painted footage are too big for git; see [Source footage](#source-footage).

## The film

A knight sits at a tech worker's desk on a vast plain, at night, under a total eclipse. The laptop is the only lamp. Brahma starts, and the companies it runs open as windows on the plain. Whatever runs in a window comes to life and steps out of it.

It is cut to 140 BPM: 64 beats, 658 frames. `film/clock.py` holds the beat of everything that happens, for picture and sound.

| Beats | Frames | Shot | What happens |
|---|---|---|---|
| 0-6 | 1-62 | `vigil` | From behind, far away. "One person. Three companies. No employees." The laptop opens |
| 6-18 | 63-185 | `boot` | Over the knight's hands. The app starts; the name, and what Brahma does; four windows fly out of the laptop and get to work |
| 18-26 | 186-267 | `reel` | Nightreel makes films. Windows full of them stand on the plain, and a whale swims out of one |
| 26-36 | 268-370 | `okra` | Okra Club designs and sells clothes. A drawing becomes the print on a hoodie, and its wearer leans out of the window |
| 36-44 | 371-453 | `bird` | Queuebird sells support software. Customers ask, and are answered in seconds. Doves fly out of the answers; the large one sweeps over the lens |
| 44-52 | 454-535 | `cash` | The phone shows the bank account and prints banknotes into a ring round the eclipse |
| 52-64 | 536-658 | `end` | The notes whirl and snap into the Brahma mark. Name, "Coming soon to Mac", github.com/08chandra/brahma |

During `reel` and `okra` an old monitor on the desk shows the same bank account. It pushes out a note at every payment, and the note breaks into gold dust that drifts to the eclipse.

Everything in it is invented: companies, sums, people, banknotes. The film says so: "Simulated footage. Not real earnings." The app on the laptop is the real one, rebuilt as a web page and measured against a screenshot (`screens/app_check.py`).

## How it is made

1. **Layout.** `blender/stage.py` sets up the desk, the knight and the camera of every shot in plain grey, so that place, scale and anatomy are right before anything is painted.
2. **Painting.** `paint/paint.sh` turns a layout into a photograph (GPT Image 2.6), `paint/edit.sh` changes one thing in it (Seedream 5.5), `paint/move.sh` films from the first picture to the last at native 1080 x 1920 (Kling 4.5). These run on Higgsfield and cost credits. The words are in `paint/prompts/`.
3. **Screens.** `screens/` is the app on the laptop. `windows/windows.html` is what runs in the open windows, on the phone and on the old monitor. Headless Chrome photographs both, frame by frame.
4. **Money.** `blender/stream.py` films the banknotes in 3D; `note.py` draws them.
5. **Picture.** `comp.py` puts it together in linear light: windows that fly out of the laptop, the films moving inside them, the live app, doves, money, lettering (`letters.py`), grain. `clean.py` and `track.py` prepare the clips for it, `doves.py` cuts out the birds.
6. **Sound.** `sound.py` makes every sound from scratch on the beat (`foley.py` holds the instruments). `sound_check.py` measures the mix and whether it hits the picture. There is no music: the song is added in Instagram, starting on a drop at 0:00.

## Making it again

```sh
export PROMO_WORK=/path/to/a/copy/of/the/source/footage
export PROMO_NODE=/folder/with/puppeteer-core     # npm i puppeteer-core
export PYTHON=/python/with/the/packages           # numpy scipy opencv-python skia-python uharfbuzz pillow
promo/film/film.sh                                # or single steps: film.sh picture file
```

This runs steps 3 to 6 in about seven minutes and writes `film/night/file/brahma-promo.mp4`, a copy under 30 MB and the cover picture into `$PROMO_WORK`. It needs a Mac with Blender 5.3, ffmpeg, Node and Google Chrome, and about 10 GB of free space.

To change a few frames only: `comp.py --frames 454-535 --out DIR`.

### Source footage

`$PROMO_WORK` starts with these files. They came from the painting step or were solved once, and cannot be made again exactly:

| Folder | What |
|---|---|
| `film/night/clip/` | the eight filmed clips, and the painted pictures that most of them start or end on |
| `film/night/win/` | the desk with empty windows, and the money shot without its money |
| `film/night/ui/_src/`, `film/ui/_src/` | pictures inside the windows and in the app; the system symbols (`screens/symbols.swift`) |
| `film/props/` | the sixteen small films, the banknote engraving, textures |
| `assets/`, `hands/`, `laptop/`, `phone/` | the knight's body, the pose of the hands, baked textures; only for `blender/stage.py` |
| `fonts/` | Grenze Gotisch, Grenze and Inter, all under the Open Font License |

## Rules

- Everything that has to be read stays inside x 50-960, y 236-1540. Instagram covers the rest.
- No real brands, banks, currencies or people.
- Ink `#0E1217`, bone `#F3EBDD`, marigold `#FFB224`.
