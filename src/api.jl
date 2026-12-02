# High-level Julian API on top of LibQX.

const L = LibQX

# default buffer sizes for text results (bytes)
const XML_MAXSIZE = 4 * 1024 * 1024
const SMALL_MAXSIZE = 64 * 1024
const PATH_MAXLEN = 512

# ------------------------------------------------------------------ devices

"""
    QXDevice(uuid, ip = "", port = 0)

A QuantumX module, identified by its UUID. All device functions accept either a
`QXDevice` or the raw UUID (`UInt64`).
"""
struct QXDevice
    uuid::UInt64
    ip::String
    port::UInt16
end
QXDevice(uuid::Integer) = QXDevice(UInt64(uuid), "", 0)

uuid(d::QXDevice) = d.uuid
uuid(u::Integer) = UInt64(u)

Base.show(io::IO, d::QXDevice) =
    print(io, "QXDevice(uuid=", d.uuid, isempty(d.ip) ? "" : ", $(d.ip):$(d.port)", ")")

const DeviceLike = Union{QXDevice,Integer}

# ------------------------------------------------------------------ init

const _initialized = Ref(false)

"""
    init(; workdir = nothing)

Start the HBM framework (`HBM_Init`). Must be called before any communication.
`workdir` sets the working directory used for log configuration (`LOGCFG.INI`).
Called automatically by `connect` and the scan functions. `HBM_Unload` is
registered to run at exit.
"""
function init(; workdir::Union{Nothing,AbstractString} = nothing)
    _initialized[] && return nothing
    workdir === nothing || set_workdir(workdir)
    @qx L.HBM_Init()
    _initialized[] = true
    atexit(unload)
    return nothing
end

"Shut down the HBM framework (`HBM_Unload`)."
function unload()
    _initialized[] || return nothing
    L.HBM_Unload()
    _initialized[] = false
    return nothing
end

isinitialized() = _initialized[]
_ensure_init() = _initialized[] || init()

"Version string of HBM_QX_Framework.dll."
dll_version() = _jl(L.HBM_XUTIL_GetDllVersion())

"UUID of this PC application within the QuantumX network."
own_uuid() = L.HBM_XCOM_GetOwnUUID()

"Set the framework working directory (`HBM_XUTIL_SetWorkDir`)."
set_workdir(dir::AbstractString) = @qx L.HBM_XUTIL_SetWorkDir(String(dir))

# ------------------------------------------------------------------ discovery

"XML description of the network adapters of this PC (`HBM_XCOM_GetNetAdapter`)."
function net_adapters(; maxsize = SMALL_MAXSIZE)
    _ensure_init()
    @qx L.HBM_XCOM_GetNetAdapter(UInt32(maxsize))
end

const ALL_ADAPTERS = typemax(UInt32)

"""
    scan_network(adapter = ALL_ADAPTERS) -> Vector{NamedTuple}

Scan the Ethernet segment for QuantumX modules (`HBM_XCOM_ScanEthSegment`).
`adapter` is the 0-based adapter index from `net_adapters()`; the default scans all.
Returns `(uuid, ip, port, name, type)` named tuples.
"""
function scan_network(adapter::Integer = ALL_ADAPTERS)
    _ensure_init()
    list = @qx L.HBM_XCOM_ScanEthSegment(UInt32(adapter))
    return [_devinfo(d) for d in list]
end

"XML result of a network scan (`HBM_XCOM_DoNetScan`)."
function scan_network_xml(adapter::Integer = ALL_ADAPTERS; maxsize = SMALL_MAXSIZE)
    _ensure_init()
    @qx L.HBM_XCOM_DoNetScan(UInt32(adapter), UInt32(maxsize))
end

"Scan the FireWire bus (`HBM_XCOM_ScanFirewireSegment`)."
function scan_firewire()
    _ensure_init()
    list = @qx L.HBM_XCOM_ScanFirewireSegment()
    return [_devinfo(d) for d in list]
end

"XML result of a FireWire scan (`HBM_XCOM_DoFirewireScan`)."
function scan_firewire_xml(; maxsize = SMALL_MAXSIZE)
    _ensure_init()
    @qx L.HBM_XCOM_DoFirewireScan(UInt32(maxsize))
end

_devinfo(d::stDeviceInfo) =
    (uuid = d.Uuid, ip = cstring(d.IpAdr), port = Int(d.Port), name = cstring(d.Name), type = cstring(d.Type))

# ------------------------------------------------------------------ connection

"""
    connect(ip; port = 5001) -> QXDevice

Open a TCP/IP connection to a module (`HBM_XCOM_ConnectToTcpIpDev`).
"""
function connect(ip::AbstractString; port::Integer = QX_DEFAULT_PORT)
    _ensure_init()
    u = @qx L.HBM_XCOM_ConnectToTcpIpDev(String(ip), UInt16(port))
    return QXDevice(u, String(ip), UInt16(port))
end

"Close the TCP/IP connection (`HBM_XCOM_DisconnectFromTcpIpDev`)."
disconnect(d::QXDevice; settle::Real = 0.1) = disconnect(d.ip; port = d.port, settle)
function disconnect(ip::AbstractString; port::Integer = QX_DEFAULT_PORT, settle::Real = 0.1)
    rc = L.HBM_XCOM_DisconnectFromTcpIpDev(String(ip), UInt16(port))
    settle > 0 && sleep(settle)       # race in the DLL's teardown, see `unsubscribe`
    return _check(:HBM_XCOM_DisconnectFromTcpIpDev, rc)
end

# ------------------------------------------------------------------ parameters (XPAR)

_view(v::ParView) = v
_view(v::Integer) = ParView(v)

"""
    read_xml(dev, view = PARVIEW_CONNECTORPARAM; current_choices_only = true, maxsize)

Read the XML parameter set of a view (`HBM_XPAR_ReadXML`).
"""
read_xml(dev::DeviceLike, view = PARVIEW_CONNECTORPARAM; current_choices_only::Bool = true, maxsize = XML_MAXSIZE) =
    @qx L.HBM_XPAR_ReadXML(uuid(dev), _view(view), UInt32(current_choices_only), UInt32(maxsize))

"""
    write_xml(dev, view, xml)

Write a complete XML parameter set (`HBM_XPAR_WriteXML`). On error, the module's
reply is available via `last_param_error()`.
"""
write_xml(dev::DeviceLike, view, xml::AbstractString) =
    @qx L.HBM_XPAR_WriteXML(uuid(dev), _view(view), String(xml), UInt32(sizeof(xml)))

"Read the XML section `xpath` of a view (`HBM_XPAR_ReadXMLSect`)."
read_xml_section(dev::DeviceLike, view, xpath::AbstractString; current_choices_only::Bool = true, maxsize = XML_MAXSIZE) =
    @qx L.HBM_XPAR_ReadXMLSect(uuid(dev), _view(view), UInt32(current_choices_only), String(xpath), UInt32(maxsize))

"Write an XML section at `xpath` (`HBM_XPAR_WriteXMLSect`)."
write_xml_section(dev::DeviceLike, view, xpath::AbstractString, xml::AbstractString) =
    @qx L.HBM_XPAR_WriteXMLSect(uuid(dev), _view(view), String(xpath), String(xml), UInt32(sizeof(xml)))

read_xsd(dev::DeviceLike, view; maxsize = XML_MAXSIZE) = @qx L.HBM_XPAR_ReadXSD(uuid(dev), _view(view), UInt32(maxsize))
read_xslt(dev::DeviceLike, view; maxsize = XML_MAXSIZE) = @qx L.HBM_XPAR_ReadXSLT(uuid(dev), _view(view), UInt32(maxsize))
read_xsd_section(dev::DeviceLike, view, xpath::AbstractString; maxsize = XML_MAXSIZE) =
    @qx L.HBM_XPAR_ReadXSDSect(uuid(dev), _view(view), String(xpath), UInt32(maxsize))
read_xslt_section(dev::DeviceLike, view, xpath::AbstractString; maxsize = XML_MAXSIZE) =
    @qx L.HBM_XPAR_ReadXSLTSect(uuid(dev), _view(view), String(xpath), UInt32(maxsize))

"Read a single numeric parameter (`HBM_XPAR_ReadDoublePar`)."
read_parameter(dev::DeviceLike, view, xpath::AbstractString, name::AbstractString) =
    @qx L.HBM_XPAR_ReadDoublePar(uuid(dev), _view(view), String(xpath), String(name))

"""
    write_parameter(dev, view, xpath, name, value)

Write a single parameter. Dispatches on the value type to
`HBM_XPAR_WriteIntPar` (Integer), `HBM_XPAR_WriteDoublePar` (Real) or
`HBM_XPAR_WriteStringPar` (String).
"""
write_parameter(dev::DeviceLike, view, xpath::AbstractString, name::AbstractString, v::Integer) =
    @qx L.HBM_XPAR_WriteIntPar(uuid(dev), _view(view), String(xpath), String(name), Int32(v))
write_parameter(dev::DeviceLike, view, xpath::AbstractString, name::AbstractString, v::Real) =
    @qx L.HBM_XPAR_WriteDoublePar(uuid(dev), _view(view), String(xpath), String(name), Float64(v))
write_parameter(dev::DeviceLike, view, xpath::AbstractString, name::AbstractString, v::AbstractString) =
    @qx L.HBM_XPAR_WriteStringPar(uuid(dev), _view(view), String(xpath), String(name), String(v))

"Restore the default settings below `xpath` (`HBM_XPAR_ActivateDefaultSetting`)."
activate_default(dev::DeviceLike, view, xpath::AbstractString) =
    @qx L.HBM_XPAR_ActivateDefaultSetting(uuid(dev), _view(view), String(xpath))

"Restore all default settings (`HBM_XPAR_ActivateAllDefaultSettings`)."
activate_all_defaults(dev::DeviceLike) = @qx L.HBM_XPAR_ActivateAllDefaultSettings(uuid(dev))

"XML error reply of the last failed parameter write (`HBM_XPAR_GetLastErrMsg`)."
last_param_error() = @qx L.HBM_XPAR_GetLastErrMsg()

"""
    parse_errors(xml; connector, channel, mode = 0, maxerrors = 16) -> Vector{Int32}

Extract error codes for a connector/channel from an XML error reply
(`HBM_XUTIL_ParseErrors`), e.g. `parse_errors(last_param_error(); connector = 3, channel = 1)`.
"""
function parse_errors(xml::AbstractString; connector::Integer, channel::Integer, mode::Integer = 0, maxerrors::Integer = 16)
    _ensure_init()
    list = zeros(Int32, maxerrors)
    rc = L.HBM_XUTIL_ParseErrors(UInt32(connector), UInt32(channel), UInt32(mode), String(xml), UInt32(sizeof(xml)), list)
    _check(:HBM_XUTIL_ParseErrors, rc)
    return filter(!=(0), list)
end

"XML list of the parameter views of a module (`HBM_XPAR_GetParViewsString`)."
param_views(dev::DeviceLike; maxsize = SMALL_MAXSIZE) = @qx L.HBM_XPAR_GetParViewsString(uuid(dev), UInt32(maxsize))

# ------------------------------------------------------------------ status (XSTAT)

"Modules connected to a device (`HBM_XSTAT_GetConnectedModules`)."
connected_modules(dev::DeviceLike; maxcount::Integer = 256) =
    @qx L.HBM_XSTAT_GetConnectedModules(uuid(dev), UInt32(maxcount))

"XML topology of the QuantumX network (`HBM_XSTAT_GetTopologyString`)."
topology(; maxsize = XML_MAXSIZE) = (_ensure_init(); @qx L.HBM_XSTAT_GetTopologyString(UInt32(maxsize)))

"Current error status entries of a module (`HBM_XSTAT_GetErrorStatus`)."
error_status(dev::DeviceLike) = @qx L.HBM_XSTAT_GetErrorStatus(uuid(dev))

"Module status entries (`HBM_XSTAT_GetModuleStatus`)."
module_status(dev::DeviceLike) = @qx L.HBM_XSTAT_GetModuleStatus(uuid(dev))

# ------------------------------------------------------------------ controls (XCTRL)

"""
    execute(dev, control, args...; timestamp = 0)

Execute a control on the module (`HBM_XCTRL_Execute`) with up to 8 string arguments.
`timestamp` is an NTP time (0 = now).
"""
function execute(dev::DeviceLike, control::AbstractString, args...; timestamp::Integer = 0)
    length(args) <= 8 || throw(ArgumentError("at most 8 control arguments"))
    @qx L.HBM_XCTRL_Execute(uuid(dev), String(control), UInt64(timestamp), Any[string(a) for a in args])
end

"Execute a control with XML parameters and return the XML answer (`HBM_XCTRL_ExecuteXMLPars`)."
execute_xml(dev::DeviceLike, control::AbstractString, xmlpars::AbstractString; timestamp::Integer = 0, maxsize = SMALL_MAXSIZE) =
    @qx L.HBM_XCTRL_ExecuteXMLPars(uuid(dev), String(control), UInt64(timestamp), String(xmlpars), UInt32(maxsize))

"XML list of available controls (`HBM_XCTRL_GetControlsString`)."
controls(dev::DeviceLike; maxsize = XML_MAXSIZE) = @qx L.HBM_XCTRL_GetControlsString(uuid(dev), UInt32(maxsize))

"XML parameter description of a control (`HBM_XCTRL_ReadXML`)."
read_control_xml(dev::DeviceLike, control::AbstractString; maxsize = XML_MAXSIZE) =
    @qx L.HBM_XCTRL_ReadXML(uuid(dev), String(control), UInt32(maxsize))

"""
    set_zero(dev, connector, channel = 1; target = nothing)

Zero (tare) a channel (`HBM_XCTRL_SetZero`), or set it to `target`
(`HBM_XCTRL_SetZeroWithTarget`).
"""
set_zero(dev::DeviceLike, connector::Integer, channel::Integer = 1; target::Union{Nothing,Real} = nothing) =
    target === nothing ? (@qx L.HBM_XCTRL_SetZero(uuid(dev), UInt32(connector), UInt32(channel))) :
                         (@qx L.HBM_XCTRL_SetZeroWithTarget(uuid(dev), UInt32(connector), UInt32(channel), Float64(target)))

"LED modes of `HBM_XCTRL_SetLedMode`, by name."
const LED_MODES = (normal = 0, green = 1, orange = 2, red = 3)

function _led_mode(mode::Symbol)
    haskey(LED_MODES, mode) ||
        throw(ArgumentError("LED mode must be one of $(join(keys(LED_MODES), ", ")), got :$mode"))
    return LED_MODES[mode]
end
function _led_mode(mode::Integer)
    0 <= mode <= 3 || throw(ArgumentError("LED mode must be 0..3, got $mode"))
    return mode
end

"""
    set_led_mode(dev, led, mode)

Set the operating mode of an LED (`HBM_XCTRL_SetLedMode`). `led` is `0` for the module
LED and `1..n` for the connector LEDs. `mode` is `:normal` (`0`, the LED shows the status
again), or blinking `:green` (`1`), `:orange` (`2`) or `:red` (`3`).

The LED keeps blinking until it is set back to `:normal`; see [`flash_led`](@ref).
"""
set_led_mode(dev::DeviceLike, led::Integer, mode::Union{Symbol,Integer}) =
    @qx L.HBM_XCTRL_SetLedMode(uuid(dev), UInt32(led), UInt32(_led_mode(mode)))

"""
    flash_led(dev, led = 0; color = :green, duration = 5)

Make an LED blink for `duration` seconds and then set it back to `:normal`, e.g. to find a
module or connector. `led = 0` is the module LED, `1..n` the connector LEDs; `led` can
also be a collection of LEDs that blink together. `color` is `:green`, `:orange` or
`:red`. The LEDs are reset even if the wait is interrupted (Ctrl-C).
"""
function flash_led(dev::DeviceLike, led = 0; color::Symbol = :green, duration::Real = 5)
    color === :normal && throw(ArgumentError("color must be :green, :orange or :red"))
    mode = _led_mode(color)
    leds = collect(Int, led)
    done = Int[]
    try
        for l in leds
            set_led_mode(dev, l, mode)
            push!(done, l)
        end
        sleep(duration)
    finally
        for l in done
            try
                set_led_mode(dev, l, :normal)
            catch e
                @warn "could not reset LED $l" exception = e
            end
        end
    end
    return nothing
end

"Restart a module (`HBM_XSYS_DoRestartSystem`)."
restart(dev::DeviceLike; cold::Bool = false, use_udp::Bool = false) = @qx L.HBM_XSYS_DoRestartSystem(uuid(dev), cold, use_udp)

# ------------------------------------------------------------------ single values (XDAQ)

"Signal ids (xpaths) available for acquisition (`HBM_XDAQ_GetSignalList`)."
signal_list(dev::DeviceLike) = String.(@qx L.HBM_XDAQ_GetSignalList(uuid(dev)))

"""
    measure(dev, connector, signal = 1; scale = SCALETP_PHYS, invalid_nan = true) -> Float64
    measure(dev, signal_id::String; invalid_nan = true) -> Float64

Read a single current measured value (`HBM_XDAQ_GetAnalogMeasVal` / `HBM_XDAQ_GetMeasVal`).
The module's invalid marker (open input, see [`INVALID_MARKER`](@ref)) is returned as
`NaN` unless `invalid_nan = false`.
"""
function measure(dev::DeviceLike, connector::Integer, signal::Integer = 1;
                 scale::ScaleType = SCALETP_PHYS, invalid_nan::Bool = true)
    v = @qx L.HBM_XDAQ_GetAnalogMeasVal(uuid(dev), UInt32(connector), UInt32(signal), scale)
    return invalid_nan ? _nan_invalid(v) : v
end
function measure(dev::DeviceLike, sigid::AbstractString; invalid_nan::Bool = true)
    v = @qx L.HBM_XDAQ_GetMeasVal(uuid(dev), String(sigid))
    return invalid_nan ? _nan_invalid(v) : v
end

"""
    measure_all(dev; enabled_only = true, maxvals = 256, invalid_nan = true) -> Vector{Float64}

One current value of every signal of the module (`HBM_XDAQ_GetAllMeasVals`). Invalid
values (open inputs) are `NaN` unless `invalid_nan = false`.
"""
function measure_all(dev::DeviceLike; enabled_only::Bool = true, maxvals::Integer = 256,
                     invalid_nan::Bool = true)
    vals = zeros(Float64, maxvals)
    n = @qx L.HBM_XDAQ_GetAllMeasVals(uuid(dev), UInt32(enabled_only), vals)
    out = vals[1:min(Int(n), maxvals)]
    return invalid_nan ? _nan_invalid!(out) : out
end

# ------------------------------------------------------------------ xpaths (XUTIL)

"""
    signal_path(connector, channel = 1, signal = 1; conntype = 1) -> String

Xpath / signal id of a signal (`HBM_XUTIL_ComposeSignalPath`), e.g. for `subscribe`.
"""
signal_path(connector::Integer, channel::Integer = 1, signal::Integer = 1; conntype::Integer = 1) =
    String(L.HBM_XUTIL_ComposeSignalPath(UInt32(connector), UInt32(channel), UInt32(signal), UInt32(conntype), UInt32(PATH_MAXLEN)))
channel_path(connector::Integer, channel::Integer = 1; conntype::Integer = 1) =
    String(L.HBM_XUTIL_ComposeChannelPath(UInt32(connector), UInt32(channel), UInt32(conntype), UInt32(PATH_MAXLEN)))
sensor_path(connector::Integer, channel::Integer = 1; conntype::Integer = 1) =
    String(L.HBM_XUTIL_ComposeSensorPath(UInt32(connector), UInt32(channel), UInt32(conntype), UInt32(PATH_MAXLEN)))
amplifier_path(connector::Integer) = String(L.HBM_XUTIL_ComposeAmplifierPath(UInt32(connector), UInt32(PATH_MAXLEN)))
alarm_path() = String(L.HBM_XUTIL_ComposeAlarmPath(UInt32(PATH_MAXLEN)))
peak_path() = String(L.HBM_XUTIL_ComposePeakPath(UInt32(PATH_MAXLEN)))
gate_path() = String(L.HBM_XUTIL_ComposeGatePath(UInt32(PATH_MAXLEN)))

"""
    parse_signal_path(xpath) -> (connector, channel, signal, conntype)
"""
function parse_signal_path(xpath::AbstractString)
    c, ch, s, t = @qx L.HBM_XUTIL_ParseSignalPath(String(xpath), UInt32(sizeof(xpath)))
    return (connector = Int(c), channel = Int(ch), signal = Int(s), conntype = Int(t))
end

# ------------------------------------------------------------------ XML composing / parsing

"""
    compose_xml(params; index = nothing, maxlen = 64k) -> String

Create the XML telegram for a parameter struct (`HBM_XUTIL_Compose*`):
`stSensor`, `stCanSigDesc`, `stCanSignalParams`, `stSignalParams`, `stAlarmGlobalParams`,
and (with `index`) `stAlarmIndexParams`, `stGateIndexParams`, `stPeakIndexParams`.
"""
compose_xml(s::stSensor; maxlen = SMALL_MAXSIZE) = (_ensure_init(); @qx L.HBM_XUTIL_ComposeSensor(s, UInt32(maxlen)))
compose_xml(s::stCanSigDesc; maxlen = SMALL_MAXSIZE) = (_ensure_init(); @qx L.HBM_XUTIL_ComposeCanSensor(s, UInt32(maxlen)))
compose_xml(s::stCanSignalParams; maxlen = SMALL_MAXSIZE) = (_ensure_init(); @qx L.HBM_XUTIL_ComposeCanSignal(s, UInt32(maxlen)))
compose_xml(s::stSignalParams; maxlen = SMALL_MAXSIZE) = (_ensure_init(); @qx L.HBM_XUTIL_ComposeSignal(s, UInt32(maxlen)))
compose_xml(s::stAlarmGlobalParams; maxlen = SMALL_MAXSIZE) = (_ensure_init(); @qx L.HBM_XUTIL_ComposeAlarmGlobal(s, UInt32(maxlen)))
compose_xml(s::stAlarmIndexParams; index::Integer, maxlen = SMALL_MAXSIZE) = (_ensure_init(); @qx L.HBM_XUTIL_ComposeAlarmIndex(UInt32(index), s, UInt32(maxlen)))
compose_xml(s::stGateIndexParams; index::Integer, maxlen = SMALL_MAXSIZE) = (_ensure_init(); @qx L.HBM_XUTIL_ComposeGateIndex(UInt32(index), s, UInt32(maxlen)))
compose_xml(s::stPeakIndexParams; index::Integer, maxlen = SMALL_MAXSIZE) = (_ensure_init(); @qx L.HBM_XUTIL_ComposePeakIndex(UInt32(index), s, UInt32(maxlen)))

"""
    parse_xml(T, xml; index = nothing) -> T

Parse an XML telegram into a parameter struct (`HBM_XUTIL_Parse*`). The inverse of
`compose_xml`.
"""
parse_xml(::Type{stSensor}, xml::AbstractString) = (_ensure_init(); @qx L.HBM_XUTIL_ParseSensor(String(xml), UInt32(sizeof(xml))))
parse_xml(::Type{stCanSigDesc}, xml::AbstractString) = (_ensure_init(); @qx L.HBM_XUTIL_ParseCanSensor(String(xml), UInt32(sizeof(xml))))
parse_xml(::Type{stCanSignalParams}, xml::AbstractString) = (_ensure_init(); @qx L.HBM_XUTIL_ParseCanSignal(String(xml), UInt32(sizeof(xml))))
parse_xml(::Type{stSignalParams}, xml::AbstractString) = (_ensure_init(); @qx L.HBM_XUTIL_ParseSignal(String(xml), UInt32(sizeof(xml))))
parse_xml(::Type{stAlarmGlobalParams}, xml::AbstractString) = (_ensure_init(); @qx L.HBM_XUTIL_ParseAlarmGlobal(String(xml)))
parse_xml(::Type{stAlarmIndexParams}, xml::AbstractString; index::Integer) = (_ensure_init(); @qx L.HBM_XUTIL_ParseAlarmIndex(UInt32(index), String(xml)))
parse_xml(::Type{stGateIndexParams}, xml::AbstractString; index::Integer) = (_ensure_init(); @qx L.HBM_XUTIL_ParseGateIndex(UInt32(index), String(xml)))
parse_xml(::Type{stPeakIndexParams}, xml::AbstractString; index::Integer) = (_ensure_init(); @qx L.HBM_XUTIL_ParsePeakIndex(UInt32(index), String(xml)))

# ------------------------------------------------------------------ signal parameters, filters

"""
    signal_params(dev, connector, channel = 1, signal = 1) -> stSignalParams

Read the parameters of a signal from `PARVIEW_CONNECTORPARAM`: output rate, filter
(`FilterType`, `FiltCharact`, `FiltFreq`), decimal places and unit.
"""
signal_params(dev::DeviceLike, connector::Integer, channel::Integer = 1, signal::Integer = 1) =
    parse_xml(stSignalParams, read_xml_section(dev, PARVIEW_CONNECTORPARAM, signal_path(connector, channel, signal)))

"Filter types for [`set_filter`](@ref), by name."
const FILTER_TYPES = (off = FILTERTYPE_OFF, lowpass = FILTERTYPE_LOWPASS, highpass = FILTERTYPE_HIGHPASS)
"Filter characteristics for [`set_filter`](@ref), by name."
const FILTER_CHARACTS = (bessel = FILTERCHARACT_BESSEL, butterworth = FILTERCHARACT_BUTTERWORTH)

# option given by name (a key of the NamedTuple `names`) or directly as an enum value
_namedarg(names, x::Enum, what) = x in values(names) ? x :
    throw(ArgumentError("$what must be one of $(join(values(names), ", ")), got $x"))
_namedarg(names, x::Symbol, what) = haskey(names, x) ? names[x] :
    throw(ArgumentError("$what must be one of :$(join(keys(names), ", :")), got :$x"))

"""
    set_filter(dev, connector, channel = 1, signal = 1; type = :lowpass, characteristic = nothing,
               freq = nothing) -> stSignalParams

Set the filter of a signal and return the signal parameters read back from the module.

* `type` – `:lowpass`, `:highpass` or `:off` (or a `FilterType` value)
* `characteristic` – `:bessel` or `:butterworth` (or a `FilterCharact` value); `nothing` keeps
  the current one
* `freq` – cutoff frequency in Hz; `nothing` keeps the current one

The other signal parameters (output rate, decimal places) are kept: the current
`stSignalParams` are read, the filter fields changed and the whole telegram written back
(`compose_xml` → `write_xml_section`). A warning is printed if the module did not take the
filter as requested or changed the output rate.

The filter runs in the module, on the samples before they are reduced to the output rate;
the module does **not** add an anti-aliasing filter for the output rate (MX840, 2026-12-02:
a 30 Hz sine acquired at 25 Hz with a 2000 Hz Bessel filter appears as a 5 Hz sine at full
amplitude). For anti-aliasing, choose a lowpass cutoff well below half the output rate.
Conversely, a very low cutoff limits the output rate (0.5 Hz Bessel: at most 300 Hz).
Filters delay the signal (5 Hz Bessel: ≈ 39 ms) and the time stamps are not corrected, so
channels compared in time need the same filter. After changing the output rate, wait ~2 s
before starting an acquisition (see `subscribe`).

```julia
set_filter(dev, 3; characteristic = :butterworth, freq = 100)   # lowpass, 100 Hz
set_filter(dev, 3; type = :off)
```
"""
function set_filter(dev::DeviceLike, connector::Integer, channel::Integer = 1, signal::Integer = 1;
                    type::Union{Symbol,FilterType} = :lowpass,
                    characteristic::Union{Nothing,Symbol,FilterCharact} = nothing,
                    freq::Union{Nothing,Real} = nothing)
    ft = _namedarg(FILTER_TYPES, type, "filter type")
    fc = characteristic === nothing ? nothing : _namedarg(FILTER_CHARACTS, characteristic, "filter characteristic")
    freq === nothing || freq > 0 || throw(ArgumentError("freq must be positive, got $freq"))
    path = signal_path(connector, channel, signal)
    old = parse_xml(stSignalParams, read_xml_section(dev, PARVIEW_CONNECTORPARAM, path))
    new = setfields(old; FilterType = ft, FiltCharact = something(fc, old.FiltCharact),
                    FiltFreq = freq === nothing ? old.FiltFreq : Float64(freq))
    write_xml_section(dev, PARVIEW_CONNECTORPARAM, path, compose_xml(new))
    act = parse_xml(stSignalParams, read_xml_section(dev, PARVIEW_CONNECTORPARAM, path))
    if act.FilterType != new.FilterType ||
       (new.FilterType != FILTERTYPE_OFF && (act.FiltCharact != new.FiltCharact || act.FiltFreq != new.FiltFreq))
        @warn "the module did not take the filter as requested" connector requested =
            (new.FilterType, new.FiltCharact, new.FiltFreq) actual = (act.FilterType, act.FiltCharact, act.FiltFreq)
    end
    act.OutputRate != old.OutputRate &&
        @warn "the output rate changed from $(old.OutputRate) Hz to $(act.OutputRate) Hz (a low cutoff limits the rate)" connector
    return act
end

# ------------------------------------------------------------------ sensors

"""
    sensor_params(dev, connector, channel = 1) -> stSensor

Read the sensor settings of a connector (type, range, bridge/thermocouple/Pt details,
scaling, unit). `HBM_XUTIL_ParseSensor` (DLL 1.4.0.1) reports `SCALING_UNKNOWN` for a Gain
scaling; the XML (`read_xml_section(dev, PARVIEW_CONNECTORPARAM, sensor_path(c))`) has it.
"""
sensor_params(dev::DeviceLike, connector::Integer, channel::Integer = 1) =
    parse_xml(stSensor, read_xml_section(dev, PARVIEW_CONNECTORPARAM, sensor_path(connector, channel)))

"Sensor types for [`set_sensor`](@ref), by name."
const SENSOR_TYPES = (voltage = VOLTAGESENSOR, current = CURRENTSENSOR, bridge = BRIDGESENSOR,
                      thermocouple = THERMOCOUPLE, pt = PTSENSOR, potentiometer = POTISENSOR)
"Bridge types for [`set_sensor`](@ref), by name."
const BRIDGE_TYPES = (full = BRIDGETYPE_FULL, half = BRIDGETYPE_HALF, quarter = BRIDGETYPE_QUARTER)
"Thermocouple types for [`set_sensor`](@ref), by name."
const TC_TYPES = (B = TCTYPE_B, E = TCTYPE_E, J = TCTYPE_J, K = TCTYPE_K, N = TCTYPE_N, R = TCTYPE_R,
                  S = TCTYPE_S, T = TCTYPE_T)
"Default unit of each sensor type, used when the type changes and no unit is given."
const DEFAULT_SENSOR_UNITS = Dict(VOLTAGESENSOR => "V", CURRENTSENSOR => "mA", BRIDGESENSOR => "mV/V",
                                  THERMOCOUPLE => "°C", PTSENSOR => "°C", POTISENSOR => "%")

_ptarg(x::PtType) = x
_ptarg(x::Integer) = x == 100 ? PTTYPE_100 : x == 1000 ? PTTYPE_1000 :
    throw(ArgumentError("pt must be 100 or 1000, got $x"))
_wiringarg(x::Wiring) = x
_wiringarg(x::Integer) = 2 <= x <= 6 ? Wiring(x) : throw(ArgumentError("wiring must be 2..6, got $x"))

"""
    _zerospan((e1 => p1, e2 => p2)) -> stScaling

Linear scaling through two points as a ZeroSpan scaling. The module's ZeroSpan has the
physical value 0 at `ElecZero` (phys = (elec - ElecZero) · PhysSpan / ElecSpan), and
`HBM_XUTIL_ComposeSensor` writes `ElecZero = ElectVal1`, `ElecSpan = ElectVal2 - ElectVal1`,
`PhysSpan = PhysVal2 - PhysVal1`, dropping `PhysVal1`; so the points are moved to where the
physical value is 0.
"""
function _zerospan(scale)
    length(scale) == 2 || throw(ArgumentError("scale must be two points (e1 => p1, e2 => p2)"))
    (e1, p1), (e2, p2) = Tuple(scale[1]), Tuple(scale[2])
    de, dp = Float64(e2 - e1), Float64(p2 - p1)
    de != 0 && dp != 0 ||
        throw(ArgumentError("scale points must differ in both the electrical and the physical value"))
    e0 = e1 - p1 * de / dp                     # electrical value where the physical value is 0
    return stScaling(SCALING_ZEROSPAN, stTwoPointScaling(e0, 0.0, e0 + de, dp))
end

"""
    sensor_xml(dev, connector, channel = 1; kw...) -> String

The sensor XML that [`set_sensor`](@ref) would write (same keywords), without writing it.
"""
function sensor_xml(dev::DeviceLike, connector::Integer, channel::Integer = 1;
                    type = nothing, range = nothing, excitation = nothing, bridge = nothing,
                    wiring = nothing, tc = nothing, pt = nothing, scale = nothing,
                    unit::Union{Nothing,AbstractString} = nothing)
    # check the arguments before contacting the module
    t = type === nothing ? nothing : _namedarg(SENSOR_TYPES, type, "sensor type")
    br = bridge === nothing ? nothing : _namedarg(BRIDGE_TYPES, bridge, "bridge type")
    tct = tc === nothing ? nothing : _namedarg(TC_TYPES, tc, "thermocouple type")
    ptt = pt === nothing ? nothing : _ptarg(pt)
    wi = wiring === nothing ? nothing : _wiringarg(wiring)
    sc = scale === nothing ? nothing : _zerospan(scale)
    range === nothing || range > 0 || throw(ArgumentError("range must be positive, got $range"))
    excitation === nothing || excitation > 0 || throw(ArgumentError("excitation must be positive, got $excitation"))
    ucode = nothing
    if unit !== nothing
        ucode = unit_code(unit)
        ucode >= 0 || throw(ArgumentError("unknown unit \"$unit\" (see `unit_code`)"))
    end

    oldxml = read_xml_section(dev, PARVIEW_CONNECTORPARAM, sensor_path(connector, channel))
    s = parse_xml(stSensor, oldxml)
    T = something(t, s.Type)
    T in values(SENSOR_TYPES) ||
        throw(ArgumentError("connector $connector has sensor type $T; supported: $(join(values(SENSOR_TYPES), ", "))"))
    changed = T != s.Type
    # The range number (MaxElecVal) is kept otherwise and means something else for the new
    # type: current 30 mA → voltage became a ±60 V range on an MX840.
    changed && range === nothing && T in (VOLTAGESENSOR, CURRENTSENSOR, BRIDGESENSOR) &&
        throw(ArgumentError("changing connector $connector from $(s.Type) to $T needs `range` " *
                            "(V, mA or mV/V); the old range $(s.MaxElecVal) would be reused"))
    misplaced(name, val, types) = val !== nothing && T ∉ types &&
        throw(ArgumentError("`$name` does not apply to sensor type $T"))
    misplaced(:excitation, excitation, (BRIDGESENSOR,)); misplaced(:bridge, bridge, (BRIDGESENSOR,))
    misplaced(:tc, tc, (THERMOCOUPLE,)); misplaced(:pt, pt, (PTSENSOR,))
    misplaced(:wiring, wiring, (BRIDGESENSOR, PTSENSOR, POTISENSOR))
    misplaced(:range, range, (VOLTAGESENSOR, CURRENTSENSOR, BRIDGESENSOR))

    kw = Dict{Symbol,Any}(:Type => T)
    range === nothing || (kw[:MaxElecVal] = Float64(range))
    if T == BRIDGESENSOR
        b = s.Bridge
        kw[:Bridge] = setfields(b; ExcitAmpl = something(excitation, b.ExcitAmpl),
                                   BridgeType = something(br, b.BridgeType), Wiring = something(wi, b.Wiring))
    elseif T == THERMOCOUPLE
        kw[:ThermoCouple] = setfields(s.ThermoCouple; Type = something(tct, s.ThermoCouple.Type))
    elseif T == PTSENSOR
        kw[:Pt] = setfields(s.Pt; Type = something(ptt, s.Pt.Type), Wiring = something(wi, s.Pt.Wiring))
    elseif T == POTISENSOR
        kw[:Poti] = setfields(s.Poti; Wiring = something(wi, s.Poti.Wiring))
    end
    if sc !== nothing
        kw[:Scaling] = sc
    elseif changed      # temperature sensors: the module's characteristic; others: identity
        kw[:Scaling] = T in (THERMOCOUPLE, PTSENSOR) ?
            stScaling(SCALING_INTERNAL, stTwoPointScaling(0, 0, 1, 1)) :
            stScaling(SCALING_ZEROSPAN, stTwoPointScaling(0, 0, 1, 1))
    end
    ucode === nothing && changed && (ucode = unit_code(DEFAULT_SENSOR_UNITS[T]))
    ucode === nothing || (kw[:PhysUnit] = UInt32(ucode))

    xml = compose_xml(setfields(s; kw...))
    # ComposeSensor (DLL 1.4.0.1) always writes <PhysUnitUsr>V</PhysUnitUsr>. A new unit is
    # given by its code (the module then reports an empty PhysUnitUsr); otherwise keep the
    # module's PhysUnitUsr.
    usr = ucode === nothing ? match(r"<PhysUnitUsr>[^<]*</PhysUnitUsr>", oldxml) : nothing
    xml = replace(xml, r"<PhysUnitUsr>[^<]*</PhysUnitUsr>" =>
                       usr === nothing ? "<PhysUnitUsr></PhysUnitUsr>" : usr.match)
    if sc === nothing && !changed
        # keep the module's scaling as it is (ParseSensor does not know e.g. Gain)
        old = match(r"<Scaling>.*?</Scaling>"s, oldxml)
        old === nothing || (xml = replace(xml, r"<Scaling>.*?</Scaling>"s => old.match))
    end
    return xml
end

"""
    set_sensor(dev, connector, channel = 1; type, range, excitation, bridge, wiring, tc, pt,
               scale, unit) -> stSensor

Change the sensor settings of an analog input connector; only the given keywords change,
everything else keeps its current value. Returns the settings read back.

* `type` – `:voltage`, `:current`, `:bridge`, `:thermocouple`, `:pt`, `:potentiometer`
  (or a `SensorType` value)
* `range` – measuring range ± (`MaxElecVal`): V (voltage), mA (current), mV/V (bridge)
* `excitation` – bridge excitation in V; `bridge` – `:full`, `:half`, `:quarter`
* `wiring` – number of wires (bridge 4/6, Pt 3/4, potentiometer 5)
* `tc` – thermocouple type `:B`, `:E`, `:J`, `:K`, `:N`, `:R`, `:S`, `:T`; `pt` – `100` or `1000`
* `scale` – linear scaling through two points `(e1 => p1, e2 => p2)` (electrical => physical),
  e.g. `(0 => 0, 10 => 250)` for 0–10 V ↦ 0–250 bar; written as a ZeroSpan scaling
* `unit` – physical unit name as known to `unit_code` (`"V"`, `"mV/V"`, `"°C"`, `"bar"`, `"N"`, …)

A change to `:voltage`, `:current` or `:bridge` needs `range`: the old range number would
otherwise be kept and mean something else (current 30 mA → voltage gave ±60 V).
When the type changes and `scale`/`unit` are not given, the scaling becomes the identity
(temperature sensors: the module's internal characteristic) and the unit the type's default
(`DEFAULT_SENSOR_UNITS`). Otherwise the module's scaling is kept exactly as it is, including
kinds `stSensor` cannot hold (Gain). The signal's output unit is set to the sensor unit.

The module rounds ranges up to the next one it has (MX840: current 20 → 30 mA, voltage
5 → 10.2 V) and replaces values it does not support (`WARN_PAR_PARSING`); the settings are
read back and every difference from the request is reported in a warning.

A zero offset (`set_zero`) is stored in physical units and subtracted after the scaling:
value = scaled − Offset. It is not changed here, so after a new type, scaling or unit it no
longer fits (a warning is printed if it is non-zero); zero the connector again.

Save the connector first if you want to go back: `xml = channel_xml(dev, c)`, later
`restore_channel(dev, c, xml)`. [`sensor_xml`](@ref) shows the XML without writing it.

```julia
set_sensor(dev, 2; type = :voltage, range = 10, scale = (0 => 0, 10 => 250), unit = "bar")
set_sensor(dev, 5; type = :thermocouple, tc = :K)
set_sensor(dev, 3; type = :bridge, bridge = :full, excitation = 2.5, wiring = 6, range = 5)
```
"""
function set_sensor(dev::DeviceLike, connector::Integer, channel::Integer = 1; kw...)
    view = PARVIEW_CONNECTORPARAM
    xml = sensor_xml(dev, connector, channel; kw...)
    rate0 = signal_params(dev, connector, channel).OutputRate
    if any(k -> haskey(kw, k), (:type, :scale, :unit))
        m = match(r"<ZeroOffset>.*?<Offset>([^<]*)</Offset>"s, channel_xml(dev, connector, channel))
        off = m === nothing ? 0.0 : something(tryparse(Float64, m[1]), 0.0)
        off != 0 && @warn "connector $connector has a zero offset of $off (old physical units, from " *
                          "`set_zero`); it is subtracted after the new scaling too — zero the connector again" connector
    end
    write_xml_section(dev, view, sensor_path(connector, channel), xml)
    s = sensor_params(dev, connector, channel)
    _check_sensor(s, connector; kw...)
    # the signal's output unit follows the sensor unit
    sp = signal_params(dev, connector, channel)
    if sp.OutputUnit != s.PhysUnit
        sp = setfields(sp; OutputUnit = s.PhysUnit, OutputUnitUsr = "")
        write_xml_section(dev, view, signal_path(connector, channel), compose_xml(sp))
        sp = signal_params(dev, connector, channel)
    end
    sp.OutputRate != rate0 &&
        @warn "the output rate changed from $rate0 Hz to $(sp.OutputRate) Hz" connector
    return s
end

# Compare the requested sensor settings with those read back; the module rounds ranges up
# (current 20 → 30 mA) and replaces values it does not support (WARN_PAR_PARSING).
function _check_sensor(s::stSensor, connector; type = nothing, range = nothing, excitation = nothing,
                       bridge = nothing, wiring = nothing, tc = nothing, pt = nothing, scale = nothing,
                       unit = nothing)
    d = Pair{Symbol,Any}[]
    chk(name, req, act) = req == act || push!(d, name => "requested $req, module has $act")
    type === nothing || chk(:type, _namedarg(SENSOR_TYPES, type, ""), s.Type)
    range === nothing || chk(:range, Float64(range), s.MaxElecVal)
    excitation === nothing || chk(:excitation, Float64(excitation), s.Bridge.ExcitAmpl)
    bridge === nothing || chk(:bridge, _namedarg(BRIDGE_TYPES, bridge, ""), s.Bridge.BridgeType)
    wiring === nothing || chk(:wiring, _wiringarg(wiring), s.Type == BRIDGESENSOR ? s.Bridge.Wiring :
                                                         s.Type == PTSENSOR ? s.Pt.Wiring : s.Poti.Wiring)
    tc === nothing || chk(:tc, _namedarg(TC_TYPES, tc, ""), s.ThermoCouple.Type)
    pt === nothing || chk(:pt, _ptarg(pt), s.Pt.Type)
    unit === nothing || unit_code(unit) == s.PhysUnit ||
        push!(d, :unit => "requested $unit, module has $(unit_name(s.PhysUnit))")
    if scale !== nothing
        r, a = _zerospan(scale).TwoPoint, s.Scaling.TwoPoint
        ok = s.Scaling.Type == SCALING_ZEROSPAN &&
             all(isapprox(getfield(r, f), getfield(a, f); rtol = 1e-5, atol = 1e-9) for f in fieldnames(stTwoPointScaling))
        ok || push!(d, :scale => "requested $r, module has $(s.Scaling)")
    end
    isempty(d) || @warn "the module did not take all sensor settings as requested" connector changes = d
    return isempty(d)
end

"""
    channel_xml(dev, connector, channel = 1) -> String

The complete settings of a connector's channel (sensor, signal, zero offset, name) as XML,
to restore them later with [`restore_channel`](@ref) (or keep them in a file).
"""
channel_xml(dev::DeviceLike, connector::Integer, channel::Integer = 1) =
    read_xml_section(dev, PARVIEW_CONNECTORPARAM, channel_path(connector, channel))

"""
    restore_channel(dev, connector, xml, channel = 1)

Write channel settings saved with [`channel_xml`](@ref) back (restores the connector exactly).
"""
restore_channel(dev::DeviceLike, connector::Integer, xml::AbstractString, channel::Integer = 1) =
    write_xml_section(dev, PARVIEW_CONNECTORPARAM, channel_path(connector, channel), xml)

"Description of the last XML parsing error (`HBM_XUTIL_GetLastXmlError`)."
last_xml_error() = _jl(L.HBM_XUTIL_GetLastXmlError())

# ------------------------------------------------------------------ units, time

"Name of a physical unit code (`HBM_XUTIL_GetUnitNameFromCode`)."
unit_name(code::Integer) = _jl(L.HBM_XUTIL_GetUnitNameFromCode(UInt32(code)))

"Physical unit code of a unit name (`HBM_XUTIL_GetUnitCodeFromName`); negative if unknown."
unit_code(name::AbstractString) = Int(L.HBM_XUTIL_GetUnitCodeFromName(String(name)))

const NTP_EPOCH = DateTime(1900, 1, 1)

"""
    ntp2datetime(ts::UInt64) -> DateTime

Convert an NTP time stamp (upper 32 bit: seconds since 1900-01-01 UTC, lower 32 bit:
fraction) to a `DateTime` (UTC, millisecond resolution).
"""
function ntp2datetime(ts::Integer)
    ts = UInt64(ts)
    secs = ts >> 32
    frac = ts & 0xffffffff
    ms = round(Int64, frac * 1000 / 2.0^32)
    return NTP_EPOCH + Second(secs) + Millisecond(ms)
end

"Convert a UTC `DateTime` to an NTP time stamp."
function datetime2ntp(t::DateTime)
    ms = Dates.value(t - NTP_EPOCH)
    secs, rem = fldmod(ms, 1000)
    return (UInt64(secs) << 32) | UInt64(round(Int64, rem * 2.0^32 / 1000))
end

"Seconds represented by an NTP time stamp (Float64)."
ntp_seconds(ts::Integer) = Float64(UInt64(ts) >> 32) + Float64(UInt64(ts) & 0xffffffff) / 2.0^32

# ------------------------------------------------------------------ logging

"""
    configure_log(type, filename; format = LOGDATAFORMAT_ASCII, wrap = LOGWRAPMODE_APPEND,
                  size = 5_000_000, source = 0xffff)

Configure framework logging on the PC (`HBM_XUTIL_ParamLogfile`). `type` is
`LOGID_COMMUNICATION`, `LOGID_ERROR` or `LOGID_DEBUG`; `source` is a mask of
`COMSRC_*`, `ERRLVL_*` or `DBGSRC_*` values.
"""
configure_log(type::Integer, filename::AbstractString; format::LogDataFormat = LOGDATAFORMAT_ASCII,
              wrap::LogWrapMode = LOGWRAPMODE_APPEND, size::Integer = 5_000_000, source::Integer = 0xffff) =
    @qx L.HBM_XUTIL_ParamLogfile(UInt32(type), String(filename), format, wrap, UInt32(size), UInt32(source))

"Add a line to a framework log file (`HBM_XUTIL_LogAdd`)."
log_add(type::Integer, text::AbstractString) = @qx L.HBM_XUTIL_LogAdd(UInt32(type), String(text))
