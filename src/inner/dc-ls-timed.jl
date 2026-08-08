# src/inner/dc-ls-timed.jl
#
# Timed DC load-shedding defender for SEQUIN-T
#
# Exposes:
#   run_dc_ls_timed(case_or_data, ref, prev_pg, Δt_minutes, R_up, R_down;
#                    allow_load_shed=true, load_shed_cost=1e6, optimizer_constructor=Gurobi.Optimizer,
#                    verbose=false)
#
# Returns a NamedTuple:
#   (load_shed::Float64, pg::Dict{Int,Float64}, status::Symbol, model::Union{Model,Nothing})
#
# If infeasible -> load_shed = Inf, pg = Dict(), status = :Infeasible
#
# Notes:
# - `ref` is the PowerModels reference network object (e.g., PowerModels.build_ref(case)[:it][:pm][:nw][1] or [0] depending on version).
#   The function assumes `ref[:gen]`, `ref[:bus]`, `ref[:branch]`, `ref[:load]` exist and are dict-like keyed by Ints.
# - `prev_pg` should have generator outputs keyed by the same generator indices as ref[:gen].
# - R_up, R_down are ramp capabilities in same power units per minute (e.g., MW/min). Δt in minutes.
# - This is a DC linear model. If your `ref` contains PTDF/B-matrix or susceptances, prefer using them; the function will try to pick branch reactance
#   fields automatically. Adjust if your ref uses different key names.
#
# Example:
#   using Gurobi
#   case = PowerModels.parse_file("data/matpower/pglib_opf_case14_ieee__api.m")
#   ref = PowerModels.build_ref(case)[:it][:pm][:nw][1]
#   prev_pg = Dict(i => ref[:gen][i]["pmin"] + 0.3*(ref[:gen][i]["pmax"]-ref[:gen][i]["pmin"]) for i in keys(ref[:gen]))
#   R_up = Dict(i => 0.05 * ref[:gen][i]["pmax"] for i in keys(ref[:gen]))
#   R_down = deepcopy(R_up)
#   res = run_dc_ls_timed(case, ref, prev_pg, 5.0, R_up, R_down; optimizer_constructor=Gurobi.Optimizer)
#

module DC_LS_TIMED

using JuMP
const MOI = JuMP.MOI
using PowerModels
using Printf

export run_dc_ls_timed, build_ramp_rates_from_ref

# ---------------------------------------------------------------------
# Helper: try to extract branch susceptance (b) from ref branch fields
# ---------------------------------------------------------------------
function _branch_susceptance(brdata)
    # Common fields in different variants: "br_x", "x", "br_r", "r"
    # DC susceptance approximated as 1/x (if x ≠ 0), with sign convention positive
    x = get(brdata, "x", nothing)
    if x === nothing
        x = get(brdata, "br_x", nothing)
    end
    if x === nothing
        # Some refs store "r" and "x" as strings. try "br_r"
        x = get(brdata, "br_x", get(brdata, "br_r", nothing))
    end
    if x === nothing || x == 0.0
        # fallback
        return 1.0
    else
        return 1.0 / x
    end
end

# ---------------------------------------------------------------------
# Helper: Build R_up / R_down dictionaries from ref if ramp fields exist
# If ref[:gen][g] has fields like "ramp_agc", "ramp_10", "ramp_30" these are usually in MW
# We provide a simple helper that uses `ramp_agc` if present, else a fraction of pmax
# ---------------------------------------------------------------------
function build_ramp_rates_from_ref(ref; default_frac_per_min=0.05)
    R_up = Dict{Int,Float64}()
    R_down = Dict{Int,Float64}()
    for (g, gdata) in ref[:gen]
        pmax = get(gdata, "pmax", get(gdata, "Pmax", 1.0))
        # try typical MATPOWER fields
        rr = get(gdata, "ramp_agc", nothing)
        if rr === nothing
            # maybe ramp_rate specified as per-unit fraction (rare)
            rr = get(gdata, "ramp_rate", nothing)
        end
        if rr === nothing
            # fallback: fraction of pmax per minute
            rr_mw_per_min = default_frac_per_min * pmax
        else
            rr_mw_per_min = float(rr)
        end
        R_up[g] = rr_mw_per_min
        R_down[g] = rr_mw_per_min
    end
    return R_up, R_down
end

# ---------------------------------------------------------------------
# Main function: run_dc_ls_timed
# ---------------------------------------------------------------------
function run_dc_ls_timed(case_or_data, ref, prev_pg::Dict{Int,Float64}, Δt_minutes::Float64, 
                         R_up::Dict{Int,Float64}, R_down::Dict{Int,Float64};
                         allow_load_shed::Bool=true, load_shed_cost::Float64=1e6,
                         optimizer_constructor=Gurobi.Optimizer, optimizer_kwargs=Dict(), verbose::Bool=false)

    # Basic validation
    gens = sort(collect(keys(ref[:gen])))
    buses = sort(collect(keys(ref[:bus])))
    branches = sort(collect(keys(ref[:branch])))
    loads = sort(collect(keys(ref[:load])))

    # Check prev_pg completeness
    for g in gens
        if !haskey(prev_pg, g)
            error("prev_pg missing generator index $g")
        end
    end

    # Build JuMP model
    model = Model(() -> optimizer_constructor(; optimizer_kwargs...))
    try
        # suppress solver output unless verbose
        if !verbose
            try
                set_silent(model)
            catch
                # ignore if optimizer doesn't support
            end
        end
    catch
        # ignore
    end

    # Decision variables
    @variable(model, pg[g in gens] >= 0)
    @variable(model, theta[b in buses])   # unconstrained angle reference later
    @variable(model, f[br in branches])
    @variable(model, shed[l in loads] >= 0)

    # Generator min/max
    for g in gens
        gdata = ref[:gen][g]
        pmin = get(gdata, "pmin", get(gdata, "Pmin", 0.0))
        pmax = get(gdata, "pmax", get(gdata, "Pmax", Inf))
        @constraint(model, pg[g] <= pmax)
        @constraint(model, pg[g] >= pmin)
    end

    # Ramping constraints (scaled by Δt)
    for g in gens
        if !haskey(R_up, g) || !haskey(R_down, g)
            error("R_up / R_down missing for generator $g")
        end
        up = R_up[g] * Δt_minutes
        down = R_down[g] * Δt_minutes
        @constraint(model, pg[g] <= prev_pg[g] + up)
        @constraint(model, pg[g] >= prev_pg[g] - down)
    end

    # Power balance per bus:
    # sum(pg at bus) + sum(inflows) - sum(outflows) == demand - shed
    # Build convenient maps:
    gens_by_bus = Dict{Int, Vector{Int}}()
    for g in gens
        b = ref[:gen][g]["bus"]
        push!(get!(gens_by_bus, b, Int[]), g)
    end
    loads_by_bus = Dict{Int, Vector{Int}}()
    for l in loads
        b = ref[:load][l]["bus"]
        push!(get!(loads_by_bus, b, Int[]), l)
    end

    # For branch direction and susceptance:
    branch_from = Dict{Int,Int}()
    branch_to = Dict{Int,Int}()
    branch_b = Dict{Int,Float64}()
    branch_rate = Dict{Int,Float64}()

    for br in branches
        brd = ref[:branch][br]
        # typical field names:
        fr = get(brd, "from", get(brd, "fbus", nothing))
        to = get(brd, "to", get(brd, "tbus", nothing))
        # older refs may use "f_bus", "t_bus"; try multiple:
        if fr === nothing
            fr = get(brd, "f_bus", nothing)
        end
        if to === nothing
            to = get(brd, "t_bus", nothing)
        end
        if fr === nothing || to === nothing
            # try string keys
            fr = get(brd, "from_i", nothing)
            to = get(brd, "to_i", nothing)
        end
        branch_from[br] = fr
        branch_to[br] = to

        # susceptance approximation
        bval = try
            _branch_susceptance(brd)
        catch
            1.0
        end
        branch_b[br] = bval

        # thermal limit
        rlimit = get(brd, "rate_a", get(brd, "rateA", Inf))
        if rlimit === nothing
            rlimit = Inf
        end
        branch_rate[br] = float(rlimit)
    end

    # Add power balance constraints
    for bus in buses
        gensum = sum(pg[g] for g in get(gens_by_bus, bus, Int[]))
        loadsum = sum(get(ref[:load][l], "pd", 0.0) for l in get(loads_by_bus, bus, Int[]))
        shedsum = sum(shed[l] for l in get(loads_by_bus, bus, Int[]))
        # flows: incoming adds, outgoing subtracts
        inflow = sum( f[br] * (branch_to[br] == bus ? 1.0 : 0.0) for br in branches )
        outflow = sum( f[br] * (branch_from[br] == bus ? 1.0 : 0.0) for br in branches )
        @constraint(model, gensum + inflow - outflow == loadsum - shedsum)
    end

    # Branch flow physics and thermal limits
    # f_br = b * (theta[from] - theta[to])
    for br in branches
        fr = branch_from[br]; to = branch_to[br]
        bval = branch_b[br]
        @constraint(model, f[br] == bval * (theta[fr] - theta[to]))
        # thermal limits (if finite)
        rlimit = branch_rate[br]
        if isfinite(rlimit)
            @constraint(model, f[br] <= rlimit)
            @constraint(model, f[br] >= -rlimit)
        end
    end

    # Fix a reference angle to avoid singularity
    # pick the first bus as reference
    if !isempty(buses)
        @constraint(model, theta[buses[1]] == 0.0)
    end

    # Objective: minimize total load shed (with big penalty)
    if allow_load_shed
        @objective(model, Min, load_shed_cost * sum(shed[l] for l in loads))
    else
        # If not allowed, we attempt to minimize generator movement or keep trivial objective
        @objective(model, Min, 0.0)
    end

    # Solve
    try
        optimize!(model)
    catch ex
        if verbose
            @warn "Solver error: $ex"
        end
        return (load_shed=Inf, pg=Dict{Int,Float64}(), status=:SolverError, model=nothing)
    end

    st = JuMP.termination_status(model)
    prim = JuMP.primal_status(model)

    if st == MOI.INFEASIBLE || prim == MOI.NO_SOLUTION
        if verbose
            @warn "Defender problem infeasible for Δt=$Δt_minutes"
            # write debug model for inspection if solver supports write
            try
                write_to_file(model, "debug_dc_ls_timed.lp")
                @info "Wrote debug_dc_ls_timed.lp"
            catch
                # ignore
            end
        end
        return (load_shed=Inf, pg=Dict{Int,Float64}(), status=:Infeasible, model=nothing)
    end

    # Collect generator outputs and total shed
    solved_pg = Dict{Int,Float64}()
    for g in gens
        solved_pg[g] = value(pg[g])
    end
    total_shed = allow_load_shed ? sum(value(shed[l]) for l in loads) : 0.0

    return (load_shed=total_shed, pg=solved_pg, status=:Optimal, model=model)
end

end # module DC_LS_TIMED

# re-export names at top-level for convenience
using .DC_LS_TIMED: run_dc_ls_timed, build_ramp_rates_from_ref
