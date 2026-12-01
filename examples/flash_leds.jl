# Make LEDs of a module blink, e.g. to find a module in a rack or a connector on it.
#
#   julia +release~x86 --project=. examples/flash_leds.jl <ip> [led ...] [options]
#
#   led ...            LEDs that blink together: 0 = module LED, 1..n = connector LEDs
#                      (default 0)
#   --color green      green | orange | red
#   --time 5           blink time in seconds
#   --walk             blink the module LED and then each connector LED in turn
#                      (`--time` per LED), to check which connector is which
#
# Examples:
#   flash_leds.jl 192.168.169.10                     module LED, green, 5 s
#   flash_leds.jl 192.168.169.10 3 4 --color red     connectors 3 and 4, red
#   flash_leds.jl 192.168.169.10 --walk --time 2
#
# The LEDs are set back to normal (status display) at the end, also after Ctrl-C.

using QuantumX

function parse_args(args)
    isempty(args) && error("usage: flash_leds.jl <ip> [led ...] [--color green|orange|red] [--time s] [--walk]")
    ip, leds, color, time, walk = args[1], Int[], :green, 5.0, false
    i = 2
    while i <= length(args)
        a = args[i]
        if a == "--walk"
            walk = true
        elseif a in ("--color", "--time")
            i < length(args) || error("$a needs a value")
            i += 1
            a == "--color" ? (color = Symbol(args[i])) : (time = parse(Float64, args[i]))
        else
            led = tryparse(Int, a)
            led === nothing && error("unknown argument $a")
            push!(leds, led)
        end
        i += 1
    end
    color in (:green, :orange, :red) || error("--color must be green, orange or red")
    return ip, isempty(leds) ? [0] : leds, color, time, walk
end

# connector numbers of the module, from the parameter XML (<Connector1>, <Connector2>, ...)
connectors(dev) = sort!(unique!([parse(Int, m[1]) for m in
                                 eachmatch(r"<Connector(\d+)>", read_xml(dev, PARVIEW_CONNECTORPARAM))]))

function main(ip, leds, color, time, walk)
    dev = connect(ip)
    try
        if walk
            for led in [0; connectors(dev)]
                println(led == 0 ? "module LED" : "connector $led")
                flash_led(dev, led; color, duration = time)
            end
        else
            println("LED ", join(leds, ", "), ": blinking $color for $time s")
            flash_led(dev, leds; color, duration = time)
        end
    finally
        disconnect(dev)
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    Base.exit_on_sigint(false)      # Ctrl-C throws InterruptException, so the LEDs are reset
    main(parse_args(ARGS)...)
end
