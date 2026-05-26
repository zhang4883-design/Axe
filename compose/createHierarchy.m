function nCreated = createHierarchy(mdl, c, m, cellEq, subsystems, varargin)
%CREATEHIERARCHY Create subsystems using the builder's computational graph.
%   nCreated = createHierarchy(mdl, c, m, cellEq, subsystems)
%   nCreated = createHierarchy(mdl, c, m, cellEq, subsystems, 'ExternalInputs', {'vds','we','TL'})
%
%   Uses the equation-to-block mapping from the builder's (odeBuilder)
%   computational graph to partition the flat model into subsystems.
%   No BFS tracing needed — the mapping is deterministic from the graph metadata.
%
%   Inputs:
%     mdl        — name of the open Simulink model (flat, already built by odeBuilder)
%     c          — computational graph object (1st output of odeBuilder)
%     m          — modelBuilder object (2nd output of odeBuilder)
%     cellEq     — cell array of equation strings (3rd output of odeBuilder)
%     subsystems — struct array defining the hierarchy:
%         .name      — subsystem name (e.g., 'FluxLinkages')
%         .equations — numeric array of equation indices (1-based, into cellEq)
%         .extras    — (optional) cell array of additional block names to include
%                      (e.g., ToWorkspace loggers: {'Save_wr_out'})
%
%   Name-Value pairs:
%     'ExternalInputs' — cell array of Constant block names that should NOT be
%                        absorbed into subsystems. These stay at top level so
%                        they can be replaced with source blocks (Step, Clock, etc.)
%                        or serve as system-level inputs visible in the diagram.
%
%   Algorithm:
%     1. For each equation, collect block handles via nodeListOfEq + nodeToBlock
%     2. Classify each block: integrator (owned by its dot-equation's group),
%        parameter constant (shared — stays at top level), or compute block
%     3. For each group: include owned integrators + exclusive compute blocks
%     4. Call createSubsystem, rename, rename Inport blocks to signal names
%
%   Integrator ownership: an integrator for state x is owned by the equation
%   that computes \dot{x}. Other equations that read x get it via an Inport.
%   This keeps each state inside its physical subsystem.
%
%   Returns the number of subsystems created.
%
%   Usage:
%     [c, m, cellEq] = odeBuilder(eqStr, mdlName, 'Params', params, 'IC', ics);
%     subs(1).name = 'FluxLinkages';
%     subs(1).equations = [1 2 3 4 5];
%     subs(2).name = 'MechanicalDynamics';
%     subs(2).equations = [6];
%     subs(2).extras = {'Save_wr_out'};
%     nCreated = createHierarchy(mdlName, c, m, cellEq, subs);

nCreated = 0;

% Parse optional arguments
p = inputParser;
p.addParameter('ExternalInputs', {}, @iscell);
p.parse(varargin{:});
externalInputs = p.Results.ExternalInputs;

% Validate model is loaded
try
    get_param(mdl, 'Handle');
catch
    builderConfig('warn', sprintf('Model %s is not loaded', mdl));
    return;
end

nEq = numel(cellEq);
nGroups = numel(subsystems);

% --- Step 0: Validate handles are not stale ---
% If the model was closed/reloaded after the build, all handles in m.nodeToBlock
% become invalid. Detect this early with a clear error instead of silently
% producing empty groups and falling through to "no top-level blocks remaining".
nTotal = m.nodeToBlock.Count;
nValid = 0;
vals = m.nodeToBlock.values;
for i = 1:min(nTotal, 20)  % spot-check first 20
    try
        get_param(vals{i}, 'Parent');
        nValid = nValid + 1;
    catch  % handle is stale (model was reloaded)
    end
end
if nValid == 0 && nTotal > 0
    error('createHierarchy:staleHandles', ...
        ['ALL block handles in m.nodeToBlock are stale (0/%d valid). ' ...
         'This happens when the model is closed/reloaded after the build. ' ...
         'The c/m variables are tied to a specific model load session. ' ...
         'Fix: do NOT close or reload the model between build and createHierarchy. ' ...
         'If you must reload, re-run [c,m,cellEq] = odeBuilder(...) on the loaded model.'], nTotal);
end

% --- Step 1: Build equation -> block handles mapping ---
% Validate handles: blocks may have been replaced after build (e.g., TL Constant -> Step)
eqHandles = cell(1, nEq);
nStale = 0;
for eq = 1:nEq
    nodes = c.nodeListOfEq{eq};
    handles = [];
    for n = 1:numel(nodes)
        if m.nodeToBlock.isKey(nodes(n))
            h = m.nodeToBlock(nodes(n));
            try
                get_param(h, 'Name');  % validates handle is still live
                handles(end+1) = h; %#ok<AGROW>
            catch
                nStale = nStale + 1;
            end
        end
    end
    eqHandles{eq} = unique(handles);
end
if nStale > 0
    fprintf('  WARNING: %d stale handles found (blocks deleted/replaced since the build)\n', nStale);
end

% --- Step 2: Build equation -> group mapping ---
eqToGroup = zeros(1, nEq);  % 0 = unassigned
for g = 1:nGroups
    for eq = subsystems(g).equations
        if eq >= 1 && eq <= nEq
            eqToGroup(eq) = g;
        end
    end
end

% --- Step 3: Identify integrators and their owning group ---
% An integrator for state x is owned by the equation that computes \dot{x}.
% Use m.varNode (state name -> block handle) for reliable lookup — nodeToBlock
% misses integrators for states that never appear on the RHS of other equations.
intOwner = containers.Map('KeyType', 'double', 'ValueType', 'double');  % handle -> group

for eq = 1:nEq
    if eqToGroup(eq) == 0, continue; end
    eqStr = strtrim(cellEq{eq});
    if startsWith(eqStr, '\dot{')
        tok = regexp(eqStr, '\\dot\{(\w+)\}', 'tokens', 'once');
        if ~isempty(tok)
            stateName = tok{1};
            if m.varNode.isKey(stateName)
                h = m.varNode(stateName);
                try
                    if strcmp(get_param(h, 'BlockType'), 'Integrator')
                        intOwner(h) = eqToGroup(eq);
                        fprintf('  Integrator %s -> %s (group %d)\n', ...
                            get_param(h, 'Name'), subsystems(eqToGroup(eq)).name, eqToGroup(eq));
                    end
                catch  % block handle invalid or deleted
                end
            end
        end
    end
end

fprintf('createHierarchy: %d integrators assigned to groups\n', intOwner.Count);

% --- Step 4: Classify blocks and build group handle sets ---
% For each group, collect:
%   - Owned integrators (from Step 3)
%   - Exclusive compute blocks (appear in only this group's equations)
%   - Multi-owner parameter Constants: INCLUDED in EVERY group that uses them
%     (they will be duplicated inside each subsystem after createSubsystem)
%   - Multi-owner non-parameter blocks (e.g., shared compute): stay at top level

% Count which groups each handle appears in
handleToGroups = containers.Map('KeyType', 'double', 'ValueType', 'any');
for g = 1:nGroups
    for eq = subsystems(g).equations
        if eq < 1 || eq > nEq, continue; end
        for h = eqHandles{eq}
            if handleToGroups.isKey(h)
                handleToGroups(h) = unique([handleToGroups(h), g]);
            else
                handleToGroups(h) = g;
            end
        end
    end
end

% Identify multi-owner parameter Constants — these get duplicated, not shared.
% A "parameter Constant" is a Constant block whose Name is NOT auto-generated
% (i.e., not 'constant', 'constant1', etc.) — it reads a workspace variable.
% EXCEPTION: Constants in externalInputs stay at top level (not duplicated).
multiOwnerParams = containers.Map('KeyType', 'double', 'ValueType', 'any');
multiOwnerNames = containers.Map('KeyType', 'double', 'ValueType', 'char');
allHandleKeys = handleToGroups.keys;
for i = 1:numel(allHandleKeys)
    h = allHandleKeys{i};
    groups = handleToGroups(h);
    if numel(groups) > 1
        try
            btype = get_param(h, 'BlockType');
            bname = get_param(h, 'Name');
            if strcmp(btype, 'Constant') && isempty(regexp(bname, '^constant\d*$', 'once'))
                % Skip if this is an external input — it stays at top level
                % odeBuilder names these with 'u_' prefix (e.g., 'u_vds')
                if ~isempty(externalInputs) && ...
                        (ismember(bname, externalInputs) || ...
                         ismember(regexprep(bname, '^u_', ''), externalInputs))
                    continue;
                end
                % Named parameter Constant used by multiple groups — duplicate it
                multiOwnerParams(h) = groups;
                multiOwnerNames(h) = bname;  % cache name before createSubsystem moves block
            end
        catch  % handle may be stale
        end
    end
end
if multiOwnerParams.Count > 0
    fprintf('  %d multi-owner parameter Constants will be duplicated into subsystems:\n', multiOwnerParams.Count);
    paramKeys = multiOwnerParams.keys;
    for i = 1:numel(paramKeys)
        fprintf('    %s -> groups %s\n', get_param(paramKeys{i}, 'Name'), mat2str(multiOwnerParams(paramKeys{i})));
    end
end

% --- Step 4b: Detect bidirectional algebraic coupling ---
% Algebraic equations that consume integrator outputs from multiple groups
% create bidirectional port dependencies. Warn the user so they can split
% such equations into their own subsystem.
fprintf('\n--- Step 4b: Bidirectional coupling check ---\n');
nBidir = 0;
for eq = 1:nEq
    if eqToGroup(eq) == 0, continue; end
    eqStr = strtrim(cellEq{eq});
    if startsWith(eqStr, '\dot{'), continue; end  % skip ODEs — they naturally read other states

    % This is an algebraic equation — check which groups own the integrators
    % that feed this equation's blocks
    inputGroups = [];
    for h = eqHandles{eq}
        try
            btype = get_param(h, 'BlockType');
        catch
            continue;
        end
        % Skip constants and the block itself — look for signal sources
        if strcmp(btype, 'Integrator')
            % This integrator is a source — find which group owns it
            if intOwner.isKey(h)
                inputGroups(end+1) = intOwner(h); %#ok<AGROW>
            end
        end
    end

    % Also trace line-level inputs: find integrators connected upstream
    for h = eqHandles{eq}
        try
            ph = get_param(h, 'PortHandles');
        catch
            continue;
        end
        for ip = 1:numel(ph.Inport)
            lh = get_param(ph.Inport(ip), 'Line');
            if lh == -1, continue; end
            srcH = get_param(lh, 'SrcPortHandle');
            if srcH == -1, continue; end
            srcBlkH = get_param(get_param(srcH, 'Parent'), 'Handle');
            try
                if strcmp(get_param(srcBlkH, 'BlockType'), 'Integrator') && intOwner.isKey(srcBlkH)
                    inputGroups(end+1) = intOwner(srcBlkH); %#ok<AGROW>
                end
            catch
            end
        end
    end

    sourceGroups = unique(inputGroups);
    % Bidirectional = algebraic eq in group A reads states owned by group B (and B ~= A)
    otherGroups = sourceGroups(sourceGroups ~= eqToGroup(eq));
    if ~isempty(otherGroups)
        nBidir = nBidir + 1;
        fprintf('  WARNING: algebraic eq %d "%s" (in %s) reads states from: %s\n', ...
            eq, eqStr, subsystems(eqToGroup(eq)).name, ...
            strjoin(arrayfun(@(g) subsystems(g).name, otherGroups, 'Uni', false), ', '));
        fprintf('           This creates bidirectional ports. Consider a separate subsystem.\n');
    end
end
if nBidir == 0
    fprintf('  No bidirectional algebraic coupling detected.\n');
else
    fprintf('  %d algebraic equation(s) create bidirectional coupling.\n', nBidir);
    fprintf('  Proceeding anyway — cleanupHierarchy will preserve cross-subsystem wires.\n');
end

groupHandles = cell(1, nGroups);
for g = 1:nGroups
    handles = [];

    % Include compute blocks from equations
    for eq = subsystems(g).equations
        if eq < 1 || eq > nEq, continue; end
        for h = eqHandles{eq}
            % Skip external input Constants — they stay at top level
            % odeBuilder names these with a 'u_' prefix (e.g., 'u_vds' for input 'vds')
            if ~isempty(externalInputs)
                try
                    if strcmp(get_param(h, 'BlockType'), 'Constant')
                        bname = get_param(h, 'Name');
                        if ismember(bname, externalInputs) || ...
                           ismember(regexprep(bname, '^u_', ''), externalInputs)
                            continue;
                        end
                    end
                catch
                end
            end

            groups = handleToGroups(h);

            if numel(groups) == 1
                % Exclusive to this group — always include
                handles(end+1) = h; %#ok<AGROW>
            elseif intOwner.isKey(h) && intOwner(h) == g
                % Shared integrator, but owned by this group
                handles(end+1) = h; %#ok<AGROW>
            elseif multiOwnerParams.isKey(h)
                % Multi-owner parameter Constant — include (will be duplicated)
                % Only include in FIRST group to avoid createSubsystem overlap.
                % Other groups get a fresh copy added after subsystem creation.
                if groups(1) == g
                    handles(end+1) = h; %#ok<AGROW>
                end
            elseif groups(1) == g
                % Shared compute block — assign to producing (first) group.
                % Other groups read its output via cross-subsystem wiring.
                handles(end+1) = h; %#ok<AGROW>
            end
        end
    end

    % Include owned integrators that weren't in eqHandles (e.g., thetae
    % whose integrator handle is not in nodeToBlock but is in varNode)
    intKeys = intOwner.keys;
    for i = 1:numel(intKeys)
        h = intKeys{i};
        if intOwner(h) == g && ~ismember(h, handles)
            handles(end+1) = h; %#ok<AGROW>
        end
    end

    % Add extra blocks (ToWorkspace loggers, etc.)
    if isfield(subsystems(g), 'extras') && ~isempty(subsystems(g).extras)
        for i = 1:numel(subsystems(g).extras)
            blkPath = [mdl '/' subsystems(g).extras{i}];
            try
                handles(end+1) = get_param(blkPath, 'Handle'); %#ok<AGROW>
            catch
                builderConfig('warn', sprintf('extra block not found: %s', blkPath));
            end
        end
    end

    groupHandles{g} = unique(handles);
    fprintf('  %s: %d blocks (%d equations)\n', subsystems(g).name, ...
        numel(groupHandles{g}), numel(subsystems(g).equations));
end

% --- Step 5: Create subsystems ---
% Order: create subsystems that OWN integrators first, then subsystems that
% READ them. This prevents createSubsystem from pulling integrators into
% reader subsystems (it can absorb connected blocks between selected handles).
ownedIntCounts = zeros(1, nGroups);
for g = 1:nGroups
    intKeys = intOwner.keys;
    for i = 1:numel(intKeys)
        if intOwner(intKeys{i}) == g
            ownedIntCounts(g) = ownedIntCounts(g) + 1;
        end
    end
end
% Create groups with FEWER owned integrators first. A group with 1 owned
% integrator (e.g., MechanicalDynamics owning wr1) must be created before
% a group with 5 (e.g., FluxLinkages), because createSubsystem absorbs
% connected blocks — if FluxLinkages goes first, it pulls in wr1 since
% wr1's output feeds flux compute blocks. Once wr1 is inside Mechanical,
% it's no longer at the top level and can't be absorbed.
[~, createOrder] = sort(ownedIntCounts, 'ascend');

for gi = 1:nGroups
    g = createOrder(gi);
    if isempty(groupHandles{g})
        builderConfig('warn', sprintf('%s has no blocks, skipping', subsystems(g).name));
        continue;
    end

    % Re-validate: keep only handles still at top level
    validHandles = [];
    for hi = 1:numel(groupHandles{g})
        h = groupHandles{g}(hi);
        try
            parentPath = get_param(h, 'Parent');
            if strcmp(parentPath, mdl)
                validHandles(end+1) = h; %#ok<AGROW>
            end
        catch
            % Handle became invalid — skip
        end
    end
    if isempty(validHandles)
        builderConfig('warn', sprintf('%s has no top-level blocks remaining, skipping', subsystems(g).name));
        continue;
    end
    if numel(validHandles) < numel(groupHandles{g})
        fprintf('  %s: %d/%d blocks still at top level (others absorbed by earlier subsystems)\n', ...
            subsystems(g).name, numel(validHandles), numel(groupHandles{g}));
    end

    try
        Simulink.BlockDiagram.createSubsystem(validHandles);

        % Find the newly created 'Subsystem' and rename it
        newSubs = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');
        renamed = false;
        for i = 1:numel(newSubs)
            sname = get_param(newSubs{i}, 'Name');
            if startsWith(sname, 'Subsystem')
                set_param(newSubs{i}, 'Name', subsystems(g).name);
                renamed = true;
                break;
            end
        end

        if ~renamed
            builderConfig('warn', sprintf('could not find Subsystem to rename for %s', subsystems(g).name));
        end

        nCreated = nCreated + 1;
        fprintf('  Created: %s\n', subsystems(g).name);
    catch ME
        builderConfig('warn', sprintf('failed to create %s: %s', subsystems(g).name, ME.message));
    end
end

% --- Step 6: Duplicate multi-owner parameter Constants into subsystems ---
% For each multi-owner parameter Constant, add a copy inside every subsystem
% that uses it (except the one that already absorbed the original in Step 5).
% This eliminates top-level parameter wires and reduces Inport count.
if multiOwnerParams.Count > 0
    fprintf('  Duplicating %d multi-owner parameter Constants into subsystems...\n', multiOwnerParams.Count);
    paramKeys = multiOwnerParams.keys;
    for i = 1:numel(paramKeys)
        h = paramKeys{i};
        groups = multiOwnerParams(h);

        % Find which subsystem got the original (the first group)
        origGroup = groups(1);
        % Use cached name (handle may be invalid after createSubsystem)
        if multiOwnerNames.isKey(h)
            paramName = multiOwnerNames(h);
        else
            try
                paramName = get_param(h, 'Name');
            catch
                continue;  % Can't recover name — skip
            end
        end
        if isempty(paramName), continue; end

        % For each OTHER group that uses this parameter, add a Constant inside
        for gi = 2:numel(groups)
            g = groups(gi);
            subPath = [mdl '/' subsystems(g).name];
            newBlkPath = [subPath '/' paramName];

            % Check if it already exists inside (e.g., absorbed by createSubsystem)
            if ~isempty(find_system(subPath, 'SearchDepth', 1, 'Name', paramName))
                continue;
            end

            try
                add_block('built-in/Constant', newBlkPath, ...
                    'Value', paramName, 'Position', [20, 20+40*(gi-1), 70, 40+40*(gi-1)]);

                % Find the Inport that was created for this parameter and rewire
                inports = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Inport');
                for ip = 1:numel(inports)
                    ipName = get_param(inports{ip}, 'Name');
                    if strcmp(ipName, paramName)
                        % Get line from this Inport's outport
                        ipPH = get_param(inports{ip}, 'PortHandles');
                        ipLine = get_param(ipPH.Outport(1), 'Line');
                        if ipLine ~= -1
                            dstPorts = get_param(ipLine, 'DstPortHandle');
                            delete_line(ipLine);
                            % Connect new Constant to same destinations
                            newPH = get_param(newBlkPath, 'PortHandles');
                            for dp = 1:numel(dstPorts)
                                if dstPorts(dp) ~= -1
                                    try
                                        add_line(subPath, newPH.Outport(1), dstPorts(dp));
                                    catch ME
                                        builderConfig('warn', sprintf('add_line failed in %s: %s', subPath, ME.message));
                                    end
                                end
                            end
                        end
                        % Delete the Inport block
                        delete_block(inports{ip});
                        fprintf('    %s: replaced Inport with internal Constant in %s\n', paramName, subsystems(g).name);
                        break;
                    end
                end
            catch ME2
                fprintf('    WARNING: could not duplicate %s into %s: %s\n', paramName, subsystems(g).name, ME2.message);
            end
        end
    end

    % Also delete any top-level Constant blocks that are now orphaned
    % (they were the original multi-owner Constants, now inside first group)
    topConsts = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Constant');
    for i = 1:numel(topConsts)
        cName = get_param(topConsts{i}, 'Name');
        if isempty(regexp(cName, '^constant\d*$', 'once'))
            % Named constant at top level — check if all its output lines are disconnected
            cPH = get_param(topConsts{i}, 'PortHandles');
            if ~isempty(cPH.Outport)
                cLine = get_param(cPH.Outport(1), 'Line');
                if cLine == -1
                    % Disconnected — safe to delete
                    delete_block(topConsts{i});
                    fprintf('    Removed orphaned top-level Constant: %s\n', cName);
                end
            end
        end
    end
end

% --- Steps 7-9 (dedup, remove unused, renumber, arrange) ---
% Handled by cleanupHierarchy after this function returns.
% createHierarchy only partitions; cleanupHierarchy does all post-partition
% cleanup including algebraic Outport protection.

fprintf('createHierarchy: created %d/%d subsystems\n', nCreated, nGroups);
fprintf('  Run cleanupHierarchy(mdl) next for port cleanup and layout.\n');

end
