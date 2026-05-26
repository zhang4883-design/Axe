function stitched = stitchCPSOutputs(derivedSpec, params)
%STITCHCPSOUTPUTS  Compute common-frame signals from disjoint-state CPS outputs.
%   stitched = stitchCPSOutputs(derivedSpec, params)
%
%   For disjoint-state CPS models, each mode has different state variables.
%   This function stitches them into common-frame signals (e.g., x_pos, y_pos)
%   using the per-mode expressions and logged timeseries data.
%
%   Inputs:
%     derivedSpec - struct from workspace 'cps_derived_outputs', containing:
%       .outputs       - struct array with .name, .expressions fields
%       .modes         - cell array of mode names
%       .state_outputs - cell array of logged state names
%     params      - struct of parameter values (for use in expressions)
%
%   Output:
%     stitched - struct with one timeseries per derived output
%       stitched.x_pos = timeseries(data, time)
%       stitched.y_pos = timeseries(data, time)
%
%   Usage:
%     % After simulation of a disjoint-state CPS model:
%     cps_derived = evalin('base', 'cps_derived_outputs');
%     params = struct('g', 9.81, 'L', 4, 'Pole', 4);
%     stitched = stitchCPSOutputs(cps_derived, params);
%     plot(stitched.x_pos.Time, stitched.x_pos.Data);
%
%   The function detects mode transitions by finding which state signals are
%   actively changing (non-constant). It assigns mode membership to each time
%   sample, then evaluates the appropriate expression.

outputs = derivedSpec.outputs;
modeNames = derivedSpec.modes;
stateNames = derivedSpec.state_outputs;
nModes = length(modeNames);

% Load all state timeseries from base workspace
stateData = struct();
commonTime = [];
for i = 1:length(stateNames)
    logName = [stateNames{i} '_log'];
    try
        ts = evalin('base', logName);
        stateData.(stateNames{i}) = ts;
        if isempty(commonTime)
            commonTime = ts.Time;
        end
    catch
        warning('stitchCPSOutputs:missingData', 'Cannot find %s in workspace', logName);
    end
end

if isempty(commonTime)
    error('stitchCPSOutputs:noData', 'No state data found in workspace.');
end

N = length(commonTime);

% Detect active mode at each time step
% Strategy: for each mode, check if its states are changing (non-constant)
% The initial mode is the one whose states start changing first.
modeActivity = zeros(N, nModes);

% Collect which states belong to which mode (by index in state_outputs)
% We use the expressions to determine which states each mode uses
for mIdx = 1:nModes
    for dIdx = 1:length(outputs)
        exprs = outputs(dIdx).expressions;
        for eIdx = 1:2:length(exprs)
            if strcmp(exprs{eIdx}, modeNames{mIdx})
                % Parse state references from expression
                expr = exprs{eIdx+1};
                tokens = regexp(expr, [modeNames{mIdx} '\.(\w+)'], 'tokens');
                for tk = 1:length(tokens)
                    sName = tokens{tk}{1};
                    if isfield(stateData, sName)
                        data = stateData.(sName).Data;
                        % Mark samples where this state is actively changing
                        diffs = [0; abs(diff(data))];
                        modeActivity(:, mIdx) = modeActivity(:, mIdx) + (diffs > 1e-10);
                    end
                end
            end
        end
    end
end

% Assign mode at each sample: whichever mode has most activity
[maxAct, modeAssignment] = max(modeActivity, [], 2);

% Break ties at duplicate timestamps (Stateflow zero-crossing events):
% At transition instants, both source and destination states jump. The source
% states are being zeroed/reset; the destination states receive meaningful values.
% Tiebreaker: pick the mode whose referenced states have larger absolute values.
for i = 2:N
    % Check for tie: multiple modes share the max activity
    if sum(modeActivity(i,:) == maxAct(i)) > 1 && maxAct(i) > 0
        % Tie — use state magnitudes as tiebreaker
        modeMagnitude = zeros(1, nModes);
        for mIdx = 1:nModes
            if modeActivity(i, mIdx) == maxAct(i)
                for dIdx = 1:length(outputs)
                    exprs = outputs(dIdx).expressions;
                    for eIdx = 1:2:length(exprs)
                        if strcmp(exprs{eIdx}, modeNames{mIdx})
                            expr = exprs{eIdx+1};
                            tokens = regexp(expr, [modeNames{mIdx} '\.(\w+)'], 'tokens');
                            for tk = 1:length(tokens)
                                sName = tokens{tk}{1};
                                if isfield(stateData, sName)
                                    modeMagnitude(mIdx) = modeMagnitude(mIdx) + abs(stateData.(sName).Data(i));
                                end
                            end
                        end
                    end
                end
            end
        end
        [~, modeAssignment(i)] = max(modeMagnitude);
    end
end

% Handle samples where no mode is active (all zeros)
% Use forward-fill: hold the last active mode. Default to mode 1 at start.
zeroRows = all(modeActivity == 0, 2);
modeAssignment(zeroRows) = 0;  % mark for fill
lastMode = 1;  % initial mode default
for i = 1:N
    if modeAssignment(i) == 0
        modeAssignment(i) = lastMode;
    else
        lastMode = modeAssignment(i);
    end
end

% Build parameter name/value list for safe substitution into expressions
% (avoids eval-into-workspace which can clobber builtins like pi, eps, inf)
paramNames = fieldnames(params);
paramValues = zeros(length(paramNames), 1);
for i = 1:length(paramNames)
    paramValues(i) = params.(paramNames{i});
end

% Compute each derived output
stitched = struct();
for dIdx = 1:length(outputs)
    do = outputs(dIdx);
    data = zeros(N, 1);

    for mIdx = 1:nModes
        % Find samples assigned to this mode
        mask = (modeAssignment == mIdx);
        if ~any(mask), continue; end

        % Find the expression for this mode
        exprs = do.expressions;
        expr = '0';
        for eIdx = 1:2:length(exprs)
            if strcmp(exprs{eIdx}, modeNames{mIdx})
                expr = exprs{eIdx+1};
                break;
            end
        end

        % Replace Mode.state references with actual data values
        evalExpr = expr;
        tokens = regexp(evalExpr, '([A-Za-z_]\w*)\.([A-Za-z_]\w*)', 'tokens');
        stateVarsUsed = {};
        for tk = 1:length(tokens)
            sName = tokens{tk}{1};  % mode name
            vName = tokens{tk}{2};  % state name
            if isfield(stateData, vName)
                stateVarsUsed{end+1} = vName; %#ok<AGROW>
            end
        end

        % Substitute parameter values into expression (safe: no workspace clobber)
        paramExpr = evalExpr;
        % Sort by name length descending to avoid partial replacements
        % (e.g., 'Lq' must be replaced before 'L')
        [~, sortIdx] = sort(cellfun(@length, paramNames), 'descend');
        for pi2 = 1:length(paramNames)
            pIdx = sortIdx(pi2);
            % Use word-boundary replacement: only replace whole identifiers
            paramExpr = regexprep(paramExpr, ['(?<![A-Za-z_])' paramNames{pIdx} '(?![A-Za-z_0-9])'], ...
                num2str(paramValues(pIdx), '%.15g'));
        end

        % Evaluate vectorized: replace state refs with array indexing
        if isempty(stateVarsUsed)
            % Constant expression (params already substituted)
            try
                constVal = eval(paramExpr);
                data(mask) = constVal;
            catch
                data(mask) = 0;
            end
        else
            % Evaluate sample-by-sample for this mode
            sampleIdx = find(mask);
            for si = 1:length(sampleIdx)
                idx = sampleIdx(si);
                sampleExpr = paramExpr;
                for tk = 1:length(tokens)
                    mName = tokens{tk}{1};
                    vName = tokens{tk}{2};
                    if isfield(stateData, vName)
                        val = stateData.(vName).Data(idx);
                        sampleExpr = strrep(sampleExpr, [mName '.' vName], num2str(val, '%.10g'));
                    end
                end
                try
                    data(idx) = eval(sampleExpr);
                catch
                    data(idx) = 0;
                end
            end
        end
    end

    stitched.(do.name) = timeseries(data, commonTime);
    fprintf('  stitchCPSOutputs: %s computed (%d samples)\n', do.name, N);
end

fprintf('stitchCPSOutputs: %d derived outputs computed.\n', length(outputs));
end
