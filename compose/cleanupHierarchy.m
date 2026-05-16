function cleanupHierarchy(mdl)
%CLEANUPHIERARCHY Run all post-createHierarchy cleanup in one call.
%   cleanupHierarchy(mdl)
%
%   Batches Phase 11c-fix through 11i into a single MATLAB call to
%   eliminate per-step MCP overhead. Runs these steps in order:
%
%     1. Deduplicate Inports (same external source -> merge)
%     2. Internalize self-feedback (subsystem output looping back as input)
%     3. Remove unused Outports (no downstream consumer at parent level)
%     4. Renumber Inport/Outport blocks sequentially
%        (Physical signal naming is LLM-driven in Phase 11c-name)
%     6. arrangeSystem inside each subsystem (NOT top level)
%
%   Does NOT do:
%     - Cross-subsystem algebraic wiring (Te, ids, iqs) — do after this
%     - Top-level layout (use layoutSignalFlow after this)
%     - Add Phase 8 programmatic blocks — do after this
%
%   Inputs:
%     mdl — name of the open Simulink model (hierarchical, after createHierarchy)
%
%   Usage:
%     nCreated = createHierarchy(mdl, c, m, cellEq, subs);
%     cleanupHierarchy(mdl);
%     % Then: wire cross-subsystem algebraic outputs
%     % Then: add Phase 8 blocks
%     % Then: layoutSignalFlow
%     save_system(mdl);

fprintf('cleanupHierarchy: starting on %s\n', mdl);

% Validate model is loaded
try
    get_param(mdl, 'Handle');
catch
    builderConfig('warn', sprintf('Model %s is not loaded', mdl));
    return;
end

allSubs = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');
nSubs = numel(allSubs);
if nSubs == 0
    builderConfig('warn', sprintf('No subsystems found in %s — nothing to clean', mdl));
    return;
end
fprintf('  Found %d subsystems\n', nSubs);

% --- Step 1: Deduplicate Inports ---
fprintf('\n--- Step 1: Deduplicate Inports ---\n');
totalDedup = 0;
for s = 1:nSubs
    subName = get_param(allSubs{s}, 'Name');
    nMerged = deduplicateInports(mdl, subName);
    totalDedup = totalDedup + nMerged;
end
fprintf('  Total duplicates removed: %d\n', totalDedup);

% --- Step 2: Internalize self-feedback ---
fprintf('\n--- Step 2: Internalize self-feedback ---\n');
totalInternalized = 0;
% Re-fetch subsystem list (port counts may have changed)
allSubs = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');
for s = 1:numel(allSubs)
    subName = get_param(allSubs{s}, 'Name');
    nFixed = internalizeSubsystemFeedback(mdl, subName);
    totalInternalized = totalInternalized + nFixed;
end
fprintf('  Total self-feedback internalized: %d\n', totalInternalized);

% --- Step 3: Remove unused Outports ---
fprintf('\n--- Step 3: Remove unused Outports ---\n');
allSubs = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');
totalRemoved = 0;
for s = 1:numel(allSubs)
    subPath = allSubs{s};
    subName = get_param(subPath, 'Name');
    subPH = get_param(subPath, 'PortHandles');
    outBlks = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Outport');

    % Build map: port number -> Outport block path
    outBlkByPort = containers.Map('KeyType', 'double', 'ValueType', 'char');
    for ob = 1:numel(outBlks)
        pn = str2double(get_param(outBlks{ob}, 'Port'));
        outBlkByPort(pn) = outBlks{ob};
    end

    % Build set of algebraic output names: top-level Outport blocks ending
    % in 'out' (e.g., Teout, idsout) indicate algebraic variables that may
    % need cross-subsystem wiring in the next step. Protect their subsystem
    % Outports from premature deletion.
    topOutBlks = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Outport');
    algNames = {};
    for to = 1:numel(topOutBlks)
        toName = get_param(topOutBlks{to}, 'Name');
        if endsWith(toName, 'out')
            algNames{end+1} = toName(1:end-3); %#ok<AGROW>
        end
    end

    for oi = numel(subPH.Outport):-1:1
        lh = get_param(subPH.Outport(oi), 'Line');
        used = false;
        if lh ~= -1
            dp = get_param(lh, 'DstPortHandle');
            if ~isempty(dp) && any(dp ~= -1), used = true; end
        end
        if ~used && outBlkByPort.isKey(oi)
            obPath = outBlkByPort(oi);
            outName = get_param(obPath, 'Name');

            % Protect algebraic outputs — they get wired in the next step
            isAlgebraic = false;
            for a = 1:numel(algNames)
                if strcmpi(outName, algNames{a}) || ...
                        contains(lower(outName), lower(algNames{a}))
                    isAlgebraic = true;
                    break;
                end
            end
            if isAlgebraic
                fprintf('  Kept Outport (algebraic, pending wiring): %s/%s\n', subName, outName);
                continue;
            end

            % Protect cross-subsystem outputs: if any destination is
            % another SubSystem, this Outport carries a physical signal
            % between subsystems and must not be removed. The line may
            % appear "unused" (DstPortHandle == -1) if the destination
            % subsystem's Inport was just deleted by Step 2
            % (internalizeSubsystemFeedback).  Re-check by scanning all
            % lines from this subsystem's external outport to see if any
            % OTHER subsystem lists it as an Inport source.
            isCrossSubsystem = false;
            if lh ~= -1
                dp = get_param(lh, 'DstPortHandle');
                for dpi = 1:numel(dp)
                    if dp(dpi) ~= -1
                        dstBlkH = get_param(dp(dpi), 'Parent');
                        dstBlkType = get_param(dstBlkH, 'BlockType');
                        if strcmp(dstBlkType, 'SubSystem')
                            isCrossSubsystem = true;
                            break;
                        end
                    end
                end
            end
            if ~isCrossSubsystem
                % Fallback: check if any other subsystem has an Inport
                % whose external line originates from this subsystem and
                % port.  This catches cases where the line object exists
                % but DstPortHandle returned -1 (stale after Step 2).
                otherSubs = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');
                for os = 1:numel(otherSubs)
                    if strcmp(get_param(otherSubs{os}, 'Name'), subName)
                        continue;  % skip self
                    end
                    osPH = get_param(otherSubs{os}, 'PortHandles');
                    for ip = 1:numel(osPH.Inport)
                        ipLine = get_param(osPH.Inport(ip), 'Line');
                        if ipLine == -1, continue; end
                        ipSrcH = get_param(ipLine, 'SrcPortHandle');
                        if ipSrcH == -1, continue; end
                        ipSrcBlk = get_param(ipSrcH, 'Parent');
                        ipSrcPort = get_param(ipSrcH, 'PortNumber');
                        parts = strsplit(ipSrcBlk, '/');
                        if strcmp(parts{end}, subName) && ipSrcPort == oi
                            isCrossSubsystem = true;
                            break;
                        end
                    end
                    if isCrossSubsystem, break; end
                end
            end
            if isCrossSubsystem
                fprintf('  Kept Outport (cross-subsystem consumer): %s/%s\n', subName, outName);
                continue;
            end

            if lh ~= -1
                try delete_line(lh); catch; end
            end
            opPH = get_param(obPath, 'PortHandles');
            intLine = get_param(opPH.Inport(1), 'Line');
            if intLine ~= -1
                try delete_line(intLine); catch; end
            end
            delete_block(obPath);
            totalRemoved = totalRemoved + 1;
            fprintf('  Removed unused Outport: %s/%s\n', subName, outName);
        end
    end
end
fprintf('  Total unused Outports removed: %d\n', totalRemoved);

% --- Step 4: Rename ports ---
% REMOVED: renameSubsystemPorts cannot determine physical signal names from
% block topology alone (auto-generated names like frac2, *25 are opaque).
% Port naming is now done by the LLM after cleanupHierarchy, using the
% (x, u, y, p) decomposition from the spec JSON.
fprintf('\n--- Step 4: Rename ports — SKIPPED (LLM-driven) ---\n');

% --- Step 5: Renumber ports sequentially ---
fprintf('\n--- Step 5: Renumber ports ---\n');
allSubs = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');
for s = 1:numel(allSubs)
    subPath = allSubs{s};
    remInps = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Inport');
    for ri = 1:numel(remInps)
        set_param(remInps{ri}, 'Port', num2str(ri));
    end
    remOuts = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Outport');
    for ri = 1:numel(remOuts)
        set_param(remOuts{ri}, 'Port', num2str(ri));
    end
end

% --- Step 6: Arrange internals of each subsystem ---
% createHierarchy only partitions; it does NOT arrange internals.
% Always arrange here so subsystem layouts are clean.
fprintf('\n--- Step 6: Arrange subsystem internals ---\n');
allSubs = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');
for s = 1:numel(allSubs)
    try
        Simulink.BlockDiagram.arrangeSystem(allSubs{s});
    catch  % may fail on empty or virtual subsystems
    end
end

% --- Summary ---
fprintf('\n--- Port summary ---\n');
allSubs = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');
for s = 1:numel(allSubs)
    subName = get_param(allSubs{s}, 'Name');
    nIn = numel(find_system(allSubs{s}, 'SearchDepth', 1, 'BlockType', 'Inport'));
    nOut = numel(find_system(allSubs{s}, 'SearchDepth', 1, 'BlockType', 'Outport'));
    fprintf('  %-30s  In: %d  Out: %d\n', subName, nIn, nOut);
end

% --- Step 7: Remove all disconnected (ghost) lines ---
% IMPORTANT: Skip physical connection lines (Simscape). Deleting them breaks
% the physical network even if they appear "disconnected" to Simulink.
fprintf('\n--- Step 7: Remove ghost lines ---\n');
allLines = find_system(mdl, 'FindAll', 'on', 'Type', 'line');
nGhost = 0;
for li = 1:numel(allLines)
    try
        src = get_param(allLines(li), 'SrcPortHandle');
        dst = get_param(allLines(li), 'DstPortHandle');
        if src == -1 || all(dst == -1)
            % Guard: skip physical connection lines (LConn/RConn ports)
            isPhysical = false;
            if src ~= -1
                portType = get_param(src, 'PortType');
                if contains(portType, 'connection', 'IgnoreCase', true)
                    isPhysical = true;
                end
            end
            if ~isPhysical && any(dst ~= -1)
                for di = 1:numel(dst)
                    if dst(di) ~= -1
                        portType = get_param(dst(di), 'PortType');
                        if contains(portType, 'connection', 'IgnoreCase', true)
                            isPhysical = true; break;
                        end
                    end
                end
            end
            if ~isPhysical
                delete_line(allLines(li));
                nGhost = nGhost + 1;
            end
        end
    catch  % line handle may already be invalid
    end
end
if nGhost > 0
    fprintf('  Removed %d ghost lines\n', nGhost);
end

fprintf('\ncleanupHierarchy: complete (dedup=%d, internalized=%d, removed=%d, ghost=%d)\n', ...
    totalDedup, totalInternalized, totalRemoved, nGhost);

end
