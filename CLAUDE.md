# CLAUDE.md

Julia interface (`QuantumX.jl`) to HBM's QuantumX low-level API, built with
[CxxWrap.jl](https://github.com/JuliaInterop/CxxWrap.jl). Windows only, 32-bit only.
Repository: https://github.com/tunelipt/QuantumX.jl

## Layout

All paths below are relative to this package folder.

```
deps/build.jl                uses deps/prebuilt/<abi>/ or compiles the wrapper → deps/usr/<abi>/, writes deps/deps.jl
deps/prebuilt/<abi>/         shipped wrapper DLLs (julia-1.10/1.13-cxxwrap-0.14): no compiler/SDK headers needed
deps/src/quantumx_wrap.cpp   CxxWrap bindings of all 125 API functions
gen/generate.jl              regenerates src/generated/{enums,errors}.jl from the SDK headers
src/QuantumX.jl              module, DLL loading, LibQX submodule, layout check, exports
src/types.jl                 Julia isbits mirrors of the C structs + helpers (cstring, cchars, setfields)
src/generated/               49 C enums as Julia @enum, 406 tError codes (generated, checked in)
src/constants.jl             selected #define constants
src/errors.jl                QXError, return-code checking (`@qx`, `_check`)
src/api.jl                   high-level API (connect, read_xml, measure, compose_xml, set_filter, set_sensor, ...)
src/daq.jl                   Subscription, read_block / request_block / wait_block, block decoding
test/runtests.jl             offline tests (97); test/hardware.jl runs if QUANTUMX_TEST_IP is set
examples/acquire.jl          port of the help file's acquisition example
examples/acquire_rate.jl     set output rate, record N s, CSV, restore rates
examples/acquire_filter.jl   same with configurable filter (CLI options), restores settings
examples/print_config.jl     print mode, sensor, signal (rate, filter) and value of all connectors
examples/configure.jl        configure one connector (sensor, scaling, rate, filter), save/restore
examples/flash_leds.jl       blink module/connector LEDs (flash_led), or walk through all
examples/acquire_sync.jl     synchronous acquisition from several modules (common start time), CSV
```

The HBM SDK is **not** part of this repository (HBM license). It is expected in the sibling folder
`../QuantumX Low-level API` (headers, `HBM_QX_Framework.{dll,lib}`, `pthreadVC2.dll`, `QuantumX_DLL.chm`;
DLL version 1.4.0.1, 2009), or wherever `QUANTUMX_SDK_DIR` points. With the prebuilt wrapper, users need only
the two runtime DLLs (`HBM_QX_Framework.dll`, `pthreadVC2.dll`) in `QUANTUMX_SDK_DIR`, the sibling folder or on `PATH`.

## Toolchain

- **32-bit Julia** (required): `HBM_QX_Framework.dll` is 32 bit. Install with `juliaup add release~x86`
  and always run `julia +release~x86`. A 64-bit Julia cannot load the DLL.
- **Compiler** (only to build the wrapper; prebuilt ones for Julia 1.10 and 1.13 + libcxxwrap_julia 0.14 are in
  `deps/prebuilt/`): MSYS2 `C:\msys64\mingw32\bin\g++.exe` (i686; `pacman -S mingw-w64-i686-gcc`).
  Override with `QUANTUMX_CXX`. `QUANTUMX_BUILD_FROM_SOURCE=1` forces compiling; `QUANTUMX_UPDATE_PREBUILT=1`
  also copies the result (stripped, ~1.7 MB) into `deps/prebuilt/<abi>/` — commit it for a new Julia/libcxxwrap
  minor version.
- **CxxWrap 0.17.x** (built and tested with 0.17.5). The wrapper is tied to the Julia minor version and the
  libcxxwrap_julia minor version (0.14.13 and 0.14.14 both work with one build). `deps.jl` records the ABI tag
  (`QX_WRAPPER_ABI`) and loading errors on a mismatch. Without `deps.jl` (fresh clone: `Pkg.instantiate`
  precompiles before `Pkg.build`) the matching prebuilt wrapper is used directly.
- HBM DLL location at run time: `hbm_dll_dir()` = `QUANTUMX_SDK_DIR`, else the build-time SDK folder, else the
  first SDK DLL on `PATH`.

## Commands

```bash
julia +release~x86 --project=. -e "using Pkg; Pkg.instantiate(); Pkg.build()"   # set up (prebuilt) wrapper
julia +release~x86 --project=. test/runtests.jl                                  # tests
julia +release~x86 --startup-file=no gen/generate.jl                             # regenerate enums/errors
```

`Pkg.test()` and running `test/runtests.jl` directly both work. If juliaup names the 32-bit channel
differently (e.g. `1.13~x86`), use that name instead of `release~x86`.

## Architecture

Two layers:

- **`QuantumX.LibQX`** – raw bindings, C names (`HBM_XPAR_ReadXML`, ...), never throw on error codes.
  Conventions: `const char*` → `String` (text outputs arrive as CxxWrap `StdString`; `_check` and the
  path helpers convert them, so the high-level API returns `String`, which regexes need); scalar
  output pointers are returned as a tuple after the return code (`rc, uuid = HBM_XCOM_ConnectToTcpIpDev(ip, port)`); text buffers take `MaxSize` and
  return a `String`; binary buffers are caller-owned Julia vectors (`ArrayRef`); C structs/enums are
  mapped with `mod.map_type` onto Julia isbits types / `@enum`s (C value names kept, `en` prefix
  dropped from type names, `enFormat` → `DaqFormat`).
- **`QuantumX`** – Julian functions that check return codes and throw `QXError(func, code)`
  (message includes the symbolic `ERR_*` name and `HBM_XUTIL_GetText` text). Positive return codes
  are only warned about when they are documented `WARN_*` codes (`HBM_Init` returns 1 on success).

## Pitfalls discovered (keep these in mind when changing things)

- **Exception models differ**: Julia 32-bit runtime uses SJLJ (`libgcc_s_sjlj-1.dll`), MSYS2 mingw32 uses
  DWARF-2. The wrapper links libstdc++/libgcc/winpthread **statically** and must not pass C++ objects
  (`std::string`, `std::vector`, `jlcxx::Array<std::string>` → `StdString`) to Julia. Return Julia
  Strings, isbits structs, tuples, or `jlcxx::Array` of isbits / `jl_value_t*` (GC-rooted with
  `JL_GC_PUSH`).
- **Two different DLLs may exist**: a *QuantumX API* installation (`C:\Program Files (x86)\HBM\QuantumX API\DLLs`,
  2012 version) may be on `PATH`; it lacks 13 functions of the SDK DLL and adds 9 others. `load_hbm_dll()`
  therefore dlopens `pthreadVC2.dll` and `HBM_QX_Framework.dll` by full path (from `hbm_dll_dir()`) before the
  wrapper; the 2012 DLL is recognised by the missing export `HBM_XDAQ_GetChannelCount` (searched in the file,
  not loaded: loading starts the DLL's threads, unloading is unsafe) and skipped on `PATH`/refused (in `LibQX.__init__`, not cached across precompilation) and errors if another copy is already loaded.
  Supporting the 2012 DLL was offered and declined for now.
- **Import library quirk**: `HBM_XCTRL_ReadXML` and `HBM_XSYS_RequestDebugInfo` are exported undecorated,
  but `HBM_QX_Framework.lib` references C++-mangled names; the wrapper resolves them with `GetProcAddress`.
  All other functions link through the MSVC `.lib` (stdcall).
- **`HBM_Init` must run before XML compose/parse** (otherwise access violation). High-level functions call
  `_ensure_init()`; `init()` registers `HBM_Unload` at exit.
- **Lengths**: reported xpath/XML lengths exclude the NUL, so writes pass `sizeof(xml)`.
- **Struct layout**: 32-bit Julia aligns Float64/UInt64 to 8 like MSVC. `check_layout()` (run in `__init__`)
  compares 73 sizes/offsets with C++ `offsetof`/`sizeof` and errors on mismatch. `stSensor` contains
  `struct stPulseWidth;`/`struct stPeriodLength;` without member names — they take no space.
- **Async reads**: `HBM_XDAQ_Async_GetMeasValBlock` writes the received length later; the C++ side keeps that
  `UINT32` per handle, and Julia keeps pending subscriptions in `_PENDING` so the buffer is not GC'd.
- Generator: header comments must be stripped in one left-to-right pass (`//***` lines), files are CRLF/cp1252.

## Status

- Verified offline: loading, layouts, xpaths, XML compose/parse round trips, units, error texts, NTP time
  conversion, network scan call, and decoding of a synthetic big-endian measured-value block via
  `HBM_XUTIL_GetDaqHeader`/`GetDaqData` (confirms the wire format).
- Verified with hardware (QuantumX module, 2026-11-19, `test/hardware.jl` passed): connect,
  `read_xml`, `signal_list`, `measure`/`measure_all`, `module_status`/`error_status`, subscribe +
  synchronous `read_block`, asynchronous `request_block`/`wait_block` (block arrives), unsubscribe/disconnect.
- Verified with hardware (2026-11-19): parameter reads/writes (`read_parameter`/`write_parameter` of
  `OutputRate`), `read_xml_section` + `parse_xml(stSignalParams, …)`, and 4 signals × 1200 Hz for 10–30 s
  (`examples/acquire_rate.jl`; blocks arrive about every 0.09 s). `AddSignal`'s `BlockSize` is in bytes
  per signal.
- MX840 output rates (probed 2026-11-19, firmware 1.5.12.0): the XSD only says `double ≥ 0`; the module rounds
  a requested `OutputRate` up to the next supported value (with `WARN_PAR_PARSING`) and caps it at 2400 Hz.
  Seen: 0.001, 0.005, 0.01, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 20, 25, 50, 75, 100, 150, 200, 300, 600, 1200, 2400.
  Always read the rate back. Connector 1 is kept at a rate ≥ the other connectors': raising it can raise
  others, and lowering it while others are higher has no effect — restore rates in reverse order (8 → 1).
  The lowpass cutoff also limits the rate (2026-11-27, Bessel): with `FiltFreq = 0.5 Hz` a requested 1200 Hz
  becomes 300 Hz (`WARN_PAR_PARSING`); 1 Hz and 5 Hz allow 1200 Hz. Write rate and filter together
  (`examples/acquire_filter.jl`) when a connector has a very low cutoff; `examples/acquire_rate.jl` warns.
- **Module crashes (reboots) were caused by how we started/read the subscription**, not by the module
  (2026-11-19). The old `subscribe` passed `StartTime = 0` to `FinishSubscription` and a 2 MB `MaxLen`
  (`MEASVALBLOCKSIZELIMIT`) to `GetMeasValBlock`; the MX840 (firmware 1.5.12) then rebooted after a few
  seconds, intermittently at first and every time later. HBM's .NET layer (`QXSimpleDAQ`, disassembled from
  the 2009 `HBM.QuantumX.dll`, same `HBM_QX_Framework.dll`) instead gets the start time from an immediate
  trigger (`ActivateTrigger` TRIGTP_IMMEDIATE + `WaitForTrigger(1000 ms)`) and passes `MaxLen = Σ(BlockSize+24)`.
  `subscribe` now does the same (`module_time`, default `blocksize = 10000`, computed `bufsize`); since then
  600 Hz (previously 6/6 crashes), 1200 Hz and 8 × 2400 Hz for 120 s run without a crash. Which of the two
  changes is the actual fix was not isolated.
- After a reboot the module answers status at ~55 s but rejects connects (`ERR_CON_ADRRESINI_FAILED`) until
  ~70 s; its clock counts from power-on (no time sync) and `write_parameter` changes are lost.
- Open inputs (no sensor; connectors 7–8 on 2026-11-19) deliver the constant `3.689349e19` =
  `reinterpret(Float32, 0x5FFFFFFF)`, the module's invalid-value marker — not a decoding error. `measure`
  returns it as a Float64 near 2^65 with noisy low bits, so `isinvalid` compares by value (rtol 1e-6 of
  `INVALID_MARKER = 2^65`). `measure`, `measure_all`, `read_block`, `wait_block` and `decode_signal` turn it
  into `NaN` by default (`invalid_nan = false` for raw values).
- `HBM_XUTIL_ParseSensor` (DLL 1.4.0.1) returns `SCALING_UNKNOWN` for the `Gain` scaling (`<m>`, `<b>`; seen on
  connectors 7–8, 2026-11-27); `examples/print_config.jl` then reads the scaling from the sensor XML.
- `HBM_XUTIL_ComposeSensor` (DLL 1.4.0.1) always writes `<PhysUnitUsr>V</PhysUnitUsr>`, whatever the struct
  holds; `examples/configure.jl` clears it (the unit is given by `PhysUnit`). Writing a saved channel XML back
  (`read_xml_section`/`write_xml_section` of `channel_path(c)`) restores a connector exactly (2026-11-27).
- **Multi-module synchronous acquisition** (`examples/acquire_sync.jl`, 2026-12-01, three MX840 on FireWire sync:
  192.168.0.219 `SyncStatus` SYNCMASTER, .217/.218 SLAVE, read from PARVIEW_SYSPARAM): take `t0, trig = module_time(master)`
  and pass `starttime = t0` to every `subscribe` (as .NET `StartDAQ(true)` does). A future start time is rejected
  (`ERR_DAQ_TRIGTIME`, even +0.6 s). At 600 Hz all first time stamps == t0; at 50 Hz the slaves' were a constant
  −9.789/−7.290 ms off (not reproduced on 2026-12-02, see below).
- **Sync verified with a common signal** (2026-12-02, DAQQuantumX, 10 Hz sine 0–0.92 V on .219:1 (master) and .217:2
  (slave), both Bessel 2000 Hz): after time stamp alignment .217 lags by 1.1–1.6 µs at 50, 600, 2400 and 19200 Hz
  (≤ 0.022 samples); first time stamps == t0 on both. With .217:2 at its original Bessel 5 Hz the signal arrives
  39.2 ms later (amplitude ×0.6) while the time stamps stay at t0: the modules do **not** compensate filter delay,
  so channels compared in time need identical filters. Yesterday's 50 Hz stamp offsets (−9.8/−7.3 ms) were not
  reproduced. Same day with .218:8 (Pt-100 connector temporarily set to voltage) as well: .217 and .218 lag the
  master by 0.3–1.2 µs at 50–19200 Hz (≤ 0.024 samples) — all three modules sample in sync.
- **Teardown race in the DLL** (2026-12-01): closing several subscriptions/triggers/connections in quick succession
  made julia.exe abort in ~30–50 % of runs (3 modules, 600 Hz): msvcrt `_purecall` on an HBM_QX_Framework worker
  thread (pthreadVC2), exception 0xC0000002 — Git Bash shows exit code 127. Fixed by a 0.1 s pause (`settle` keyword)
  after the DLL call in `unsubscribe`, `clear_trigger` and `disconnect` (12/12 + 6/6 clean afterwards); a pause
  after `unsubscribe` alone was not enough (2/8 crashes). `read_parameter` was a red herring. Python/.NET is slower
  between calls and did not show it.
- **Block size limit at high rates** (2026-12-01): `acquire_sync.jl` with 8 connectors × 19200 Hz and 4 s blocks requested
  ≈ 2.46 MB per module (> `MEASVALBLOCKSIZELIMIT`); all three modules rebooted (a slave then reported SINGLE,
  then ERR_TRANS_REQ_TIMEOUT / ERR_TCP_CONNECT_FAILED). `subscribe` now refuses `bufsize > MEASVALBLOCKSIZELIMIT`
  (ArgumentError); the example uses ~1 s blocks, ≤ 1 MB per module. 3 × 60 s at 8 × 3 × 19200 Hz then ran clean.
  These MX840s accept 19200 Hz here, unlike the 2400 Hz cap probed on 2026-11-19 (reason not checked; filter settings?).
- **Polling async blocks** (2026-12-01, for DAQQuantumX.jl): `HBM_XCOM_Async_ReadData_Timeout` returns
  `ERR_EVFLG_TIMEOUT` (not `ERR_EVFLG_PTHREADS`) while a block has not arrived; `wait_block(sub; timeout_ms)` and the
  wrapper's length bookkeeping (`async_pending`) now use it — before, a timed-out poll freed the length the DLL
  still writes. The DLL can also report completion (rc 0) just before it stores the length (~1 in 400 polled blocks,
  3 × 8 signals × 2400 Hz → length 0, `GetDaqHeader` fails); `async_len` waits up to 100 ms for a non-zero length.
  Afterwards 5237 polled blocks / 30 s decoded without failures or time stamp gaps. Request handles are slot numbers
  (0, 1, 2, …) reused across modules.
- 2026-12-01 afternoon: the slaves' connectors had a 5 Hz Bessel lowpass and refused 19200 Hz (stay at 2400 Hz,
  `WARN_PAR_PARSING`), the master (2000 Hz cutoff) accepted it.
- **No anti-aliasing for the output rate** (2026-12-02, .219:1, 30 Hz sine 0–0.93 V, Bessel 2000 Hz lowpass): at
  100/50/25 Hz output rate it appears at 30/20/5 Hz with unchanged amplitude (0.463–0.465 V) — the module reduces
  to the output rate without filtering; the user's lowpass (`FilterType`/`FiltCharact`/`FiltFreq`, computed in the
  module, not the DLL: the DLL only has their XML tag names) is the only anti-aliasing. Verified with `set_filter`
  (60 Hz mains hum on the then open input, 25 Hz rate → 10 Hz alias): Bessel 2000 Hz 0.284 V, Butterworth 10 Hz
  0.0004 V (−57 dB), Bessel 10 Hz 0.0076 V (−31 dB), Butterworth 5 Hz gone.
- **Pause after lowering the output rate** (2026-12-02, .219:1): starting a subscription right after a rate decrease
  (e.g. 25 → 20, 20 → 10, 10 → 5 Hz) failed in `FinishSubscription` with `ERR_DAQ_TRIGTIME` (4 of 7 starts) or the
  module stopped answering (`ERR_TRANS_REQ_TIMEOUT`) and **rebooted** (twice). Raising the rate never failed. With a
  2 s pause between `write_parameter(OutputRate)` and `module_time`/`subscribe`: 12/12 (twice). DAQQuantumX's
  `daqstart` waits `RATE_SETTLE = 2 s` after its last rate change. Explicit start times 0–2 s in the past were all
  accepted (the module then delivers data from that time on). Whether filter changes need the pause too: not checked.
- `signal_params(dev, c)` / `set_filter(dev, c; type, characteristic, freq)` (added 2026-12-02): read-modify-write
  of `stSignalParams` via `compose_xml` → `write_xml_section`, warns if the module changes the filter or the rate.
  Butterworth and Bessel accepted on an MX840.
- `sensor_params` / `set_sensor(dev, c; type, range, excitation, bridge, wiring, tc, pt, scale, unit)` / `sensor_xml`
  (dry run) / `channel_xml` + `restore_channel` (added 2026-12-02, verified on .219, all connectors restored byte for byte):
  `HBM_XUTIL_ComposeSensor` maps `stTwoPointScaling(e1,p1,e2,p2)` to ZeroSpan `ElecZero = e1, ElecSpan = e2−e1,
  PhysSpan = p2−p1`, **dropping p1**; the module computes phys = (e − ElecZero)·PhysSpan/ElecSpan, so `_zerospan`
  moves the points to where phys = 0 (.219:8 strain gauge: (0=>100, 1=>200) and (1=>0, 3=>50) give the expected
  values to 0.02). Without type/scale changes the module's `<Scaling>` element (e.g. Gain, which ParseSensor reports
  as UNKNOWN) and `PhysUnitUsr` are spliced back: an unchanged sensor round-trips byte for byte. The module rounds
  ranges up (full bridge 2 → 5 mV/V, half bridge 100 → 300, current 20 → 30 mA, voltage 5 → 10.2 V) and keeps
  unsupported values (bridge excitation 5 V; `WARN_PAR_PARSING`); a quarter bridge (after a half bridge, range 300)
  gave `ERR_PAR_XMLINVALID`. `set_sensor` reads back and warns per difference. The channel's `ZeroOffset/Offset`
  (from `set_zero`, physical units) is subtracted **after** scaling (.219:8 has 0.2657) and not adjusted — warned.
  `examples/configure.jl` now uses `set_sensor`/`sensor_xml` (its old `--scale` dropped p1 and reset Gain scalings). A type change keeps `MaxElecVal` (current 30 mA → voltage became ±60 V), so changing to voltage/current/bridge requires `range` (ArgumentError). DAQQuantumX has `set_filter`/`set_sensor`/`set_zero`/`set_led_mode`/`flash_led` methods for its channels (all, or by name/number). Its `daqpeek(dev, k)` returns the aligned samples k:samplesread during an acquisition; `DAQQuantumX.jl/examples/live` streams them over TCP (`LiveStream.jl`, 32-bit) to a GLMakie viewer in 64-bit Julia (`viewer.jl`, own Project.toml), because GLMakie crashes in 32-bit Julia: ModernGL's `ccall`s lack `stdcall`, which 32-bit Windows OpenGL needs (2026-12-02; stream verified bit-identical with `daqread`, viewer verified at 600/2400 Hz). **Server/client** (2026-12-02): `DAQQuantumX.Server` (src/server.jl; app `quantumx-server` via `[apps]` submodule, `julia -m DAQQuantumX.Server`; port 5600, localhost unless `--host`, optional `--token`) serves sessions with their own `DaqQuantumX` (op allowlist `DEVOPS`, modules locked per session, cleanup on disconnect, warnings forwarded) to `../DAQQuantumXClient.jl` (`DaqQuantumXClient <: AbstractInputDev`, no QuantumX dependency since QuantumX cannot load in 64 bit). `src/protocol.jl` must stay identical in both packages (client test compares them; bump `PROTOCOL_VERSION` on changes); it encodes plain values only (Int64 on the wire: on 32-bit Julia compare with `Int64(…)`). Verified from 64-bit Julia 1.12 with .219/.217: acquire, peek = read, rate warning forwarded, second client refused, abrupt disconnect cleaned up, app + token. Log output to a redirected file needed explicit flushing (`FlushLogger`). `channel_info(dev[, channels])` (2026-12-07; client too, server op `:channel_info`, protocol 2 adds `Dict{String,Any}`) returns per channel a `Dict{String,Any}` (`name`, `module`, `connector`, `label`, `unit`, `rate`, `zero`, `sensor` Dict, `filter` Dict; keys/values follow set_sensor/set_filter, strings for categories) from one `channel_xml` read per connector (24 channels 1.5 s; sections parsed with ParseSensor/ParseSignal equal sensor_params/signal_params). ZeroSpan → `scale` = [[ElecZero, 0], [ElecZero+ElecSpan, PhysSpan]]; Gain → `m`, `b` as stored (b adds to the value, checked on .219:1 with ~0 V input; m not checked: no input signal, and the module silently keeps Internal when Gain is written to a Pt connector). Pt sensors report MaxElectrical 1e100 (range omitted). **`HBM_XUTIL_ParseSensor` does not clear its output**: fields absent from the XML keep the previous parse's values (an empty `<Sensor/>` returned the last parsed type) — only read fields of the parsed type. `daqinfo(dev)` (DAQQuantumX and client, server op `:daqinfo`) returns a `Dict{String,Any}` with `name`, `devtype`, `rate`/`time`/`nsamples` (if configured), `modules` (Dicts ip, master, sync) and `channels` (= `channel_info(dev)`); 3 modules / 24 channels 0.65 s direct, ~3 s through the server. DAQQuantumX reexports QuantumX's `scan_network`/`scan_firewire`/`net_adapters` (2026-12-07); the server runs them without a device (`SERVEROPS`), the client calls them with a temporary connection (`server`/`port`/`token` keywords) or through a `DaqQuantumXClient`. `scan_network` takes ~3 s and blocks Julia, so the server refuses it while any session acquires; an empty result arrives as `Any[]`. `set_zero` (`HBM_XCTRL_SetZero`/`SetZeroWithTarget`) verified 2026-12-02 on .219:8 (strain gauge): reads 0.001 after zeroing, 0.9998 with target 1; stored Offset = value before − target; `restore_channel` restores the offset.
- LEDs (`set_led_mode`, `flash_led`, `examples/flash_leds.jl`; added 2026-12-01): `HBM_XCTRL_SetLedMode` LED 0 =
  module, 1..n = connectors; modes 0 normal, 1 green, 2 orange, 3 red blinking. 2026-12-01: accepted by three
  modules (192.168.0.217–219; module LED, connectors 1–8, setting a non-blinking LED to normal). Checked visually 2026-12-02 (DAQQuantumX
  `set_led_mode`, .219:1 green, .219:8 red, .217:2 orange, .218:5 green): LED n = connector n, colours as named;
  the LEDs keep blinking after disconnect until set back to normal.
- **Not yet verified with hardware**: the values/layout of asynchronous data formats
  (assumed `[NTP timestamp][value]`; the test only checks that a block arrives). A CAN `AsyncSignal`
  subscribed on its own is accepted and reports `0x5C` (FLOAT_ASYNC → `SignalBlock{Float32}`), but delivered
  0 values (connector in analog mode, no CAN traffic), so the layout needs a CAN source to verify.
- Mixing a sync (analog) and an async (CAN) signal in one subscription fails in `FinishSubscription` with
  `ERR_DAQ_TRIGTIME` (start time 0); each works alone. Not yet investigated (separate subscriptions? explicit
  start time?). Run hardware tests with
  `QUANTUMX_TEST_IP=<module ip> julia +release~x86 --project=. test/runtests.jl`.
