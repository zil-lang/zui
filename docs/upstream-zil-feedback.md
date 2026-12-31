# ZIL ↔ ZUI Companion Engineering Feedback Log

Baseline compiler: `zil 0.10.0` (`zil-lang/zil` `main@d1c6f781b3dea21c3d3bc7a135e2e3d98abd35d2`)

## 1. Existing Upstream Issues Tracked (#311, #315–#318)

| Issue | Status in ZUI | Transition Path & Exit Criterion |
|---|---|---|
| [#311](https://github.com/zil-lang/zil/issues/311) `PoolKey` in scope-placed struct with sibling `Vec<Key<@self.pool>>` | Avoided cleanly | `zui_core.SlotStore<T>` uses Vec-backed non-wrapping generational slot tables with `StoreTag` (also satisfies v0.6.2 §2.1 non-wrapping retirement & dual gen-1 store distinction). |
| [#315](https://github.com/zil-lang/zil/issues/315) Propagate known element type `E` into `[E; N]` array literal | Avoided cleanly | All `El` and `TabDef` array elements are typed concrete values before entering container arrays. |
| [#316](https://github.com/zil-lang/zil/issues/316) Region mismatch diagnostics `expected El, found El` | Tracked | No runtime workaround required; improves author ergonomics once landed upstream. |
| [#317](https://github.com/zil-lang/zil/issues/317) Propagate `Fn^` param types inside generic config record literals | Avoided cleanly | Callbacks passed as direct positional arguments (`when`, `fb_with`, action bindings). |
| [#318](https://github.com/zil-lang/zil/issues/318) Comptime `#(...)` read-only UTF-8 slices | Avoided cleanly | `zui_style.StyleRegistry` parses ZSS once at runtime into versioned bounded `StylePack` cache (matches v0.6.2 §4.1). |

## 2. Newly Discovered Upstream Compiler Bug: Multi-Package Module Identity (`ZIL-MOD-DEDUP`)

- **Location**: `crates/zil-driver/src/lib.rs:2369-2477` (`by_logical: HashMap<String, ModuleId>`)
- **Symptom**: `E-TYPE-MISMATCH: expected RootId, found RootId` when compiling a consumer package against a multi-file dependency package.
- **Root Cause**: The frontend module loader deduplicates loaded source units strictly by the joined logical import path (`imp_path.join(".")`), NOT by canonicalized file path (`PathBuf`).
  - Inside dependency package `dep`: `dep/b.zil` executes `import a;` -> loaded with logical key `"a"` and assigned `ModuleId(k1)`.
  - Inside downstream consumer `app`: `app/main.zil` executes `import dep.a;` and `import dep.b;` -> `dep/a.zil` is loaded a second time with logical key `"dep.a"` and assigned `ModuleId(k2) != ModuleId(k1)`.
  - Nominal structs/enums defined in `dep/a.zil` thus become two incompatible nominal types across `dep.b` and `app`.
- **Minimal Reproduction**:
  ```text
  dep/Zil.toml   -> [package] root = "a.zil"
  dep/a.zil      -> pub struct Id { pub v: u64 }
  dep/b.zil      -> import a; pub fn take(id: a.Id) -> u64 { return id.v; }
  app/Zil.toml   -> [package] root = "main.zil"  [dependencies] dep = { path = "../dep" }
  app/main.zil   -> import dep.a; import dep.b;
                    pub fn main() -> i32 { let x = a.Id { v: 1u64 }; let _ = b.take(x); return 0; }
  ```
- **Suggested Upstream Fix**: Maintain a `by_canonical_path: HashMap<PathBuf, ModuleId>` alongside `by_logical` when `ResolvedImportSource::File(path)` resolves to a canonical filesystem path, reusing the existing `ModuleId` before allocating `ModuleId(next_id)`.
- **Active ZUI Transition Path**: Every ZUI library package exports its public types/functions from its canonical root `lib.zil`, so all transitive consumers import `import zui_abi;`, `import zui_core;`, etc. under one identical logical key. Once upstream fixes canonical-path deduplication, multi-file submodule splitting inside packages can be re-enabled transparently without changing consumer signatures.

## 3. Observed Toolchain Gaps for Future Targets (Non-Blocking)

- **Linux native C library linking flags**: `zil build` currently links `-lm` on Linux (`crates/zil-backend-llvm/src/body_build.rs`), without a `--link-lib` equivalent to Windows' `--windows-lib`. ZUI cleanly bridges `libfreetype.so.6`, `libharfbuzz.so.0`, `libwayland-client.so.0`, and `libvulkan.so.1` via glibc 2.39 built-in `dlopen`/`dlsym` (`libc.so.6`). Adding an explicit `--link-lib` CLI/manifest option would further simplify static/dynamic C ABI packaging on Linux/macOS.
- **Persistent Wasm32 & ARM64/Apple targets**: Tracked per `zui-goal-v0.6.2.md` §2 & `zil` `goal.md` (`G10.18`); `packages/zui_web_mobile` keeps all WebGPU/Metal/Android contracts aligned in advance.
