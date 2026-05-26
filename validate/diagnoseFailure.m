function diagnosis = diagnoseFailure(topMdl, extraction, simOut, tests) %#ok<INUSD>
%DIAGNOSEFAILURE Automated first-pass diagnosis of simulation test failures.
%
%   diagnosis = diagnoseFailure(topMdl, extraction, simOut, tests)
%
%   Takes a model that has been simulated and whose tests show CLOSE or FAIL,
%   and categorizes each failure into a structured diagnosis with:
%     - category (what kind of failure)
%     - likely_cause (physics explanation)
%     - fix_hint (what to change and WHERE — extraction vs plan)
%     - confidence ('high', 'medium', 'low')
%
%   Inputs:
%     topMdl     - char, name of the Simulink model (loaded)
%     extraction - struct, the extraction spec (what the system IS)
%     simOut     - Simulink.SimulationOutput from sim()
%     tests      - struct array from evaluateTests (with .status, .expected,
%                  .simulated, .error_pct, .name, .unit fields)
%
%   Output:
%     diagnosis - struct array (one per failed/close test) with fields:
%       .test_name      - which test failed
%       .category       - classification string (see below)
%       .subcategory    - finer classification
%       .likely_cause   - human-readable explanation
%       .fix_hint       - what to change
%       .fix_target     - 'extraction' | 'plan' | 'both' | 'simulation_setup'
%       .confidence     - 'high' | 'medium' | 'low'
%       .evidence       - struct with supporting data
%
%   Categories:
%     'numerical_blowup'    - simulation diverged (NaN/Inf/huge values)
%     'zero_output'         - signal stuck at zero (missing connection or IC)
%     'wrong_sign'          - correct magnitude, wrong polarity
%     'integer_multiple'    - off by factor of 2, 2*pi, etc.
%     'order_of_magnitude'  - off by ~10x, 100x (unit or scaling error)
%     'parameter_error'     - wrong parameter value (5-50% off)
%     'dynamics_shape'      - wrong transient shape (overdamped vs underdamped)
%     'steady_state_offset' - correct dynamics, DC offset
%     'timing_error'        - correct shape/magnitude, wrong time scale
%     'unclassified'        - doesn't fit known patterns
%
%   Example:
%     simOut = sim(mdl);
%     results = evaluateTests(tests);
%     failIdx = ~strcmp({results.status}, 'PASS');
%     if any(failIdx)
%         diagnosis = diagnoseFailure(mdl, extraction, simOut, results(failIdx));
%         for d = 1:numel(diagnosis)
%             fprintf('[%s] %s: %s\n  Fix: %s (target: %s)\n', ...
%                 diagnosis(d).category, diagnosis(d).test_name, ...
%                 diagnosis(d).likely_cause, diagnosis(d).fix_hint, ...
%                 diagnosis(d).fix_target);
%         end
%     end
%
%   See also: evaluateTests, validatePlan, executePlan

%% Handle empty input
if isempty(tests)
    diagnosis = struct('test_name',{}, 'category',{}, 'subcategory',{}, ...
        'likely_cause',{}, 'fix_hint',{}, 'fix_target',{}, ...
        'confidence',{}, 'evidence',{});
    return;
end

%% Filter to only CLOSE/FAIL tests
failMask = ~strcmp({tests.status}, 'PASS');
failedTests = tests(failMask);

if isempty(failedTests)
    diagnosis = struct('test_name',{}, 'category',{}, 'subcategory',{}, ...
        'likely_cause',{}, 'fix_hint',{}, 'fix_target',{}, ...
        'confidence',{}, 'evidence',{});
    return;
end

%% Gather simulation metadata
simMeta = gatherSimMeta(simOut);

%% Classify each failure
nFail = numel(failedTests);
diagnosis = struct('test_name',cell(1,nFail), 'category',cell(1,nFail), ...
    'subcategory',cell(1,nFail), 'likely_cause',cell(1,nFail), ...
    'fix_hint',cell(1,nFail), 'fix_target',cell(1,nFail), ...
    'confidence',cell(1,nFail), 'evidence',cell(1,nFail));

for i = 1:nFail
    t = failedTests(i);
    diagnosis(i).test_name = t.name;
    diagnosis(i).evidence = struct();

    % Run classifiers in priority order (first match wins)
    % Each classifier returns [matched, result_struct]
    [matched, res] = classifyNumericalBlowup(t, simMeta);
    if ~matched, [matched, res] = classifyZeroOutput(t, simMeta); end
    if ~matched, [matched, res] = classifyWrongSign(t); end
    if ~matched, [matched, res] = classifyIntegerMultiple(t); end
    if ~matched, [matched, res] = classifyOrderOfMagnitude(t); end
    if ~matched, [matched, res] = classifyTimingError(t); end
    if ~matched, [matched, res] = classifySteadyStateOffset(t); end
    if ~matched, [matched, res] = classifyParameterError(t); end

    if matched
        diagnosis(i).category = res.category;
        diagnosis(i).subcategory = res.subcategory;
        diagnosis(i).likely_cause = res.likely_cause;
        diagnosis(i).fix_hint = res.fix_hint;
        diagnosis(i).fix_target = res.fix_target;
        diagnosis(i).confidence = res.confidence;
        diagnosis(i).evidence = res.evidence;
    else
        % Unclassified
        diagnosis(i).category = 'unclassified';
        diagnosis(i).subcategory = '';
        diagnosis(i).likely_cause = sprintf('Test "%s" failed (%.1f%% error) but pattern not recognized.', ...
            t.name, t.error_pct);
        diagnosis(i).fix_hint = 'Manual investigation needed. Check equation derivation and parameter sources.';
        diagnosis(i).fix_target = 'both';
        diagnosis(i).confidence = 'low';
    end
end

%% Print summary
printDiagnosisSummary(diagnosis);

end

%% ========================================================================
function simMeta = gatherSimMeta(simOut)
%GATHERSIMMETA Extract metadata from simulation output for diagnosis.
    simMeta = struct();
    simMeta.completed = true;
    simMeta.hasLogsout = false;
    simMeta.signals = struct('name',{}, 'hasNaN',{}, 'hasInf',{}, ...
        'isZero',{}, 'finalValue',{}, 'maxAbs',{}, 'minVal',{});

    % Check if simulation completed
    if isprop(simOut, 'SimulationMetadata')
        md = simOut.SimulationMetadata;
        if isprop(md, 'ModelInfo') && isfield(md.ModelInfo, 'StopTime')
            simMeta.stopTime = str2double(md.ModelInfo.StopTime);
        end
    end

    % Extract signal info from logsout
    if isprop(simOut, 'logsout') && ~isempty(simOut.logsout)
        simMeta.hasLogsout = true;
        nSig = simOut.logsout.numElements;
        for si = 1:min(nSig, 50) % cap at 50 to avoid slowdown
            try
                sig = simOut.logsout.get(si);
                data = sig.Values.Data;
                simMeta.signals(si).name = sig.Name;
                simMeta.signals(si).hasNaN = any(isnan(data(:)));
                simMeta.signals(si).hasInf = any(isinf(data(:)));
                simMeta.signals(si).isZero = all(abs(data(:)) < 1e-15);
                simMeta.signals(si).finalValue = data(end);
                simMeta.signals(si).maxAbs = max(abs(data(:)));
                simMeta.signals(si).minVal = min(data(:));
            catch
                % skip unreadable signals
            end
        end
    end
end

%% ========================================================================
function [matched, res] = classifyNumericalBlowup(t, simMeta)
%CLASSIFYNUMERICALBLOWUP Detect NaN, Inf, or divergent simulation.
    matched = false;
    res = struct();

    if isnan(t.simulated) || isinf(t.simulated)
        matched = true;
        res.category = 'numerical_blowup';
        res.subcategory = 'nan_inf';
        res.likely_cause = 'Simulation produced NaN/Inf. Likely algebraic loop, division by zero, or unstable numerics.';
        res.fix_hint = 'Check for: (1) missing initial conditions causing 0/0, (2) algebraic loops needing IC block, (3) stiff system needing implicit solver (ode15s/ode23t).';
        res.fix_target = 'plan';
        res.confidence = 'high';
        res.evidence.simulated = t.simulated;
        return;
    end

    % Check for very large values (divergence before hitting Inf)
    if abs(t.simulated) > 1e10 && abs(t.expected) < 1e6
        matched = true;
        res.category = 'numerical_blowup';
        res.subcategory = 'divergence';
        res.likely_cause = sprintf('Output diverged to %.2e (expected ~%.2e). Positive feedback loop or unstable integration.', ...
            t.simulated, t.expected);
        res.fix_hint = 'Check sign conventions in feedback loops. Verify damping terms have correct sign. Consider reducing step size or switching to stiff solver.';
        res.fix_target = 'extraction';
        res.confidence = 'high';
        res.evidence.ratio = abs(t.simulated / t.expected);
        return;
    end

    % Check if ANY signal in simMeta has NaN/Inf (even if this test value is finite)
    if simMeta.hasLogsout
        badSigs = {};
        for si = 1:numel(simMeta.signals)
            if simMeta.signals(si).hasNaN || simMeta.signals(si).hasInf
                badSigs{end+1} = simMeta.signals(si).name; %#ok<AGROW>
            end
        end
        if ~isempty(badSigs)
            matched = true;
            res.category = 'numerical_blowup';
            res.subcategory = 'propagated_nan';
            res.likely_cause = sprintf('NaN/Inf detected in signals: %s. May have propagated to this test output.', ...
                strjoin(badSigs(1:min(3,end)), ', '));
            res.fix_hint = sprintf('Trace upstream from signal "%s" to find the source of NaN. Check division, sqrt of negative, log of zero.', badSigs{1});
            res.fix_target = 'extraction';
            res.confidence = 'medium';
            res.evidence.bad_signals = badSigs;
        end
    end
end

%% ========================================================================
function [matched, res] = classifyZeroOutput(t, simMeta)
%CLASSIFYZEROOUTPUT Detect signal stuck at zero.
    matched = false;
    res = struct();

    if abs(t.simulated) < 1e-15 && abs(t.expected) > 1e-6
        matched = true;
        res.category = 'zero_output';
        res.evidence.expected = t.expected;

        % Try to determine WHY it's zero
        if simMeta.hasLogsout
            nZero = sum([simMeta.signals.isZero]);
            nTotal = numel(simMeta.signals);
            if nZero > nTotal * 0.5
                res.subcategory = 'all_zero';
                res.likely_cause = sprintf('Most signals (%d/%d) are zero. Model likely has disconnected ports or missing inputs/ICs.', nZero, nTotal);
                res.fix_hint = 'Check: (1) all inports connected, (2) initial conditions non-zero where needed, (3) source/input blocks providing signal.';
                res.fix_target = 'plan';
                res.confidence = 'high';
            else
                res.subcategory = 'single_zero';
                res.likely_cause = sprintf('Signal "%s" is zero but expected %.4g %s. Likely disconnected path or zero IC propagating.', ...
                    t.name, t.expected, t.unit);
                res.fix_hint = 'Trace this signal back: is its source port connected? Is an upstream gain accidentally zero? Is the IC set?';
                res.fix_target = 'plan';
                res.confidence = 'medium';
            end
        else
            res.subcategory = 'unknown';
            res.likely_cause = sprintf('Output is zero, expected %.4g. No logsout available for deeper analysis.', t.expected);
            res.fix_hint = 'Add signal logging and re-simulate to trace where signal drops to zero.';
            res.fix_target = 'plan';
            res.confidence = 'low';
        end
    end
end

%% ========================================================================
function [matched, res] = classifyWrongSign(t)
%CLASSIFYWRONGSIGN Detect correct magnitude but wrong polarity.
    matched = false;
    res = struct();

    if t.expected == 0 || t.simulated == 0
        return;
    end

    if sign(t.simulated) ~= sign(t.expected)
        magRatio = abs(t.simulated) / abs(t.expected);
        if magRatio > 0.3 && magRatio < 3.0
            matched = true;
            res.category = 'wrong_sign';
            res.subcategory = 'sign_flip';
            res.likely_cause = sprintf('Got %.4g but expected %.4g — magnitude is close (ratio=%.2f) but sign is flipped.', ...
                t.simulated, t.expected, magRatio);
            res.fix_hint = 'Check: (1) sign convention in equations (body-frame vs world-frame), (2) feedback polarity (negative feedback implemented as positive?), (3) coordinate axis direction.';
            res.fix_target = 'extraction';
            res.confidence = 'high';
            res.evidence.magnitude_ratio = magRatio;
        end
    end
end

%% ========================================================================
function [matched, res] = classifyIntegerMultiple(t)
%CLASSIFYINTEGERMULTIPLE Detect errors that are exact factors (2, pi, 2*pi, etc).
    matched = false;
    res = struct();

    if t.expected == 0 || t.simulated == 0
        return;
    end

    ratio = t.simulated / t.expected;
    absRatio = abs(ratio);

    % Known conversion factors to check
    factors = struct( ...
        'value', {2, 0.5, pi, 1/pi, 2*pi, 1/(2*pi), 30/pi, pi/30, 9.81, 1/9.81, 1000, 0.001, 60, 1/60}, ...
        'name',  {'2x', '0.5x', 'pi', '1/pi', '2*pi', '1/(2*pi)', 'rad/s_to_rpm', 'rpm_to_rad/s', 'g', '1/g', '1000x', '0.001x', '60x', '1/60x'}, ...
        'hint',  { ...
            'Doubled somewhere — check if equation has extra factor of 2', ...
            'Halved somewhere — check if equation missing factor of 2', ...
            'Off by pi — likely rad vs half-revolution confusion', ...
            'Off by 1/pi — likely half-revolution vs rad confusion', ...
            'Off by 2*pi — likely rad/s vs Hz (or rev/s) conversion missing', ...
            'Off by 1/(2*pi) — likely Hz vs rad/s conversion missing', ...
            'Converting rad/s to rpm needs *30/pi — check unit chain', ...
            'Converting rpm to rad/s needs *pi/30 — check unit chain', ...
            'Off by g=9.81 — likely missing gravity term or kg vs N confusion', ...
            'Off by 1/g — likely extra gravity division or N vs kg confusion', ...
            'Off by 1000x — likely m vs mm, or kg vs g, or W vs kW', ...
            'Off by 0.001x — likely mm vs m, or g vs kg, or kW vs W', ...
            'Off by 60x — likely per-second vs per-minute', ...
            'Off by 1/60 — likely per-minute vs per-second'} ...
    );

    for fi = 1:numel(factors)
        if abs(absRatio - factors(fi).value) / factors(fi).value < 0.05
            matched = true;
            res.category = 'integer_multiple';
            res.subcategory = factors(fi).name;
            res.likely_cause = sprintf('Simulated/Expected ratio = %.4f ≈ %s. %s', ...
                ratio, factors(fi).name, factors(fi).hint);
            res.fix_hint = sprintf('Look for unit conversion error in extraction equations. Factor: %s. Check parameter definitions in extraction.parameters.', ...
                factors(fi).name);
            res.fix_target = 'extraction';
            res.confidence = 'high';
            res.evidence.ratio = ratio;
            res.evidence.matched_factor = factors(fi).name;
            return;
        end
    end
end

%% ========================================================================
function [matched, res] = classifyOrderOfMagnitude(t)
%CLASSIFYORDEROFMAGNITUDE Detect ~10x or ~100x errors (scaling/unit class).
    matched = false;
    res = struct();

    if t.expected == 0 || t.simulated == 0
        return;
    end

    ratio = abs(t.simulated / t.expected);
    logRatio = log10(ratio);

    % Check if it's close to an integer power of 10
    if abs(logRatio) >= 0.8 && abs(logRatio) <= 3.2
        nearestPow = round(logRatio);
        if abs(logRatio - nearestPow) < 0.15 && nearestPow ~= 0
            matched = true;
            res.category = 'order_of_magnitude';
            res.subcategory = sprintf('10^%d', nearestPow);
            res.likely_cause = sprintf('Off by ~10^%d (ratio=%.2f). Likely a unit class mismatch (e.g., m vs km, Pa vs kPa) or missing/extra scaling constant.', ...
                nearestPow, ratio);
            res.fix_hint = sprintf('Check parameter units in extraction. A 10^%d error often means one parameter is in SI while equations expect a different prefix. Verify all parameters have consistent units.', nearestPow);
            res.fix_target = 'extraction';
            res.confidence = 'medium';
            res.evidence.ratio = ratio;
            res.evidence.log10_ratio = logRatio;
        end
    end
end

%% ========================================================================
function [matched, res] = classifyTimingError(t)
%CLASSIFYTIMINGERROR Detect correct magnitude but wrong time scale.
    matched = false;
    res = struct();

    % Timing errors show as correct final value but wrong settling/peak time.
    % We can only detect this if the error is moderate AND the name suggests timing.
    timingKeywords = {'time', 'settling', 'rise', 'peak', 'period', 'frequency', 'bandwidth'};
    isTimingTest = any(cellfun(@(kw) contains(lower(t.name), kw), timingKeywords));

    if isTimingTest && t.error_pct > 5 && t.error_pct < 200
        ratio = t.simulated / t.expected;
        if ratio > 0 % same sign
            matched = true;
            res.category = 'timing_error';
            if ratio > 1
                res.subcategory = 'too_slow';
                res.likely_cause = sprintf('Timing %.1fx slower than expected. System may have extra damping or larger time constants.', ratio);
            else
                res.subcategory = 'too_fast';
                res.likely_cause = sprintf('Timing %.1fx faster than expected. System may have less damping or smaller time constants.', ratio);
            end
            res.fix_hint = 'Check damping coefficients, time constants, and inertia values in extraction.parameters. A timing error often points to wrong J, B, R, or C values.';
            res.fix_target = 'extraction';
            res.confidence = 'medium';
            res.evidence.timing_ratio = ratio;
        end
    end
end

%% ========================================================================
function [matched, res] = classifySteadyStateOffset(t)
%CLASSIFYSTEADYSTATEOFFSET Detect constant DC offset on otherwise correct signal.
    matched = false;
    res = struct();

    % A steady-state offset: error is moderate, both values are same sign,
    % and the difference is additive rather than multiplicative
    if t.expected == 0 || t.simulated == 0
        return;
    end

    if sign(t.simulated) == sign(t.expected) && t.error_pct > 5 && t.error_pct < 80
        diff = t.simulated - t.expected;
        ratio = abs(t.simulated / t.expected);

        % Offset pattern: difference is small relative to the magnitude
        % but large enough to fail (5-50% off)
        if ratio > 0.5 && ratio < 2.0 && t.error_pct > 5 && t.error_pct < 50
            matched = true;
            res.category = 'steady_state_offset';
            res.subcategory = 'dc_offset';
            res.likely_cause = sprintf('Offset of %.4g %s (%.1f%% error). Correct trend but constant bias — likely missing term in steady-state equation or wrong equilibrium calculation.', ...
                diff, t.unit, t.error_pct);
            res.fix_hint = 'Check: (1) equilibrium equation completeness (missing drag/friction term?), (2) gravity/buoyancy offsets, (3) sensor bias or coordinate frame offset.';
            res.fix_target = 'extraction';
            res.confidence = 'medium';
            res.evidence.offset = diff;
            res.evidence.ratio = ratio;
        end
    end
end

%% ========================================================================
function [matched, res] = classifyParameterError(t)
%CLASSIFYPARAMETERERROR Generic parameter error (5-50% off, no structural pattern).
    matched = false;
    res = struct();

    if t.error_pct > 5 && t.error_pct <= 50 && ~isinf(t.error_pct)
        if sign(t.simulated) == sign(t.expected) || t.expected == 0
            matched = true;
            res.category = 'parameter_error';
            res.subcategory = 'value_mismatch';
            res.likely_cause = sprintf('%.1f%% error — consistent with one or more parameter values being slightly wrong (transcription error, approximation, or different operating point).', ...
                t.error_pct);
            res.fix_hint = 'Cross-check extraction.parameters against source. Common: (1) reading plot values imprecisely, (2) using nominal vs actual, (3) temperature-dependent values at wrong T.';
            res.fix_target = 'extraction';
            res.confidence = 'low';
            res.evidence.error_pct = t.error_pct;
        end
    end
end

%% ========================================================================
function printDiagnosisSummary(diagnosis)
%PRINTDIAGNOSISSUMMARY Print formatted diagnosis table.
    if isempty(diagnosis)
        fprintf('\n  diagnoseFailure: No failures to diagnose.\n');
        return;
    end

    fprintf('\n');
    fprintf('╔══════════════════════════════════════════════════════════════════════════╗\n');
    fprintf('║                        FAILURE DIAGNOSIS REPORT                         ║\n');
    fprintf('╠══════════════════════════════════════════════════════════════════════════╣\n');

    for i = 1:numel(diagnosis)
        d = diagnosis(i);
        fprintf('║ [%d] %-30s                                     ║\n', i, d.test_name);
        fprintf('║     Category:   %-20s  Confidence: %-6s          ║\n', d.category, d.confidence);
        fprintf('║     Fix target: %-52s ║\n', d.fix_target);
        fprintf('║     Cause: %-57s ║\n', truncStr(d.likely_cause, 57));
        fprintf('║     Hint:  %-57s ║\n', truncStr(d.fix_hint, 57));
        if i < numel(diagnosis)
            fprintf('╟──────────────────────────────────────────────────────────────────────────╢\n');
        end
    end

    fprintf('╚══════════════════════════════════════════════════════════════════════════╝\n');

    % Category counts
    cats = {diagnosis.category};
    uniqueCats = unique(cats);
    fprintf('\nCategory summary: ');
    for ci = 1:numel(uniqueCats)
        fprintf('%s=%d ', uniqueCats{ci}, sum(strcmp(cats, uniqueCats{ci})));
    end
    fprintf('\n');

    % Fix target summary
    targets = {diagnosis.fix_target};
    nExtraction = sum(strcmp(targets, 'extraction'));
    nPlan = sum(strcmp(targets, 'plan'));
    nBoth = sum(strcmp(targets, 'both'));
    nSetup = sum(strcmp(targets, 'simulation_setup'));
    fprintf('Fix targets: extraction=%d, plan=%d, both=%d, simulation_setup=%d\n', ...
        nExtraction, nPlan, nBoth, nSetup);
end

%% ========================================================================
function s = truncStr(str, maxLen)
%TRUNCSTR Truncate string to maxLen with ellipsis.
    if numel(str) <= maxLen
        s = str;
    else
        s = [str(1:maxLen-3) '...'];
    end
end
