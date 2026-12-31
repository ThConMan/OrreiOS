# OrreiOS

Pokémon Colosseum and Pokémon XD: Gale of Darkness on iPhone, with everything Orre Launcher adds on the PC. The games are compiled ahead of time for the phone's processor, so they run without JIT and without a computer nearby.

![Colosseum sideways, upright, and resizing the game screen in the editor](images/screens.png)

## What's in it

- The real Orre Launcher pages: Play, Settings, Saves, Pokédex, the randomizer, and the extra Pokémon from generations 4 through 7.
- Touch controls you can rearrange however you like. Add buttons, copy them, change their size and color, and move or resize the game screen itself. Upright and sideways each keep their own layout.
- Auto saves in slots of their own. They never write over a save you made, and both games use the same system.
- MENU goes back to the launcher without quitting the game.
- 30, 60 or 120 fps, or Unlimited if you want to see what your phone can do (it gets warm).
- A stats overlay with frame rate, frame time, memory, battery and heat.

## What you need

- An iPhone on iOS 16 or newer.
- A way to install an `.ipa`: AltStore, SideStore, Sideloadly, a signing service like Signulous, or your own certificate. Any of them works.
- Your own copy of the games as `.iso` files: Colosseum (USA, GC6E01) and XD (USA, GXXE01). No game files come with the app.

## Installing

1. Download the latest `OrreiOS-x.x.ipa` from Releases.
2. Install it the way you normally sign apps.
3. Open it, tap Play and pick your disc in Files.

To update, install the new version over the old one. Deleting the app deletes your saves with it.

Extra memory (optional): if the way you sign has an Increased Memory Limit option, turn it on for OrreiOS. It gives the game more room, which helps most on iOS 27. If yours doesn't have one, it still works.

The Battle Revolution and Ultra Sun models can't be made on a phone. Make them with Orre Launcher on a PC from your own games, then import them in the app. [How to add the 3D models](docs/MODELS.md) shows each step.

## If something breaks

Tap Report in the launcher's bottom bar, say what went wrong and what you were doing, add up to 3 pictures or clips if they help, and tap Send. Your iPhone's model, the names of the files in OrreiOS's folder, the logs and any crash reports go with it, never your saves. You get a short code to mention if you ask about it, and the report is deleted after 90 days, pictures and clips after 14. Save a file makes a text file in Files > OrreiOS > Reports instead, to attach to an issue.

## Good to know

- Unlimited frame rate makes the phone warm and drains the battery faster. Your screen still shows at most 120 frames a second.
- Deleting the app deletes your saves. Install updates over the old version instead.
- Want to use the Android version? See [OrreDROID](https://github.com/ThConMan/OrreDROID).

## Source code

All of it is here, under the MIT license (see `LICENSE`). The libraries in `ext/` that come from other projects, such as mGBA, keep their own licenses.

- `ios/app/OrreiOS.m` is the iPhone app. `ios/launcher/` lets Orre Launcher run on the phone. `host/ios.c` starts the game.
- Everything else is the PC port OrreiOS is built from. `docs/PORT.md` is its own README and `docs/DEVELOPMENT.md` explains how it works.
- `docs/IPHONE.md` explains how the iPhone build is made.

No game data is in this repository, and none can be built without your own discs.

## Credits

The PC port of both games is by Chase ([chasem-dev](https://github.com/chasem-dev), SoftwareAura), with help from its other contributors. It compiles the [pkmn-colosseum](https://github.com/dougchansan/pkmn-colosseum) decompilation and draws with [sms-pc-port](https://github.com/chasem-dev/sms-pc-port)'s renderer, and [Orre Launcher](https://github.com/chasem-dev/orre-launcher) is Chase's too. OrreiOS is the iPhone side of that work: the app, the touch controls, the save slots and the changes the phone needed. Chase asked for it to be open source.

**Thanks to jorenmartijn**, whose Orre Bug Tracker inspired the log search and statuses we use to sort through your bug reports.

OrreiOS isn't an official Orre Launcher release, so please report problems here, not to Chase. Not affiliated with Nintendo, Game Freak, Creatures or The Pokémon Company.
