# `arkts_runtime` — ArkTS Foreign Runtime for Cangjie

`ForeignRuntime<ArkTSRuntime>` implementation for `Extern<ArkTSRuntime>` on HarmonyOS, built on fused N-API ops as a drop-in replacement for `ohos.ark_interop`.

```cangjie
let api = ArkTSRuntime.requireArkModule("entry/src/main/ets/Rectangle")
let rect = api.createRectangle()
rect.width = 5.0
let area = ArkTSRuntime.fromExtern<Float64>(rect.area())
```

## Layout

| Path | Contents |
|---|---|
| `arkts_runtime/` | Core library (`src/` Cangjie, `native/` C++ N-API bridge), `testapp/`, `hostcheck.sh`, `devicetest.sh` |
| `demos/hello/` | Cangjie UI calling ArkTS with a Cangjie callback |
| `demos/rectangle/` | Cangjie UI driving an ArkTS class module |
| `demos/benchmarks/` | 27-benchmark suite vs `ohos.ark_interop` (`run.py`) |
| `dependencies_libs/` | Prebuilt arm64-v8a Cangjie 6.1 `.so`s (`base/` for all apps, `ui/` for Cangjie UI apps) |

## Requirements

- macOS or Linux
- DevEco Studio (`DEVECO_HOME`, default `/Applications/DevEco-Studio.app/Contents`)
- Cangjie 6.1 SDK with `Extern<T>` / `ForeignRuntime<T>` (`CANGJIE_SDK`, default `~/.cangjie-sdk/6.1/cangjie`)
- Connected HarmonyOS device via `hdc` (for device tests, demos, and benchmarks)

## Integration

1. **Depend on `arkts_runtime`** in `entry/cjpm.toml` (path dependency + `--link-options="-lace_napi.z -L ${ARKTS_RUNTIME_NATIVE_LIB} -larkts_runtime_native"`).
2. **Bundle native & Cangjie libs** in `entry/hvigorfile.ts`: copy `dependencies_libs/base` (plus `ui` if using Cangjie UI) into `entry/libs/` and run `arkts_runtime/native/build.sh` (see `demos/hello/entry/hvigorfile.ts`).
3. **Bind once** on the ArkTS thread during `JSModule.registerModule`:
   ```cangjie
   if (!ArkTSRuntime.isBound()) { ArkTSRuntime.bind(runtime.getNapiEnv()) }
   ```
4. **Scope rule:** Wrap Extern work inside Cangjie UI handlers and `postJSTask` bodies in `ArkTSRuntime.newScope { ... }`. (JS exports and `ArkTSRuntime.function` callbacks already run inside an engine scope.)

## Running

Physical devices require signing: open the app folder in DevEco Studio → *File → Project Structure → Project → Signing Configs → Automatically generate signature*.

```sh
# Host typecheck, C++ syntax checks, and native budget unit test (no device)
./arkts_runtime/hostcheck.sh

# Full device test suite + differential tests vs ArkTS and ark_interop
./arkts_runtime/devicetest.sh

# Benchmarks vs ohos.ark_interop (writes CSV, HTML, TSV to demos/benchmarks/results/)
python3 demos/benchmarks/run.py
```

Open `demos/hello` or `demos/rectangle` in DevEco Studio to build and run the UI demos.

## Benchmarks

On Huawei ALN-AL80 (release, 27 benchmarks): **1.04x** median speedup (**1.03x** geometric mean) vs `ohos.ark_interop`. Run `python3 demos/benchmarks/run.py` to generate fresh CSV, HTML, and TSV reports.
