# Smokin’ Guns (Godot Port)

A high-fidelity port of [Smokin’ Guns 1.1](https://github.com/smokin-guns/SmokinGuns)
from ioquake3 to Godot 4.8.

The ambition is to recreate the original game as faithfully as possible,
both visually and mechanically. Maps, models, animations and sounds are
imported directly from the original game. The same attention to detail
extends to gameplay, down to reproducing the floating-point rounding
behavior of the original acceleration code.

[![Original and Port main menus](.github/readme/menu.webp)](.github/readme/menu.html?raw=1 "Download the interactive menu comparison")

## Preserving the original, building for the future

A faithful recreation provides a foundation for the game to evolve.
The long-term goal is to make individual systems interchangeable,
allowing players to choose between the original experience and more
modern interpretations, independently of one another.

The aiming system is an early example of this approach. Alongside the
original center-screen aiming, the port offers two experimental
alternatives, **Free Aim** and **Dynamic Aim**, introducing independent
weapon movement, simulated weapon handling and iron sights on supported
weapons.

The original experience remains the reference as the project evolves.

![Original and Dynamic Aim replay the same turns. The Colt leads the camera in Dynamic Aim, even with the iron sights raised.](.github/readme/aiming.webp)

## Installation

[What changed in alpha.16](CHANGELOG.md)

Both installers import Smokin’ Guns 1.1 into a separate folder and leave your
original files untouched. Supply your Smokin’ Guns 1.1 files or use the
[third-party asset mirror](https://github.com/perpetual-hydrofoil/smokinguns/releases/tag/v1.1-1).

### Windows

1. Download **Smokin-Guns-Setup.exe** from the [releases page](https://github.com/larnoux/smoking-godot/releases) and run it.
2. Choose an installation folder, then select your Smokin’ Guns 1.1 folder or let Setup download a copy.
3. Wait for the import to finish, then choose **Play**.

<details>
<summary>Updating an existing installation</summary>

Close the game before running Setup. From alpha.9 or later,
choose **Update** in alpha.16 to keep your folder, settings and compatible assets.
For alpha.8 or earlier, choose a new folder and import the original files again.

</details>

### Linux

Use an x86-64 Linux desktop with glibc and allow 5 GB of free space.
Run Setup as your normal user, without `sudo`.

1. Download **Smokin-Guns-Setup-Linux-x86_64.run** and **Smokin-Guns-Setup-Linux-x86_64.run.sha256** from the [same release](https://github.com/larnoux/smoking-godot/releases).
2. Open a terminal in the download folder. Run these commands to verify the checksum and start Setup.

   ```sh
   sha256sum -c Smokin-Guns-Setup-Linux-x86_64.run.sha256 &&
   chmod +x Smokin-Guns-Setup-Linux-x86_64.run &&
   ./Smokin-Guns-Setup-Linux-x86_64.run
   ```

3. Click **Install**, then **Play now**. If Setup opens in the terminal, type **I** and press **Enter**, then press **Enter** again at **Play now?**.
4. In the game window, click **Choose folder…** to select your Smokin’ Guns 1.1 folder, or **Download** to get a copy.

Open **Play Smokin' Guns** from your applications menu to play again.
Use **Manage Smokin' Guns** to repair imported assets or uninstall.
If the menu entries are missing, run the installer again and choose **Play** (**P** in the terminal).

<details>
<summary>Updating or repairing a Linux installation</summary>

Close the game and run the latest verified installer. Choose **Update**
or **Repair** (**I** in the terminal). Graphical Setup requires X11 or
XWayland and blocks downgrades. Use `--text` to open its terminal menu.
Setup installs under `~/.local/share/smokin-guns` by default and respects
`XDG_DATA_HOME`. Uninstall keeps imported assets and settings unless
you explicitly select them for removal.

</details>

## Gameplay and engine fidelity

[![Canyon Main Street in Smokin’ Guns 1.1 and Godot 4.8](.github/readme/canyon.webp)](.github/readme/canyon.html?raw=1 "Download the interactive comparison")

### Faithful to Smokin’ Guns 1.1

- Weapon mechanics, ballistics and damage
- Movement physics
- Economy, equipment and purchasing
- Gatling guns, explosives and throwable weapons
- Deathmatch, Team Deathmatch, Duel, Round Teamplay and Bank Robbery

### Rebuilt for Godot

- **Rendering.** Godot renders the original maps and assets through its
  native rendering pipeline.
- **Movement.** The port preserves the original movement rules
  while introducing camera interpolation and smoother stair transitions.
- **Bot AI.** Rewritten navigation, combat and decision-making help bots
  explore, work together and pursue objectives, particularly in Bank Robbery.
- **Multiplayer (experimental).** The port uses new networking code
  that has seen limited testing. Original Smokin’ Guns clients and
  servers are incompatible.

> [!WARNING]
> Host only on a trusted LAN or VPN, and do not forward the server port.
> By default the server listens on every network interface. It has no
> password: anyone who can reach the port with a matching build can join.
> Only the player who started the game with Create Server can use the server
> admin controls. Other players can call a vote to change the map, mode or match
> options, unless the host turns voting off. A dedicated server has voting but no
> in-game admin. Traffic is not encrypted, and there is no way to kick a player.

### Optional alternatives

| System | Alternative |
|---|---|
| Aiming | Experimental Free Aim and Dynamic Aim with independent weapon movement and iron sights on supported weapons |
| Movement | Alternative movement physics without fall damage |
| Bot AI | Explore or Classic roaming, with optional tactical planning in Explore |
| Bank Robbery | Ticket-based respawns in waves |
| Gun smoke | Volumetric simulated smoke |
| Weapon lighting | Dynamic lighting and reflections |
| Main menu | Recreated tabletop and menus |

Click the green photo album in the main menu to switch between the
original artwork and the port’s recreation.

![Smoke drifts across a sunlit street in Canyon after two shots from a Winchester 1897](.github/readme/smoke.webp)

## Original game assets

The importer reads the original game archives and converts 39 maps for
Godot, including their geometry, collision, textures and baked lighting.
It also brings in character and weapon models, their animations and the
original sound effects.

## Building from source

- [Run and build the game](docs/GETTING_STARTED.md)
- [Build and use the content importer](docs/CONTENT_IMPORTER.md)
- [Build the Windows and Linux installers](docs/BUILDING.md)
- [Dependencies and setup](docs/DEPENDENCIES.md)

## AI use

All code written for the Godot port was developed with AI assistance.

New menu artwork was created in Blender with AI assistance. No images or
3D models were generated directly by AI. Setup shows the same menu
artwork on both systems.

## License and credits

The port’s code is [GPL-3.0-or-later](LICENSE). Artwork and original game content have their own terms, listed in [credits](docs/CREDITS.md) and [source provenance](docs/PROVENANCE.md). Third-party software and fonts are listed in [third-party components](THIRD_PARTY.md).
