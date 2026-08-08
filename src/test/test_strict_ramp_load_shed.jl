function test_strict_ramp_load_shed()
    # Load case data and reference
    data, ref = init_models_data_ref("pglib_opf_case14_ieee.m"; do_perturb_loads=false)
    
    # Set all generator outputs to low initial power (near zero)
    prev_pg = Dict(i => 0.01 for i in keys(ref[:gen]))
    
    # Use strict ramp rates: 1% of Pmax per minute
    R_up, R_down = parse_ramp_rates(data, "default", 0.01)
    
    # Fail lines with the highest power flows one by one
    pf = Dict(i => abs(br["pf"]) for (i, br) in ref[:branch])
    lines_to_fail = sort(collect(pf), by=x -> -x[2])[1:2] |> x -> map(first, x)
    
    # Simulate failures with short Δt = 0.1 minutes between attacks
    Δt = 0.1
    
    # Initialize case copy
    case_test = deepcopy(data)
    
    total_shed = 0.0
    
    # Loop over lines to fail sequentially
    for (round, line) in enumerate(lines_to_fail)
        # Fail the line
        case_test["branch"][string(line)]["br_status"] = 0
        PowerModels.propagate_topology_status!(case_test)
        
        # Build updated reference
        ref_test = PowerModels.build_ref(case_test)[:it][:pm][:nw][0]
        
        # Solve defender with ramp constraints and previous generator output state
        result = run_dc_ls_timed(data, ref, prev_pg, Δt, R_up, R_down)
        
        println("Round $round: Fail line $line, Load shed = $(round(result.load_shed, digits=3)) MW")
        total_shed += result.load_shed
        
        # Update prev_pg for next round
        prev_pg = result.pg
    end
    
    println("Total Load Shed after failures: ", round(total_shed, digits=3), " MW")
end
