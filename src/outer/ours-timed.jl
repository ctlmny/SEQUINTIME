# ours-timed.jl - SEQUIN-T with variable timing

""" Run SEQUIN-T algorithm with variable timing """
function run_approach_timed(cliargs::Dict, mp_file::String)::PermutationResults
    data, ref = init_models_data_ref(
        mp_file; 
        do_perturb_loads=cliargs["do_perturb_loads"])
    return solve_approach_timed(cliargs, data, ref)
end

""" Solve SEQUIN-T with lazy constraint callback and timing optimization """
function solve_approach_timed(cliargs::Dict, data::Dict, ref::Dict)
    # Cache the generator setpoints and loads at equilibrium
    setpoints = Dict(i => gen["pg"] for (i, gen) in ref[:gen])
    loads = Dict(i => load["pd"] for (i, load) in ref[:load])
    pf = Dict(i => br["pf"] for (i,br) in ref[:branch])

    # Parse ramp rates based on CLI args
    R_up, R_down = parse_ramp_rates(data, 
                                     cliargs["ramp_rate_source"], 
                                     cliargs["ramp_rate_default"])

                                     
    init_it_data = IterDataTimed(loads, setpoints, pf)


    # Get initial high power flow lines
    pfs = get_top_pfs_timed(data, ref, init_it_data, R_up, R_down, cliargs;
            init=true,
            n=10)

    solutions = Dict()
    
    for p0 in pfs
        # Reset state for this starting line
        setpoints = Dict(i => gen["pg"] for (i, gen) in ref[:gen])
        loads = Dict(i => load["pd"] for (i, load) in ref[:load])
        pf = Dict(i => br["pf"] for (i,br) in ref[:branch])

        permutation = []  # Will store tuples of (line, Δt)
        it_data = IterDataTimed(loads, setpoints, pf)
        branches = nothing

        println("\n=== Starting attack sequence with initial line $p0 ===")

        for attack_round in 1:cliargs["line_budget"]
            # Select next (line, Δt) pair
            if attack_round == 1
                next_line = p0
                next_Δt = cliargs["dt_min"]  # Start with minimum time
            else
                if cliargs["attack_timing"] == "fixed"
                    # Fixed timing mode (backward compatible with original SEQUIN)
                    next_line = get_top_impacts_timed(data, ref, it_data, R_up, R_down, cliargs; 
                                                     branches=branches, n=1)[1]
                    next_Δt = cliargs["dt_max"]
                elseif cliargs["attack_timing"] == "grid"
                    # Grid search over (line, Δt) space
                    next_line, next_Δt = select_line_and_timing_grid(
                        data, ref, it_data, R_up, R_down, cliargs; 
                        branches=branches)
                else  # "opt" mode
                    error("Full optimization mode not yet implemented - use 'grid' or 'fixed'")
                end
            end
            
            # Add to attack sequence
            push!(permutation, (line=next_line, Δt=next_Δt))
            push!(it_data.timings, next_Δt)
            it_data.lines = [p.line for p in permutation]  # Extract just line IDs

            
            println("Round $attack_round: Attacking line $next_line after Δt=$(Base.round(next_Δt, digits=2)) min")
            
            # Solve defender with timed ramp constraints
            result = solve_defender_timed(data, ref, it_data, next_Δt, R_up, R_down, cliargs)
            
            println("  → Load shed: $(Base.round(result.load_shed, digits=3)) MW")
            
            # Update state for next round
            it_data.prev_gen_setpoints = it_data.next_gen_setpoints
            it_data.next_gen_setpoints = result.pg
            it_data.prev_pg = result.pg  # This becomes prev_pg for next round
            it_data.prev_br_pf = it_data.next_br_pf
            it_data.next_br_pf = result.p
            it_data.solution = Solution(
                it_data.lines,
                [],
                it_data.timings,
                result.load_shed,
                0.0,  # time_integrated_shed (can compute if needed)
                Dict()
            )
            
            # Get branches with high power flow for next iteration
            branches = get_top_pfs_timed(data, ref, it_data, R_up, R_down, cliargs; 
                    init=false, n=10)
        end

        # Save final solution
        solutions[[(p.line, p.Δt) for p in permutation]] = it_data.solution
        
        println("=== Completed attack sequence ===")
        println("Total load shed: $(Base.round(it_data.solution.load_shed, digits=3)) MW")
        println("Attack sequence: $([(p.line, Base.round(p.Δt, digits=2)) for p in permutation])")
    end

    return pack_permutation_solution(solutions)
end

""" Get lines with top power flows """
function get_top_pfs_timed(data, ref, it_data, R_up, R_down, cliargs; 
                          init=false, n=1)
    if init
        # Use initial power flows
        pf = Dict(i => abs(br["pf"]) for (i, br) in ref[:branch])
    else
        # Use current power flows from it_data
        pf = it_data.next_br_pf
    end
    pfs = sort(collect(pf), by=x -> (-x[2], x[1]))
    return map(first, pfs[1:min(n, length(pfs))])
end

""" Get lines with highest cut impact (greedy selection) """
function get_top_impacts_timed(data, ref, it_data, R_up, R_down, cliargs; 
                              branches=nothing, n=1)
    impacts = Dict()
    
    (branches == nothing) && (branches = keys(ref[:branch]))
    
    for line in branches
        in(line, it_data.lines) && continue  # Skip already interdicted
        
        # Compute impact of cutting this line with current timing
        Δt = cliargs["dt_max"]  # Use max time for fixed-timing impact
        ci = compute_cut_impact_timed(data, ref, it_data, line, Δt, 
                                     R_up, R_down, cliargs)
        impacts[line] = ci
    end
    
    if isempty(impacts)
        return []
    end
    
    sorted_impacts = sort(collect(impacts), by=x -> -x[2])
    return map(first, sorted_impacts[1:min(n, length(sorted_impacts))])
end

""" Grid search to select best (line, Δt) combination """
function select_line_and_timing_grid(data, ref, it_data, R_up, R_down, cliargs; 
                                    branches=nothing, 
                                    weight_ci=0.6, weight_tc=0.4)
    (branches == nothing) && (branches = keys(ref[:branch]))
    
    best = (line=nothing, Δt=cliargs["dt_min"], score=-Inf)
    
    for line in branches
        in(line, it_data.lines) && continue  # Skip interdicted lines
        
        # Grid search over Δt
        Δt = cliargs["dt_min"]
        while Δt <= cliargs["dt_max"] + 1e-9
            # Compute cut impact with this timing
            ci = compute_cut_impact_timed(data, ref, it_data, line, Δt, 
                                         R_up, R_down, cliargs)
            
            # Simple temporal criticality: prefer times that maximize damage
            # More sophisticated version could compute actual criticality change
            tc = ci / (Δt + 1e-6)  # Damage per unit time
            
            score = weight_ci * ci + weight_tc * tc
            
            if score > best.score
                best = (line=line, Δt=Δt, score=score)
            end
            
            Δt += cliargs["dt_step"]
        end
    end
    
    if best.line === nothing
        # Fallback if no valid line found
        println("Warning: No valid line found in grid search")
        return first(setdiff(keys(ref[:branch]), it_data.lines)), cliargs["dt_min"]
    end
    
    return best.line, best.Δt
end

""" Compute cut impact if we fail a line after waiting Δt """
function compute_cut_impact_timed(data, ref, it_data, line, Δt, R_up, R_down, cliargs)
    # Create test case with this additional line failure
    case_test = deepcopy(data)
    for i in it_data.lines
        case_test["branch"][string(i)]["br_status"] = 0
    end
    case_test["branch"][string(line)]["br_status"] = 0
    PowerModels.propagate_topology_status!(case_test)
    
    # Get previous generator setpoints
    prev_pg = it_data.prev_pg
    
    # Solve defender with timed constraints
    ref_test = PowerModels.build_ref(case_test)[:it][:pm][:nw][0]
    
    try
        result = run_dc_ls_timed(case_test, ref_test, prev_pg, Δt, R_up, R_down)
        return result.load_shed
    catch e
        println("Warning: Failed to compute cut impact for line $line, Δt=$Δt: $e")
        return 0.0
    end
end

""" Solve defender problem with timed ramp constraints """
function solve_defender_timed(data, ref, it_data, Δt, R_up, R_down, cliargs)
    # Create case with current interdictions
    case = deepcopy(data)
    for i in it_data.lines
        case["branch"][string(i)]["br_status"] = 0
    end
    PowerModels.propagate_topology_status!(case)
    
    # Get previous generator outputs
    prev_pg = it_data.prev_pg
    
    # Build updated reference
    ref_updated = PowerModels.build_ref(case)[:it][:pm][:nw][0]
    
    # Solve with timed defender
    return run_dc_ls_timed(case, ref_updated, prev_pg, Δt, R_up, R_down)
end

""" Extended IterData with timing information """
mutable struct IterDataTimed
    lines::Vector{Int}
    prev_loads::Dict
    next_loads::Dict
    prev_gen_setpoints::Dict
    next_gen_setpoints::Dict
    prev_pg::Dict{Int,Float64}
    timings::Vector{Float64}
    prev_br_pf::Dict
    next_br_pf::Dict
    solution::Solution
end

function IterDataTimed(loads, setpoints, pf)
    return IterDataTimed(
        Int[],           # lines
        loads,           # prev_loads
        Dict(),          # next_loads
        setpoints,       # prev_gen_setpoints
        Dict(),          # next_gen_setpoints
        setpoints,       # prev_pg (initialized same as setpoints)
        Float64[],       # timings
        pf,              # prev_br_pf
        Dict(),          # next_br_pf
        Solution()       # solution
    )
end