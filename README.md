<p align="center"><img src="mac/icon.png" width="128" alt=""></p>

# Flip

A small, fast ⌘Tab for macOS, written in [Blood](https://github.com/anomalyco/blood). I was using AltTab but only really needed a few of its features, so I built just those.

- ⌘Tab goes back to the previous window (not the previous app), from any Space, including minimized, hidden and full-screen windows
- Hold ⌘ (or ⌥) to see all windows with their icon, title and a live picture, keep pressing Tab to move through them
- ⌥Tab does the same as ⌘Tab
- Add Shift to go backwards, Esc cancels, pointing at a window selects it and clicking switches to it
- Apps with no open windows are listed at the end

There are no settings.

## How fast

Measured on an M5 with synthetic key presses and small test windows, from letting go of the keys to the other window receiving a keystroke:

| | Median |
|---|---|
| Back and forth between two apps | 23 ms |
| Between two windows of the same app | 21 ms |
| Full-screen window on another Space | 26 ms |
| Minimized window | 262 ms |

It uses around 12 MB of memory before the first time the panel opens, more once it holds window pictures.

## If it crashes

macOS doesn't turn its own ⌘Tab back on when an app that took it over dies. So Flip runs as two processes: one does the switching, the other watches it, gives ⌘Tab back to macOS if it crashes or freezes, and restarts it. After 5 restarts within a minute it gives up and leaves you with the normal macOS switcher.

## Install

Needs macOS 27 and Xcode. I've only run it on 27.4 on Apple silicon.

1. Download Blood 0.0.28 and put it in `.toolchain/`, so that `.toolchain/blood` is the compiler.
2. To keep the permissions between builds, put the name of a code signing certificate in `.signing-identity`. Without one macOS will ask again after each build.
3. Quit AltTab or any other switcher that uses ⌘Tab or ⌥Tab.
4. Build and install:

```sh
./build.sh
./install.sh live
```

Then allow Flip under Accessibility (to switch windows) and Screen Recording (for titles and pictures) in System Settings. Nothing leaves your Mac, there is no network code.

`./install.sh test` uses ⌃⌥Tab instead, if you want to try it next to another switcher. `./install.sh remove` uninstalls it.

## Things to know

- Switching to a specific window and taking pictures of it both rely on private macOS calls, so an update could break it.
- macOS 27.4 has [frozen for at least one AltTab user](https://github.com/lwouis/alt-tab-macos/issues/6219) when a window was captured just as another came to the front. It looks like a macOS bug and I haven't seen it with Flip. To be safe, Flip only captures while the panel is open and stops before it switches.

## Code

The decisions (which window is next, when to restart) are in Blood and have tests: `switcher.blood`, `restart.blood`, `main.blood`. Everything that talks to macOS is Objective-C in `mac/`.

`harness/` has the end-to-end tests. `harness/run-focus.sh` takes over the screen for a minute or two, sends real shortcuts and checks which window gets the next keystroke. `harness/crash.sh` kills Flip in different ways and checks the shortcut comes back. Run `harness/build.sh` first.

## Credits

[yabai](https://github.com/asmvik/yabai) (MIT) for working out how to focus a single window and tell real windows apart. [AltTab](https://github.com/lwouis/alt-tab-macos) for the idea. No AltTab code is used here.
