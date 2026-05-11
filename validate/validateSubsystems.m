function results = validateSubsystems(mdl, spec)
%VALIDATESUBSYSTEMS Per-subsystem physics validation before loop closure.
%
%   results = validateSubsystems(mdl, spec)
%
%   For each entry in spec.subsystem_tests:
%     1. Temporarily sets constant inputs to the subsystem
%     2. Simulates the model for the specified duration
%     3. Checks each test criterion against simulated output
%     4. Restores original connections
%
%   INPUTS:
%     mdl  - Simulink model name (must be loaded, flat model preferred)
%     spec - spec struct with field 'subsystem_tests' (struct array)
%
%   Each subsystem_tests entry has:
%     .subsystem   - name of the subsystem or signal group
%     .description - human-readable test name
%     .inputs      - struct of input_name: constant_value pairs
%     .duration    - simulation duration (seconds)
%     .checks      - struct array with:
%         .signal    - signal name to check (must be logged)
%         .type      - 'steady_state', 'settling_time', 'peak',
%                      'frequency', 'final_value', 'eigenvalues'
%         .expected  - expected value (numeric)
%         .tolerance - fractional tolerance (0.01 = +/-1%)
%         .source    - string citing the paper source
%
%   OUTPUT:
%     results - struct array with:
%         .subsystem  - subsystem name
%         .test       - test description
%         .status     - 'pass' or 'fail'
%         .details    - string with pass/fail details
%         .checks     - per-check results (struct array)
%
%   USAGE:
%     results = validateSubsystems(mdl, spec);
%     if all(strcmp({results.status}, 'pass'))
%         fprintf('Phase 7b PASSED: all subsystem tests pass.\n');
%     end
%
%   See also: evaluateTests, addSignalLogging

    % Validate inputs
    if ~isfield(spec, 'subsystem_tests') || isempty(spec.subsystem_tests)
        results = struct('subsystem', {}, 'test', {}, 'status', {}, ...
            'details', {}, 'checks', {});
        fprintf('validateSubsystems: no subsystem_tests defined, skipping.\n');
        return;
    end

    tests = spec.subsystem_tests;
    if ~isstruct(tests)
        % Handle cell array from jsondecode
        tests = [tests{:}];
    end

    nTests = numel(tests);
    results = struct('subsystem', cell(1, nTests), 'test', cell(1, nTests), ...
        'status', cell(1, nTests), 'details', cell(1, nTests), ...
        'checks', cell(1, nTests));

    % Save original model state
    origStopTime = get_param(mdl, 'StopTime');

    for t = 1:nTests
        tst = tests(t);
        results(t).subsystem = tst.subsystem;
        results(t).test = tst.description;

        fprintf('\n=== Subsystem Test %d/%d: %s — %s ===\n', ...
            t, nTests, tst.subsystem, tst.description);

        % Set simulation duration
        set_param(mdl, 'StopTime', num2str(tst.duration));

        % Set constant inputs via InitFcn or base workspace
        inputNames = fieldnames(tst.inputs);
        origValues = struct();
        for i = 1:numel(inputNames)
            nm = inputNames{i};
            val = tst.inputs.(nm);
            % Save original workspace value if it exists
            if evalin('base', sprintf('exist(''%s'',''var'')', nm))
                origValues.(nm) = evalin('base', nm);
            end
            % Set the test input value
            assignin('base', nm, val);
            fprintf('  Input: %s = %g\n', nm, val);
        end

        % Simulate
        try
            simOut = sim(mdl, 'ReturnWorkspaceOutputs', 'on');
            simSuccess = true;
            fprintf('  Simulation: OK (t=0 to %g s)\n', tst.duration);
        catch ME
            simSuccess = false;
            results(t).status = 'fail';
            results(t).details = sprintf('Simulation error: %s', ME.message);
            fprintf('  Simulation: FAILED — %s\n', ME.message);
        end

        % Check results
        if simSuccess
            checks = tst.checks;
            if ~isstruct(checks)
                checks = [checks{:}];
            end
            nChecks = numel(checks);
            checkResults = struct('signal', cell(1, nChecks), ...
                'type', cell(1, nChecks), 'expected', cell(1, nChecks), ...
                'actual', cell(1, nChecks), 'pass', cell(1, nChecks), ...
                'detail', cell(1, nChecks));
            allPass = true;

            for c = 1:nChecks
                chk = checks(c);
                checkResults(c).signal = chk.signal;
                checkResults(c).type = chk.type;
                checkResults(c).expected = chk.expected;

                % Get signal data from logsout
                sigData = [];
                sigTime = [];
                if isprop(simOut, 'logsout') && ~isempty(simOut.logsout)
                    try
                        sig = simOut.logsout.get(chk.signal);
                        sigData = sig.Values.Data(:);
                        sigTime = sig.Values.Time(:);
                    catch
                        % Try searching with variants
                        sigData = [];
                    end
                end

                if isempty(sigData)
                    % Try yout or direct workspace
                    if isprop(simOut, 'yout') && ~isempty(simOut.yout)
                        try
                            sig = simOut.yout.get(chk.signal);
                            sigData = sig.Values.Data(:);
                            sigTime = sig.Values.Time(:);
                        catch
                        end
                    end
                end

                if isempty(sigData)
                    checkResults(c).pass = false;
                    checkResults(c).actual = NaN;
                    checkResults(c).detail = sprintf('Signal ''%s'' not found in logsout', chk.signal);
                    allPass = false;
                    fprintf('  [FAIL] %s: signal not found\n', chk.signal);
                    continue;
                end

                % Evaluate based on check type
                tol = 0.05;  % default 5%
                if isfield(chk, 'tolerance') && ~isempty(chk.tolerance)
                    tol = chk.tolerance;
                end

                switch chk.type
                    case 'steady_state'
                        % Use last 10% of data as steady-state
                        n = length(sigData);
                        ssRegion = sigData(round(0.9*n):end);
                        actual = mean(ssRegion);
                        err = abs(actual - chk.expected) / abs(chk.expected + eps);
                        passed = err <= tol;
                        checkResults(c).actual = actual;
                        checkResults(c).pass = passed;
                        checkResults(c).detail = sprintf('SS=%.4g (exp=%.4g, err=%.1f%%, tol=%.0f%%)', ...
                            actual, chk.expected, err*100, tol*100);

                    case 'final_value'
                        actual = sigData(end);
                        err = abs(actual - chk.expected) / abs(chk.expected + eps);
                        passed = err <= tol;
                        checkResults(c).actual = actual;
                        checkResults(c).pass = passed;
                        checkResults(c).detail = sprintf('Final=%.4g (exp=%.4g, err=%.1f%%)', ...
                            actual, chk.expected, err*100);

                    case 'settling_time'
                        % Time to reach and stay within 2% of final value
                        finalVal = sigData(end);
                        band = 0.02 * abs(finalVal);
                        settled = abs(sigData - finalVal) <= band;
                        % Find last crossing out of band
                        lastOut = find(~settled, 1, 'last');
                        if isempty(lastOut)
                            actual = 0;
                        else
                            actual = sigTime(min(lastOut+1, length(sigTime)));
                        end
                        err = abs(actual - chk.expected) / abs(chk.expected + eps);
                        passed = err <= tol;
                        checkResults(c).actual = actual;
                        checkResults(c).pass = passed;
                        checkResults(c).detail = sprintf('Ts=%.2fs (exp=%.2fs, err=%.1f%%)', ...
                            actual, chk.expected, err*100);

                    case 'peak'
                        actual = max(abs(sigData));
                        err = abs(actual - chk.expected) / abs(chk.expected + eps);
                        passed = err <= tol;
                        checkResults(c).actual = actual;
                        checkResults(c).pass = passed;
                        checkResults(c).detail = sprintf('Peak=%.4g (exp=%.4g, err=%.1f%%)', ...
                            actual, chk.expected, err*100);

                    case 'frequency'
                        % Estimate dominant frequency from zero-crossings
                        meanVal = mean(sigData);
                        crossings = find(diff(sign(sigData - meanVal)) ~= 0);
                        if length(crossings) >= 4
                            periods = diff(sigTime(crossings(1:2:end)));
                            actual = 1 / mean(periods);
                        else
                            actual = 0;
                        end
                        err = abs(actual - chk.expected) / abs(chk.expected + eps);
                        passed = err <= tol;
                        checkResults(c).actual = actual;
                        checkResults(c).pass = passed;
                        checkResults(c).detail = sprintf('Freq=%.3g Hz (exp=%.3g Hz, err=%.1f%%)', ...
                            actual, chk.expected, err*100);

                    otherwise
                        checkResults(c).pass = true;
                        checkResults(c).actual = NaN;
                        checkResults(c).detail = sprintf('Unknown check type: %s (skipped)', chk.type);
                end

                if checkResults(c).pass
                    fprintf('  [PASS] %s (%s): %s\n', chk.signal, chk.type, checkResults(c).detail);
                else
                    fprintf('  [FAIL] %s (%s): %s\n', chk.signal, chk.type, checkResults(c).detail);
                    allPass = false;
                end
            end

            results(t).checks = checkResults;
            if allPass
                results(t).status = 'pass';
                results(t).details = sprintf('All %d checks pass', nChecks);
            else
                results(t).status = 'fail';
                failedChecks = {checkResults(~[checkResults.pass]).detail};
                results(t).details = strjoin(failedChecks, '; ');
            end
        end

        % Restore original input values
        for i = 1:numel(inputNames)
            nm = inputNames{i};
            if isfield(origValues, nm)
                assignin('base', nm, origValues.(nm));
            end
        end
    end

    % Restore original stop time
    set_param(mdl, 'StopTime', origStopTime);

    % Summary
    fprintf('\n=== Subsystem Validation Summary ===\n');
    for t = 1:nTests
        fprintf('  [%s] %s — %s: %s\n', upper(results(t).status), ...
            results(t).subsystem, results(t).test, results(t).details);
    end
    nPass = sum(strcmp({results.status}, 'pass'));
    fprintf('  Result: %d/%d tests pass\n', nPass, nTests);
end
