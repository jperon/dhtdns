# Lua 5.5.0 (vendored for dhtdns)

Provenance of the C sources in this directory.

- Upstream: <https://www.lua.org/ftp/lua-5.5.0.tar.gz>
- Version: Lua 5.5.0
- Archive SHA-256:
  `57ccc32bbbd005cab75bcc52444052535af691789dba2b9016d5c50640d68b3d`
- Release date: 2025-12-15
- License: MIT (see <https://www.lua.org/license.html>)

## What is vendored

Only the `src/` `.c` and `.h` files needed to build `lua.a` are kept here,
exactly as for the Lua 5.4.3 copy in `../lua`. Not vendored:

- `src/lua.c`, `src/luac.c` are kept (they are part of the source set) but
  their `main()` objects (`lua.o`, `luac.o`) are **not** compiled: the
  embedded-module launcher owns `main`.
- `src/Makefile` and `src/lua.hpp` are omitted (build system and C++ wrapper,
  not needed).
- No binaries, no `doc/`, no `test/`, no `man/`.

The compiled object set is the `CORE_O` + `LIB_O` lists of the upstream
`src/Makefile`; it is identical between Lua 5.4 and Lua 5.5.

The copy under `../lua` (Lua 5.4.3) has no provenance file of its own, although
`cosmo/build-lua.sh` and `cosmo.nix` both reference a `README.md`. This file
documents 5.5.0 only.
