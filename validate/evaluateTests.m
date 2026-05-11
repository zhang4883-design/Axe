function results = evaluateTests(tests, varargin)
%EVALUATETESTS Score validation test scenarios as PASS / CLOSE / FAIL.
%   results = evaluateTests(tests)
%   results = evaluateTests(tests, 'Setpoints', setpoints)
%
%   tests — struct array with fields:
%     .name       — test name (e.g., 'Locked Rotor Test')
%     .expected   — expected numeric value
%     .simulated  — simulated numeric value
%     .unit       — unit string (e.g., 'rpm', 'A', 'Nm')
%     .source     — where the expected value comes from (e.g., 'Table 2')
%     .notes      — optional notes (default '')
%
%   Name-Value pairs:
%     'Setpoints' — struct with field names = signal names, values = setpoint values
%                   Used for anti-circular validation detection.
%                   If a test's expected value matches a setpoint, it is flagged
%                   as CIRCULAR (still scored, but warning printed).
%
%   results — same struct array with added fields:
%     .error_pct  — percentage error (absolute)
%     .status     — 'PASS', 'CLOSE', or 'FAIL'
%     .circular   — logical, true if flagged as circular validation
%
%   Thresholds:
%     PASS:  |error| <= 5%
%     CLOSE: 5% < |error| <= 25%
%     FAIL:  |error| > 25%, or wrong sign, or NaN/Inf
%
%   Usage:
%     tests(1).name = 'No-load speed';
%     tests(1).expected = 1800;
%     tests(1).simulated = 1795;
%     tests(1).unit = 'rpm';
%     tests(1).source = 'synchronous speed = 120*f/P';
%     results = evaluateTests(tests);
%
%   Anti-circular example:
%     setpoints.V_cmd = 23.646;
%     setpoints.psi_cmd = 0;
%     results = evaluateTests(tests, 'Setpoints', setpoints);
%     % Tests where expected==V_cmd or expected==psi_cmd get circular=true

% --- Parse optional arguments ---
setpoints = struct();
for k = 1:2:numel(varargin)
    if strcmpi(varargin{k}, 'Setpoints')
        setpoints = varargin{k+1};
    end
end

% --- Scoring thresholds (percent error, absolute value) ---
PASS_THRESHOLD  = 5;   % |error| <= this => PASS
CLOSE_THRESHOLD = 25;  % |error| <= this (but > PASS) => CLOSE; above => FAIL

results = tests;

fprintf('\n%-30s %12s %12s %8s %8s\n', 'Test', 'Expected', 'Simulated', 'Error%', 'Status');
fprintf('%s\n', repmat('-', 1, 78));

for i = 1:numel(tests)
    t = tests(i);

    % Default notes field
    if ~isfield(t, 'notes') || isempty(t.notes)
        results(i).notes = '';
    end

    expected = t.expected;
    simulated = t.simulated;

    % Handle NaN / Inf
    if isnan(simulated) || isinf(simulated)
        results(i).error_pct = Inf;
        results(i).status = 'FAIL';
        fprintf('%-30s %12.4g %12s %8s %8s\n', t.name, expected, 'NaN/Inf', 'N/A', 'FAIL');
        continue;
    end

    % Handle expected = 0 (use absolute error threshold)
    if expected == 0
        abserr = abs(simulated);
        if abserr < 1e-6
            results(i).error_pct = 0;
            results(i).status = 'PASS';
        else
            results(i).error_pct = Inf;
            results(i).status = 'FAIL';
        end
        fprintf('%-30s %12.4g %12.4g %8s %8s\n', t.name, expected, simulated, ...
            sprintf('%.1f', abserr), results(i).status);
        continue;
    end

    % Percentage error
    err_pct = abs((simulated - expected) / expected) * 100;
    results(i).error_pct = err_pct;

    % Wrong sign check
    if sign(simulated) ~= sign(expected) && expected ~= 0
        results(i).status = 'FAIL';
        results(i).notes = [results(i).notes ' Wrong sign.'];
    elseif err_pct <= PASS_THRESHOLD
        results(i).status = 'PASS';
    elseif err_pct <= CLOSE_THRESHOLD
        results(i).status = 'CLOSE';
    else
        results(i).status = 'FAIL';
    end

    fprintf('%-30s %12.4g %12.4g %7.1f%% %8s\n', ...
        t.name, expected, simulated, err_pct, results(i).status);
end

fprintf('%s\n', repmat('-', 1, 78));

% --- Anti-circular validation check ---
spFields = fieldnames(setpoints);
nCircular = 0;
for i = 1:numel(results)
    results(i).circular = false;
    if ~isempty(spFields)
        for j = 1:numel(spFields)
            spVal = setpoints.(spFields{j});
            if isnumeric(spVal) && isnumeric(results(i).expected)
                if abs(results(i).expected - spVal) < 1e-10 * max(1, abs(spVal))
                    results(i).circular = true;
                    nCircular = nCircular + 1;
                    fprintf('  WARNING: Test "%s" expected=%.4g matches setpoint %s=%.4g (circular validation)\n', ...
                        results(i).name, results(i).expected, spFields{j}, spVal);
                    break;
                end
            end
        end
    end
end

% Summary
nPass  = sum(strcmp({results.status}, 'PASS'));
nClose = sum(strcmp({results.status}, 'CLOSE'));
nFail  = sum(strcmp({results.status}, 'FAIL'));
fprintf('Summary: %d PASS, %d CLOSE, %d FAIL out of %d tests\n', ...
    nPass, nClose, nFail, numel(results));
if nCircular > 0
    fprintf('  *** %d tests flagged as CIRCULAR — these prove nothing about plant physics ***\n', nCircular);
end

end
