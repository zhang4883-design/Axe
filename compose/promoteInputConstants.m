function nPromoted = promoteInputConstants(mdl, names, opts)
%PROMOTEINPUTCONSTANTS Move input Constants from subsystems to top level.
%   nPromoted = promoteInputConstants(mdl, names)
%   nPromoted = promoteInputConstants(mdl, names, opts)
%
%   After createHierarchy + cleanupHierarchy, all named Constants end up
%   inside subsystems — both parameters and inputs. This function takes
%   the INPUT variable names (the u vector) and promotes them to top-level
%   visible blocks, making them explicit on the diagram while keeping the
%   model self-contained (press Play works).
%
%   Classification (determined by LLM in Phase 4-5 from equation structure):
%     Given xdot = f(x, u, p), y = g(x, u, p):
%       x = states:     have \dot{x} — own integrators (stay in subsystem)
%       p = parameters: properties OF the system (mass, resistance, gain)
%       u = inputs:     signals APPLIED TO the system (voltage, torque,
%                       disturbances, commands, references)
%
%   The distinction between p and u is SEMANTIC, not numeric:
%     - Parameters may be large or small, but describe the system itself
%     - Inputs may be nonzero (Vi=460V, TL=100Nm) — they're what the paper
%       applies in simulation scenarios
%   The authoritative source is spec.inputs (set by the LLM from equation
%   structure). Do NOT rely on workspace values to guess.
%
%   Inputs:
%     mdl   — name of the open Simulink model (hierarchical)
%     names — cell array of input variable names to promote (REQUIRED)
%             From spec:  {spec.inputs.name}
%             Manual:     {'TL', 'Vi', 'Xdist', 'Ydist', 'Ndist'}
%             Matched against the Constant block's VALUE field inside subsystems.
%     opts  — (optional) struct:
%       .srcW    — top-level block width (default: 50)
%       .srcH    — top-level block height (default: 20)
%       .gap     — gap from subsystem (default: 30)
%
%   Algorithm:
%     For each name in the input list:
%       1. Find Constant blocks inside subsystems whose Value == name
%       2. Replace the internal Constant with an Inport (preserving wiring)
%       3. Create a top-level Constant (Value = name) if not already present
%       4. Wire top-level Constant → subsystem Inport
%     Same variable in multiple subsystems → one top-level block, branched lines.
%
%   Handles:
%     - Already at top level (skips — nothing to promote)
%     - Fan-out: internal Constant feeding multiple blocks (all rewired)
%     - Multi-subsystem: same variable in 2+ subsystems (one source, branched)
%     - Not found in any subsystem (warning, skip)
%
%   Usage:
%     % From spec (use this in pipeline — Phase 11 or after Phase 8):
%     promoteInputConstants(mdl, {spec.inputs.name});
%
%     % Manual:
%     promoteInputConstants(mdl, {'TL', 'Vi', 'Xdist'});
%
%   Pipeline integration (after cleanupHierarchy, before layoutSignalFlow):
%     cleanupHierarchy(mdl);
%     promoteInputConstants(mdl, {spec.inputs.name});
%     layoutSignalFlow(mdl, chain, sources);

nPromoted = 0;

if nargin < 2 || isempty(names)
    fprintf('promoteInputConstants: names required (use {spec.inputs.name}).\n');
    return;
end
if nargin < 3, opts = struct(); end
if ~isfield(opts, 'srcW'), opts.srcW = 50; end
if ~isfield(opts, 'srcH'), opts.srcH = 20; end
if ~isfield(opts, 'gap'), opts.gap = 30; end

% Validate model is loaded
try
    get_param(mdl, 'Handle');
catch
    builderConfig('warn', sprintf('Model %s is not loaded', mdl));
    return;
end

% Normalize names input
if ischar(names), names = {names}; end
if isstring(names), names = cellstr(names); end

% Get all subsystems at top level
allSubs = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');
if isempty(allSubs)
    fprintf('promoteInputConstants: no subsystems found, nothing to do.\n');
    return;
end

fprintf('promoteInputConstants: promoting %d input(s) in %s\n', numel(names), mdl);

% Track top-level blocks created (for fan-out: same var in multiple subsystems)
createdTopLevel = containers.Map('KeyType', 'char', 'ValueType', 'char');

for ni = 1:numel(names)
    varName = names{ni};

    % Skip if already at top level
    if isAlreadyTopLevel(mdl, varName)
        fprintf('  %s: already at top level, skip.\n', varName);
        continue;
    end

    % Scan all subsystems for Constants with Value == varName
    promoted = false;
    for si = 1:numel(allSubs)
        subPath = allSubs{si};
        subName = get_param(subPath, 'Name');

        innerConsts = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Constant');
        for ic = 1:numel(innerConsts)
            constPath = innerConsts{ic};
            if ~strcmp(get_param(constPath, 'Value'), varName), continue; end

            fprintf('  %s: promoting from %s\n', varName, subName);

            % Get position and downstream connections
            constPos = get_param(constPath, 'Position');
            constPH = get_param(constPath, 'PortHandles');
            if isempty(constPH.Outport), continue; end

            dstHandles = [];
            outLine = get_param(constPH.Outport(1), 'Line');
            if outLine ~= -1
                dstHandles = get_param(outLine, 'DstPortHandle');
                delete_line(outLine);
            end

            % Replace Constant with Inport
            delete_block(constPath);
            inportName = varName;
            inportPath = [subPath '/' inportName];
            existingInp = find_system(subPath, 'SearchDepth', 1, ...
                'BlockType', 'Inport', 'Name', inportName);
            if ~isempty(existingInp)
                inportPath = existingInp{1};
            else
                add_block('built-in/Inport', inportPath, 'Position', constPos);
            end

            % Rewire to same destinations
            inpPH = get_param(inportPath, 'PortHandles');
            for d = 1:numel(dstHandles)
                if dstHandles(d) ~= -1
                    try
                        add_line(subPath, inpPH.Outport(1), dstHandles(d));
                    catch; end
                end
            end

            % Renumber all Inports sequentially
            allInports = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Inport');
            for ri = 1:numel(allInports)
                set_param(allInports{ri}, 'Port', num2str(ri));
            end

            % Create or reuse top-level Constant
            if ~createdTopLevel.isKey(varName)
                topBlkPath = createTopLevelSource(mdl, varName, subPath, opts);
                createdTopLevel(varName) = topBlkPath;
            end

            % Wire top-level → subsystem Inport
            topBlkPath = createdTopLevel(varName);
            topPH = get_param(topBlkPath, 'PortHandles');
            subPH = get_param(subPath, 'PortHandles');
            newPortNum = str2double(get_param(inportPath, 'Port'));
            if newPortNum <= numel(subPH.Inport)
                try
                    add_line(mdl, topPH.Outport(1), subPH.Inport(newPortNum), ...
                        'autorouting', 'smart');
                catch; end
            end

            promoted = true;
            nPromoted = nPromoted + 1;
        end
    end

    if ~promoted
        fprintf('  %s: not found in any subsystem.\n', varName);
    end
end

fprintf('promoteInputConstants: done (%d promoted).\n', nPromoted);
end

% =========================================================================
function exists = isAlreadyTopLevel(mdl, varName)
%ISALREADYTOPLEVEL Check if a source block for this variable exists at top level.
exists = false;

% Check Constants by Value field
topConsts = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Constant');
for i = 1:numel(topConsts)
    if strcmp(get_param(topConsts{i}, 'Value'), varName)
        exists = true; return;
    end
end

% Check Steps by Name — match exact name or word-boundary pattern
% (e.g., 'TL' matches 'Step_TL' or 'TL_step' but NOT 'TLoad' or 'ATL')
topSteps = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Step');
for i = 1:numel(topSteps)
    nm = get_param(topSteps{i}, 'Name');
    if strcmp(nm, varName) || ~isempty(regexp(nm, ['(^|[_\W])' varName '($|[_\W])'], 'once'))
        exists = true; return;
    end
end

% Check FromWorkspace blocks
topFW = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'FromWorkspace');
for i = 1:numel(topFW)
    nm = get_param(topFW{i}, 'Name');
    if strcmp(nm, varName) || ~isempty(regexp(nm, ['(^|[_\W])' varName '($|[_\W])'], 'once'))
        exists = true; return;
    end
end
end

% =========================================================================
function topBlkPath = createTopLevelSource(mdl, varName, subPath, opts)
%CREATETOPLEVELSOURCE Add a top-level Constant block positioned left of subsystem.
topBlkName = [varName '_in'];
topBlkPath = [mdl '/' topBlkName];

% Avoid name collision
suffix = 0;
while true
    try
        get_param(topBlkPath, 'Handle');
        suffix = suffix + 1;
        topBlkName = sprintf('%s_in%d', varName, suffix);
        topBlkPath = [mdl '/' topBlkName];
    catch
        break;
    end
end

subPos = get_param(subPath, 'Position');
srcX = subPos(1) - opts.srcW - opts.gap;
srcY = (subPos(2) + subPos(4))/2 - opts.srcH/2;
add_block('simulink/Sources/Constant', topBlkPath, ...
    'Value', varName, ...
    'Position', [srcX, srcY, srcX+opts.srcW, srcY+opts.srcH]);
fprintf('    Created: %s\n', topBlkName);
end
