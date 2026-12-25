# Menu artwork

These are the finished pictures and fonts of the HD menu, and the program icon.
The installers pack them and take their own pictures from them. `art.json` lists each file, its place in the installed game, its size and
its SHA-256.

## Replace a picture

1. Run this from the repository root:

   ```
   python tools/public_release/art_surface.py replace submenus/settings.avif path/to/new.avif
   ```

   It copies the file and updates every list and game script that names its
   hash. It prints what it changed. On an error it changes nothing.
2. Build the game and look at the picture in it. A game that was built before
   does not know the new hash and ignores the picture.
3. If the new picture shows something else, change its row below and run
   `python tools/public_release/art_surface.py update`.
4. Commit all the files that changed.

`add <path> <installed path> <file>` and `remove <path>` work the same way. The
files in `setup/` have no installed path. Edit
the table below after them, then run `update`. The menu pages must be AVIF
pictures of 5120 x 2880 pixels, and the loading wood 3840 x 2160. Each may have
4 MiB.

## Files

See [artwork credits and terms](../docs/CREDITS.md). The home relief reproduces
only the visible surfaces from the rendered depth images. The original model
files are absent.

| File | What it is | Where it appears |
|---|---|---|
| `home/menu.zip` | The table on the first menu page: pictures, light effects, click areas and a relief | First menu page, side picture of both installers |
| `submenus/single-player.avif` | Revolvers, cartridges and playing cards | Single player, setup and quit pages |
| `submenus/multiplayer.avif` | Three revolvers | Multiplayer pages |
| `submenus/settings.avif` | Workbench with gun parts | Graphics, audio, controls, gameplay and player pages |
| `submenus/connect.avif` | Empty table | Connection page |
| `arrows/previous.png` | Cartridge pointing left | Back arrow on the menu pages |
| `arrows/previous-hover.png` | The same, lit | Back arrow under the pointer |
| `arrows/next.png` | Cartridge pointing right | Forward arrow on the menu pages |
| `arrows/next-hover.png` | The same, lit | Forward arrow under the pointer |
| `setup/icon.ico` | Crossed Peacemaker and Schofield revolvers, 16 to 256 pixels | Icon of the Windows game and Setup |
| `setup/icon.png` | The same, 256 pixels | Base of the icon for Manage Smokin' Guns |
| `title/title.png` | "Smokin' Guns" lettering | Title on the first menu page |
| `loading/wood.avif` | Dark table top | Background of the match loading screen |
| `loading/paper.webp` | Sheet of old paper | Behind the map picture on the match loading screen |
| `fonts/anton.ttf` | Anton font | Headings |
| `fonts/anton-OFL.txt` | Licence of Anton | Installed next to the font |
| `fonts/oswald.ttf` | Oswald font | Menu and loading screen text |
| `fonts/oswald-OFL.txt` | Licence of Oswald | Installed next to the font |
| `licences/smokin-guns.txt` | Licence text of Smokin' Guns 1.1 | Installed with the artwork |
