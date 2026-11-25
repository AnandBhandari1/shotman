# Shotman

Shotman is a small macOS menu bar app for screenshots and screen recordings, with a command line tool (`shotman`) for scripts and agents. Both use one shared Swift library, ShotmanCore.

## Requirements

- macOS 14 or later
- Swift 5.10 or later (Xcode or Command Line Tools)
- Screen & System Audio Recording permission for Shotman (and for your terminal when you use the CLI)
- Microphone permission only when you record the microphone

## Build

```
swift build
scripts/build-app.sh
```

`scripts/build-app.sh` makes a release build and writes `build/Shotman.app` and `build/shotman`, both ad-hoc signed.

- `scripts/build-app.sh --bump` raises the patch version in `VERSION` first.
- `scripts/build-app.sh --bump --install` also replaces `/Applications/Shotman.app` and starts it.

## Menu bar app

Start it with `open /Applications/Shotman.app` or `open build/Shotman.app`. It has no Dock icon.

Hotkeys (Control + Option + Command):

- 1: screenshot full screen
- 2: screenshot window
- 3: screenshot area
- 4: record full screen
- 5: record window
- 6: record area
- 0: stop recording

The menu also has switches for microphone, system sound, 60 fps and the window after capture, plus Edit Last Shot, Open Recent and Open Captures Folder.

Captures are saved to `~/Pictures/Shotman` and copied to the clipboard.

## Command line

```
shotman shot [--area x,y,w,h | --window <id> | --display <id>] [--delay s] [--out file.png] [--overwrite]
shotman record [--area x,y,w,h | --window <id> | --display <id>] [--duration s] [--fps 30|60] [--delay s] [--mic] [--system-audio] [--no-cursor] [--out file.mp4] [--overwrite]
shotman list-windows
shotman list-displays
shotman version
shotman help
```

Output is JSON. Errors are JSON with `"ok": false` and a non-zero exit code.

## Project layout

- `Sources/ShotmanCore`: capture, recording, output and permission code
- `Sources/ShotmanApp`: menu bar app, area and window picker, preview window, editor
- `Sources/shotman`: command line tool
- `Resources/Info.plist`: app bundle template
- `scripts/build-app.sh`: build, sign and install script
- `VERSION`: app version
