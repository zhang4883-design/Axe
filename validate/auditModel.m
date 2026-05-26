function [pass, report] = auditModel(mdl)
%AUDITMODEL Post-build audit — detects builder violations in a Simulink model.
%
%   [pass, report] = auditModel(mdl)
%
%   Scans a built model for signs of shortcut construction that bypasses
%   the xToSimV2 builder pipeline. Specifically checks for:
%     1. MATLAB Function blocks used as component implementations
%     2. Excessive use of Mux/Demux patterns (sign of manual build)
%     3. Missing InitFcn (parameters not managed properly)
%     4. Missing signal logging
%     5. Unnamed signals on key paths
%
%   This is a MANDATORY check in Stage E (validate). A model that fails
%   auditModel must be rebuilt using the correct builders.
%
%   Input:
%     mdl - string, name of loaded Simulink model
%
%   Output:
%     pass   - logical, true if model passes audit (no violations)
%     report - struct with:
%       .matlabFunctions   - cell array of MATLAB Function block paths
%       .muxDemuxCount     - number of Mux/Demux blocks (threshold: >4 is suspect)
%       .hasInitFcn        - logical, true if model has InitFcn callback
%       .violations        - cell array of violation descriptions
%       .score             - double [0,1], compliance score
%       .summary           - string, one-line summary
%
%   Example:
%     [pass, report] = auditModel('Boeing737');
%     if ~pass
%         fprintf('AUDIT FAILED — rebuild with proper builders:\n');
%         cellfun(@(s) fprintf('  %s\n', s), report.violations);
%     end
%
%   See also: validatePlan, executePlan, verifyArchitecture

%% Initialize
report = struct();
report.matlabFunctions = {};
report.muxDemuxCount = 0;
report.hasInitFcn = false;
report.violations = {};
report.score = 1.0;
report.summary = '';

fprintf('\n=== auditModel: Scanning "%s" ===\n', mdl);

if ~bdIsLoaded(mdl)
    try
        load_system(mdl);
    catch
        report.violations{end+1} = sprintf('Cannot load model "%s"', mdl);
        pass = false;
        report.score = 0;
        report.summary = 'FAIL — model not loadable';
        return;
    end
end

%% Check 1: MATLAB Function blocks
% These are acceptable ONLY for tightly-coupled nonlinear algebra that
% genuinely cannot be expressed with standard blocks or builders.
% Threshold: 0 is ideal, 1-2 is acceptable with justification, 3+ is a red flag.
mfBlocks = find_system(mdl, 'LookUnderMasks', 'all', 'FollowLinks', 'on', ...
    'MaskType', 'MATLAB Function');
% Also search by block type for MATLAB Function blocks
sfBlocks = find_system(mdl, 'LookUnderMasks', 'all', 'FollowLinks', 'on', ...
    'BlockType', 'SubSystem');

% Check which subsystems contain Stateflow EMCharts (MATLAB Function signature)
sf = sfroot();
emCharts = sf.find('-isa', 'Stateflow.EMChart');
for i = 1:numel(emCharts)
    chartPath = emCharts(i).Path;
    if startsWith(chartPath, mdl)
        report.matlabFunctions{end+1} = chartPath;
    end
end

nMF = numel(report.matlabFunctions);
fprintf('  MATLAB Function blocks: %d\n', nMF);
for i = 1:nMF
    fprintf('    [%d] %s\n', i, report.matlabFunctions{i});
end

if nMF == 0
    fprintf('    PASS — no MATLAB Function blocks (ideal)\n');
elseif nMF <= 2
    report.violations{end+1} = sprintf('WARN: %d MATLAB Function block(s) — justify each one. Did a builder exist?', nMF);
    report.score = report.score - 0.1 * nMF;
    fprintf('    WARN — %d found (acceptable only with justification)\n', nMF);
else
    report.violations{end+1} = sprintf('FAIL: %d MATLAB Function blocks — this is a builder bypass. Rebuild using odeBuilder/blocksetBuilder/stateflowBuilder.', nMF);
    report.score = report.score - 0.15 * nMF;
    fprintf('    FAIL — %d found (builder pipeline was bypassed)\n', nMF);
end

%% Check 2: Mux/Demux pattern (sign of "pack everything into one function")
muxBlocks = find_system(mdl, 'LookUnderMasks', 'all', 'BlockType', 'Mux');
demuxBlocks = find_system(mdl, 'LookUnderMasks', 'all', 'BlockType', 'Demux');
report.muxDemuxCount = numel(muxBlocks) + numel(demuxBlocks);

fprintf('  Mux/Demux blocks: %d (%d Mux, %d Demux)\n', ...
    report.muxDemuxCount, numel(muxBlocks), numel(demuxBlocks));

if report.muxDemuxCount > 6
    report.violations{end+1} = sprintf('WARN: %d Mux/Demux blocks — typical of manual Mux→MATLABFunction→Demux pattern. Proper builders produce clean signal-flow wiring.', report.muxDemuxCount);
    report.score = report.score - 0.05;
    fprintf('    WARN — excessive (>6), likely manual build pattern\n');
end

%% Check 3: InitFcn callback
initFcn = get_param(mdl, 'InitFcn');
report.hasInitFcn = ~isempty(strtrim(initFcn));
fprintf('  InitFcn: %s\n', string(report.hasInitFcn));

if ~report.hasInitFcn
    report.violations{end+1} = 'FAIL: No InitFcn — model parameters are not managed. Use writeInitFcn.';
    report.score = report.score - 0.15;
end

%% Check 4: Signal logging
hasLogging = false;
try
    loggedSignals = find_system(mdl, 'FindAll', 'on', 'Type', 'line', 'DataLogging', 'on');
    hasLogging = ~isempty(loggedSignals);
catch
    % Older approach: check if any outport has logging
end
fprintf('  Signal logging: %s\n', string(hasLogging));

if ~hasLogging
    report.violations{end+1} = 'WARN: No signal logging configured — use addSignalLogging';
    report.score = report.score - 0.05;
end

%% Check 5: Model built via builder (check for telltale signs)
% odeBuilder leaves behind: Constant blocks named after parameters,
% Integrator blocks named after states, AddBlock annotations
integratorBlocks = find_system(mdl, 'LookUnderMasks', 'all', 'BlockType', 'Integrator');
constantBlocks = find_system(mdl, 'LookUnderMasks', 'all', 'BlockType', 'Constant');
fprintf('  Integrators: %d, Constants: %d\n', numel(integratorBlocks), numel(constantBlocks));

% If there are MATLAB Functions but NO Integrators/Constants at the same level,
% it means the dynamics are hidden inside MATLAB Functions (very bad)
if nMF > 0 && numel(integratorBlocks) == 0
    report.violations{end+1} = 'FAIL: MATLAB Function blocks present but NO Integrator blocks — dynamics are hidden inside opaque code. Use odeBuilder to expose state as proper Simulink integrators.';
    report.score = report.score - 0.3;
end

%% Check 6: Persistent variables in MATLAB Functions (causes sample time issues)
nPersistent = 0;
for i = 1:numel(emCharts)
    chartPath = emCharts(i).Path;
    if startsWith(chartPath, mdl)
        script = emCharts(i).Script;
        if contains(script, 'persistent')
            nPersistent = nPersistent + 1;
            report.violations{end+1} = sprintf('WARN: "%s" uses persistent variables — causes discrete/continuous conflicts. Use Stateflow chart or blocksetBuilder PID instead.', chartPath);
        end
    end
end
if nPersistent > 0
    report.score = report.score - 0.1 * nPersistent;
    fprintf('  Persistent variables in MATLAB Functions: %d (causes sample time issues)\n', nPersistent);
end

%% Check 7: Compile warnings
% Run model update and capture any diagnostic warnings.
% These are reported in report.warnings for the LLM to triage:
% - Easy fixes (clear message, obvious resolution): LLM fixes immediately
% - Hard/ambiguous warnings: LLM ignores or reports to user
report.warnings = {};
lastwarn('');
try
    set_param(mdl, 'SimulationCommand', 'update');
    [warnMsg, warnId] = lastwarn;
    if ~isempty(warnMsg)
        % Strip HTML hyperlinks for clean text
        cleanMsg = regexprep(warnMsg, '<[^>]+>', '');
        report.warnings{end+1} = struct('id', warnId, 'message', cleanMsg);
    end
catch ME
    report.warnings{end+1} = struct('id', 'compile_error', 'message', ME.message);
end
fprintf('  Compile warnings: %d\n', numel(report.warnings));
for wi = 1:numel(report.warnings)
    fprintf('    [%s] %s\n', report.warnings{wi}.id, report.warnings{wi}.message);
end

%% Score and summary
report.score = max(0, report.score);
pass = report.score >= 0.7 && ~any(startsWith(report.violations, 'FAIL'));

if pass
    report.summary = sprintf('PASS (score: %.0f%%) — %d warning(s)', report.score*100, numel(report.violations));
else
    nFail = sum(startsWith(report.violations, 'FAIL'));
    report.summary = sprintf('FAIL (score: %.0f%%) — %d violation(s), %d fatal', ...
        report.score*100, numel(report.violations), nFail);
end

fprintf('\n  %s\n', report.summary);
if ~pass
    fprintf('  ACTION: Rebuild using proper builders (executePlan).\n');
    fprintf('  Do NOT proceed to validation with a failing audit.\n');
end
fprintf('\n');

end
