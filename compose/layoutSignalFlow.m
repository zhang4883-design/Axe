function layoutSignalFlow(mdl, subsystemOrder, sources)
%LAYOUTSIGNALFLOW Position subsystems left-to-right following signal flow.
%   layoutSignalFlow(mdl, subsystemOrder, sources)
%
%   Positions subsystems in a horizontal chain matching the physical signal
%   flow, with source blocks positioned above/below their consumers.
%   Feedback paths (right-to-left connections) route along the bottom.
%
%   Inputs:
%     mdl             — model name (must be loaded)
%     subsystemOrder  — cell array of block names in signal-flow order,
%                        e.g., {'Inverter', 'abc_to_dq', 'FluxLinkage',
%                               'CurrentCalc', 'TorqueCalc', 'Mechanical'}
%     sources         — (optional) struct array defining source blocks:
%                        .name     — block name (e.g., 'we', 'Vi', 'TL_step')
%                        .consumer — name of the subsystem it feeds (for
%                                    vertical alignment)
%                        .position — 'above' or 'below' (default: 'below')
%                        If omitted, source blocks are left in place.
%
%   The function:
%     1. Positions each subsystem left-to-right with compact spacing (60px gap)
%     2. Sizes each subsystem block proportional to max(nInports, nOutports)
%     3. Positions source blocks to the LEFT of the port they feed (port-aligned)
%     4. Positions Outport blocks after the last subsystem
%     5. Deletes all top-level lines and reconnects via port handles with
%        'smart' autorouting (keeps lines short and avoids special-char issues)
%     6. Runs arrangeSystem on each subsystem's internals
%
%   Example:
%     sources(1) = struct('name', 'we', 'consumer', 'Inverter', 'position', 'below');
%     sources(2) = struct('name', 'Vi', 'consumer', 'Inverter', 'position', 'below');
%     sources(3) = struct('name', 'TL_step', 'consumer', 'Mechanical', 'position', 'above');
%     layoutSignalFlow('my_model', ...
%         {'Inverter','abc_to_dq','FluxLinkage','CurrentCalc','TorqueCalc','Mechanical'}, ...
%         sources);

if nargin < 3, sources = []; end

% Normalize inputs: allow cell arrays of strings for subsystemOrder and sources
if iscell(subsystemOrder) && ~isempty(subsystemOrder) && ischar(subsystemOrder{1})
    % Already correct format (cell array of names)
end
% If sources is a cell array of strings (block names), convert to struct array
% with auto-detection (no consumer specified — will use auto-detect logic)
if iscell(sources) && ~isempty(sources) && (ischar(sources{1}) || isstring(sources{1}))
    sources = [];  % Fall through to auto-detect path below
end

% Validate model and subsystems exist
try
    get_param(mdl, 'Handle');
catch
    builderConfig('warn', sprintf('Model %s is not loaded', mdl));
    return;
end
r = validateHandles(mdl, subsystemOrder);
if ~isempty(r.missing)
    fprintf('layoutSignalFlow: %d of %d blocks missing, proceeding with valid blocks only\n', ...
        numel(r.missing), numel(subsystemOrder));
end

% === Layout geometry constants ===
% These define the signal-flow left-to-right layout grid.
% Subsystems are placed in a horizontal row at yCenter; each block's height
% scales with its port count (portH per port, clamped to minH).  Unconnected
% inports get small "source" blocks placed srcGap pixels above the port.
xStart   = 120;     % left margin (px from canvas origin)
xSpacing = 60;      % horizontal gap between subsystems (compact)
yCenter  = 200;     % vertical center of the main row
subW     = 100;     % default subsystem width
portH    = 25;      % height per port (used to scale block height)
minH     = 60;      % minimum block height
srcGap   = 40;      % horizontal gap between source block and consumer
srcW     = 50;      % source block width
srcH     = 20;      % source block height

% === Step 1: Position subsystems left-to-right ===
% If a source block feeds a non-first subsystem, widen the gap before that
% subsystem so the source can sit in between with adequate clearance.
srcClearance = 10;  % minimum px clearance on each side of a source block

% Pre-scan: which subsystems have a source block placed before them?
subsWithSrcBefore = containers.Map();  % subsystem name → true
if ~isempty(sources)
    for si = 1:numel(sources)
        consIdx = find(strcmp(subsystemOrder, sources(si).consumer), 1);
        if ~isempty(consIdx) && consIdx > 1
            subsWithSrcBefore(sources(si).consumer) = true;
        end
    end
end

xPos = xStart;
subPositions = containers.Map();  % name -> [left top right bottom]

for i = 1:numel(subsystemOrder)
    sName = subsystemOrder{i};
    blkPath = [mdl '/' sName];

    if ~exist_block(blkPath)
        fprintf('layoutSignalFlow: block %s not found, skipping.\n', sName);
        continue;
    end

    % Add extra gap before this subsystem if a source block sits in between
    % (xSpacing already provides left clearance from preceding subsystem)
    if subsWithSrcBefore.isKey(sName)
        xPos = xPos + srcW + srcClearance;  % room for source block + right clearance
    end

    % Determine height from port count
    ph = get_param(blkPath, 'PortHandles');
    nPorts = max(numel(ph.Inport), numel(ph.Outport));
    h = max(minH, nPorts * portH + 20);

    pos = [xPos, yCenter - h/2, xPos + subW, yCenter + h/2];
    set_param(blkPath, 'Position', pos);
    subPositions(sName) = pos;

    xPos = xPos + subW + xSpacing;
end

% === Step 2: Position source blocks ===
% Strategy: place each source block to the LEFT of the subsystem port it
% feeds, vertically aligned with that port. This keeps lines short and
% avoids long routing from a distant source column.
srcTypes = {'Constant', 'Step', 'FromWorkspace', 'Clock', 'DigitalClock'};
if ~isempty(sources)
    for i = 1:numel(sources)
        src = sources(i);
        blkPath = [mdl '/' src.name];
        if ~exist_block(blkPath)
            fprintf('layoutSignalFlow: source %s not found, skipping.\n', src.name);
            continue;
        end

        % Find consumer position
        if subPositions.isKey(src.consumer)
            cPos = subPositions(src.consumer);
        elseif exist_block([mdl '/' src.consumer])
            cPos = get_param([mdl '/' src.consumer], 'Position');
        else
            continue;
        end

        % Position source to the LEFT of its consumer, 'right' orientation,
        % Y-aligned with its destination port for a straight horizontal line.
        set_param(blkPath, 'Orientation', 'right');
        srcX = cPos(1) - srcW - srcGap;
        srcY = (cPos(2) + cPos(4))/2 - srcH/2;  % default: center of consumer

        % Align Y with actual destination port (straight horizontal line)
        ph = get_param(blkPath, 'PortHandles');
        if ~isempty(ph.Outport)
            lineH = get_param(ph.Outport(1), 'Line');
            if lineH ~= -1
                dstPorts = get_param(lineH, 'DstPortHandle');
                if ~isempty(dstPorts) && dstPorts(1) ~= -1
                    portPos = get_param(dstPorts(1), 'Position');
                    srcY = portPos(2) - srcH/2;
                end
            end
        end

        set_param(blkPath, 'Position', [srcX, srcY, srcX+srcW, srcY+srcH]);
    end
else
    % Auto-detect source blocks (Constants, Steps, FromWorkspace) and place
    % them near their consumer subsystems.
    % When a source connects to MULTIPLE destinations, align X with the
    % LEFTMOST consumer in the chain (earliest in signal flow).
    for t = 1:numel(srcTypes)
        srcBlocks = find_system(mdl, 'SearchDepth', 1, 'BlockType', srcTypes{t});
        for si = 1:numel(srcBlocks)
            ph = get_param(srcBlocks{si}, 'PortHandles');
            if isempty(ph.Outport), continue; end
            lineH = get_param(ph.Outport(1), 'Line');
            if lineH == -1, continue; end
            dstPorts = get_param(lineH, 'DstPortHandle');
            if isempty(dstPorts) || dstPorts(1) == -1, continue; end

            % Find the LEFTMOST destination among chain subsystems
            bestIdx = [];
            bestChainPos = inf;
            for dp = 1:numel(dstPorts)
                if dstPorts(dp) == -1, continue; end
                dstBlk = get_param(dstPorts(dp), 'Parent');
                [~, dstName] = fileparts(dstBlk);
                if subPositions.isKey(dstName)
                    chainIdx = find(strcmp(subsystemOrder, dstName), 1);
                    if ~isempty(chainIdx) && chainIdx < bestChainPos
                        bestChainPos = chainIdx;
                        bestIdx = dp;
                    end
                end
            end

            if ~isempty(bestIdx)
                dstBlk = get_param(dstPorts(bestIdx), 'Parent');
                [~, dstName] = fileparts(dstBlk);
                cPos = subPositions(dstName);
                portPos = get_param(dstPorts(bestIdx), 'Position');
                srcX = cPos(1) - srcW - srcGap;
                srcY = portPos(2) - srcH/2;
                set_param(srcBlocks{si}, 'Orientation', 'right');
                set_param(srcBlocks{si}, 'Position', [srcX, srcY, srcX+srcW, srcY+srcH]);
            end
        end
    end
end

% === Step 3: Position top-level Outport blocks ===
outports = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Outport');
if ~isempty(outports)
    % Find rightmost subsystem position
    xMax = xStart;
    for i = 1:numel(subsystemOrder)
        if subPositions.isKey(subsystemOrder{i})
            p = subPositions(subsystemOrder{i});
            xMax = max(xMax, p(3));
        end
    end

    xOut = xMax + 80;
    yOut = yCenter - numel(outports) * 15;
    for i = 1:numel(outports)
        set_param(outports{i}, 'Position', [xOut, yOut, xOut+30, yOut+14]);
        yOut = yOut + 30;
    end
end

% === Step 3b: Position Terminator blocks close to their source ===
terminators = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Terminator');
for i = 1:numel(terminators)
    ph = get_param(terminators{i}, 'PortHandles');
    if isempty(ph.Inport), continue; end
    lineH = get_param(ph.Inport(1), 'Line');
    if lineH == -1, continue; end
    srcPort = get_param(lineH, 'SrcPortHandle');
    if srcPort == -1, continue; end
    % Get position of source port
    srcPos = get_param(srcPort, 'Position');  % [x y]
    % Place terminator 40px to the right, centered vertically on port
    tW = 20; tH = 14;
    tPos = [srcPos(1)+40, srcPos(2)-tH/2, srcPos(1)+40+tW, srcPos(2)+tH/2];
    set_param(terminators{i}, 'Position', tPos);
end

% === Step 3c: Position Ground blocks close to their destination ===
grounds = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Ground');
for i = 1:numel(grounds)
    ph = get_param(grounds{i}, 'PortHandles');
    if isempty(ph.Outport), continue; end
    lineH = get_param(ph.Outport(1), 'Line');
    if lineH == -1, continue; end
    dstPorts = get_param(lineH, 'DstPortHandle');
    if isempty(dstPorts) || dstPorts(1) == -1, continue; end
    dstPos = get_param(dstPorts(1), 'Position');
    gW = 20; gH = 14;
    gPos = [dstPos(1)-40-gW, dstPos(2)-gH/2, dstPos(1)-40, dstPos(2)+gH/2];
    set_param(grounds{i}, 'Position', gPos);
end

% === Step 3d: Position orphan blocks (not in chain, sources, outports, etc.) ===
% Any top-level block not yet positioned by steps 1-3c gets placed near
% the neighbor it connects to. This prevents stray integrators or other
% leftover blocks from drifting to extreme positions after line rerouting.
allTopBlocks = find_system(mdl, 'SearchDepth', 1, 'Type', 'Block');
% Build set of already-handled block paths
handled = containers.Map();
for i = 1:numel(subsystemOrder)
    handled([mdl '/' subsystemOrder{i}]) = true;
end
if ~isempty(sources)
    for i = 1:numel(sources)
        handled([mdl '/' sources(i).name]) = true;
    end
end
for i = 1:numel(outports), handled(outports{i}) = true; end
for i = 1:numel(terminators), handled(terminators{i}) = true; end
for i = 1:numel(grounds), handled(grounds{i}) = true; end
% Also mark auto-detected source types as handled
for t = 1:numel(srcTypes)
    detectedSrcs = find_system(mdl, 'SearchDepth', 1, 'BlockType', srcTypes{t});
    for si = 1:numel(detectedSrcs)
        handled(detectedSrcs{si}) = true;
    end
end

% Find orphans
orphanYOffset = 100;  % place orphans below main row
for i = 1:numel(allTopBlocks)
    blkPath = allTopBlocks{i};
    if handled.isKey(blkPath), continue; end
    % Skip annotations (they're type 'Block' but we only want real blocks)
    if strcmp(get_param(blkPath, 'Type'), 'annotation'), continue; end

    % Find connected neighbor to position near
    ph = get_param(blkPath, 'PortHandles');
    neighborPos = [];

    % Check outport connections -> where does this block's output go?
    if ~isempty(ph.Outport)
        for op = 1:numel(ph.Outport)
            lineH = get_param(ph.Outport(op), 'Line');
            if lineH == -1, continue; end
            dstPorts = get_param(lineH, 'DstPortHandle');
            for dp = 1:numel(dstPorts)
                if dstPorts(dp) == -1, continue; end
                dstBlk = get_param(dstPorts(dp), 'Parent');
                if ~strcmp(dstBlk, blkPath)
                    neighborPos = get_param(dstBlk, 'Position');
                    break;
                end
            end
            if ~isempty(neighborPos), break; end
        end
    end

    % Check inport connections -> where does this block's input come from?
    if isempty(neighborPos) && ~isempty(ph.Inport)
        for ip = 1:numel(ph.Inport)
            lineH = get_param(ph.Inport(ip), 'Line');
            if lineH == -1, continue; end
            srcPort = get_param(lineH, 'SrcPortHandle');
            if srcPort == -1, continue; end
            srcBlk = get_param(srcPort, 'Parent');
            if ~strcmp(srcBlk, blkPath)
                neighborPos = get_param(srcBlk, 'Position');
                break;
            end
        end
    end

    % Position orphan near its neighbor (below it) or at end of chain
    curPos = get_param(blkPath, 'Position');
    blkW = curPos(3) - curPos(1);
    blkH = curPos(4) - curPos(2);
    if ~isempty(neighborPos)
        newX = neighborPos(1);
        newY = neighborPos(4) + orphanYOffset;
    else
        % No neighbor found — place at end of chain below
        newX = xPos - subW;
        newY = yCenter + minH + orphanYOffset;
    end
    set_param(blkPath, 'Position', [newX, newY, newX+blkW, newY+blkH]);
end

% === Step 3e: Re-position source blocks after orphan sweep ===
% Source blocks were positioned in Step 2 using destination port positions,
% but intermediate blocks (orphans, other sources) hadn't been repositioned
% yet. Now re-sweep sources using:
%   - EARLIEST consumer in chain for X alignment (leftmost destination)
%   - Declared consumer's port Y for vertical alignment (short line to primary)
% When a source connects to MULTIPLE chain subsystems, X must be left of
% the earliest one — otherwise the source sits between consumers.
if ~isempty(sources)
    for i = 1:numel(sources)
        src = sources(i);
        blkPath = [mdl '/' src.name];
        if ~exist_block(blkPath), continue; end

        % Find the EARLIEST consumer in the chain for X and Y positioning
        % (leftmost subsystem among all destinations — straight line to nearest port)
        ph = get_param(blkPath, 'PortHandles');
        earliestPos = [];
        earliestPortY = [];
        if ~isempty(ph.Outport)
            lineH = get_param(ph.Outport(1), 'Line');
            if lineH ~= -1
                dstPorts = get_param(lineH, 'DstPortHandle');
                bestChainIdx = inf;
                for dp = 1:numel(dstPorts)
                    if dstPorts(dp) == -1, continue; end
                    dstBlkPath = get_param(dstPorts(dp), 'Parent');
                    [~, dstName] = fileparts(dstBlkPath);
                    % Check chain position
                    chainIdx = find(strcmp(subsystemOrder, dstName), 1);
                    if ~isempty(chainIdx) && chainIdx < bestChainIdx
                        bestChainIdx = chainIdx;
                        earliestPos = subPositions(dstName);
                        portPos = get_param(dstPorts(dp), 'Position');
                        earliestPortY = portPos(2) - srcH/2;
                    end
                end
            end
        end

        % Get consumer position for reference
        if subPositions.isKey(src.consumer)
            consumerPos = subPositions(src.consumer);
        elseif exist_block([mdl '/' src.consumer])
            consumerPos = get_param([mdl '/' src.consumer], 'Position');
        elseif ~isempty(earliestPos)
            consumerPos = earliestPos;
        else
            continue;
        end

        % All sources: 'right' orientation, left of consumer, port-aligned.
        set_param(blkPath, 'Orientation', 'right');

        % X position: place in the gap BETWEEN the preceding subsystem
        % and the consumer with adequate clearance on both sides.
        consumerChainIdx = find(strcmp(subsystemOrder, src.consumer), 1);
        if ~isempty(consumerChainIdx) && consumerChainIdx > 1
            prevSub = subsystemOrder{consumerChainIdx - 1};
            if subPositions.isKey(prevSub)
                prevPos = subPositions(prevSub);
                srcX = prevPos(3) + srcClearance;  % clearance after preceding subsystem
            else
                srcX = consumerPos(1) - srcW - srcClearance;
            end
        elseif ~isempty(earliestPos)
            srcX = earliestPos(1) - srcW - srcGap;
        else
            srcX = consumerPos(1) - srcW - srcGap;
        end

        % Y: align with earliest consumer's port (straight line)
        srcY = earliestPortY;

        % Fallback vertical position
        if isempty(srcY)
            cy = (consumerPos(2) + consumerPos(4)) / 2;
            if isfield(src, 'position') && strcmp(src.position, 'above')
                srcY = consumerPos(2) - srcGap - srcH;
            else
                srcY = cy - srcH/2;
            end
        end
        set_param(blkPath, 'Position', [srcX, srcY, srcX+srcW, srcY+srcH]);
    end

    % Also position any undeclared source-type blocks (e.g., Clock) that
    % weren't in the sources struct. Align with their destination port.
    declaredNames = {sources.name};
    for t = 1:numel(srcTypes)
        srcBlocks = find_system(mdl, 'SearchDepth', 1, 'BlockType', srcTypes{t});
        for si = 1:numel(srcBlocks)
            blkName = get_param(srcBlocks{si}, 'Name');
            if ismember(blkName, declaredNames), continue; end  % already handled
            ph = get_param(srcBlocks{si}, 'PortHandles');
            if isempty(ph.Outport), continue; end
            lineH = get_param(ph.Outport(1), 'Line');
            if lineH == -1, continue; end
            dstPorts = get_param(lineH, 'DstPortHandle');
            if isempty(dstPorts) || dstPorts(1) == -1, continue; end
            % Find earliest chain consumer
            bestChainIdx = inf;
            bestDp = [];
            for dp = 1:numel(dstPorts)
                if dstPorts(dp) == -1, continue; end
                dstBlk = get_param(dstPorts(dp), 'Parent');
                [~, dstName] = fileparts(dstBlk);
                chainIdx = find(strcmp(subsystemOrder, dstName), 1);
                if ~isempty(chainIdx) && chainIdx < bestChainIdx
                    bestChainIdx = chainIdx;
                    bestDp = dp;
                end
            end
            if ~isempty(bestDp)
                dstBlk = get_param(dstPorts(bestDp), 'Parent');
                [~, dstName] = fileparts(dstBlk);
                cPos = subPositions(dstName);
                portPos = get_param(dstPorts(bestDp), 'Position');
                curPos = get_param(srcBlocks{si}, 'Position');
                bW = curPos(3) - curPos(1);
                bH = curPos(4) - curPos(2);
                newX = cPos(1) - bW - srcGap;
                newY = portPos(2) - bH/2;
                set_param(srcBlocks{si}, 'Position', [newX, newY, newX+bW, newY+bH]);
            end
        end
    end
end

% === Step 3f: Resolve source block overlaps ===
% After positioning all source blocks, check for overlaps among them and nudge
% conflicting blocks vertically. Blocks can't overlap each other.
% Account for block name text height (~20px below block when NamePlacement=normal).
allTopBlocks = find_system(mdl, 'SearchDepth', 1, 'Type', 'Block');
allTopBlocks = allTopBlocks(~strcmp(allTopBlocks, mdl));
overlapPad = 5;
nameHeight = 20;  % approximate height of block name text
maxPasses = 5;  % iterate until no overlaps or max passes
for pass = 1:maxPasses
    moved = false;
    for i = 1:numel(allTopBlocks)
        posA = get_param(allTopBlocks{i}, 'Position');
        % Extend bounding box to include name text area
        npA = get_param(allTopBlocks{i}, 'NamePlacement');
        snA = get_param(allTopBlocks{i}, 'ShowName');
        if strcmp(snA, 'on') && strcmp(npA, 'normal')
            extA = [posA(1), posA(2), posA(3), posA(4) + nameHeight];
        elseif strcmp(snA, 'on') && strcmp(npA, 'alternate')
            extA = [posA(1), posA(2) - nameHeight, posA(3), posA(4)];
        else
            extA = posA;
        end
        for j = i+1:numel(allTopBlocks)
            posB = get_param(allTopBlocks{j}, 'Position');
            npB = get_param(allTopBlocks{j}, 'NamePlacement');
            snB = get_param(allTopBlocks{j}, 'ShowName');
            if strcmp(snB, 'on') && strcmp(npB, 'normal')
                extB = [posB(1), posB(2), posB(3), posB(4) + nameHeight];
            elseif strcmp(snB, 'on') && strcmp(npB, 'alternate')
                extB = [posB(1), posB(2) - nameHeight, posB(3), posB(4)];
            else
                extB = posB;
            end
            % Check overlap including name areas
            if extA(1)-overlapPad < extB(3) && extA(3)+overlapPad > extB(1) && ...
               extA(2)-overlapPad < extB(4) && extA(4)+overlapPad > extB(2)
                % Overlap detected — nudge the lower block further down
                overlapAmount = min(extA(4), extB(4)) - max(extA(2), extB(2)) + overlapPad;
                if (posA(2) + posA(4))/2 > (posB(2) + posB(4))/2
                    % A is below B — push A down
                    newPosA = posA + [0, overlapAmount, 0, overlapAmount];
                    set_param(allTopBlocks{i}, 'Position', newPosA);
                    posA = newPosA;
                    extA = extA + [0, overlapAmount, 0, overlapAmount];
                else
                    % B is below A — push B down
                    newPosB = posB + [0, overlapAmount, 0, overlapAmount];
                    set_param(allTopBlocks{j}, 'Position', newPosB);
                    posB = newPosB;
                    extB = extB + [0, overlapAmount, 0, overlapAmount];
                end
                moved = true;
            end
        end
    end
    if ~moved, break; end
end

% === Step 3f-fix: Re-align source blocks after overlap resolution ===
% Step 3f may have pushed source blocks away from their ideal Y (port-aligned).
% Re-snap each source to its destination port Y ONLY if it won't cause overlap.
% Priority: no overlap > straight line.
for t = 1:numel(srcTypes)
    srcBlocks = find_system(mdl, 'SearchDepth', 1, 'BlockType', srcTypes{t});
    for si = 1:numel(srcBlocks)
        ph = get_param(srcBlocks{si}, 'PortHandles');
        if isempty(ph.Outport), continue; end
        lineH = get_param(ph.Outport(1), 'Line');
        if lineH == -1, continue; end
        dstPorts = get_param(lineH, 'DstPortHandle');
        if isempty(dstPorts) || dstPorts(1) == -1, continue; end
        % Find closest (leftmost) destination port Y
        bestX = inf; bestY = [];
        for dp = 1:numel(dstPorts)
            if dstPorts(dp) == -1, continue; end
            dstPos = get_param(dstPorts(dp), 'Position');
            if dstPos(1) < bestX
                bestX = dstPos(1);
                bestY = dstPos(2);
            end
        end
        if isempty(bestY), continue; end
        % Compute candidate position
        curPos = get_param(srcBlocks{si}, 'Position');
        curOutY = get_param(ph.Outport(1), 'Position');
        dy = bestY - curOutY(2);
        if abs(dy) <= 2, continue; end  % already aligned
        candPos = curPos + [0 dy 0 dy];
        % Check overlap with all other blocks
        wouldOverlap = false;
        for j = 1:numel(allTopBlocks)
            if strcmp(allTopBlocks{j}, srcBlocks{si}), continue; end
            otherPos = get_param(allTopBlocks{j}, 'Position');
            if candPos(1) < otherPos(3) && candPos(3) > otherPos(1) && ...
               candPos(2) < otherPos(4) && candPos(4) > otherPos(2)
                wouldOverlap = true;
                break;
            end
        end
        if ~wouldOverlap
            set_param(srcBlocks{si}, 'Position', candPos);
        end
    end
end

% === Step 3g: Adjust NamePlacement to avoid name-block/name-line collisions ===
% For blocks in a vertical stack, the name label (below by default) can overlap
% the block underneath. Rules:
%   - Block has neighbor below within 40px: name ABOVE (alternate)
%   - Block has neighbors both above AND below: hide name for source blocks
%     (their value/icon is sufficient), keep name above for subsystems
%   - Otherwise: name below (normal)
nameProximity = 40;  % px threshold for "close neighbor"
for i = 1:numel(allTopBlocks)
    posA = get_param(allTopBlocks{i}, 'Position');
    hasBlockBelow = false;
    hasBlockAbove = false;
    for j = 1:numel(allTopBlocks)
        if i == j, continue; end
        posB = get_param(allTopBlocks{j}, 'Position');
        % Same X column?
        if posA(1) < posB(3) && posA(3) > posB(1)
            if posB(2) > posA(4) && posB(2) - posA(4) < nameProximity
                hasBlockBelow = true;
            end
            if posA(2) > posB(4) && posA(2) - posB(4) < nameProximity
                hasBlockAbove = true;
            end
        end
    end

    if hasBlockBelow && hasBlockAbove
        % Sandwiched — hide name for source-type blocks (value visible on face)
        blkType = get_param(allTopBlocks{i}, 'BlockType');
        if ismember(blkType, srcTypes)
            set_param(allTopBlocks{i}, 'ShowName', 'off');
        else
            set_param(allTopBlocks{i}, 'NamePlacement', 'alternate');
        end
    elseif hasBlockBelow
        set_param(allTopBlocks{i}, 'NamePlacement', 'alternate');
    elseif hasBlockAbove
        set_param(allTopBlocks{i}, 'NamePlacement', 'normal');
    end
end

% === Step 4: Re-route top-level lines ===
% Delete all top-level lines and reconnect using port handles with smart
% autorouting. Using handles (not block names) avoids the special-character
% issue that broke the previous name-based approach.
topLines = find_system(mdl, 'SearchDepth', 1, 'FindAll', 'on', 'Type', 'Line');
conns = zeros(0, 2);  % [srcPortHandle, dstPortHandle]
for j = 1:numel(topLines)
    srcPort = get_param(topLines(j), 'SrcPortHandle');
    dstPort = get_param(topLines(j), 'DstPortHandle');
    if srcPort ~= -1 && ~isempty(dstPort)
        for k = 1:numel(dstPort)
            if dstPort(k) ~= -1
                conns(end+1, :) = [srcPort, dstPort(k)]; %#ok<AGROW>
            end
        end
    end
end
delete_line(topLines);

% Sort connections: for each source port, connect FARTHEST destination first.
% This makes the trunk line extend to the far consumer, and closer consumers
% branch off at a natural point along the trunk (not at the source port).
if ~isempty(conns)
    srcX = arrayfun(@(h) getPortX(h), conns(:,1));
    dstX = arrayfun(@(h) getPortX(h), conns(:,2));
    dist = dstX - srcX;
    [~, sortIdx] = sort(dist, 'descend');
    conns = conns(sortIdx, :);
end

nReconnected = 0;
for j = 1:size(conns, 1)
    try
        add_line(mdl, conns(j,1), conns(j,2), 'autorouting', 'smart');
        nReconnected = nReconnected + 1;
    catch
        % Port already connected (branch line duplicate) — skip
    end
end
fprintf('layoutSignalFlow: positioned %d subsystems, %d sources, %d outports, rerouted %d lines.\n', ...
    numel(subsystemOrder), numel(sources), numel(outports), nReconnected);

% === Step 4b: Reorder inports to reduce line crossings ===
% Rule: forward inputs (source to the left) should enter at top ports;
%        feedback inputs (source to the right) should enter at bottom ports.
% Only reorder if it strictly reduces the crossing count.
nReordered = 0;
for i = 1:numel(subsystemOrder)
    sName = subsystemOrder{i};
    blkPath = [mdl '/' sName];
    if ~exist_block(blkPath), continue; end

    ph = get_param(blkPath, 'PortHandles');
    nIn = numel(ph.Inport);
    if nIn < 2, continue; end  % need >=2 ports for crossing to matter

    % Classify each inport as forward or feedback based on source X
    blkPos = get_param(blkPath, 'Position');
    blkX = blkPos(1);  % left edge of destination block

    srcXs = nan(1, nIn);
    isFeedback = false(1, nIn);
    allConnected = true;
    for p = 1:nIn
        lineH = get_param(ph.Inport(p), 'Line');
        if lineH == -1, allConnected = false; break; end
        srcPort = get_param(lineH, 'SrcPortHandle');
        if srcPort == -1, allConnected = false; break; end
        srcPos = get_param(srcPort, 'Position');
        srcXs(p) = srcPos(1);
        isFeedback(p) = srcPos(1) > blkX;
    end
    if ~allConnected, continue; end
    if ~any(isFeedback) || all(isFeedback), continue; end  % need mix

    % Count current crossings
    currentCrossings = countFBCrossings(isFeedback, srcXs);

    % Propose new order: forward first (by srcX ascending), feedback last (by srcX descending)
    fwdIdx = find(~isFeedback);
    fbkIdx = find(isFeedback);
    [~, fwdSort] = sort(srcXs(fwdIdx), 'ascend');
    [~, fbkSort] = sort(srcXs(fbkIdx), 'descend');
    newOrder = [fwdIdx(fwdSort), fbkIdx(fbkSort)];  % newOrder(newPos) = oldPos

    % Count proposed crossings
    proposedCrossings = countFBCrossings(isFeedback(newOrder), srcXs(newOrder));

    if proposedCrossings >= currentCrossings, continue; end

    % --- Reorder is beneficial: apply it ---

    % 1. Record which source feeds each current port position
    connSrcs = zeros(1, nIn);
    for p = 1:nIn
        lineH = get_param(ph.Inport(p), 'Line');
        connSrcs(p) = get_param(lineH, 'SrcPortHandle');
    end

    % 2. Delete inbound lines to this block
    for p = 1:nIn
        lineH = get_param(ph.Inport(p), 'Line');
        if lineH ~= -1, delete_line(lineH); end
    end

    % 3. Reorder Inport blocks inside subsystem
    inportBlocks = find_system(blkPath, 'SearchDepth', 1, 'BlockType', 'Inport');
    if numel(inportBlocks) ~= nIn, continue; end  % safety

    % Build map: portPosition -> Inport block path
    portToBlock = cell(1, nIn);
    for b = 1:numel(inportBlocks)
        pNum = str2double(get_param(inportBlocks{b}, 'Port'));
        if pNum >= 1 && pNum <= nIn
            portToBlock{pNum} = inportBlocks{b};
        end
    end
    if any(cellfun(@isempty, portToBlock)), continue; end  % safety

    % Two-pass reassignment (avoid duplicate port numbers)
    % Use nIn+offset to avoid expanding block to 100+ ports
    for b = 1:numel(inportBlocks)
        curPort = str2double(get_param(inportBlocks{b}, 'Port'));
        set_param(inportBlocks{b}, 'Port', num2str(curPort + nIn));
    end
    for newPos = 1:nIn
        oldPos = newOrder(newPos);
        set_param(portToBlock{oldPos}, 'Port', num2str(newPos));
    end

    % Restore block position (port reassignment can resize the block)
    set_param(blkPath, 'Position', blkPos);

    % 4. Reconnect lines to new port positions
    ph = get_param(blkPath, 'PortHandles');  % re-read after reorder
    for newPos = 1:nIn
        oldPos = newOrder(newPos);
        try
            add_line(mdl, connSrcs(oldPos), ph.Inport(newPos), 'autorouting', 'smart');
        catch
        end
    end

    nReordered = nReordered + 1;
    fprintf('  layoutSignalFlow: reordered %s inports (crossings: %d -> %d)\n', ...
        sName, currentCrossings, proposedCrossings);
end
if nReordered > 0
    fprintf('  layoutSignalFlow: reduced crossings on %d block(s)\n', nReordered);
end

% === Step 4c: Route feedback lines below the main chain ===
% Feedback lines (source X > destination X) are right-to-left connections.
% Simulink's autorouter often routes them through the forward chain, making
% them invisible. Force them below all blocks with explicit waypoints.
%
% Strategy: delete feedback lines, then re-add with 'autorouting','off' and
% explicit Points that go: srcPort -> down to feedbackY -> left to dstX -> up to dstPort.

% Find the bottom edge of all blocks in the main chain
allChainBlocks = find_system(mdl, 'SearchDepth', 1, 'Type', 'Block');
maxBottomY = 0;
for bi = 1:numel(allChainBlocks)
    bpos = get_param(allChainBlocks{bi}, 'Position');
    maxBottomY = max(maxBottomY, bpos(4));
end
feedbackY = maxBottomY + 60;  % route feedback lines 60px below lowest block

% Find feedback lines (source to the right of destination)
topLines = find_system(mdl, 'SearchDepth', 1, 'FindAll', 'on', 'Type', 'Line');
nFeedbackRouted = 0;
for j = 1:numel(topLines)
    try
        srcPort = get_param(topLines(j), 'SrcPortHandle');
        dstPort = get_param(topLines(j), 'DstPortHandle');
        if srcPort == -1 || isempty(dstPort) || dstPort(1) == -1, continue; end
        srcPos = get_param(srcPort, 'Position');
        dstPos = get_param(dstPort(1), 'Position');

        % Feedback: source X > destination X (right-to-left)
        if srcPos(1) > dstPos(1) + 50  % 50px threshold to ignore minor offsets
            % This is a feedback line — reroute it below
            % Record connection, delete, re-add with waypoints
            srcH = srcPort;
            dstH = dstPort(1);

            % Delete the existing line
            delete_line(topLines(j));

            % Build waypoints: src -> down -> left -> up -> dst
            pts = [srcPos(1), srcPos(2); ...      % start at source port
                   srcPos(1), feedbackY; ...       % go down
                   dstPos(1), feedbackY; ...       % go left along bottom
                   dstPos(1), dstPos(2)];          % go up to dest port

            % Add line with explicit points (no autorouting)
            lineH = add_line(mdl, srcH, dstH, 'autorouting', 'off');
            set_param(lineH, 'Points', pts);
            nFeedbackRouted = nFeedbackRouted + 1;
        end
    catch
        % Line may already be deleted or invalid — skip
    end
end
if nFeedbackRouted > 0
    fprintf('  layoutSignalFlow: routed %d feedback line(s) below main chain (y=%d)\n', ...
        nFeedbackRouted, feedbackY);
end

% === Step 5: REMOVED ===
% Do NOT call arrangeSystem on subsystem internals — beautifyFlat is the
% sole authority for subsystem layout. arrangeSystem overrides alignment
% and straight-line fixes that beautifyFlat applies.

% === Step 6: Color subsystems ===
% Apply distinct pastel background colors to subsystems for visual clarity.
% Uses light tints (high value, low saturation) so text remains readable.
colors = { ...
    '[0.85, 0.93, 1.00]', ... % light blue
    '[0.85, 0.96, 0.85]', ... % light green
    '[1.00, 0.93, 0.82]', ... % light orange
    '[0.94, 0.87, 0.96]', ... % light purple
    '[1.00, 1.00, 0.85]', ... % light yellow
    '[0.85, 0.96, 0.96]', ... % light cyan
    '[1.00, 0.88, 0.88]', ... % light red
    '[0.93, 0.93, 0.93]'  ... % light gray
};
for i = 1:numel(subsystemOrder)
    sName = subsystemOrder{i};
    blkPath = [mdl '/' sName];
    if exist_block(blkPath)
        try
            colorIdx = mod(i-1, numel(colors)) + 1;
            set_param(blkPath, 'BackgroundColor', colors{colorIdx});
        catch
        end
    end
end

% === Step 7: REMOVED ===
% Do NOT call arrangeSystem on the top level — it overrides the signal-flow
% positions set in Steps 1-3. With feedback loops (e.g., MechanicalDynamics
% → FluxLinkages), arrangeSystem places blocks near their feedback
% destination instead of respecting the declared signal-flow order.

% === Step 8: Align boundary ports to minimize line crossings ===
% After wiring, adjacent subsystems may have mismatched port order causing
% lines to cross. Reorder inport numbers so connected pairs align.
alignBoundaryPorts(mdl);

% === Step 9: Fix diagonal lines ===
% The autorouter sometimes produces short diagonal shortcuts when port Ys
% are slightly misaligned. Force all segments to be orthogonal.
% NOTE: fixDiagonalLines now handles branched lines by fixing child segments
% in-place (no delete+redraw of parent trees), preserving line topology.
fixDiagonalLines(mdl);

% === Step 10: Offset fan-out junction points from source port ===
% When a source port fans out to 2+ destinations, the autorouter places the
% branch point right at the port face (no visible trunk). This step extends
% the parent line's trunk segment so the junction sits jnctOffset px past the
% source port, then fixes any child waypoints that reference the old position.
%
% Runs AFTER fixDiagonalLines so that diagonal corrections don't destroy
% the junction offset (fixDiagonalLines handles branched lines in-place).
%
% Approach (verified): set_param(parentLine, 'Points', [srcX,srcY; jnctX,srcY])
% moves the junction; children's first points auto-move to the new junction.
% Any child waypoints still referencing old X need manual correction.
jnctOffset = 25;  % px from source port to junction
nFanFixed = 0;

topLines = find_system(mdl, 'SearchDepth', 1, 'FindAll', 'on', 'Type', 'Line');
for j = 1:numel(topLines)
    try
        parent = get_param(topLines(j), 'LineParent');
        if parent ~= -1, continue; end  % skip children
        dstPorts = get_param(topLines(j), 'DstPortHandle');
        if numel(dstPorts) < 2, continue; end  % not a fan-out

        srcPort = get_param(topLines(j), 'SrcPortHandle');
        if srcPort == -1, continue; end
        srcPos = get_param(srcPort, 'Position');

        % Skip feedback fan-outs (any dest to the left of source)
        allForward = true;
        for di = 1:numel(dstPorts)
            if dstPorts(di) == -1, allForward = false; break; end
            dPos = get_param(dstPorts(di), 'Position');
            if dPos(1) < srcPos(1), allForward = false; break; end
        end
        if ~allForward, continue; end

        % Read current parent trunk points
        parentPts = get_param(topLines(j), 'Points');

        % Only process if trunk is short (junction near port face)
        % Parent trunk is typically [srcX,srcY; jnctX,srcY] — 2 points, horizontal
        if size(parentPts,1) ~= 2, continue; end
        oldJnctX = parentPts(2,1);

        % Clamp junction X to not exceed nearest destination minus margin
        nearestDstX = inf;
        for di = 1:numel(dstPorts)
            if dstPorts(di) ~= -1
                dX = get_param(dstPorts(di), 'Position');
                nearestDstX = min(nearestDstX, dX(1));
            end
        end
        newJnctX = min(srcPos(1) + jnctOffset, nearestDstX - 5);

        % Skip if junction is already offset enough or clamp leaves no room
        if newJnctX <= srcPos(1) + 3, continue; end
        if oldJnctX >= newJnctX - 3, continue; end

        % Extend parent trunk to new junction X
        newParentPts = [srcPos(1), srcPos(2); newJnctX, srcPos(2)];
        set_param(topLines(j), 'Points', newParentPts);

        % Fix child line waypoints that still reference old junction X
        % After moving parent, children's first point auto-moves to newJnctX.
        % But interior waypoints may still reference oldJnctX.
        childLines = find_system(mdl, 'SearchDepth', 1, 'FindAll', 'on', 'Type', 'line');
        for ci = 1:numel(childLines)
            try
                if get_param(childLines(ci), 'LineParent') ~= topLines(j), continue; end
                childPts = get_param(childLines(ci), 'Points');
                if size(childPts,1) < 2, continue; end
                % Fix waypoints that reference old junction X
                modified = false;
                for pi = 2:size(childPts,1)-1  % skip first (pinned) and last (dest)
                    if childPts(pi,1) == oldJnctX
                        childPts(pi,1) = newJnctX;
                        modified = true;
                    end
                end
                if modified
                    set_param(childLines(ci), 'Points', childPts);
                end
            catch
            end
        end

        nFanFixed = nFanFixed + 1;
    catch
        % Skip failures silently
    end
end
if nFanFixed > 0
    fprintf('  layoutSignalFlow: offset %d fan-out junction(s) from source port\n', nFanFixed);
end

end

% =========================================================================
function exists = exist_block(blkPath)
    try
        get_param(blkPath, 'Handle');
        exists = true;
    catch
        exists = false;
    end
end

% =========================================================================
function x = getPortX(portHandle)
%GETPORTX Get X position of a port handle.
    pos = get_param(portHandle, 'Position');
    x = pos(1);
end

% =========================================================================
function n = countFBCrossings(isFB, srcXs)
%COUNTFBCROSSINGS Count line crossings for a given port ordering.
%   Crossing occurs when a line entering port i must cross a line entering
%   port j (j > i). Two lines cross if their source Y-ordering differs from
%   their port ordering. Since we don't track exact Y paths, we approximate:
%   a crossing occurs when a feedback line (from right) enters ABOVE a
%   forward line (from left), because the feedback line wraps around below
%   the block and must cross the forward line's path to reach a higher port.
%   Also counts crossings among forward lines entering out of left-to-right
%   order (a far-left source entering below a closer source).
    n = 0;
    nPorts = numel(isFB);
    for a = 1:nPorts
        for b = a+1:nPorts
            % Port a is above port b (lower port index = higher Y position on block)
            if isFB(a) && ~isFB(b)
                % Feedback above forward: guaranteed crossing
                n = n + 1;
            elseif ~isFB(a) && ~isFB(b)
                % Two forward lines: cross if source order inverted
                if srcXs(a) > srcXs(b)
                    n = n + 1;
                end
            elseif isFB(a) && isFB(b)
                % Two feedback lines: cross if the closer feedback is above farther one
                if srcXs(a) < srcXs(b)
                    n = n + 1;
                end
            end
            % forward above feedback = no crossing (normal)
        end
    end
end
