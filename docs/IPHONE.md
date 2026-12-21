# How the iPhone build works

iOS doesn't let an app make code while it runs, so there's no JIT here. Every function of both games is compiled ahead of time on a PC into iPhone code, and a Mac links that with the support code into one app.

## The parts

- `ios/app/OrreiOS.m` is the app. It runs Node in a thread and shows Orre Launcher's pages in a web view. When you tap Play, it opens the game's framework and calls `colo_ios_run` (`host/ios.c`).
- `ios/launcher/` lets Orre Launcher, unchanged, run on the phone's Node 18. `start.js` sets it up, `electron.js` stands in for Electron, and `page.js` and `phone.css` are the phone's side of the pages. That Node has no JIT, no WebAssembly and no ICU, and `polyfill.js` and `letters.js` fill in what the launcher needs.
- Each game is its own framework with its own SDL and renderer. Only one is ever opened.
- `host/ios.c` puts the games' data in place, maps game memory with `vm_remap`, finds the disc and starts the game through SDL. Game memory starts at `0x800000000`; iPhones refuse higher addresses.
- `host/touch.c` draws the touch controls and turns touches into controller input.

## Building

You need the PC port's build first: `docs/DEVELOPMENT.md` covers it, and Orre Launcher's own build gives you the compiler and the game's compiled units. Then, on Windows in Git Bash:

```
. tools/ios_env.sh
ninja -C build -f build.ninja game
python3 -X utf8 tools/ios_objects.py build/syms-from-launcher.ld build/redefine-from-launcher.txt build/libc-names.txt build/host-names.txt 10
python3 -X utf8 tools/ios_link.py check build/link-from-launcher
bash tools/ios_pack.sh
```

`ios_objects.py` turns the game's units into iPhone objects, `ios_link.py check` makes sure everything links, and `ios_pack.sh` packs the result, with Orre Launcher's pages, into `build/ios-game.tar.gz`. That file holds compiled game code, so don't share it.

On a Mac, unpack it in this folder and run:

```
bash tools/ios_app.sh
```

It builds SDL2, the renderer and the GBA core, links each game as a framework and makes `build/ios/OrreiOS-unsigned.ipa`. `.github/workflows/iphone-app.yml` does the same on GitHub's Mac. It expects the packed file in a release named `game-objects` of a private repository, never a public one.

XD is built the same way with `COLO_GAME=xd` set before `tools/ios_env.sh`.

## Checks you can run on a PC

| What | How |
| --- | --- |
| Both games link | `python3 -X utf8 tools/ios_link.py check build/link-from-launcher`, and for XD `check build/xd-game/from-pc` |
| The app's own code | `bash tools/ios_shell_check.sh` (it uses stand-ins for Apple's headers) |
| The launcher, with the phone's limits | `python3 tools/ios_launcher.py ../orre-launcher build/launcher-app ...`, then `tools/launcher_pc.sh NODE18 FILES DATA BINARIES` and open the address it prints |
| Touch controls | `tools/touch_test.sh` |

## What can't work on a phone

Making the Battle Revolution or 3DS models (that needs Python, so make them on a PC and import them), Steam, Discord, the GameCube USB adapter, and updating the game from inside the launcher. OrreiOS is updated as a whole app.
