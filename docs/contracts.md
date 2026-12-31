# ZUI Frozen Engineering Contracts (v0.6.2 + 4 GM Cross-Platform Rules)

Baseline: `zil-lang/zil` `review-zui` @ `14bd506907324bba34d53c9be98a1c0ddf599aba` (`v0.6.2` + `gm-review.md`).

## 1. Unidirectional Package Dependency DAG

```text
zui_abi (zero deps)
  ├── zui_core     (deps: zui_abi)
  ├── zui_text     (deps: zui_abi)
  ├── zui_2d       (deps: zui_abi)
  │     └── zui_gfx (deps: zui_abi, zui_2d)
  ├── zui_style    (deps: zui_abi)
  ├── zui_data     (deps: zui_abi)
  └── zui_host     (deps: zui_abi, zui_core, zui_text, zui_2d, zui_gfx)
        ├── zui_controls       (deps: zui_abi, zui_core, zui_style, zui_text, zui_2d, zui_host)
        ├── zui_platform_linux (deps: zui_abi, zui_core, zui_text, zui_2d, zui_gfx, zui_host)
        └── zui_platform_win32 (deps: zui_abi, zui_core, zui_text, zui_2d, zui_gfx, zui_host)
```

**Hard Invariant**: Deleting `packages/zui_platform_win32` MUST NOT break compilation or tests of any other package or application.

## 2. Four Mandatory Cross-Platform Rules (GM Review)

1. **Parent-relative `PopupAnchor`** (`zui_abi.lifecycle.PopupAnchor` + `PopupMode`):
   No global screen coordinates anywhere in shared packages. Supports both `InSurfaceOverlay` and `HostPositionedSubsurface` (Wayland `xdg_positioner` / Win32 / AppKit).
2. **Async-only Clipboard / DnD / FilePick** (`zui_abi.input.GestureToken` + `AsyncReqTicket`):
   No synchronous blocking clipboard read in shared packages. All requests carry user gesture proof + `(root_gen, owner_gen, slot, slot_gen, req_seq)` liveness receipt.
3. **Pluggable `UnicodeProvider`** (`zui_text.unicode`):
   Unicode segmentation (UAX #29 grapheme/word, UAX #14 line break, UAX #9 BiDi, UAX #24 script) is isolated behind `UnicodeProvider` with a pure-ZIL table-driven core and pluggable ICU4X/ICU4C seam, paired with HarfBuzz + FreeType dynamic C ABI (with deterministic fallback).
4. **Fractional-DPI Physical-Edge Snapping** (`zui_abi.geom.snap_rect_physical`):
   Layout stays in logical `f64`. Adjacent edges snap via parent-accumulated coordinates `snap(x)` and `snap(x + w)`, `phys_w = x1 - x0`, eliminating 1px hairline seams at 125%/150%/262.5% DPI.

## 3. Five Independent Lifecycles

`RootId`, `HostViewId`, `SurfaceId`, `DeviceId`, `SessionId` each carry non-wrapping `u64` generations (`zui_abi.identity.next_gen`). Destroying a surface NEVER destroys the `Root`, committed document edits, drafts, or valid input sessions.

## 4. Known ZIL 0.10 Compiler Constraints (Avoidance Rules)

- **#311**: Do NOT store `Pool<T>` and `Vec<Key<@self.pool>>` in a scope-placed struct (`...@s`). Use `zui_core.store`'s non-wrapping generational `SlotStore<T>` instead.
- **#315**: Elements in `[T; N]` array literals should already have concrete type `T`.
- **#317**: Pass closure callbacks as direct positional parameters, not inside generic config record literals.
- **#318**: Do NOT parse static UTF-8 strings inside `#(...)` comptime expressions; parse once at runtime and cache with versioned keys.
- **ZIL-MOD-DEDUP** (`crates/zil-driver/src/lib.rs:2369`): `zil-driver` deduplicates imported modules by logical path (`by_logical`) rather than canonical file path. Therefore, if a dependency package `dep` has submodules `a.zil` and `b.zil` where `b` does `import a;` and a consumer does `import dep.a;` + `import dep.b;`, `a.zil` gets two distinct `ModuleId`s (`expected T, found T`). **Rule**: Every ZUI library package MUST export its public types/functions from its canonical root `lib.zil` (so all consumers write `import zui_abi;`, `import zui_core;`, etc. with identical logical names across any transitive diamond). Internal helper files are only allowed if external consumers never import them directly.
