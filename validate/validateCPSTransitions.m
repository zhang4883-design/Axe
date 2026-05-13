function results = validateCPSTransitions(mdl, simOut)
%VALIDATECPSTRANSITIONS  Verify energy/continuity at CPS mode transitions.
%   results = validateCPSTransitions(mdl, simOut)
%
%   Checks transition verification specs stored in model UserData by
%   odeBuilder_cps. For each transition with a .verify field, evaluates
%   the source and destination expressions at the transition instant and
%   compares them within tolerance.
%
%   Inputs:
%     mdl    - model name (must have UserData.cps_transition_verify)
%     simOut - Simulink.SimulationOutput from sim(mdl)
%
%   Output:
%     results - struct array with fields:
%       .source       - source mode name
%       .destination  - destination mode name
%       .type         - 'energy' or 'continuity'
%       .source_val   - evaluated source expression at transition
%       .dest_val     - evaluated destination expression at transition
%       .error        - relative error
%       .tolerance    - specified tolerance
%       .status       - 'PASS' or 'FAIL'
%
%   Usage:
%     simOut = sim('pole_vaulter');
%     results = validateCPSTransitions('pole_vaulter', simOut);
%     for i = 1:numel(results)
%         fprintf('%s->%s (%s): %s (error=%.4f%%)\n', ...
%             results(i).source, results(i).destination, ...
%             results(i).type, results(i).status, results(i).error*100);
%     end

results = struct('source',{},'destination',{},'type',{},...
    'source_val',{},'dest_val',{},'error',{},'tolerance',{},'status',{});

% Retrieve verification specs from base workspace (stored by odeBuilder_cps)
try
    cps_vs = evalin('base', 'cps_verify_specs');
    verifySpecs = cps_vs.transitions;
    modeNames = cps_vs.modes;
catch
    fprintf('validateCPSTransitions: no verify specs in workspace (cps_verify_specs).\n');
    return;
end

% Get mode_id timeseries to find transition instants
try
    mode_id = evalin('base', 'mode_id_log');
catch
    % Try simOut.logsout
    try
        mode_id = simOut.logsout.get('mode_id').Values;
    catch
        fprintf('validateCPSTransitions: cannot find mode_id_log. Run with disjoint topology.\n');
        return;
    end
end

t = mode_id.Time;
mid = mode_id.Data;

% Find transition instants (where mode_id changes)
transitionIdx = find(diff(mid) ~= 0);

for k = 1:numel(verifySpecs)
    vs = verifySpecs(k);
    srcModeId = find(strcmp(modeNames, vs.source));
    dstModeId = find(strcmp(modeNames, vs.destination));

    if isempty(srcModeId) || isempty(dstModeId)
        continue;
    end

    % Find the transition instant where mode changes from src to dst
    for tIdx = 1:length(transitionIdx)
        idx = transitionIdx(tIdx);
        if mid(idx) == srcModeId && mid(idx+1) == dstModeId
            % Found the transition. For source expression, use the last sample
            % where the source mode was fully active (idx-1 if same time exists
            % at idx due to Stateflow zero-crossing duplicate samples).
            % For destination, use the first sample in the new mode (idx+1).
            srcSampleIdx = idx;
            % If there's a prior sample at the same time or just before with
            % the same mode, prefer it (avoids post-reset values at t=tTransition)
            if idx > 1 && mid(idx-1) == srcModeId
                srcSampleIdx = idx - 1;
            end
            tBefore = t(srcSampleIdx);
            tAfter = t(idx+1);

            % Get all state values at these sample indices from workspace logs
            srcVal = eval_expr_at_index(vs.source_expr, srcSampleIdx, modeNames);
            dstVal = eval_expr_at_index(vs.dest_expr, idx+1, modeNames);

            if ~isnan(srcVal) && ~isnan(dstVal)
                if abs(srcVal) > eps
                    relErr = abs(dstVal - srcVal) / abs(srcVal);
                else
                    relErr = abs(dstVal - srcVal);
                end

                r.source = vs.source;
                r.destination = vs.destination;
                r.type = vs.type;
                r.source_val = srcVal;
                r.dest_val = dstVal;
                r.error = relErr;
                r.tolerance = vs.tolerance;
                if relErr <= vs.tolerance
                    r.status = 'PASS';
                else
                    r.status = 'FAIL';
                end
                results(end+1) = r; %#ok<AGROW>

                fprintf('  %s->%s (%s): src=%.4g, dst=%.4g, err=%.2f%% [%s]\n', ...
                    vs.source, vs.destination, vs.type, srcVal, dstVal, relErr*100, r.status);
            end
            break;
        end
    end
end

if isempty(results)
    fprintf('validateCPSTransitions: no transitions matched verify specs.\n');
end
end

function val = eval_expr_at_index(expr, sampleIdx, modeNames)
%EVAL_EXPR_AT_INDEX  Evaluate expression using logged timeseries at a sample index.
%   Uses direct index lookup (not interpolation) to avoid ambiguity with
%   duplicate timestamps at Stateflow zero-crossing events.
    val = NaN;

    % Find all Mode.state references (mode names start with a letter)
    tokens = regexp(expr, '([A-Za-z_]\w*)\.([A-Za-z_]\w*)', 'tokens');
    evalExpr = expr;

    for i = 1:length(tokens)
        modeName = tokens{i}{1};
        stateName = tokens{i}{2};

        % Get the logged timeseries from base workspace
        logName = [stateName '_log'];
        try
            ts = evalin('base', logName);
            % Direct index lookup (no interpolation ambiguity)
            stateVal = ts.Data(sampleIdx);
            % Replace in expression
            evalExpr = strrep(evalExpr, [modeName '.' stateName], num2str(stateVal, '%.10g'));
        catch
            return;  % Can't find data, return NaN
        end
    end

    % Replace any remaining parameter names with workspace values
    remainingIds = regexp(evalExpr, '(?<!\w)([A-Za-z_]\w*)(?!\w)', 'tokens');
    for i = 1:length(remainingIds)
        sym = remainingIds{i}{1};
        if ismember(sym, modeNames), continue; end
        try
            pVal = evalin('base', sym);
            if isnumeric(pVal) && isscalar(pVal)
                evalExpr = regexprep(evalExpr, ['(?<!\w)' sym '(?!\w)'], num2str(pVal, '%.10g'));
            end
        catch
            % Not a parameter, might be a function (sin, cos, etc.) - leave it
        end
    end

    try
        val = eval(evalExpr);
    catch
        val = NaN;
    end
end
