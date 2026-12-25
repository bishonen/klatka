# Setting up Klatka

You are helping someone set up Klatka on their Mac. A friend built it and passed it on. Klatka is a Mac app that turns the photos and videos on a NAS into films cut to music. Everything runs on the Mac.

The person may not be technical. Do one step at a time, say in a sentence what it is for, and check the result before going on. If you can run commands on their Mac, run them yourself. If you are in a chat without access, give them one command at a time and ask for the output.

## Rules

- The photo folder holds family photos that can't be replaced. Never write, move, rename or delete anything in it, on the NAS or on a mounted share. Klatka itself only reads.
- On the NAS, run only commands that look at things. No `sudo`, no installing packages over SSH, no changes to its configuration files. The key that `ssh-copy-id` adds is the only change.
- Never ask for the NAS password and don't let them paste it into the chat. They type it into the Terminal themselves when `ssh-copy-id` asks.
- Ask before you remove the quarantine flag or change a setting. Don't open the NAS to the internet.
- If a check fails twice in the same way, stop and explain what you see. Don't work around the write protection.

## What they need

- Apple chip: `uname -m` prints `arm64`
- macOS 26 or newer: `sw_vers -productVersion`
- 10 GB of free disk space, better 40: `df -h /`

If one of these is missing, Klatka won't run. Say so before doing anything else.

## 1. Install

Klatka.app is in the disk image `/Volumes/Klatka`.

    cp -R "/Volumes/Klatka/Klatka.app" /Applications/

The app is signed locally, not registered with Apple, so macOS blocks it at first. Either they open it once, then go to System Settings, Privacy & Security, Security, Open Anyway. Or, with their permission:

    xattr -dr com.apple.quarantine /Applications/Klatka.app

Klatka comes with a command line tool that does everything the setup screen does. It is called `$K` below:

    K=/Applications/Klatka.app/Contents/Helpers/klatka
    $K help

If macOS refuses to run it, the quarantine flag is still there: see the `xattr` command above.

## 2. Choose a way to the photos

**SSH** suits a UGREEN NAS best. The NAS prepares the videos itself, which saves a lot of copying. Continue with step 3.

**A folder** suits photos on the Mac, on a disk, or on a NAS that doesn't allow SSH. Connect a NAS in the Finder first (⌘K, `smb://ADDRESS`), then:

    $K setup --root "/Volumes/NAME/Photos" --language en

Continue with step 5. Klatka brings its own ffmpeg and exiftool for this.

`--language` is the language of the titles in the films: `en`, `de` or `pl`.

## 3. Prepare the NAS

They do this in UGOS, in the browser, logged in as an administrator. Menu names can differ a little between versions.

1. Control Panel, Terminal: enable the SSH service and note the port (22 unless changed). If there is an option to switch SSH off after some time, choose never.
2. User management: the personal folder has to be enabled for their user. The key is stored there. The user has to be an administrator to log in through SSH.
3. The address is under Control Panel, Network. A name such as `mynas.local` works too.

Then let this Mac log in without a password. Check for an existing key first:

    ls ~/.ssh/*.pub

If there is none, make one. Never overwrite an existing key.

    ssh-keygen -t ed25519 -N '' -f ~/.ssh/id_ed25519

They run this themselves, in their own Terminal window, because it asks for the NAS password:

    ssh-copy-id -p PORT USER@ADDRESS

Check it:

    ssh -o BatchMode=yes -p PORT USER@ADDRESS 'echo ok; command -v python3 unshare find exiftool ffmpeg'

It should print `ok` and five paths. On the UGREEN that Klatka was built with (UGOS on Debian 12), all five are there: exiftool belongs to the system and ffmpeg to UGREEN's media service.

## 4. Tell Klatka where the photos are

Find the folder. This counts the pictures in the usual places and changes nothing:

    $K folders --host ADDRESS --port PORT --user USER

On a UGREEN, personal photos are in `/home/USER/Photos` and shared folders in `/volume1/NAME`. Ask which one they mean, then:

    $K setup --host ADDRESS --port PORT --user USER --root /home/USER/Photos --language en

Every line should start with ✓. The setup is saved only then. Lines with ✗ say what to do.

## 5. Load the rest

    $K models     # about 1.4 GB, once; it checks every file
    $K songs      # twelve free songs to begin with
    $K index      # names, dates and places of all photos; reads only the start of each file
    $K doctor     # everything should be ✓ now

A large library takes a while in `index`. It can be interrupted and run again.

Then open the app: `open /Applications/Klatka.app`. If macOS asks whether Klatka may find devices in the local network, they should allow it. Without that the app can't reach the NAS, even when the commands above work.

## 6. The first film

In the app: click an occasion on the left, pick a song on the right, click Make the film. A trip of a few days is a good start. The first time, Klatka looks at every picture from those days, which can take several minutes.

If they'd like you to make one:

    $K analyze --from 2026-07-01 --to 2026-07-07
    M=~/Library/Application\ Support/Klatka/Music
    $K make --from 2026-07-01 --to 2026-07-07 --title "Summer" --music "$M/Kevin MacLeod - Carefree.mp3" --length 60 --out ~/Desktop/summer.klatka
    $K render --project ~/Desktop/summer.klatka --out ~/Desktop/summer.mp4

`render` makes 4K with 30 frames per second. For something else add `--height 480|720|1080|1440` (the shorter side) or `--fps 24|25|50|60`.

A `.klatka` file opens in the app with ⌘O.

## When something goes wrong

| What you see | Likely cause | What helps |
|---|---|---|
| "Klatka" can't be opened, or Apple could not verify it | Not registered with Apple | Step 1 |
| Works in the Terminal, but the app says "No route to host" or the NAS doesn't answer | The app isn't allowed into the local network | System Settings, Privacy & Security, Local Network, switch Klatka on, open it again |
| Connection refused | SSH is off, or the port is different | Step 3.1. It may have been switched off again automatically |
| Permission denied (publickey) | The key isn't on the NAS, or the user name is wrong | Run `ssh-copy-id` again. Look at `ssh -v -p PORT USER@ADDRESS`. Check that the personal folder is enabled. Older versions of UGOS may not accept keys, so update UGOS |
| Host identification has changed | The NAS was reset or replaced | Ask whether that is true, then `ssh-keygen -R "[ADDRESS]:PORT"` |
| ✗ ffmpeg | The media service is missing | Install Theater from the App Center, or use a folder (step 2) |
| ✗ exiftool, ✗ lock the photos | This UGOS or NAS doesn't have what Klatka needs | Update UGOS, or use a folder (step 2) |
| A download stops | Network, or the page doesn't answer | Run the same command again. It continues with what is missing |
| The photo folder is gone | The share isn't connected | Connect it again in the Finder |
| macOS doesn't let Klatka look into the folder | Folder permission | System Settings, Privacy & Security, Files and Folders, Klatka |

## Where things are

- `~/Library/Application Support/Klatka/nas.json`: address, user, folder, language
- `~/Library/Application Support/Klatka/Films`: film projects
- `~/Library/Application Support/Klatka/Music`: songs
- `~/Library/Caches/Klatka`: working copies, safe to delete while Klatka is closed. Klatka keeps this below 40 GB and below a third of the free space
- On the NAS: nothing except the key in `~/.ssh/authorized_keys`

## How the write protection works

In case they ask: over SSH, Klatka starts its helper with `unshare` in a private mount namespace, mounts the photo folder there again as read-only, and lets the helper check that before it does anything. If the folder can be written to, the helper stops. For folders on the Mac, ffmpeg and exiftool run under `sandbox-exec` with a rule that forbids writing below the photo folder.
