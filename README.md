# Metroid Prime Hunters Recomp

Metroid Prime Hunters for desktop, using the shared
[ndsrecomp engine](https://github.com/RetroPortingToolKit/ndsrecomp).
This is an early beta. Online play is experimental.

Supply your original **USA revision 0** cartridge (`AMHE`, 64 MiB). Select it
in the launcher, then press Play. No BIOS or firmware dump is required.
The original cartridge file is read only; cartridge progress is kept in a
`.sav` file beside it. Keep that save when moving your cartridge.

The shared launcher provides screen layouts, touch and controller bindings,
and a Mods page. Widescreen defaults to Fit to screen on the upper screen;
the lower touch screen keeps its original shape. Prime Controls and HD
Rendering retain their saved choices. Gameplay Diagnostics is a visible,
saved mod. Installed mods may patch guest memory and the loaded cartridge
without changing your original file.

On a controller, click the left stick to switch the right stick from aiming to
the touch cursor on the lower screen. Move it with the right stick and press the
right trigger to tap. Click the left stick again to aim. The button can be
changed under the gamepad controls as **Touch cursor (toggle)**.

This repository contains title data, coverage addresses and artwork. The
engine owns the application, extraction, code generation, live code provider,
build settings and packaging. Uncovered execution uses the counted CPU
fallback; exit diagnostics report native and interpreted guest instructions
for ARM9 and ARM7 separately. Current-build execution states are disposable;
in-game cartridge saves are retained.

## Building from source

Use a recursive clone, Python with the declared requirements, and the MinGW
toolchain described in the engine's
[shared application guide](ndsrecomp/docs/SHARED_APPLICATION.md).
From this repository:

```sh
python ndsrecomp/tools/nds.py --title game.toml --rom original.nds --build-dir build --toolchain-bin /path/to/mingw/bin --cache-dir /path/to/shared/cache build
python ndsrecomp/tools/nds.py --title game.toml --build-dir build --toolchain-bin /path/to/mingw/bin stage
```

`quick` is the development default. `release` is optimized, `lle` selects the
reference build, and `qa-stop-on-miss` is a developer coverage build. The
engine packager builds releases from default-branch source and pinned
dependencies. Generated code, retail inputs, private captures and warmed
code caches are excluded from source control.

The consolidated delivery is Windows first. Existing Linux and Steam Deck
downloads remain published; their packaging on the shared entry is later work.
Historical release notes are in [docs](docs); current downloads are on the
[releases page](https://github.com/mstan/MetroidPrimeHuntersRecomp/releases).
