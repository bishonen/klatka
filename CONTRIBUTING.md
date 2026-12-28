# Contributing

Ideas, bug reports and pull requests are welcome. For anything bigger than a fix, please open an issue first, so that nobody builds something twice.

## Building

You need a Mac with an Apple chip, macOS 26 and the Command Line Tools (`xcode-select --install`). Xcode isn't necessary.

    ./scripts/build-app.sh
    open -a Klatka

This puts the app into your Applications folder. To keep the Klatka you use apart from the one you work on, name a folder: `./scripts/build-app.sh out`. The first build also compiles ffmpeg, which takes about two minutes.

To try something without touching your own library, use a separate profile. Klatka then keeps its catalogue, films and copies in that folder, and starts with the setup:

    CFFIXED_USER_HOME=/tmp/klatka-test out/Klatka.app/Contents/MacOS/Klatka

`scripts/test-cards.sh out/Klatka.app folder-with-pictures` plays through what happens with a memory card, on a disk image and with a profile of its own.

## Rules that don't bend

- **Photos are never changed.** Nothing may write to the photo folder. Every command on the NAS goes through `NASConnection`, which mounts the folder read-only first. For local folders, helper programs run in a sandbox that can't write there. Don't add a way around either of them.
- **Pictures stay at home.** Klatka downloads models, songs and a list of towns. It uploads nothing.
- **Only open licences.** New models, code and music need a licence that allows everybody to use and share them, commercial use included. Check the licence of the weights as well as the code, because they often differ. Add the part to `THIRD-PARTY.md`.
- **No private pictures in issues or pull requests**, neither yours nor anybody else's. The pictures listed in `docs/CREDITS.md` are free to use for examples.

## Before you send it

Run the checks from the README. They drive the real app with a copy of a film. If you changed how a film is cut, add one or two frames or a short clip that shows the difference.

If you replace the picture model, everything that compares pictures needs new numbers: `Sight.alike`, `Axes` in `Director.swift` and the limits in `Occasion.swift`. Raise `Sight.version`, so that pictures are looked at again.

## Where things are

`Sources/KlatkaCore` holds everything that can work without a window: the NAS, catalogue, picture and music analysis, the director and the renderer. `Sources/KlatkaApp` is the app, `Sources/klatka` the command line tool. The README explains how a film comes together.

By sending a pull request you agree that your contribution is under the MIT licence.
