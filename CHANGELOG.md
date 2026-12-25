# Changelog

## 0.1.0-alpha.17

For Windows x64 and Linux x86-64.

The game plays like alpha.16, and both versions can play together.

### Setup

- Windows Setup can update alpha.9 to alpha.16 in place. Close the game and
  choose **Update** to keep your folder, settings and compatible imports.

### Source

- License headers and file descriptions are shorter. The copyright holders,
  years, licenses and original source files are still named.
- The notes in the settings and data files are shorter. The values are the
  same.
- Most changes to a comment no longer ask for a new engine build or new maps.

### Known limitations

- Multiplayer is experimental. There is no password, and no way to kick a
  player. Host only for people you trust.
- Linux requires an x86-64 glibc system. The original 1.1 game content
  is imported separately on both platforms.

Prerelease for testing. Keep the included credits and license
files with the software.

## 0.1.0-alpha.16

For Windows x64 and Linux x86-64.

### Multiplayer

- Online play answers sooner. The server runs your commands as soon as they
  arrive, and a short stall no longer leaves you waiting after it is over.
- The second pistol fires at once online, like the first.
- Other players move more smoothly when their connection is late.
- A team score below zero is shown. Before, the scores stopped changing
  until that team scored again.
- A server refuses oversized join requests before reading them.

### Game

- A very short press of the fire button always counts.
- The game keeps your name, body, sound, match and hosting options and the
  last map you picked.
- A weapon notice no longer stays on screen after a death.

### Setup

- The Linux package includes the license texts of the Rust standard library,
  musl, libunwind and the GCC runtime.
- Windows Setup can update alpha.9 to alpha.15 in place. Close the game and
  choose **Update** to keep your folder, settings and compatible imports.

### Known limitations

- Multiplayer is experimental. There is no password, and no way to kick a
  player. Host only for people you trust.
- Linux requires an x86-64 glibc system. The original 1.1 game content
  is imported separately on both platforms.

Prerelease for testing. Keep the included credits and license
files with the software.

## 0.1.0-alpha.15

For Windows x64 and Linux x86-64.

### Multiplayer

- Create Server joins your own server however long it takes to start.
  Before, a server that needed more than about 15 seconds could be missed,
  and the game reported that it could not reach it.
- The vote menu and the host's admin panel ask for the game mode first,
  then list only the maps that support it.

### Setup

- Windows and Linux Setup show the menu table artwork. The Windows
  installer has the crossed revolvers icon.
- The Linux download is about a quarter smaller.
- Windows Setup can update alpha.9 to alpha.14 in place. Close the game and
  choose **Update** to keep your folder, settings and compatible imports.

### Known limitations

- Multiplayer is experimental. There is no password, and no way to kick a
  player. Host only for people you trust.
- The player name returns to “Stranger” after a restart.
- Linux requires an x86-64 glibc system. The original 1.1 game content
  is imported separately on both platforms.

Prerelease for testing. Keep the included credits and license
files with the software.

## 0.1.0-alpha.14

For Windows x64 and Linux x86-64.

### Multiplayer

- When the game that started a server with Create Server closes, its server
  stops too. Before, closing the window during a match left the server
  running, and the next game hosted on that computer joined the old match.

### Setup

- Windows Setup can update alpha.9 to alpha.13 in place. Close the game and
  choose **Update** to keep your folder, settings and compatible imports.

### Known limitations

- Multiplayer is experimental. There is no password, and no way to kick a
  player. Host only for people you trust.
- On a slow or very busy computer, Create Server can report that it could
  not reach the server. Return to the main menu and try again.
- The player name returns to “Stranger” after a restart.
- Linux requires an x86-64 glibc system. The original 1.1 game content
  is imported separately on both platforms.

Prerelease for testing. Keep the included credits and license
files with the software.

## 0.1.0-alpha.13

Changes since alpha.12, listed below, for Windows x64 and Linux x86-64.

### Multiplayer

- Players can call a vote to change the map, mode, limits, bots or match
  options. Press **F5** to call one, **F1** for yes and **F2** for no.
  The player who hosts can cancel a vote or turn voting off.
- Only the player who started a server with Create Server can use its
  admin controls. A dedicated server has no in-game admin.
- Everyone in a match needs alpha.13. Older versions cannot join.
- In Bank Robbery and Round Teamplay, you keep your weapon in hand when a
  round starts. Before, it could refuse to fire until you switched weapons.

### Menus

- The map lists show only maps from Smokin’ Guns 1.1. The three test arenas
  made of boxes are hidden. To list them, turn on the developer options at the
  bottom of the Gameplay page.
- The playing cards and the photo album on the tabletop are new models made
  for this port.
- The weapon lighting settings moved to the left column of the Graphics
  page, so the page fits at 720p.

### Setup

- Windows Setup can update alpha.9 to alpha.12 in place. Close the game and
  choose **Update** to keep your folder, settings and compatible imports.
- Windows Setup loads system libraries only from the Windows folder.
- Both installers can be built from this repository and public downloads.
  See [Build the installers](docs/BUILDING.md).

### Known limitations

- Multiplayer is experimental. There is no password, and no way to kick a
  player. Host only for people you trust.
- Linux requires an x86-64 glibc system. The original 1.1 game content
  is imported separately on both platforms.

Prerelease for testing. Keep the included credits and license
files with the software.

## 0.1.0-alpha.12

Changes since alpha.11
for Windows x64 and Linux x86-64.

### Linux

- Setup now opens a graphical installer on X11 and XWayland. Use `--text`
  to open the terminal menu.
- The game now starts with the HD tabletop, submenus and loading artwork.
  Click the green photo album to switch to the original 1.1 menus and back.
  The native decoder needs no Wine or separately installed AVIF codecs.
- Setup checks available space and blocks downgrades. Uninstall keeps
  imported assets and settings by default. You can review their sizes
  and select which to remove.

### Windows

- Setup can update alpha.11 in place. Upgrades from alpha.9 and alpha.10
  remain supported. Close the game and choose **Update** to keep your
  folder, settings and compatible imports.

### Documentation and credits

- The [README](README.md) adds Linux instructions, interactive comparisons
  of the menus and Canyon, an Original versus Dynamic Aim demonstration
  and a daylight Winchester 1897 smoke clip.
- The source license guide and installer notices make the artwork credits
  and dependency terms easier to find. The illustrated comparisons are
  available in the repository. The installers include the source text.

### Known limitations

- Multiplayer is experimental. A reconnect test can count one extra or
  missing player shadow. The Graphics screen can require scrolling at 720p.
- Linux requires an x86-64 glibc system. The original 1.1 game content
  is imported separately on both platforms.

Prerelease for testing. Keep the included credits and license
files with the software.
