# TrackpadClick

**Hear your clicks when your Mac's trackpad can no longer make you feel them.**

TrackpadClick is a tiny menu bar app for Macs whose Force Touch trackpad has **dead or weak haptic
feedback**. On these trackpads the "click" is not a physical button. A small vibration motor (Apple's
Taptic Engine) fakes it. When that motor fails, weakens, or stops working after a repair, the trackpad
still registers clicks but gives no feedback at all, and it is hard to tell whether a click happened.

TrackpadClick fills that gap: every time you click, it plays a short, realistic click sound through
the Mac's speakers, so you know the click registered, the way the trackpad used to tell you.

It is equally useful for anyone who simply wants audible click feedback, for example people who find
the haptic click too subtle.

---

## Features

- **A click sound on every press and release.** Works for the trackpad and for mouse clicks
  (left, right and other buttons), in every app and on the menu bar.
- **Two sounds to choose from:**
  - **MacBook Pro (recorded):** a real MacBook Pro trackpad press and release (default).
  - **Classic tick:** a short, crisp tick.
- **Click volume that ignores the Mac's volume keys.** Five levels, from *Very soft* to *Very loud*,
  set only in the app's menu. The app reads the Mac's current volume on the fly and cancels it out, so
  turning music up or down does not change your clicks. A line in the menu shows down to which Mac
  volume the click stays steady.
- **First click after typing plays in full.** The audio wakes up as soon as you move the pointer,
  before you click.
- **Optional release click**, a **Test sound** button, an **on/off switch**, and **Open at login**.
- **No sound files.** Both sounds are stored in the code as numbers and generated in memory at
  startup. The app bundles and plays no MP3 or WAV.

## Compatibility

| | |
|---|---|
| **macOS** | 11 Big Sur and later |
| **Processors** | Universal app: runs natively on **Intel** and **Apple Silicon** (M1 and later); no Rosetta needed |
| **Made for** | Any Mac with a Force Touch trackpad whose haptics are dead or weak, such as the 12-inch Retina MacBook (2015–2017), MacBook Pro (2015 and later) and MacBook Air (2018 and later). It also works with external mice and Magic Trackpads. |
| **Audio output** | Built-in speakers, headphones, and external outputs. It follows the Mac when you switch output. |

Developed and used day to day on a 12-inch Retina MacBook (Intel Core M) running macOS Big Sur.
The Apple Silicon build is compiled and signed, but it has not yet been tried on an M-series Mac.

## Lightweight by design

TrackpadClick is built to sit in the menu bar all day without being noticed:

- **Small:** the app itself is about **0.4 MB**; most of the ~0.6 MB download is its icon.
- **No CPU when idle:** it uses no timers or polling. It only wakes when macOS reports a click or,
  while asleep, the first pointer movement.
- **Audio switches itself off** after 20 seconds without clicks, so it uses nothing while you read or
  type.
- **Little work per click:** the sounds are precomputed once, at the speaker's own sample rate, so
  nothing is decoded or converted while playing. The Mac's volume is re-read only when it actually
  changes.
- **About 28 MB of memory**, mostly the standard macOS app frameworks.
- **No network access and no data collection.** The app never connects to the internet.

## Installing

1. Download `TrackpadClick-v1.12.zip` and unzip it.
2. Drag **TrackpadClick.app** into **Applications**.
3. Open it for the first time. The app is not notarised by Apple, so macOS asks for confirmation:
   - **macOS 11–14:** right-click the app → **Open** → **Open**.
   - **macOS 15 and later:** double-click the app, close the warning, then go to
     **System Settings → Privacy & Security** and click **Open Anyway**.
4. A cursor icon appears in the menu bar. Click it, choose your sound and volume, and turn on
   **Open at login**.

## Building from source

You need a Mac with the free Xcode Command Line Tools (`xcode-select --install`); the full Xcode app is
not required.

```sh
cd TrackpadClick
./build.sh
```

This compiles a universal app (Intel and Apple Silicon, macOS 11+), adds the icon, signs it ad hoc and
writes `TrackpadClick.app` next to the script.

Each push to this repository also builds the app on GitHub's macOS machines
(`.github/workflows/build-trackpadclick.yml`) and publishes the zip to the `builds` branch.

### Project layout

```
README.md                               this file
TrackpadClick/main.swift                the whole app (one Swift file, ~600 lines)
TrackpadClick/Info.plist                app metadata (version, icon, menu bar only)
TrackpadClick/build.sh                  build script
TrackpadClick/icon/icon.svg             app icon, editable source
TrackpadClick/icon/icon_1024.png        app icon, rendered (turned into AppIcon.icns at build time)
.github/workflows/build-trackpadclick.yml   automatic build on GitHub
```

### Diagnostics

To see what the app reads from the Mac's volume:

```sh
/Applications/TrackpadClick.app/Contents/MacOS/TrackpadClick --volume-report
```

## Limits

- The sound comes from the speakers, not from under your finger, so it confirms a click by ear; it
  cannot recreate the physical feel.
- When the Mac's volume is very low or muted, the click gets quieter or silent. No app can make the
  speaker louder than the Mac allows. Lower click levels stay steady down to lower Mac volumes.
- Force click (the deeper second press) does not get its own sound.

## Credits

The "MacBook Pro (recorded)" sound is taken from
[BigSoundBank sound no. 1738, "MacBook Pro trackpad, single click"](https://bigsoundbank.com/macbook-pro-trackpad-single-click-s1738.html)
by Joseph Sardin, released into the public domain (CC0).

Version 1.12
