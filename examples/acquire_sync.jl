# Acquire data from several synchronized modules at the same time.
#
#   julia +release~x86 --project=. examples/acquire_sync.jl [options] <ip>:<connectors> ...
#
#   <ip>:<connectors>   a module and its connectors, e.g. 192.168.0.219:1,2 or 192.168.0.217:1-4
#   --rate 1200         output rate in Hz for all connectors (MX840: ... 50, 75, 100, 150, 200,
#                       300, 600, 1200, 2400); without --rate the current rates are used and
#                       must be equal. Changed rates are restored at the end.
#   --time 10           measuring time in s
#   --out data.csv      write the data as CSV (column t in s, then one column per connector)
#
# Example:
#   acquire_sync.jl --rate 600 --time 30 --out run1.csv 192.168.0.219:1-4 192.168.0.217:1,2 192.168.0.218:5
#
# How it works:
# * The modules must be synchronized with each other (FireWire/backplane: one module is
#   SyncStatus = SYNCMASTER, the others SLAVE). Their clocks then run locked to the master.
# * The current time of the sync master is read (immediate trigger, `module_time`) and every
#   module is subscribed with that same start time. A module delivers its data from the sample
#   at (or just before) the start time, so all modules start together.
# * Each module time-stamps its first sample in its own clock. The data are aligned by these
#   time stamps to the nearest sample and trimmed to the same length; the remaining offset
#   (below one sample period) is printed per module.
# * Blocks are requested from all modules in parallel (`request_block`/`wait_block`).
#
# * The start time must not lie in the future (ERR_DAQ_TRIGTIME, even +0.6 s); the master's
#   current time is slightly in the past by the time the slaves are subscribed, which is fine.
#
# Tested 2026-12-01 with three MX840 (192.168.0.219 master, .217/.218 slaves): at 600 Hz all
# first samples are time-stamped exactly at the start time. At 50 Hz the slaves' first samples
# were stamped a constant 9.789 ms / 7.290 ms before the master's (identical in every run).
# Whether such an offset is in the clock values or in the sampling instants can only be told
# with a common signal on the modules (see `--check` below).
#
#   --check             print the lag between the first connector of every module and the first
#                       connector of the first module (cross-correlation, in samples). Feed the
#                       same signal (e.g. a function generator) into those connectors.

using QuantumX
using Printf

const NTP = 2.0^32          # NTP time stamps: seconds × 2^32 (Float64: 2^32 overflows Int on 32 bit)

struct ModuleSpec
    ip::String
    connectors::Vector{Int}
end

function parse_connectors(s)
    cs = Int[]
    for part in split(s, ',')
        r = split(part, '-')
        length(r) == 1 ? push!(cs, parse(Int, r[1])) : append!(cs, parse(Int, r[1]):parse(Int, r[2]))
    end
    return unique(cs)
end

function parse_args(args)
    usage = "usage: acquire_sync.jl [--rate Hz] [--time s] [--out file.csv] [--check] <ip>:<connectors> ..."
    specs, rate, time, out, check = ModuleSpec[], nothing, 10.0, nothing, false
    i = 1
    while i <= length(args)
        a = args[i]
        if a in ("--rate", "--time", "--out")
            i < length(args) || error("$a needs a value\n$usage")
            i += 1
            a == "--rate" ? (rate = parse(Float64, args[i])) :
            a == "--time" ? (time = parse(Float64, args[i])) : (out = args[i])
        elseif a == "--check"
            check = true
        elseif occursin(':', a)
            ip, cs = split(a, ':'; limit = 2)
            push!(specs, ModuleSpec(ip, parse_connectors(cs)))
        else
            error("unknown argument $a\n$usage")
        end
        i += 1
    end
    isempty(specs) && error(usage)
    length(unique(s.ip for s in specs)) == length(specs) || error("each module may appear only once")
    return specs, rate, time, out, check
end

"`SyncStatus` of a module (SYNCMASTER, SLAVE, SINGLE, ...) from its system parameters."
function sync_status(dev)
    m = match(r"<SyncStatus>([^<]*)</SyncStatus>", read_xml(dev, PARVIEW_SYSPARAM))
    return m === nothing ? "unknown" : uppercase(m[1])
end

"Set the output rate of the connectors, read it back; returns the old rates for `restore_rates`."
function set_rates!(dev, connectors, rate)
    view = PARVIEW_CONNECTORPARAM
    old = Pair{Int,Float64}[]
    for c in sort(connectors)        # MX840: connector 1 is kept at a rate >= the others'
        push!(old, c => read_parameter(dev, view, signal_path(c), "OutputRate"))
        write_parameter(dev, view, signal_path(c), "OutputRate", rate)
    end
    return old
end

function restore_rates(dev, old)
    view = PARVIEW_CONNECTORPARAM
    for (c, r) in Iterators.reverse(old)    # reverse order, see set_rates!
        write_parameter(dev, view, signal_path(c), "OutputRate", r)
    end
end

current_rate(dev, c) = read_parameter(dev, PARVIEW_CONNECTORPARAM, signal_path(c), "OutputRate")

# lag (in samples) of y relative to x that maximizes the cross-correlation, |lag| <= maxlag
function xcorr_lag(x, y; maxlag = 50)
    x = x .- sum(x) / length(x)
    y = y .- sum(y) / length(y)
    n = length(x)
    best, bestlag = -Inf, 0
    for lag in -maxlag:maxlag
        s = 0.0
        for i in max(1, 1 - lag):min(n, n - lag)
            s += x[i] * y[i+lag]
        end
        s > best && ((best, bestlag) = (s, lag))
    end
    return bestlag
end

function main(specs, rate, duration, outfile, check)
    devs = QXDevice[]
    old_rates = Dict{Int,Vector{Pair{Int,Float64}}}()     # module index => saved rates
    subs = Subscription[]
    master_trigger = nothing
    local data, starts, fs, nsamples, t0
    try
        for s in specs
            push!(devs, connect(s.ip))
        end

        # --- synchronization: find the sync master
        status = [sync_status(d) for d in devs]
        for (d, st) in zip(devs, status)
            println(d.ip, ": ", st)
        end
        imaster = findfirst(==("SYNCMASTER"), status)
        if imaster === nothing || any(st -> st ∉ ("SYNCMASTER", "SLAVE"), status)
            @warn "the modules do not report a sync master with slaves; their clocks are " *
                  "independent and the data are only roughly aligned (start within ~0.1 s)"
            imaster = something(imaster, 1)
        end

        # --- output rates
        if rate !== nothing
            for (k, (d, s)) in enumerate(zip(devs, specs))
                old_rates[k] = set_rates!(d, s.connectors, rate)
            end
        end
        rates = [current_rate(d, c) for (d, s) in zip(devs, specs) for c in s.connectors]
        all(==(rates[1]), rates) ||
            error("the connectors run at different output rates $(unique(rates)) Hz" *
                  (rate === nothing ? "; set one with --rate" : " (requested $rate Hz; a lowpass filter may limit it)"))
        fs = rates[1]
        rate !== nothing && fs != rate && @warn "the modules use $fs Hz instead of $rate Hz"
        nsamples = round(Int, fs * duration)
        println("rate $fs Hz, $duration s = $nsamples samples per connector")

        # --- common start: current time of the sync master, the same start time for all modules
        t0, master_trigger = module_time(devs[imaster])
        for (d, s) in zip(devs, specs)
            # ~1 s of Float32 values per signal and block, at most ~1 MB per module: requests
            # near the 2 MB limit (e.g. 8 × 19200 Hz × 4 s) rebooted the modules
            n = length(s.connectors)
            blocksize = min(max(10000, ceil(Int, fs * 4)), fld(1_000_000, n) - QuantumX.DAQ_HEADER_SIZE)
            push!(subs, subscribe(d, [signal_path(c) for c in s.connectors]; starttime = t0, blocksize))
        end

        # --- acquisition: request blocks from all modules in parallel, then collect them.
        # Keep reading until every signal has nsamples plus 2 samples of margin for the alignment.
        data   = [[Float32[] for _ in s.connectors] for s in specs]
        starts = [fill(UInt64(0), length(s.connectors)) for s in specs]   # time stamp of first sample
        need   = nsamples + 2
        tprint = time()
        while any(length(v) < need for mod in data for v in mod)
            foreach(request_block, subs)
            for (k, sub) in enumerate(subs)
                for b in wait_block(sub)
                    isempty(b.values) && continue
                    i = b.usersigid
                    isempty(data[k][i]) && (starts[k][i] = b.header.TimeStamp)
                    append!(data[k][i], b.values)
                end
            end
            if time() - tprint > 2
                n = minimum(length(v) for mod in data for v in mod)
                @printf("%5.1f / %.1f s\n", n / fs, duration)
                tprint = time()
            end
        end
    finally
        for sub in subs
            try
                unsubscribe(sub)
            catch e
                @warn "unsubscribe failed ($(sub.dev.ip))" exception = e
            end
        end
        if master_trigger !== nothing
            try
                clear_trigger(master_trigger)
            catch e
                @warn "could not remove the start trigger" exception = e
            end
        end
        for (k, old) in old_rates
            try
                restore_rates(devs[k], old)
            catch e
                @warn "could not restore the output rates of $(devs[k].ip)" old exception = e
            end
        end
        for d in devs
            try
                disconnect(d)
            catch
            end
        end
    end

    # --- alignment: start at the latest first sample, drop earlier samples (nearest sample)
    tstart = maximum(maximum(st) for st in starts)
    println("\nfirst sample (module clocks) relative to the start time, and alignment:")
    columns, names = Vector{Vector{Float32}}(), String[]
    for (k, s) in enumerate(specs)
        for (i, c) in enumerate(s.connectors)
            dt   = (Int64(tstart) - Int64(starts[k][i])) / NTP     # s this signal started earlier
            skip = round(Int, dt * fs)
            push!(columns, data[k][i][skip+1:skip+nsamples])
            push!(names, "$(s.ip)/$c")
            @printf("  %-20s %+9.3f ms;  skip %d samples, remaining offset %+8.3f ms\n", names[end],
                    (Int64(starts[k][i]) - Int64(t0)) / NTP * 1000, skip, (skip / fs - dt) * 1000)
        end
    end

    t = (0:nsamples-1) ./ fs
    println()
    for (nm, v) in zip(names, columns)
        ok = filter(!isnan, v)
        isempty(ok) ? println("  $nm: no valid values (open input?)") :
            @printf("  %-20s mean %.6g  min %.6g  max %.6g\n", nm, sum(ok) / length(ok), minimum(ok), maximum(ok))
    end

    if check
        # first connector of every module vs. first connector of the first module
        println("\nlag (cross-correlation) relative to $(names[1]); needs a common signal on these connectors:")
        ref = Float64.(columns[1])
        j = 1
        for (k, s) in enumerate(specs)
            k == 1 || println("  ", names[j], ": ", xcorr_lag(ref, Float64.(columns[j])), " samples")
            j += length(s.connectors)
        end
    end

    if outfile !== nothing
        open(outfile, "w") do io
            println(io, join(["t"; names], ","))
            for i in 1:nsamples
                println(io, join([t[i]; [v[i] for v in columns]], ","))
            end
        end
        println("written: ", outfile)
    end
    return t, names, columns
end

if abspath(PROGRAM_FILE) == @__FILE__
    Base.exit_on_sigint(false)      # Ctrl-C throws InterruptException: subscriptions are closed, rates restored
    main(parse_args(ARGS)...)
end
