"""
    QuantumX

Julia interface to the HBM QuantumX low-level API (`HBM_QX_Framework.dll`), built with
CxxWrap.jl. Requires a **32-bit (x86) Julia** because the HBM DLL is 32 bit.

Two layers:

* `QuantumX.LibQX` – raw 1:1 bindings, C names (`LibQX.HBM_XPAR_ReadXML`, ...),
  returning the C return code (plus outputs as a tuple). No exceptions on error codes.
* `QuantumX` – Julian functions (`connect`, `read_xml`, `subscribe`, `read_block`, ...)
  that check return codes and throw [`QXError`](@ref).
"""
module QuantumX

using CxxWrap
using Libdl
using Dates

"ABI tag of the running Julia/libcxxwrap_julia, as used for deps/prebuilt (see deps/build.jl)."
function wrapper_abi()
    jll = only(m for (id, m) in Base.loaded_modules if id.name == "libcxxwrap_julia_jll")
    v = pkgversion(jll)
    return "julia-$(VERSION.major).$(VERSION.minor)-cxxwrap-$(v.major).$(v.minor)"
end

# Which wrapper DLL to load. The package folder may be shared by several Julia versions, so
# the wrapper is chosen for the running one (ABI tag, see deps/build.jl):
#   1. the one recorded in deps/deps.jl by the last Pkg.build, if it was for this ABI;
#   2. one compiled locally into deps/usr/<abi>/;
#   3. the shipped deps/prebuilt/<abi>/.
# deps.jl may be missing (fresh clone that Pkg.instantiate precompiles before building, or a
# package added by URL without a build).
const DEPS_DIR = normpath(joinpath(@__DIR__, "..", "deps"))
const DEPS_FILE = joinpath(DEPS_DIR, "deps.jl")
# Track the deps folder, not deps.jl: a missing file would make every precompile cache stale,
# while the folder's mtime changes when Pkg.build creates deps.jl.
@static if VERSION >= v"1.11"
    include_dependency(DEPS_DIR; track_content = false)
else
    include_dependency(DEPS_DIR)
end
isfile(DEPS_FILE) && include_dependency(DEPS_FILE)

const QX_WRAPPER_ABI = wrapper_abi()
const libquantumx_wrap, QX_SDK_DIR = let
    # read the `const NAME = "string"` lines of deps.jl without evaluating it (evaluating into
    # another module is not allowed during precompilation)
    deps = Dict{Symbol,String}()
    if isfile(DEPS_FILE)
        for ex in Meta.parseall(read(DEPS_FILE, String)).args
            ex isa Expr && ex.head === :const && ex.args[1] isa Expr && ex.args[1].head === :(=) &&
                ex.args[1].args[2] isa String && (deps[ex.args[1].args[1]] = ex.args[1].args[2])
        end
    end
    get(name, default) = Base.get(deps, name, default)
    sdk = get(:QX_SDK_DIR, normpath(joinpath(DEPS_DIR, "..", "..", "QuantumX Low-level API")))
    candidates = String[]
    get(:QX_WRAPPER_ABI, "") == QX_WRAPPER_ABI && push!(candidates, get(:libquantumx_wrap, ""))
    push!(candidates, joinpath(DEPS_DIR, "usr", QX_WRAPPER_ABI, "libquantumx_wrap.dll"),
          joinpath(DEPS_DIR, "prebuilt", QX_WRAPPER_ABI, "libquantumx_wrap.dll"))
    i = findfirst(isfile, candidates)
    i === nothing &&
        error("No QuantumX wrapper for $QX_WRAPPER_ABI (prebuilt ones: " *
              join(readdir(joinpath(DEPS_DIR, "prebuilt")), ", ") * "). Run `using Pkg; Pkg.build(\"QuantumX\")` " *
              "with a 32-bit Julia to compile one (needs the HBM SDK and MinGW g++).")
    candidates[i], sdk
end

"""
    hbm_dll_dir() -> String

Folder of the HBM runtime DLL `HBM_QX_Framework.dll` (the 2009 SDK version 1.4.0.1, which
needs `pthreadVC2.dll`). Searched in this order:

1. `ENV["QUANTUMX_SDK_DIR"]`
2. the SDK folder used when the package was built (if it holds the DLL)
3. the folders on `PATH`; a *QuantumX API* installation's DLL (2012) is skipped, it lacks
   functions the wrapper needs.

The HBM DLLs are not shipped with QuantumX.jl (HBM license).
"""
function hbm_dll_dir()
    dir = get(ENV, "QUANTUMX_SDK_DIR", "")
    isempty(dir) || return dir
    isfile(joinpath(QX_SDK_DIR, "HBM_QX_Framework.dll")) && return QX_SDK_DIR
    for d in split(get(ENV, "PATH", ""), ';'; keepempty = false)
        path = joinpath(d, "HBM_QX_Framework.dll")
        isfile(path) && _is_sdk_dll(path) && return String(d)
    end
    error("HBM_QX_Framework.dll (SDK version 1.4.0.1) not found. Set ENV[\"QUANTUMX_SDK_DIR\"] to its folder " *
          "or add the folder to PATH. pthreadVC2.dll must be in the same folder or on PATH.")
end

# The SDK DLL exports HBM_XDAQ_GetChannelCount, the 2012 "QuantumX API" DLL does not.
# Search the export name in the file instead of loading it: loading runs the DLL's
# initialization (threads), and unloading it again is not safe.
_is_sdk_dll(path) = isfile(path) && occursin("HBM_XDAQ_GetChannelCount", read(path, String))

"Folder of HBM_QX_Framework.dll; kept for compatibility, see [`hbm_dll_dir`](@ref)."
sdk_dir() = hbm_dll_dir()

# The wrapper DLL imports HBM_QX_Framework.dll, which imports pthreadVC2.dll. Windows
# would search PATH and may find another HBM_QX_Framework.dll there (e.g. from a "QuantumX
# API" installation with a different set of exports), so load them explicitly by full path
# before the wrapper. dlopen is reference counted, so calling this repeatedly is harmless.
function load_hbm_dll()
    Sys.WORD_SIZE == 32 || error("QuantumX needs a 32-bit Julia (HBM_QX_Framework.dll is 32 bit). " *
                                 "Install one with `juliaup add release~x86`.")
    dir = hbm_dll_dir()
    hbm = joinpath(dir, "HBM_QX_Framework.dll")
    isfile(hbm) || error("HBM_QX_Framework.dll not found in $dir (set ENV[\"QUANTUMX_SDK_DIR\"])")
    _is_sdk_dll(hbm) || error("$hbm is not the SDK version 1.4.0.1 (probably the 2012 QuantumX API DLL); " *
                              "QuantumX needs the SDK DLL.")
    for lib in ("pthreadVC2.dll", "HBM_QX_Framework.dll")
        path = joinpath(dir, lib)
        if !isfile(path)
            lib == "pthreadVC2.dll" || error("$lib not found in $dir (set ENV[\"QUANTUMX_SDK_DIR\"])")
            # not next to the HBM DLL: let Windows find it on PATH
            Libdl.dlopen(lib; throw_error = false) === nothing &&
                error("pthreadVC2.dll (needed by HBM_QX_Framework.dll) not found in $dir or on PATH")
            continue
        end
        h = Libdl.dlopen(path)
        loaded = Libdl.dlpath(h)
        if lowercase(normpath(loaded)) != lowercase(normpath(path))
            error("A different $lib is already loaded in this Julia process:\n  $loaded\n" *
                  "QuantumX wants\n  $path\nStart a fresh Julia session and load QuantumX " *
                  "before anything else that uses the HBM API.")
        end
    end
    return nothing
end

"""
Raw CxxWrap bindings of the QuantumX API. Function names are the C names.
See `deps/src/quantumx_wrap.cpp` for the calling conventions.
"""
module LibQX
    using CxxWrap
    import ..QuantumX

    include("generated/enums.jl")
    include("types.jl")

    QuantumX.load_hbm_dll()
    @wrapmodule(() -> QuantumX.libquantumx_wrap)

    function __init__()
        QuantumX.load_hbm_dll()
        @initcxx
    end
end

using .LibQX
# re-export the enums, constants and mirrored struct types
for n in LibQX.GENERATED_ENUM_NAMES
    @eval const $n = LibQX.$n
    # export the prefixed C value names (PARVIEW_IOPARAM, BRIDGESENSOR, ...); generic
    # names such as NORMAL, SYNC or Active stay qualified (QuantumX.NORMAL)
    occursin('_', string(n)) && @eval export $n
end
for n in (:BRIDGESENSOR, :INDBRIDGESENSOR, :VOLTAGESENSOR, :CURRENTSENSOR, :THERMOCOUPLE, :PTSENSOR,
          :POTISENSOR, :LVDTSENSOR, :COUNTERSENSOR, :FREQUENCYSENSOR, :SSISENSOR, :PWMSENSOR, :IEPESENSOR,
          :PRESSURESENSOR, :INDCOUNTERSENSOR, :INDFREQUENCYSENSOR, :PULSEWIDTHSENSOR, :PERIODSENSOR)
    @eval export $n
end
for T in LibQX.MIRRORED_STRUCTS
    n = nameof(T)
    @eval const $n = LibQX.$n
end
const cstring = LibQX.cstring
const cchars = LibQX.cchars
const setfields = LibQX.setfields
const next_timestamp = LibQX.next_timestamp
const current_value = LibQX.current_value
const status_value = LibQX.status_value

include("generated/errors.jl")
include("constants.jl")
include("errors.jl")
include("api.jl")
include("daq.jl")

function __init__()
    check_layout()
end

"""
    check_layout()

Compare the memory layout of the Julia mirror structs with the C++ `sizeof`/`offsetof`
values. Throws if they differ (which would corrupt data passed to the DLL).
"""
function check_layout()
    names, offs = LibQX.layout_info()
    entries = filter(!isempty, split(names, ','))
    bad = String[]
    for (entry, cval) in zip(entries, offs)
        tname, field = split(entry, '.')
        T = getfield(LibQX, Symbol(tname == "DeviceInfo" ? "stDeviceInfo" : tname))
        jval = field == "sizeof" ? sizeof(T) : Int(fieldoffset(T, Base.fieldindex(T, Symbol(field))))
        jval == cval || push!(bad, "$entry: C++ $cval, Julia $jval")
    end
    isempty(bad) || error("QuantumX: struct layout mismatch between C++ and Julia:\n" * join(bad, "\n"))
    return length(entries)
end

export QXError, QXDevice, uuid
export init, unload, isinitialized, dll_version, own_uuid, set_workdir
export net_adapters, scan_network, scan_network_xml, scan_firewire, scan_firewire_xml
export connect, disconnect
export read_xml, write_xml, read_xml_section, write_xml_section, read_xsd, read_xslt,
       read_xsd_section, read_xslt_section, read_parameter, write_parameter,
       activate_default, activate_all_defaults, last_param_error, param_views
export connected_modules, topology, error_status, module_status
export execute, execute_xml, controls, read_control_xml, set_zero, set_led_mode, flash_led, restart
export signal_list, measure, measure_all, signal_params, set_filter
export sensor_params, set_sensor, sensor_xml, channel_xml, restore_channel
export signal_path, channel_path, sensor_path, amplifier_path, alarm_path, peak_path, gate_path,
       parse_signal_path, compose_xml, parse_xml
export unit_name, unit_code, error_text, ntp2datetime, datetime2ntp
export Subscription, subscribe, unsubscribe, module_time, clear_trigger, INVALID_MARKER, isinvalid, read_block, request_block, wait_block, SignalBlock,
       timestamps
export cstring, cchars, setfields, current_value, next_timestamp, status_value
export stSensor, stCanSigDesc, stSignalParams, stCanSignalParams, stAlarmIndexParams,
       stAlarmGlobalParams, stPeakIndexParams, stGateIndexParams, stTrigInfo, stDaqHeader,
       stErrStatItem, stModStatItem, stConModulInfo, stDeviceInfo, stScaling, stTwoPointScaling,
       stBridgeSensor, stIndBridgeSensor, stThermoCouple, stPt, stFrequency, stCounter, stSSI,
       stPotentiometer, stPressure, stSensorIdent
export ParView, ScaleType, SensorType, BridgeType, Wiring, ExcitationFreq, ScalingType, FilterType,
       FilterCharact, TcType, PtType, TrigType, DaqFormat

end # module
