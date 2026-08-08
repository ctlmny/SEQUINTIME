# experiment_h1_timing_matters.jl
# Hypothesis H1: Timing increases worst-case disruption when ramps are binding

using PowerModels
using JuMP
using Gurobi
using JSON
using Plots
using Statistics
using Random

include("src/inner/dc-ls-timed.jl")
include("src/utils/optimizationutils.jl")

# Suppress PowerModels info messages
PowerModels.silence()

# Set random seed for reproducibility
Random.seed!(42)

println("="^60)
println("EXPERIMENT H1: Impact of Variable Timing")
println("="^60)

# Test parameters
cases = ["pglib_opf_case240_pserc.m"]
k_values = [2, 3, 4]
ramp_rates = [0.03, 0.05, 0.10]  # 3%, 5%, 10% of Pmax per minute

results = Dict()

for case in cases
    case_name = split(case, ".")[1]
    println("\n>>> Testing case: $case_name")
    
    # Load data
    data_file = "data/matpower/$case"
    data = PowerModels.parse_file(data_file)
    ref = PowerModels.build_ref(data)[:it][:pm][:nw][0]
    
    results[case_name] = Dict()
    
    for k in k_values
        println("  k = $k failures")
        results[case_name][k] = Dict()
        
        for ramp_pct in ramp_rates
            println("    Ramp rate = $(ramp_pct*100)% Pmax/min")
            
            # Setup ramp rates
            R_up = Dict(i => gen["pmax"] * ramp_pct for (i, gen) in ref[:gen])
            R_down = Dict(i => gen["pmax"] * ramp_pct for (i, gen) in ref[:gen])
            
            # Run multiple trials with random attack sequences
            n_trials = 5  # Average over 5 random attack sequences
            timing_results = Dict{Float64, Vector{Float64}}()
            
            for trial in 1:n_trials
                println("      Trial $trial/$n_trials...")
                
                # Randomly select k lines to attack
                available_lines = collect(keys(ref[:branch]))
                attack_sequence = shuffle(available_lines)[1:k]
                
                # Test different timing strategies
                for Δt in [0.0, 1.0, 5.0, 10.0, 15.0, 20.0, 30.0, 50.0]
                    # Initialize: Start at equilibrium (50% of capacity)
                    initial_pg = Dict(i => gen["pmax"] * 0.5 for (i, gen) in ref[:gen])
                    
                    # Simulate k sequential failures with state tracking
                    case_test = deepcopy(data)
                    current_pg = copy(initial_pg)  # Track generator state across rounds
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
                    
                    # Store result for this trial
                    if !haskey(timing_results, Δt)
                        timing_results[Δt] = Float64[]
                    end
                    push!(timing_results[Δt], total_shed)
                end
            end
            
            # Average results across trials
            avg_timing_results = Dict{Float64, Float64}()
            for (Δt, sheds) in timing_results
                # Filter out Inf values for averaging
                feasible_sheds = filter(!isinf, sheds)
                if !isempty(feasible_sheds)
                    avg_timing_results[Δt] = mean(feasible_sheds)
                else
                    avg_timing_results[Δt] = Inf
                end
            end
            
            results[case_name][k][ramp_pct] = avg_timing_results
            
            # Print summary
            println("      Average Results (over $n_trials trials):")
            for (Δt, shed) in sort(collect(avg_timing_results))
                status = isinf(shed) ? "INFEAS" : "$(round(shed, digits=2)) p.u."
                println("        Δt=$(lpad(Δt, 5))min → $status")
            end
        end
    end
end

# Save results
open("output/experiment_h1_results.json", "w") do f
    JSON.print(f, results, 4)
end

println("\n" * "="^60)
println("Results saved to output/experiment_h1_results.json")
println("="^60)

# Generate plots
println("\nGenerating plots...")

for case_name in keys(results)
    for k in keys(results[case_name])
        p = plot(
            title="$case_name: Impact of Timing (k=$k, averaged over 5 trials)",
            xlabel="Inter-failure Time Δt (minutes)",
            ylabel="Average Load Shed (p.u.)",
            legend=:topright,
            size=(800, 600)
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
        
        savefig(p, "output/figures/h1_$(case_name)_k$(k)_random.png")
        println("  Saved: output/figures/h1_$(case_name)_k$(k)_random.png")
    end
end

println("\n✓ Experiment H1 complete!")