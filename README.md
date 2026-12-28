<p align="center"><img src="docs/icon.png" width="112" alt=""></p>

# Klatka

Klatka makes films out of the photos and videos on your NAS or your Mac. It picks the good shots, cuts them to a song and adds titles, maps and transitions. Then you can change whatever you like. *Klatka* is Polish for a single frame of film.

It runs entirely on your Mac. No picture is uploaded, and there is no account or subscription.

![The editor with a film about a road trip](docs/editor.jpg)

*The pictures on this page are free ones from Unsplash and the US National Park Service, see the [credits](docs/CREDITS.md).*

## What it does

- **Finds the occasions.** Trips, birthdays and days at the beach appear as suggestions, taken from dates, places, folder names and what the pictures show. Click one, or choose dates and folders yourself.
- **Picks the shots.** Screenshots, blurry pictures and near duplicates stay out, and so does anything too private to show around. You can always add a picture or lock it.
- **Listens to the song.** Cuts fall on beats, chapters begin where the music changes, and the biggest moment waits for the drop.
- **Makes the most of videos.** A long clip can appear several times, each time with another part of it. Some are cut on the beat and jump a few seconds ahead with every cut. A slider says whether a film should be mostly photos or mostly videos.
- **Works with depth.** Photos get a slow camera move with real layers. Titles can stand behind people, and somebody can step out of the picture.
- **Knows what to do with upright videos.** In a wide film they aren't just cropped. Some stand whole in front of their own blurred light, some pull back or go in on a face, two or three stand side by side, and a crop follows whoever moves. They fill the frame only if nobody gets cut off.
- **Keeps good sound.** Laughter and singing from your videos stay in the film, and the music makes room for them.

![Twelve moments from the same film](docs/film.jpg)

You can edit everything on a timeline or a storyboard: trim, swap, reorder, slow down, reframe, retitle. For every shot Klatka sorts all of your material by how well it fits there, and you can filter it by photos and videos. When you make a shot shorter, a new picture takes the time that becomes free, or the next shot gets longer if you prefer that. Seven beginnings and four endings can be tried on a finished film with a click, and the rest of it stays as it is.

The storyboard shows the film as cards under a small player and a strip with the song, the photos and the videos. There you can look at only the photos or only the videos, replace or lock a whole chapter, or move it to another place.

"Another version" cuts the same material differently and keeps what you locked. Films export as HEVC in 480p, 720p, 1080p, 1440p or 4K with 24, 25, 30, 50 or 60 frames per second, in 16:9, 9:16, 1:1 or 4:5.

About a thousand free songs are built in as a list, by Scott Buckley, Kevin MacLeod and artists on the Internet Archive. You can listen before you choose, and your own files work too.

![Choosing a song](docs/music.jpg)

Several folders are no problem: each keeps its own catalogue, and you switch between them in a menu. New photos are found when Klatka opens. Only folders that changed since the last time are listed, so with 100,000 files on a NAS that takes under a second. The library (⌘4) shows what is in a folder, what Klatka sees in a picture, which films use it and how much space everything takes. Whatever you delete there is a copy on your Mac, never a photo.

A memory card can be used just once. Klatka notices when you put one in and offers it. It shows only what is on the card at that moment, so nothing from last time turns up after you have emptied it. A film from a card keeps copies of its pictures, and Klatka tells you when the card can come out. "Use a Folder Once…" does the same with any other folder.

![The library with one video chosen](docs/library.jpg)

## What you need

- A Mac with an Apple chip and macOS 26
- Photos on a NAS that you can reach over SSH, or in any folder your Mac can open
- About 10 GB of free disk space, better 40

Klatka was made for a UGREEN NAS (UGOS). Another NAS works if it runs Linux and has `python3`, `unshare`, `find`, `exiftool` and `ffmpeg`. If it doesn't, connect it in the Finder and choose the folder instead.

## Getting started

There is no download yet, so you build the app yourself. The Command Line Tools are enough (`xcode-select --install`).

    git clone https://github.com/bishonen/klatka.git
    cd klatka
    ./scripts/build-app.sh
    open -a Klatka

The script puts the app into your Applications folder, so Spotlight and Raycast find it. Run it again after an update, with Klatka closed. `./scripts/build-app.sh some/folder` builds it somewhere else.

The first build also compiles ffmpeg, which takes about two minutes. When Klatka starts, it asks where your photos are and downloads its models (about 1.4 GB, once).

[`handoff/START HERE.html`](handoff/START%20HERE.html) explains the setup step by step, including the NAS. [`handoff/CLAUDE.md`](handoff/CLAUDE.md) is the same for Claude, if you want help from it.

## Your photos can't be changed

- **On a NAS**, every command runs in a private mount namespace in which the photo folder is mounted read-only ([`NAS.swift`](Sources/KlatkaCore/NAS.swift)). The helper checks that before it does anything, and refuses to start if the folder can be written to.
- **In a folder**, ffmpeg and exiftool run under `sandbox-exec` with a rule that forbids writing there.

Everything Klatka makes stays on the Mac: the catalogue, films, music and models in `~/Library/Application Support/Klatka`, and working copies in `~/Library/Caches/Klatka`. The working copies are kept below 40 GB and a third of the free space, and can be deleted at any time while Klatka is closed.

If you used the app when it was still called Kadr, its folders keep their old name and your films stay in the list.

## How a film is made

1. **Index.** Names, dates and places are read from the file headers. Pictures from WhatsApp have no date inside, so it comes from their name.
2. **Look.** Once per file: faces, smiles, sharpness and composition (Apple Vision), what the picture shows (SigLIP 2), laughter and voices (SoundAnalysis), movement of the camera and of the people.
3. **Listen.** Beats, bars, sections, energy and the drop.
4. **Direct.** Days become occasions, and occasions become chapters. Cut points are chosen on the beat. Then the pictures are cast into them so that energy matches the music, shot sizes alternate, the eye doesn't have to jump, and time runs forward. See [`Director.swift`](Sources/KlatkaCore/Director.swift) and [`Staging.swift`](Sources/KlatkaCore/Staging.swift).
5. **Render.** One Metal pipeline draws both the preview and the export.

Most joins are plain cuts. The rest follow from movement and mood. [`Pieces.swift`](Sources/KlatkaCore/Pieces.swift) decides where a film may show off: four panels that open one by one on the beat, prints thrown on a table, a gallery to walk through, a map between two places, time running backwards. Each has a limit per film and waits for a strong beat. The "Effects" slider says how much of it there is.

[`Cutout.swift`](Sources/KlatkaCore/Cutout.swift) cuts people out with BiRefNet: the whole picture first, then a close-up of every head for the hair. It gives the result a score. Below 0.60 a photo stays flat, and below 0.90 no title goes behind it. LaMa paints the background the people were covering, so nothing smears when the layers move apart.

## Command line

The app contains a tool that does the same without a window: `/Applications/Klatka.app/Contents/Helpers/klatka`.

    klatka places                                          # your folders; "klatka places use 2" opens the second
    klatka index                                           # reads what is new
    klatka analyze --from 2026-05-01 --to 2026-05-31
    klatka make    --from 2026-05-01 --to 2026-05-31 --title "West Coast" --music song.mp3 --length 75 --out a.klatka
    klatka change  --project a.klatka --opening trace --ending prints --out b.klatka
    klatka sheet   --project a.klatka --out sheet.jpg      # one frame per shot
    klatka render  --project a.klatka --out a.mp4 --height 720 --fps 30
    klatka doctor                                          # says what is missing

`klatka help` lists the rest. Some options for `make`: `--opening letters|behind|simple`, `--design classic|modern|editorial|quiet`, `--ending rewind|prints`, `--flair 0…1`, `--video 0…1` (how much of the film should be video), `--upright auto|whole|fill`, `--size 1080x1920`, `--seed 3`.

## Checks

These drive the real app with a copy of a film, and leave your films alone.

    K=/Applications/Klatka.app/Contents/MacOS/Klatka
    $K --open a.klatka --exercise            # every edit, films, playback
    $K --open a.klatka --mouse --exercise    # gestures on the timeline, keys
    $K --open a.klatka --remake --exercise   # beginnings, endings, lengths, jump cuts, other pictures, chapters
    $K --open a.klatka --again --exercise    # cutting the same film again
    $K --open a.klatka --tricks --exercise   # panels, prints, time, music browser
    $K --open a.klatka --upright --exercise  # the ways an upright picture can be shown

`./scripts/package.sh` builds a disk image to pass on, and stops if anything personal ended up in it.

## Limits

- The app is in English. Titles in the films can be English, German or Polish.
- It isn't registered with Apple. A copy that you download or get from a friend has to be allowed once in the system settings. One you build yourself opens normally.
- Names for places come from the nearest town, so a day in a national park may be called after a village you never visited. Click a title on the timeline to change it.
- The filter for private pictures is good but not perfect. Look through a film before you share it.

## Contributing

Ideas and pull requests are welcome, see [CONTRIBUTING.md](CONTRIBUTING.md).

## Licence

Klatka is under the [MIT licence](LICENSE). It uses ffmpeg, ExifTool, SigLIP 2, Depth Anything V2 Small, BiRefNet, LaMa, Natural Earth and GeoNames, all under open licences of their own: see [THIRD-PARTY.md](THIRD-PARTY.md). If you share a film with a song that asks for it, name the musician. "Copy credit" gives you the line.
