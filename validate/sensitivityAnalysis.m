function results = sensitivityAnalysis(mdl, params, metric, opts)
%SENSITIVITYANALYSIS Perturb parameters and measure effect on key metric.
%   results = sensitivityAnalysis(mdl, params, metric)
%   results = sensitivityAnalysis(mdl, params, metric, opts)
%
%   General sensitivity analysis for any Simulink ODE model. Perturbs each
%   parameter by ±delta%, re-simulates, and measures the effect on a
%   user-defined metric (e.g., settling time, steady-state value, overshoot).
%
%   Inputs:
%     mdl    — Simulink model name (must be loaded)
%     params — struct of parameter names and baseline values to perturb
%              e.g., struct('K',10, 'tau',2, 'zeta',0.7)
%     metric — metric definition, one of:
%              (a) function handle: @(simOut) → scalar value
%              (b) struct with:
%                  .signal  — signal name in logsout
%                  .type    — 'final' | 'max' | 'min' | 'settling' | 'overshoot'
%                  .target  — (for 'settling') target value
%                  .tol     — (for 'settling') tolerance band (default 0.02)
%     opts   — (optional) struct with:
%       .delta       — perturbation fraction (default: 0.10 = ±10%)
%       .stop_time   — simulation stop time (default: model's current)
%       .verbose     — print table (default: true)
%       .plot        — generate tornado chart (default: false)
%       .figDir      — directory to save plot (default: pwd)
%       .filename    — plot filename (default: 'sensitivity_tornado.png')
%
%   Output:
%     results — struct array (one per parameter) with:
%       .param      — parameter name
%       .baseline   — baseline metric value
%       .plus       — metric value with +delta perturbation
%       .minus      — metric value with -delta perturbation
%       .sensitivity — normalized sensitivity: (plus-minus)/(2*delta*baseline)
%       .sensitive  — true if |sensitivity| > 1 (metric changes faster than param)
%
%   Example:
%     params = struct('K_psi', 5, 'K_r', 2, 'tau_r', 10);
%     metric.signal = 'psi';
%     metric.type = 'settling';
%     metric.target = 30;  % degrees
%     results = sensitivityAnalysis('my_model', params, metric);
%
%   Example with function handle:
%     metric_fn = @(simOut) simOut.logsout.get('Yo').Values.Data(end);
%     results = sensitivityAnalysis('ship_model', params, metric_fn);

% Defaults
if nargin < 4, opts = struct(); end
if ~isfield(opts, 'delta'), opts.delta = 0.10; end
if ~isfield(opts, 'verbose'), opts.verbose = true; end
if ~isfield(opts, 'plot'), opts.plot = false; end
if ~isfield(opts, 'figDir'), opts.figDir = pwd; end
if ~isfield(opts, 'filename'), opts.filename = 'sensitivity_tornado.png'; end

% Ensure model is loaded
if ~bdIsLoaded(mdl), load_system(mdl); end

% Get stop time
if isfield(opts, 'stop_time') && ~isempty(opts.stop_time)
    stopTime = opts.stop_time;
else
    stopTime = str2double(get_param(mdl, 'StopTime'));
end

% Get parameter names
paramNames = fieldnames(params);
nParams = numel(paramNames);

% Run baseline simulation
setParamsInWorkspace(params, paramNames);
set_param(mdl, 'StopTime', num2str(stopTime));
simOutBase = sim(mdl);
baselineValue = evaluateMetric(simOutBase, metric);

% Perturb each parameter
results = struct('param',{},'baseline',{},'plus',{},'minus',{},'sensitivity',{},'sensitive',{});

for i = 1:nParams
    pName = paramNames{i};
    pVal = params.(pName);

    % Skip zero-valued parameters (can't perturb by percentage)
    if pVal == 0
        results(i).param = pName;
        results(i).baseline = baselineValue;
        results(i).plus = baselineValue;
        results(i).minus = baselineValue;
        results(i).sensitivity = 0;
        results(i).sensitive = false;
        continue;
    end

    % +delta
    pertParams = params;
    pertParams.(pName) = pVal * (1 + opts.delta);
    setParamsInWorkspace(pertParams, paramNames);
    try
        simOutPlus = sim(mdl);
        plusValue = evaluateMetric(simOutPlus, metric);
    catch
        plusValue = NaN;
    end

    % -delta
    pertParams.(pName) = pVal * (1 - opts.delta);
    setParamsInWorkspace(pertParams, paramNames);
    try
        simOutMinus = sim(mdl);
        minusValue = evaluateMetric(simOutMinus, metric);
    catch
        minusValue = NaN;
    end

    % Restore baseline
    setParamsInWorkspace(params, paramNames);

    % Compute normalized sensitivity
    if baselineValue == 0
        sensitivity = (plusValue - minusValue) / (2 * opts.delta);
    else
        sensitivity = (plusValue - minusValue) / (2 * opts.delta * abs(baselineValue));
    end

    results(i).param = pName;
    results(i).baseline = baselineValue;
    results(i).plus = plusValue;
    results(i).minus = minusValue;
    results(i).sensitivity = sensitivity;
    results(i).sensitive = abs(sensitivity) > 1;
end

% Print results table
if opts.verbose
    fprintf('\n=== SENSITIVITY ANALYSIS ===\n');
    fprintf('Metric baseline: %.6g | Perturbation: ±%.0f%%\n', baselineValue, opts.delta*100);
    fprintf('%-20s %12s %12s %12s %12s %8s\n', ...
        'Parameter', 'Baseline', ['+' num2str(opts.delta*100) '%'], ...
        ['-' num2str(opts.delta*100) '%'], 'Sensitivity', 'Flag');
    fprintf('%s\n', repmat('-', 1, 80));
    for i = 1:nParams
        flag = '';
        if results(i).sensitive, flag = '*** HIGH'; end
        fprintf('%-20s %12.4g %12.4g %12.4g %12.4f %8s\n', ...
            results(i).param, results(i).baseline, results(i).plus, ...
            results(i).minus, results(i).sensitivity, flag);
    end
    fprintf('%s\n', repmat('-', 1, 80));
    nHigh = sum([results.sensitive]);
    fprintf('High-sensitivity parameters: %d / %d\n', nHigh, nParams);
end

% Tornado chart
if opts.plot
    generateTornado(results, opts);
end

end

%% Local: set parameters in base workspace
function setParamsInWorkspace(params, paramNames)
    for i = 1:numel(paramNames)
        assignin('base', paramNames{i}, params.(paramNames{i}));
    end
end

%% Local: evaluate metric from simOut
function val = evaluateMetric(simOut, metric)
    if isa(metric, 'function_handle')
        val = metric(simOut);
        return;
    end

    % Struct-based metric
    sig = simOut.logsout.get(metric.signal);
    data = sig.Values.Data(:);
    time = sig.Values.Time(:);

    switch metric.type
        case 'final'
            val = data(end);
        case 'max'
            val = max(data);
        case 'min'
            val = min(data);
        case 'overshoot'
            if isfield(metric, 'target')
                val = (max(data) - metric.target) / metric.target * 100;
            else
                val = max(data) - data(end);
            end
        case 'settling'
            if ~isfield(metric, 'tol'), metric.tol = 0.02; end
            target = metric.target;
            band = abs(target) * metric.tol;
            settled = abs(data - target) <= band;
            % Find last time it leaves the band
            idxSettled = find(settled, 1, 'first');
            if ~isempty(idxSettled)
                % Verify it stays settled
                if all(settled(idxSettled:end))
                    val = time(idxSettled);
                else
                    % Find the last exit from band, settling = next entry
                    lastExit = find(~settled & (1:numel(settled))' >= idxSettled, 1, 'last');
                    if ~isempty(lastExit) && lastExit < numel(settled)
                        val = time(lastExit + 1);
                    else
                        val = time(end);  % never fully settled
                    end
                end
            else
                val = time(end);  % never reached band
            end
        otherwise
            error('sensitivityAnalysis:unknownMetric', 'Unknown metric type: %s', metric.type);
    end
end

%% Local: tornado chart
function generateTornado(results, opts)
    nParams = numel(results);
    fig = figure('Position', [100 100 600 max(200, 40*nParams)], 'Visible', 'on');

    baseline = results(1).baseline;
    plusDelta = [results.plus] - baseline;
    minusDelta = [results.minus] - baseline;

    % Sort by absolute range
    ranges = abs(plusDelta) + abs(minusDelta);
    [~, sortIdx] = sort(ranges, 'ascend');

    barh(1:nParams, plusDelta(sortIdx), 'FaceColor', [0.2 0.6 0.9]); hold on;
    barh(1:nParams, minusDelta(sortIdx), 'FaceColor', [0.9 0.4 0.2]);

    yticks(1:nParams);
    yticklabels({results(sortIdx).param});
    xlabel(sprintf('Change in metric from baseline (%.4g)', baseline));
    title('Parameter Sensitivity (Tornado Chart)');
    legend({['+' num2str(opts.delta*100) '%'], ['-' num2str(opts.delta*100) '%']}, 'Location', 'best');
    grid on;

    if ~isfolder(opts.figDir), mkdir(opts.figDir); end
    figFile = fullfile(opts.figDir, opts.filename);
    saveas(fig, figFile);
    close(fig);
    fprintf('sensitivityAnalysis: saved %s\n', figFile);
end
