# plot_results.jl
# Generate publication-quality plots from experiment results

using JSON
using Plots
using Statistics

# Set plot defaults
default(fontfamily="Computer Modern", 
        linewidth=2, 
        framestyle=:box, 
        label=nothing, 
        grid=true)

println("Loading experimental results...")

# Load H1 results
h1_results = JSON.parsefile("output/experiment_h1_results.json")

# Plot 1: Critical Time Threshold (like your test results)
println("\nGenerating Plot 1: Critical Time Threshold...")

case = "pglib_opf_case14_ieee"
k = 2
ramp_pct = "0.05"

if haskey(h1_results, case) && haskey(h1_results[case], string(k))
    timing_data = h1_results[case][string(k)][ramp_pct]
    times = sort([parse(Float64, t) for t in keys(timing_data)])
    sheds = [timing_data[string(t)] for t in times]
    
    # Separate feasible and infeasible
    feasible_times = [t for (t, s) in zip(times, sheds) if !isinf(s)]
    feasible_sheds = [s for s in sheds if !isinf(s)]
    infeas_times = [t for (t, s) in zip(times, sheds) if isinf(s)]
    
    p1 = plot(
        title="Critical Time Threshold (IEEE 14-bus, k=$k)",
        xlabel="Inter-failure Time Δt (minutes)",
        ylabel="Load Shed (MW)",
        size=(800, 500),
        legend=:topright
    )
    
    # Plot feasible region
    if !isempty(feasible_times)
        plot!(p1, feasible_times, feasible_sheds,
              label="Feasible",
              marker=:circle,
              markersize=8,
              color=:blue,
              linewidth=3)
    end
    
    # Mark infeasible region
    if !isempty(infeas_times)
        scatter!(p1, infeas_times, fill(maximum(feasible_sheds) * 1.2, length(infeas_times)),
                label="Infeasible",
                marker=:x,
                markersize=10,
                color=:red)
    end
    
    # Add critical threshold line
    if !isempty(feasible_times) && !isempty(infeas_times)
        critical_time = minimum(feasible_times)
        vline!(p1, [critical_time],
              label="Critical Threshold",
              linestyle=:dash,
              color=:green,
              linewidth=2)
        
        annotate!(p1, critical_time, maximum(feasible_sheds) * 0.9,
                 text("Δt = $(critical_time) min", 10, :green, :left))
    end
    
    savefig(p1, "output/figures/critical_threshold.png")
    println("  ✓ Saved: output/figures/critical_threshold.png")
end

# Plot 2: Ramp Rate Sensitivity
println("\nGenerating Plot 2: Ramp Rate Sensitivity...")

if haskey(h1_results, case) && haskey(h1_results[case], string(k))
    p2 = plot(
        title="Impact of Generator Ramp Rates (IEEE 14-bus, k=$k)",
        xlabel="Inter-failure Time Δt (minutes)",
        ylabel="Load Shed (MW)",
        size=(800, 500),
        legend=:bottomright
    )
    
    ramp_rates = sort([parse(Float64, r) for r in keys(h1_results[case][string(k)])])
    
    for ramp in ramp_rates
        timing_data = h1_results[case][string(k)][string(ramp)]
        times = sort([parse(Float64, t) for t in keys(timing_data)])
        sheds = [timing_data[string(t)] for t in times]
        
        # Only plot feasible points
        feasible_times = [t for (t, s) in zip(times, sheds) if !isinf(s)]
        feasible_sheds = [s for s in sheds if !isinf(s)]
        
        if !isempty(feasible_times)
            plot!(p2, feasible_times, feasible_sheds,
                  label="$(ramp*100)% Pmax/min",
                  marker=:circle,
                  linewidth=2)
        end
    end
    
    savefig(p2, "output/figures/ramp_rate_sensitivity.png")
    println("  ✓ Saved: output/figures/ramp_rate_sensitivity.png")
end

# Plot 3: Case Comparison
println("\nGenerating Plot 3: Case Size Comparison...")

p3 = plot(
    title="Timing Impact Across Different Cases",
    xlabel="Inter-failure Time Δt (minutes)",
    ylabel="Load Shed (MW)",
    size=(800, 500),
    legend=:topright
)

for case_name in keys(h1_results)
    if haskey(h1_results[case_name], string(2))
        timing_data = h1_results[case_name][string(2)]["0.05"]
        times = sort([parse(Float64, t) for t in keys(timing_data)])
        sheds = [timing_data[string(t)] for t in times]
        
        feasible_times = [t for (t, s) in zip(times, sheds) if !isinf(s)]
        feasible_sheds = [s for s in sheds if !isinf(s)]
        
        if !isempty(feasible_times)
            # Extract case number
            case_num = match(r"case(\d+)", case_name)
            label = case_num !== nothing ? "Case $(case_num[1])" : case_name
            
            plot!(p3, feasible_times, feasible_sheds,
                  label=label,
                  marker=:circle,
                  linewidth=2)
        end
    end
end

savefig(p3, "output/figures/case_comparison.png")
println("  ✓ Saved: output/figures/case_comparison.png")

# Load and plot H2 results if available
if isfile("output/experiment_h2_results.json")
    println("\nGenerating Plot 4: Temporal Chokepoints...")
    
    h2_results = JSON.parsefile("output/experiment_h2_results.json")
    
    if haskey(h2_results, "all_results")
        results = h2_results["all_results"]
        feasible = filter(r -> !isinf(r["total_shed"]), results)
        
        if !isempty(feasible)
            # Extract timing patterns
            round1_times = [r["timing"][1] for r in feasible]
            round2_times = [r["timing"][2] for r in feasible]
            total_sheds = [r["total_shed"] for r in feasible]
            
            p4 = scatter(
                round1_times,
                round2_times,
                marker_z=total_sheds,
                title="Timing Strategy Impact (k=3, first 2 rounds)",
                xlabel="Round 1 Δt (minutes)",
                ylabel="Round 2 Δt (minutes)",
                marker=:circle,
                markersize=10,
                colorbar_title="Load Shed (MW)",
                size=(800, 600),
                color=:viridis
            )
            
            # Mark best strategy
            best = h2_results["best"]
            scatter!(p4, [best["timing"][1]], [best["timing"][2]],
                    marker=:star,
                    markersize=15,
                    color=:red,
                    label="Best Strategy")
            
            savefig(p4, "output/figures/temporal_chokepoints.png")
            println("  ✓ Saved: output/figures/temporal_chokepoints.png")
        end
    end
end

# Generate summary statistics
println("\n" * "="^70)
println("SUMMARY STATISTICS")
println("="^70)

for case_name in keys(h1_results)
    println("\n$case_name:")
    for k_str in keys(h1_results[case_name])
        k = parse(Int, k_str)
        println("  k = $k:")
        
        for ramp_str in keys(h1_results[case_name][k_str])
            ramp = parse(Float64, ramp_str)
            timing_data = h1_results[case_name][k_str][ramp_str]
            
            times = [parse(Float64, t) for t in keys(timing_data)]
            sheds = collect(values(timing_data))
            
            feasible_sheds = filter(!isinf, sheds)
            infeasible_count = count(isinf, sheds)
            
            if !isempty(feasible_sheds)
                avg_shed = mean(feasible_sheds)
                max_shed = maximum(feasible_sheds)
                min_shed = minimum(feasible_sheds)
                
                println("    Ramp=$(ramp*100)%: Avg=$(round(avg_shed, digits=2)) MW, " *
                       "Range=[$(round(min_shed, digits=2)), $(round(max_shed, digits=2))] MW, " *
                       "Infeasible=$infeasible_count/$(length(sheds))")
            end
        end
    end
end

println("\n✓ All plots generated successfully!")
println("\nPlots saved in output/figures/:")
println("  1. critical_threshold.png - Shows feasibility transition")
println("  2. ramp_rate_sensitivity.png - Impact of different ramp rates")
println("  3. case_comparison.png - Different system sizes")
println("  4. temporal_chokepoints.png - Optimal timing varies by round (if H2 ran)")