<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/banner-dark.png">
  <img src="docs/banner-light.png" alt="Tapestry: tap, hold, or swipe. Run anything. A macOS menu bar app that turns trackpad taps, holds, and diagonal swipes into keys, Shortcuts, and apps.">
</picture>

<p align="center">
  <a href="https://github.com/HMDRAMS-DEV/tapestry/releases/latest"><b>Download for macOS</b></a>
</p>

Tapestry turns trackpad gestures into actions, without BetterTouchTool. Tap five fingers to press Return, hold three to keep Option down for push-to-talk, or swipe four fingers up-right to run a Shortcut.

## Gestures

Each gesture is a finger count and a motion:

- **Fingers:** three, four, or five.
- **Tap:** rest the fingers without moving, then lift within 0.6 seconds. Quicker touches than the tap press time (Settings, 200 ms by default) are ignored, so drags and swipes don't trigger taps.
- **Hold:** rest the fingers for a moment. A key stays down until you lift.
- **Swipe:** up, down, left, right, or diagonal, within a second. It runs as soon as the fingers travel about a sixth of the trackpad's height, without waiting for them to lift. Straight swipes must stay within 20° of their direction, diagonals within 12° of a true diagonal, like corner to corner. Movements in between are left to macOS.

Only the fingers that make the gesture are counted. A thumb resting on the trackpad, or a palm or arm brushing its edge, is left out, so it doesn't turn a three-finger swipe into a four-finger one. Those touches still reach macOS as usual.

Each gesture runs in every app, or only in the apps you add under **Apps** on its card. When two gestures match, one set for the app in front runs before one for all apps, so the same swipe can press different keys in different apps.

To set a gesture by doing it, open its card, click **Record Gesture**, then tap, hold, or swipe on the trackpad. Tapestry fills in the fingers and motion, or says why the gesture didn't count. Gestures don't run their actions while recording.

## Actions

- **Key:** any key or shortcut, like Return, ⌘↩, or Option on its own. Click the key field and press it.
- **Shortcut:** runs one of your Shortcuts.app shortcuts by name.
- **Open:** opens an app or a link.

## Setup

1. Build and open Tapestry (see below). The woven glyph appears in the menu bar, and the gestures window opens.
2. Grant Accessibility when macOS asks. Tapestry needs it to press keys. If you missed the prompt, use **Allow** in the menu bar popover.
3. While the app in front has a swipe for the fingers on the trackpad, Tapestry stops them from also scrolling the page. Otherwise it only listens to the trackpad, and can't stop macOS from also acting on the same gesture. If a three-finger tap also looks things up, turn off Look up & data detectors in System Settings > Trackpad. If your swipes also switch Spaces, move those system gestures to a finger count you don't use here.

**Open Tapestry at login** is in Settings.

## How it works

Tapestry reads raw touches from Apple's private `MultitouchSupport` framework, the same one BetterTouchTool uses. It follows each contact to pick out a gesture's fingers, setting aside ones that land on the very edge or that were already resting when the fingers arrived. For those fingers it tracks the most down at once, how long they stayed, how far their center moved, and whether they all moved the same way. When that matches a gesture for the app in front, it posts key events with `CGEvent`, runs `shortcuts run`, or opens the app or link with `NSWorkspace`. An event tap drops scroll events while the fingers of a swipe set for the app in front travel together. Two fingers scrolling beside a resting one scroll as usual. Tapestry has no network access and no analytics. It stores only your gestures.

Because the framework is private, a future macOS update could break it.

## Install

Download `Tapestry.dmg` from the [latest release](https://github.com/HMDRAMS-DEV/tapestry/releases/latest), open it, and drag Tapestry to Applications. It is signed and notarized.

## Build

Requirements: macOS 15 or later on Apple silicon and the Xcode Command Line Tools. You don't need Xcode.

```sh
./build.sh
open build/Tapestry.app
```

macOS ties the Accessibility permission to the app's signature. `build.sh` signs with a code signing certificate named "Tapestry Local Signing" if your keychain has one, so the permission survives rebuilds. Without it the build is ad-hoc signed, and after each rebuild you need to remove Tapestry from System Settings > Privacy & Security > Accessibility and add it again.

To run the tests: `./test.sh`. They feed made-up touches through the gesture code and record the actions instead of pressing keys.

To redraw the icon: `swift scripts/render-icon.swift`. To redraw the README banner: `scripts/render-banner.sh` (needs Google Chrome).

## License

MIT
