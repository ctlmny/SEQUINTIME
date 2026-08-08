# experiment_h1_deterministic.jl
# Hypothesis H1: Timing increases worst-case disruption when ramps are binding
# DETERMINISTIC VERSION: Uses worst-case line selection

using PowerModels
using JuMP
using Gurobi
using JSON
using Plots
using Statistics

include("src/inner/dc-ls-timed.jl")
include("src/utils/optimizationutils.jl")

# Suppress PowerModels info messages
PowerModels.silence()

println("="^60)
println("EXPERIMENT H1: Impact of Variable Timing (DETERMINISTIC)")
println("="^60)

# Test parameters
cases = ["pglib_opf_case14_ieee__api.m"]
k_values = [2, 3, 4]
ramp_rates = [0.03, 0.05, 0.10]  # 3%, 5%, 10% of Pmax per minute

results = Dict()

"""
Compute line criticality based on thermal rating and connectivity.
Higher rating + lower redundancy = more critical
"""
function compute_line_criticality(ref)
    criticality = Dict{Int, Float64}()
    
    for (line_id, branch) in ref[:branch]
        # Use thermal rating as base criticality
        rating = branch["rate_a"]
        
        # Bonus for connecting to high-load buses
        f_bus = branch["f_bus"]
        t_bus = branch["t_bus"]
        
        load_f = sum(ref[:load][l]["pd"] for l in ref[:bus_loads][f_bus]; init=0.0)
        load_t = sum(ref[:load][l]["pd"] for l in ref[:bus_loads][t_bus]; init=0.0)
        
        # Criticality = rating × (1 + load factor)
        criticality[line_id] = rating * (1.0 + 0.1 * (load_f + load_t))
    end
    
    return criticality
end

for case in cases
    case_name = split(case, ".")[1]
    println("\n>>> Testing case: $case_name")
    
    # Load data
    data_file = "data/matpower/$case"
    data = PowerModels.parse_file(data_file)
    ref = PowerModels.build_ref(data)[:it][:pm][:nw][0]
    
    # Compute line criticality ONCE for this case
    criticality = compute_line_criticality(ref)
    
    # Sort lines by criticality (highest first)
    sorted_lines = sort(collect(criticality), by=x -> -x[2])
    
    results[case_name] = Dict()
    
    for k in k_values
        println("  k = $k failures")
        
        # Select k most critical lines
        attack_sequence = [line_id for (line_id, crit) in sorted_lines[1:k]]
        println("    Attack sequence: $attack_sequence")
        
        results[case_name][k] = Dict()
        
        for ramp_pct in ramp_rates
            println("    Ramp rate = $(ramp_pct*100)% Pmax/min")
            
            # Setup ramp rates
            R_up = Dict(i => gen["pmax"] * ramp_pct for (i, gen) in ref[:gen])
            R_down = Dict(i => gen["pmax"] * ramp_pct for (i, gen) in ref[:gen])
            
            # Test different timing strategies with SAME attack sequence
            timing_results = Dict{Float64, Float64}()
            
            for Δt in [0.0, 1.0, 5.0, 10.0, 15.0, 20.0, 30.0, 50.0]
                # Initialize: Start at equilibrium (50% of capacity)
                initial_pg = Dict(i => gen["pmax"] * 0.5 for (i, gen) in ref[:gen])
                
                # Simulate k sequential failures with state tracking
                case_test = deepcopy(data)
                current_pg = copy(initial_pg)
                total_shed = 0.0
                
                for (round, line) in enumerate(attack_sequence)
                    # Fail this line
                    case_test["branch"][string(line)]["br_status"] = 0
                    PowerModels.propagate_topology_status!(case_test)
                    ref_test = PowerModels.build_ref(case_test)[:it][:pm][:nw][0]
                    
                    # Solve defender with Δt time, starting from PREVIOUS round's dispatch
                    try
                        result = run_dc_ls_timed(case_test, ref_test, current_pg, Δt, R_up, R_down)
                        total_shed = result.load_shed  # Final shed after this round
                        current_pg = result.pg  # Update state for next round!
                    catch e
                        total_shed = Inf
                        break
                    end
                end
                
                timing_results[Δt] = total_shed
            end
            
            results[case_name][k][ramp_pct] = timing_results
            
            # Print summary
            println("      Results:")
            for (Δt, shed) in sort(collect(timing_results))
                status = isinf(shed) ? "INFEAS" : "$(round(shed, digits=2)) p.u."
                println("        Δt=$(lpad(Δt, 5))min → $status")
            end
        end
    end
end

# Save results
open("output/experiment_h1_deterministic.json", "w") do f
    JSON.print(f, results, 4)
end

println("\n" * "="^60)
println("Results saved to output/experiment_h1_deterministic.json")
println("="^60)

# Generate plots
println("\nGenerating plots...")

for case_name in keys(results)
    for k in keys(results[case_name])
        p = plot(
            title="$case_name: Impact of Timing (k=$k, worst-case lines)",
            xlabel="Inter-failure Time Δt (minutes)",
            ylabel="Load Shed (p.u.)",
            legend=:topright,
            size=(800, 600),
            grid=true,
            gridstyle=:dot,
            gridalpha=0.3
        )
        
        for ramp_pct in sort(collect(keys(results[case_name][k])))
            timing_data = results[case_name][k][ramp_pct]
            times = sort(collect(keys(timing_data)))
            sheds = [timing_data[t] for t in times]
            
            # Replace Inf with NaN for plotting
            sheds = [isinf(s) ? NaN : s for s in sheds]
            
            plot!(p, times, sheds, 
                  label="Ramp=$(ramp_pct*100)%",
                  marker=:circle,
                  linewidth=2,
                  markersize=6)
        end
        
        savefig(p, "output/figures/h1_$(case_name)_k$(k)_deterministic.png")
        println("  Saved: output/figures/h1_$(case_name)_k$(k)_deterministic.png")
    end
end

# Generate comparison table
println("\n" * "="^60)
println("SUMMARY TABLE")
println("="^60)

for case_name in sort(collect(keys(results)))
    println("\n$case_name:")
    for k in sort(collect(keys(results[case_name])))
        println("  k=$k:")
        for ramp_pct in sort(collect(keys(results[case_name][k])))
            timing_data = results[case_name][k][ramp_pct]
            
            # Get min/max shed (excluding Inf)
            feasible_sheds = filter(!isinf, collect(values(timing_data)))
            if !isempty(feasible_sheds)
                worst = maximum(feasible_sheds)
                best = minimum(feasible_sheds)
                impact = ((worst - best) / best) * 100
                
                println("    Ramp=$(ramp_pct*100)%: " *
                       "Worst=$(round(worst, digits=2)) p.u., " *
                       "Best=$(round(best, digits=2)) p.u., " *
                       "Impact=$(round(impact, digits=1))%")
            else
                println("    Ramp=$(ramp_pct*100)%: All infeasible")
            end
        end
    end
end

println("\n✓ Experiment H1 (Deterministic) complete!")