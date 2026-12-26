# Linux release build

Linux and Steam Deck releases use the engine's shared builder and release
container, described in
[ndsrecomp/docs/linux-release-build.md](../ndsrecomp/docs/linux-release-build.md).
From a normal clone with its submodules:

```sh
C="python ndsrecomp/tools/linux_container.py --title . --work /big/linux --ccache /big/ccache --rom original.nds"
$C -- --profile release --jobs 8 --lto-jobs 4 build
$C --input route.txt -- --profile release --input-script /input/route.txt --frames 6600 shards
$C -- --profile release --archive /work/out/MetroidPrimeHuntersRecomp-linux-v0.8.7-x86_64.AppImage package
```

`route.txt` is an input script that reaches gameplay in Adventure mode; the
`shards` step compiles the code pages that the route runs from guest RAM.

Up to v0.8.2 this repository had its own Linux scripts and container. They
were removed with the move to the shared builder; see commit `f65b386`.
