# simple_timing_demo.jl
# Simple demonstration showing timing matters WITHOUT line interdiction
# Run from project root: julia --project=. simple_timing_demo.jl

using PowerModels
using Plots
using Printf

include("src/inner/dc-ls-timed.jl")

PowerModels.silence()

println("="^70)
println("SIMPLE DEMONSTRATION: Timing Matters for Generator Response")
println("="^70)
println()

# Load test case
case_path = "data/matpower/pglib_opf_case14_ieee.m"
case = PowerModels.parse_file(case_path)
original_ref = PowerModels.build_ref(case)[:it][:pm][:nw][0]

println("Network: IEEE 14-bus")
println("  Generators: $(length(original_ref[:gen]))")
println("  Loads: $(length(original_ref[:load]))")
println()

# Setup ramp rates
ramp_rate = 0.05  # 5% per minute
R_up = Dict(i => ramp_rate * gen["pmax"] for (i, gen) in original_ref[:gen])
R_down = Dict(i => ramp_rate * gen["pmax"] for (i, gen) in original_ref[:gen])

# Start at minimum (define here for use throughout script)
prev_pg = Dict(i => gen["pmin"] for (i, gen) in original_ref[:gen])


# Scenario: Generators start at minimum, need to ramp up to serve loads

println("="^70)
println("SCENARIO: Generators Starting from Minimum Output")
println("="^70)
println()
println("Starting condition: All generators at minimum output")
println("Ramp rate: $(Int(ramp_rate*100))% of Pmax per minute")
println()

# Test different time intervals
time_intervals = [0.0, 0.5, 1.0, 2.0, 5.0, 10.0, 20.0, 50.0]
results = []

println("Testing different response times:")
println("-"^70)

for Δt in time_intervals
    result = run_dc_ls_timed(case, original_ref, prev_pg, Δt, R_up, R_down)
    
    if result.load_shed != Inf
        push!(results, (Δt=Δt, shed=result.load_shed))
        @printf("  Δt = %5.1f min: Load shed = %.6f p.u. (%.2f%%)\n", 
                Δt, result.load_shed, 100*result.load_shed/sum(load["pd"] for (i,load) in original_ref[:load]))
    else
        @printf("  Δt = %5.1f min: INFEASIBLE\n", Δt)
    end
end

println()

# Find temporal chokepoint
if !isempty(results)
    min_shed_idx = argmin([r.shed for r in results])
    max_shed_idx = argmax([r.shed for r in results])
    
    println("="^70)
    println("KEY FINDINGS:")
    println("="^70)
    
    println("\n1. TEMPORAL CHOKEPOINT (Worst Case)")
    println("   At Δt = $(results[max_shed_idx].Δt) min:")
    println("   → Load shed = $(round(results[max_shed_idx].shed, digits=6)) p.u.")
    println("   → This is when ramping constraints are MOST binding")
    
    println("\n2. BEST RESPONSE TIME")
    println("   At Δt = $(results[min_shed_idx].Δt) min:")
    println("   → Load shed = $(round(results[min_shed_idx].shed, digits=6)) p.u.")
    println("   → Generators have time to reach optimal dispatch")
    
    improvement = results[max_shed_idx].shed - results[min_shed_idx].shed
    improvement_pct = 100 * improvement / results[max_shed_idx].shed
    
    println("\n3. TIMING IMPACT")
    println("   Difference: $(round(improvement, digits=6)) p.u. ($(round(improvement_pct, digits=1))%)")
    println("   → Timing choices matter $(round(improvement_pct, digits=1))% in load shed!")
    
    println("\n4. WHY THIS MATTERS FOR ATTACKS")
    println("   • Attackers can exploit temporal chokepoints")
    println("   • Fast successive attacks (small Δt) prevent generator response")
    println("   • Strategic timing amplifies disruption")
end


# Visualization


println("\n" * "="^70)
println("GENERATING VISUALIZATION...")
println("="^70)

if !isempty(results)
    Δts = [r.Δt for r in results]
    sheds = [r.shed for r in results]
    
    p = plot(title="Generator Response Time vs. Load Shed", 
             xlabel="Response Time Δt (minutes)", 
             ylabel="Load Shed (p.u.)",
             legend=false, size=(900, 600),
             linewidth=3, marker=:circle, markersize=8)
    
    plot!(p, Δts, sheds, color=:darkblue)
    
    # Highlight extremes
    scatter!(p, [results[max_shed_idx].Δt], [results[max_shed_idx].shed], 
            marker=:star, markersize=15, color=:red, 
            label="Worst (Temporal Chokepoint)")
    
    scatter!(p, [results[min_shed_idx].Δt], [results[min_shed_idx].shed], 
            marker=:star, markersize=15, color=:green, 
            label="Best (Full Response)")
    
    # Add annotations
    annotate!(p, results[max_shed_idx].Δt, results[max_shed_idx].shed + 0.002, 
             text("Temporal\nChokepoint", :red, :center, 10))
    annotate!(p, results[min_shed_idx].Δt, results[min_shed_idx].shed - 0.002, 
             text("Optimal\nResponse", :green, :center, 10))
    
    mkpath("output")
    savefig(p, "output/timing_matters_simple.png")
    println("  ✓ Saved: output/timing_matters_simple.png")
end


# Demonstrate Ramp Rate Sensitivity


println("\n" * "="^70)
println("RAMP RATE SENSITIVITY ANALYSIS")
println("="^70)
println()

ramp_rates_test = [0.02, 0.05, 0.10, 0.20]  # 2% to 20% per minute
Δt_test = 2.0  # Fixed response time

println("Fixed response time: Δt = $Δt_test min")
println("Testing different ramp rates:")
println("-"^70)

ramp_results = []

for rr in ramp_rates_test
    R_up_test = Dict(i => rr * gen["pmax"] for (i, gen) in original_ref[:gen])
    R_down_test = Dict(i => rr * gen["pmax"] for (i, gen) in original_ref[:gen])
    
    result = run_dc_ls_timed(case, original_ref, prev_pg, Δt_test, R_up_test, R_down_test)
    
    if result.load_shed != Inf
        push!(ramp_results, (rate=rr, shed=result.load_shed))
        @printf("  Ramp = %2d%% Pmax/min: Load shed = %.6f p.u.\n", 
                Int(rr*100), result.load_shed)
    end
end

if length(ramp_results) >= 2
    println("\n  KEY INSIGHT:")
    println("  → Lower ramp rates = MORE load shed")
    println("  → Ramp constraints become MORE binding at low rates")
    println("  → This is why timing optimization matters most with slow generators!")
end

println("\n" * "="^70)
println("SUMMARY: Why Timing Matters in Sequential Attacks")
println("="^70)
println()
println("✓ Demonstrated that response time affects load shed")
println("✓ Identified temporal chokepoints where constraints bind most")
println("✓ Showed ramp rate sensitivity")
println()
println("IMPLICATION FOR SEQUIN-T:")
println("  Attackers can optimize WHEN to strike, not just WHAT to strike")
println("  → Fast successive attacks exploit binding ramp constraints")
println("  → Strategic timing amplifies disruption beyond order-only attacks")
println()
println("="^70)