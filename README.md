# QuantumX.jl

Julia interface to the **HBM QuantumX low-level API** (`HBM_QX_Framework.dll`), built with
[CxxWrap.jl](https://github.com/JuliaInterop/CxxWrap.jl).

## Requirements

| What | Why | How |
|---|---|---|
| **32-bit Julia** | `HBM_QX_Framework.dll` is a 32-bit DLL and can only be loaded into a 32-bit process | `juliaup add release~x86`, then start with `julia +release~x86` |
| HBM runtime DLLs | `HBM_QX_Framework.dll` (SDK version 1.4.0.1) and `pthreadVC2.dll` from the HBM QuantumX low-level API SDK; **not included** (HBM license) | put their folder on `PATH` or set `QUANTUMX_SDK_DIR` |

The CxxWrap wrapper (`libquantumx_wrap.dll`) is shipped prebuilt in `deps/prebuilt/` for
**Julia 1.10 and 1.13 (x86) with CxxWrap 0.17 / libcxxwrap_julia 0.14**, so neither a compiler nor the SDK
headers are needed:

```bash
cd QuantumX.jl
julia +release~x86 --project=. -e "using Pkg; Pkg.instantiate()"
```

`HBM_QX_Framework.dll` is looked up in `QUANTUMX_SDK_DIR`, then in `../QuantumX Low-level API`
next to the package, then on `PATH`; `pthreadVC2.dll` must be in the same folder or on `PATH`.
The DLL of a *QuantumX API* installation (2012, e.g. `C:\Program Files (x86)\HBM\QuantumX API\DLLs`)
lacks functions the wrapper needs and is skipped.

## Building the wrapper

For other Julia or libcxxwrap_julia versions, `Pkg.build()` compiles the wrapper. This needs

* 32-bit MinGW-w64 `g++`: MSYS2 `pacman -S mingw-w64-i686-gcc` (default path
  `C:\msys64\mingw32\bin\g++.exe`, or set `QUANTUMX_CXX`);
* the HBM SDK folder (headers, `HBM_QX_Framework.lib`): `../QuantumX Low-level API` next to the
  package, or set `QUANTUMX_SDK_DIR`.

```bash
julia +release~x86 --project=. -e "using Pkg; Pkg.build()"
```

`Pkg.build()` uses the prebuilt wrapper when it matches the running Julia; with
`QUANTUMX_BUILD_FROM_SOURCE=1` it compiles anyway (into `deps/usr/<abi>/`), and
`QUANTUMX_UPDATE_PREBUILT=1` also copies the result into `deps/prebuilt/<abi>/` (to ship a
wrapper for another Julia version). Rebuild after a CxxWrap update that changes the
libcxxwrap_julia minor version; loading QuantumX reports a mismatch.

Tests (no hardware needed; set `QUANTUMX_TEST_IP` to also run the hardware tests):

```bash
julia +release~x86 --project=. test/runtests.jl
```

## Usage

```julia
using QuantumX

dev = connect("192.168.169.10")                # QXDevice; HBM_Init is called automatically
scan_network()                                 # modules on the Ethernet segment

# parameters
xml = read_xml(dev, PARVIEW_CONNECTORPARAM)
sp  = stSignalParams(Number = 1, FilterType = FILTERTYPE_LOWPASS, FiltCharact = FILTERCHARACT_BESSEL,
                     FiltFreq = 100, OutputRate = 600, DecimalPlaces = 5)
write_xml_section(dev, PARVIEW_CONNECTORPARAM, channel_path(3), compose_xml(sp))

# filter of one signal (connector 3; channel/signal default to 1); other parameters are kept
set_filter(dev, 3; type = :lowpass, characteristic = :butterworth, freq = 10)
set_filter(dev, 3; type = :off)
signal_params(dev, 3)                          # stSignalParams: OutputRate, FilterType, FiltFreq, ...

# sensor of one connector; only the given settings change, the rest is kept
xml = channel_xml(dev, 2)                      # save the connector's settings first
set_sensor(dev, 2; type = :voltage, range = 10, scale = (0 => 0, 10 => 250), unit = "bar")
set_sensor(dev, 5; type = :thermocouple, tc = :K)
set_sensor(dev, 3; type = :bridge, bridge = :full, excitation = 2.5, wiring = 6, range = 5)
sensor_params(dev, 2)                          # stSensor
restore_channel(dev, 2, xml)                   # back to the saved settings, exactly

# single values
measure(dev, 3)                                # connector 3, signal 1, physical units (NaN if open)
measure_all(dev)

# LEDs: 0 = module, 1..n = connectors
flash_led(dev, 3; color = :orange, duration = 5)   # blink, then back to normal
set_led_mode(dev, 0, :green); set_led_mode(dev, 0, :normal)

# continuous acquisition
sub = subscribe(dev, [signal_path(c) for c in 1:4])   # blocksize = 10000 bytes per signal
blocks = read_block(sub)                       # Vector{SignalBlock}, values in host order
blocks[1].values, timestamps(blocks[1])
request_block(sub); blocks = wait_block(sub)   # asynchronous variant
unsubscribe(sub)

disconnect(dev)
```

Several synchronized modules (FireWire/backplane sync, one `SYNCMASTER`, the others `SLAVE`)
start together when all subscriptions get the master's current time as start time:

```julia
t0, trig = module_time(master)                  # immediate trigger on the sync master
subs = [subscribe(d, [signal_path(1), signal_path(2)]; starttime = t0) for d in devs]
# ... request_block / wait_block ...
foreach(unsubscribe, subs); clear_trigger(trig)
```

`examples/acquire_sync.jl` does this for any set of modules and connectors, aligns the data
by their time stamps and writes a CSV:

```
julia +release~x86 --project=. examples/acquire_sync.jl --rate 600 --time 30 --out run.csv 192.168.0.219:1-4 192.168.0.217:1,2
```

**Filters and output rate (MX840, firmware 1.5.12).** The Bessel/Butterworth lowpass runs in
the module, on the samples before they are reduced to the output rate. The module adds **no**
anti-aliasing filter for the output rate: a 30 Hz sine acquired at 25 Hz with a 2000 Hz
lowpass shows up as a 5 Hz sine at full amplitude. Set the lowpass cutoff well below half
the output rate (at 25 Hz, a 10 Hz Butterworth suppressed a 60 Hz signal's alias by 57 dB, a
10 Hz Bessel by 31 dB). A very low cutoff limits the output rate (0.5 Hz: at most 300 Hz).
Filter delays are not corrected in the time stamps (5 Hz Bessel: ≈ 39 ms).

**Sensors.** `set_sensor` reads the settings back and warns about every difference: the
module rounds ranges up to the ones it has (bridge 2 → 5 mV/V, current 20 → 30 mA) and keeps
its old value when it does not support one (bridge excitation 5 V on an MX840). `scale` is a
straight line through two points `(e1 => p1, e2 => p2)`. A zero offset from `set_zero` is
stored in physical units and subtracted after the scaling, so zero the connector again after
changing the scaling, unit or type (`set_sensor` warns).

After **lowering** an output rate, wait about 2 s before subscribing: started immediately,
the module rejected the start time (`ERR_DAQ_TRIGTIME`) or even rebooted.

Errors: functions throw `QXError(func, code)`; its message includes the symbolic name
(`ERR_TCP_CONNECT_FAILED`, …) and the DLL's error text.

### Raw layer

Every exported C function is available in `QuantumX.LibQX` under its C name, returning
the C return code instead of throwing:

```julia
using QuantumX: LibQX
rc, uuid = LibQX.HBM_XCOM_ConnectToTcpIpDev("192.168.169.10", 0x1389)
rc, xml  = LibQX.HBM_XPAR_ReadXML(uuid, LibQX.PARVIEW_IOPARAM, 1, 4_000_000)
```

Conventions (see the header of `deps/src/quantumx_wrap.cpp`):

* output pointers are returned as a tuple after the return code;
* text buffers (`char*`, `UINT32* len`, `MaxSize`) take `MaxSize` and return a `String`;
* binary buffers are caller-owned Julia vectors (`Vector{UInt8}`, `Vector{Float64}`, `Vector{Int32}`);
* C structs map 1:1 to Julia isbits types (`stSensor`, `stTrigInfo`, …). Create them with
  keyword constructors (unset fields are zero), read `char[N]` fields with `cstring`,
  and modify copies with `setfields`.
* C enums are Julia `@enum`s (`ParView`, `SensorType`, …; C value names are kept).

## Design notes

* **C++ runtime isolation.** Julia's 32-bit runtime uses SJLJ exceptions while MSYS2's
  mingw32 GCC uses DWARF-2. The wrapper links libstdc++/libgcc/winpthread statically and
  passes no C++ objects (`std::string`, `std::vector`) to Julia; only Julia values,
  isbits structs and tuples cross the boundary.
* **DLL selection.** `HBM_QX_Framework.dll` and `pthreadVC2.dll` are loaded by full path
  from the SDK folder before the wrapper, so a different `HBM_QX_Framework.dll` on `PATH`
  (e.g. from a *QuantumX API* installation) is not picked up. If another copy is already
  loaded in the process, loading fails with an explanatory error.
* **Layout check.** On load, the sizes and field offsets of all mirrored structs are compared
  with C++ `sizeof`/`offsetof`; a mismatch is an error.
* **Import library quirk.** `HBM_XCTRL_ReadXML` and `HBM_XSYS_RequestDebugInfo` are exported
  undecorated by the DLL, but `HBM_QX_Framework.lib` references them by C++-mangled names, so
  the wrapper resolves these two with `GetProcAddress`.
* **Asynchronous reads.** The length variable written by `HBM_XDAQ_Async_GetMeasValBlock`
  is kept alive in C++ per request handle, and the Julia receive buffer stays referenced until
  `wait_block` completes.
* **Teardown pauses.** `unsubscribe`, `clear_trigger` and `disconnect` wait 0.1 s
  (`settle` keyword) after the DLL call. Without the pause, `HBM_QX_Framework.dll` 1.4.0.1
  intermittently aborts the process (a worker thread calls a pure virtual function, exit code
  0xC0000002) when several subscriptions/connections are closed in quick succession.
* `gen/generate.jl` regenerates `src/generated/{enums,errors}.jl` from the SDK headers.

## Not verified without hardware

The offline test suite covers loading, struct layouts, xpaths, XML compose/parse round trips,
units, error texts, time conversion and decoding of a synthetic measured value block via
`HBM_XUTIL_GetDaqHeader`/`GetDaqData`. Communication with a module (parameters, measurement,
asynchronous reads, the timestamp layout of asynchronous signal formats) still needs
testing with a real device: `QUANTUMX_TEST_IP=… julia +release~x86 --project=. test/runtests.jl`.
