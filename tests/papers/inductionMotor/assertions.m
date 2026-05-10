function results = assertions(spec, mdl)
%ASSERTIONS Post-build assertions for the Leedy 2013 induction motor test.
%   results = assertions(spec, mdl)
%
%   Runs after the full xToSimV2 pipeline completes. Checks that the LLM
%   made the correct decisions (equation form, subsystem structure, etc.)
%
%   Inputs:
%     spec — final spec struct (after all phases)
%     mdl  — model name (string)
%
%   Outputs:
%     results — struct array with .name, .pass, .message

results = struct('name', {}, 'pass', {}, 'message', {});

%% 1. validateExtraction must pass clean (no circular deps)
[isClean, flags] = validateExtraction(spec);
r.name = 'validateExtraction_clean';
r.pass = isClean;
if isClean
    r.message = 'PASS: No circular dependencies detected';
else
    r.message = sprintf('FAIL: %d circular dep flags — should have used Eq 28-31 expanded form', numel(flags));
end
results(end+1) = r;

%% 2. FluxLinkages must NOT take current inputs (ids, iqs, idr, iqr)
forbidden_inputs = {'ids', 'iqs', 'idr', 'iqr'};
r.name = 'fluxlinkages_no_current_inputs';

flIdx = find(strcmp({spec.physical_subsystems.name}, 'FluxLinkages'));
if isempty(flIdx)
    r.pass = false;
    r.message = 'FAIL: No FluxLinkages subsystem found in spec';
else
    fl = spec.physical_subsystems(flIdx);
    found = intersect(fl.inports, forbidden_inputs);
    r.pass = isempty(found);
    if r.pass
        r.message = sprintf('PASS: FluxLinkages inports = {%s} (no currents)', strjoin(fl.inports, ', '));
    else
        r.message = sprintf('FAIL: FluxLinkages has current inputs {%s} — used compact form instead of Eq 28-31', strjoin(found, ', '));
    end
end
results(end+1) = r;

%% 3. Correct subsystem set
expected_subs = {'FluxLinkages', 'CurrentAlgebra', 'ElectromagneticTorque', 'MechanicalDynamics'};
r.name = 'subsystem_set';
if isfield(spec, 'physical_subsystems') && ~isempty(spec.physical_subsystems)
    actual_subs = {spec.physical_subsystems.name};
    missing = setdiff(expected_subs, actual_subs);
    extra = setdiff(actual_subs, expected_subs);
    r.pass = isempty(missing) && isempty(extra);
    if r.pass
        r.message = 'PASS: Correct 4 subsystems';
    else
        r.message = sprintf('FAIL: missing={%s}, extra={%s}', strjoin(missing,', '), strjoin(extra,', '));
    end
else
    r.pass = false;
    r.message = 'FAIL: No physical_subsystems in spec';
end
results(end+1) = r;

%% 4. Correct state count and names
expected_states = sort({'lamds', 'lamqs', 'lamdr', 'lamqr', 'wr'});
r.name = 'state_variables';
if isfield(spec, 'states') && ~isempty(spec.states)
    actual_states = sort({spec.states.name});
    r.pass = isequal(actual_states, expected_states);
    if r.pass
        r.message = 'PASS: 5 correct state variables';
    else
        r.message = sprintf('FAIL: expected {%s}, got {%s}', strjoin(expected_states,', '), strjoin(actual_states,', '));
    end
else
    r.pass = false;
    r.message = 'FAIL: No states in spec';
end
results(end+1) = r;

%% 5. Equation form check — ODEs should NOT contain bare 'ids', 'iqs' etc.
%    If expanded form (Eq 28-31) is used, the ODE strings reference lamds/lamdr/sigma directly
r.name = 'equation_form_expanded';
if isfield(spec, 'equations_builder') && ~isempty(spec.equations_builder)
    eqStr = spec.equations_builder;
    % Extract ODE substrings (after \dot{...} = )
    odeRHS = regexp(eqStr, '\\dot\{[^}]+\}\s*=\s*([^"]+)"', 'tokens');
    hasCurrentInODE = false;
    for i = 1:numel(odeRHS)
        rhs = odeRHS{i}{1};
        % Check for bare 'ids', 'iqs', 'idr', 'iqr' as whole words in ODE RHS
        if ~isempty(regexp(rhs, '\bids\b|\biqs\b|\bidr\b|\biqr\b', 'once'))
            % Exception: the wr ODE contains Te which contains ids/iqs — check if it's the flux ODEs
            if ~contains(rhs, 'Te')
                hasCurrentInODE = true;
                break;
            end
        end
    end
    r.pass = ~hasCurrentInODE;
    if r.pass
        r.message = 'PASS: Flux ODEs use expanded form (no current variables in RHS)';
    else
        r.message = 'FAIL: Flux ODEs contain ids/iqs/idr/iqr — used compact Eq 1-4 instead of expanded Eq 28-31';
    end
else
    r.pass = false;
    r.message = 'FAIL: No equations_builder in spec';
end
results(end+1) = r;

%% 6. Model simulates without error
r.name = 'model_simulates';
try
    set_param(mdl, 'StopTime', '5');
    simOut = sim(mdl);
    r.pass = true;
    r.message = 'PASS: Model simulates without error';
catch ME
    r.pass = false;
    r.message = sprintf('FAIL: Simulation error: %s', ME.message);
end
results(end+1) = r;

%% 7. Validation: no-load speed reaches synchronous
r.name = 'validation_noload_speed';
if exist('simOut', 'var')
    try
        wr_sig = simOut.logsout.get('wr');
        if isa(wr_sig, 'Simulink.SimulationData.Dataset')
            wr_sig = wr_sig.get(wr_sig.numElements);
        end
        wr_final = wr_sig.Values.Data(end);
        err_pct = abs(wr_final - 377) / 377 * 100;
        r.pass = err_pct < 5;
        r.message = sprintf('%s: wr=%.1f rad/s (expected 377, error=%.1f%%)', ...
            ternary(r.pass, 'PASS', 'FAIL'), wr_final, err_pct);
    catch ME
        r.pass = false;
        r.message = sprintf('FAIL: Could not extract wr: %s', ME.message);
    end
else
    r.pass = false;
    r.message = 'FAIL: No simulation output available';
end
results(end+1) = r;

%% Print summary
fprintf('\n=== ASSERTION RESULTS: Induction Motor Test ===\n');
nPass = sum([results.pass]);
nTotal = numel(results);
for i = 1:nTotal
    fprintf('  [%s] %s: %s\n', ternary(results(i).pass, 'OK', 'XX'), results(i).name, results(i).message);
end
fprintf('Summary: %d/%d passed\n', nPass, nTotal);
fprintf('================================================\n');

end

function s = ternary(cond, a, b)
    if cond, s = a; else, s = b; end
end
