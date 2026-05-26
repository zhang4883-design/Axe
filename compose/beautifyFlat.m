function beautifyFlat(blkPath, varargin)
%BEAUTIFYFLAT Apply conservative heuristic corrections to a block diagram.
%
%   beautifyFlat(blkPath)
%   beautifyFlat(blkPath, 'Recurse', true)
%
%   Conservative cleanup: nudges sources, adds terminators, cleans lines.
%   Only moves blocks when confident the move improves the layout.
%   Does NOT reinvent layout from scratch.
%
%   === LAYOUT RULES (learned from manual corrections) ===
%
%   Rule 1: STRAIGHT LINES ARE ALWAYS THE GOAL.
%     When two connected blocks have a small Y offset (5-50px), nudge the
%     downstream block to eliminate the vertical jog. A straight horizontal
%     line is always better than one with a small unnecessary bend.
%     (Implemented in Pass 10: finalAlignForStraightLines)
%
%   Rule 2: HIGH-FANOUT SIGNALS USE A TWO-LEVEL COMB PATTERN.
%     For 3+ destinations from one source port:
%       - ONE visible junction at the autorouter exit (srcX+25, trunkY)
%       - Above-trunk dests (Y < trunkY): branch UP from junction, then
%       rightnow
%       - On-trunk dests (same Y): straight horizontal from junction
%       - Below-trunk dests (Y > trunkY+30): share a SINGLE below-rail at the
%         Y of the farthest-X below-trunk destination. One vertical drop from
%         junction to rail, then horizontal rail serves all below-trunk dests.
%     (Implemented in Pass 8+9: rerouteAllLines, 3+ destination case)
%
%   Rule 3: ALL LINE SEGMENTS MUST BE ORTHOGONAL.
%     Every segment is either perfectly horizontal or perfectly vertical.
%     No diagonals. When post-processing line Points, always include the
%     pinned branch-point and route through intermediate orthogonal waypoints.
%     (Enforced by comb post-processing in rerouteAllLines)
%
%   Rule 4: SUM BLOCKS — FORWARD SIGNAL ON MIDDLE PORT.
%     For a 3-input Sum on the forward chain, reorder signs so the main
%     (driving/positive) signal arrives at the middle port. The middle port
%     aligns with the outport Y, making the forward path a straight
%     horizontal through-line. Auxiliary (negative) inputs arrive top/bottom.
%     (Implemented in Pass 1b: reorderSumForStraightThrough)
%
%   ======================================================
%
%   Passes (in order):
%     1.  (Optional) arrangeSystem baseline — off by default
%     2.  Move sources near consumers (nudge only if >200px away)
%     3.  Position fan-out taps near source (reduce junction clutter)
%     4.  Move computation blocks near consumer
%     5.  Insert Terminators on unused outports
%     6.  Clean dangling lines
%     7.  Align connected blocks (first pass — before routing)
%     8+9. Atomic reroute: single-dst smart + multi-dst comb pattern
%     10. Final alignment for straight lines (after all moves/routing)
%
%   Inputs:
%     blkPath   — full block path (model name or 'model/Subsystem')
%
%   Name-Value pairs:
%     'Recurse'   — logical (default: true), apply recursively to child subsystems
%     'Verbose'   — logical (default: true), print progress
%     'Baseline'  — logical (default: true), run arrangeSystem first
%
%   Does NOT handle:
%     - Simscape subsystem internals (falls back to arrangeSystem only)
%     - Stateflow chart internals
%     - Top-level inter-subsystem layout (use layoutSignalFlow for that)
%
%   See also: layoutSignalFlow, arrangeSystem

%% Parse inputs
p = inputParser;
p.addRequired('blkPath', @ischar);
p.addParameter('Recurse', true, @islogical);
p.addParameter('Verbose', true, @islogical);
p.addParameter('Baseline', false, @islogical);
p.parse(blkPath, varargin{:});

doRecurse = p.Results.Recurse;
verbose = p.Results.Verbose;
doBaseline = p.Results.Baseline;

% Check if this level contains Simscape blocks directly — if so, just arrangeSystem and return
simscapeBlks = find_system(blkPath, 'SearchDepth', 1, 'BlockType', 'SimscapeBlock');
if ~isempty(simscapeBlks)
    if verbose
        fprintf('beautifyFlat: %s contains Simscape blocks — using arrangeSystem only.\n', blkPath);
    end
    try
        Simulink.BlockDiagram.arrangeSystem(blkPath);
    catch
    end
    return;
end

% Detect if we're at the model root level (top-level diagram).
% At root level, layoutSignalFlow owns block positioning — beautifyFlat should
% only recurse into subsystems without moving top-level blocks around.
isRootLevel = strcmp(blkPath, bdroot(blkPath));

%% Pass 1: Baseline layout via arrangeSystem (skip if already signal-flow)
if doBaseline && ~isRootLevel
    if ~isAlreadySignalFlow(blkPath)
        try
            Simulink.BlockDiagram.arrangeSystem(blkPath);
        catch
        end
    end
end

if ~isRootLevel
    %% Pass -1: Enforce Inport/Outport edge positioning (AFTER arrangeSystem).
    %  HARD RULE: Inport blocks always on the left edge, Outport blocks always
    %  on the right edge. Must run after Baseline (arrangeSystem) so we can read
    %  the final consumer positions to align Inport Y with their destinations.
    enforcePortEdgePositions(blkPath);

    %% Pass 0: Chain alignment — detect main signal chain, align horizontally.
    %  Finds the longest forward path from any Inport to any Outport. Aligns
    %  all blocks on that chain to a single Y level (determined by the junction
    %  block with most connections). Secondary inputs (constants) move above/below.
    nChainAlign = alignMainChain(blkPath);

    %% Pass 0b: Name cleanup — hide names that overlap port lines.
    %  Sum/Product blocks: always hide (signs/symbol visible on face).
    %  Other blocks: if name below and a port exits below block, flip to above.
    nNameFix = fixNamePortOverlap(blkPath);

    %% Pass 1b: Reorder Sum block signs so forward-chain signal is on middle port.
    %  For a 3-input Sum, the middle port aligns with the outport Y. Putting the
    %  main (positive/forward) signal there makes it a straight through-line.
    nSumReorder = reorderSumForStraightThrough(blkPath);

    %% Pass 2: Move sources near consumers (conservative — only if far away)
    nMoved = moveSourcesNearConsumers(blkPath);

    %% Pass 3: Position fan-out taps near their source (reduce junction clutter)
    [nFanout, fanoutMoved] = positionFanoutTapsNearSource(blkPath);

    %% Pass 4: Move single-in/single-out computation blocks near consumer
    nCompMoved = moveComputationNearConsumer(blkPath, fanoutMoved);

    %% Pass 5: Insert Terminators on unused outports
    nTerms = insertTerminators(blkPath);

    %% Pass 6: Clean dangling lines
    nCleaned = cleanDanglingLines(blkPath);

    %% Pass 7: Align connected blocks vertically (eliminate diagonal lines)
    %  Only run if earlier passes changed something (avoids fight with Pass 10 on reruns)
    if nSumReorder + nMoved + nFanout + nCompMoved > 0
        nAligned = alignConnectedBlocks(blkPath);
    else
        nAligned = 0;
    end

    %% Pass 8+9: Atomic reroute — single-dst lines get smart routing,
    %%           multi-dst (3+) lines get comb-pattern routing (X-sorted add_line order)
    [nRouted, nComb] = rerouteAllLines(blkPath);

    %% Pass 8b: Reorder inports to reduce line crossings.
    %  Same logic as layoutSignalFlow Step 4b but works without an explicit chain.
    %  For each block with >=2 inports where some come from the left (forward)
    %  and some from the right (feedback), reorder so forward ports are on top
    %  and feedback ports on bottom. Only applies if crossing count decreases.
    nCrossReorder = reorderInportsForCrossings(blkPath);

    %% Pass 10: Final alignment — eliminate small vertical jogs introduced by earlier passes.
    %  Earlier passes (source moving, fanout positioning, computation moving) can shift
    %  blocks and create small Y offsets (5-50px) between connected ports that should be
    %  straight horizontal lines. This FINAL pass sweeps all single-dest lines and nudges
    %  the downstream block to align its inport Y with the source outport Y.
    %  Rule: straight horizontal lines are ALWAYS preferred over lines with small bends.
    if nChainAlign + nNameFix + nSumReorder + nMoved + nFanout + nCompMoved + nRouted + nComb + nCrossReorder > 0
        nFinalAlign = finalAlignForStraightLines(blkPath);
    else
        nFinalAlign = 0;
    end

    if verbose
        fprintf('beautifyFlat: %s — chain %d, nameFix %d, sumReorder %d, moved %d sources, %d fanout taps, %d compute, aligned %d, +%d terminators, cleaned %d lines, routed %d, comb %d, crossReorder %d, final-align %d.\n', ...
            blkPath, nChainAlign, nNameFix, nSumReorder, nMoved, nFanout, nCompMoved, nAligned, nTerms, nCleaned, nRouted, nComb, nCrossReorder, nFinalAlign);
    end
else
    if verbose
        fprintf('beautifyFlat: %s — skipping top-level passes (layoutSignalFlow owns this level).\n', blkPath);
    end
end

%% Recurse into child subsystems
if doRecurse
    childSubs = find_system(blkPath, 'SearchDepth', 1, 'BlockType', 'SubSystem');
    childSubs = childSubs(~strcmp(childSubs, blkPath));
    for i = 1:numel(childSubs)
        % Skip if it's a masked library block (don't touch internals)
        if strcmp(get_param(childSubs{i}, 'Mask'), 'on')
            continue;
        end
        % Skip if it contains a Stateflow chart
        sfBlks = find_system(childSubs{i}, 'SearchDepth', 1, 'BlockType', 'SubSystem', ...
            'SFBlockType', 'Chart');
        if ~isempty(sfBlks)
            continue;
        end
        beautifyFlat(childSubs{i}, 'Recurse', true, 'Verbose', verbose, 'Baseline', doBaseline);
    end
end

end

%% ===================================================================
%  BASELINE SKIP HEURISTIC
%  ===================================================================

function skip = isAlreadySignalFlow(blkPath)
%ISALREADYSIGNALFLOW True if blocks are already in left-to-right signal-flow order.
%   Checks whether the longest forward path (Inport → ... → Outport) has
%   monotonically increasing X coordinates. If so, arrangeSystem would destroy
%   a good layout — skip it.
%
%   Heuristic: trace each Inport forward (BFS, max 20 hops). If >=80% of
%   forward edges have srcX < dstX, the layout is already signal-flow.

    skip = false;
    allBlks = find_system(blkPath, 'SearchDepth', 1, 'Type', 'block');
    allBlks(strcmp(allBlks, blkPath)) = [];
    if numel(allBlks) < 3, return; end  % trivial — let arrangeSystem handle

    nForward = 0;  % edges where src.X < dst.X
    nBackward = 0; % edges where src.X >= dst.X

    for bi = 1:numel(allBlks)
        ph = get_param(allBlks{bi}, 'PortHandles');
        srcPos = get_param(allBlks{bi}, 'Position');
        srcXright = srcPos(3);  % right edge of source block
        for oi = 1:numel(ph.Outport)
            ln = get_param(ph.Outport(oi), 'Line');
            if ln == -1, continue; end
            dstPorts = get_param(ln, 'DstPortHandle');
            for di = 1:numel(dstPorts)
                if dstPorts(di) == -1, continue; end
                dstBlk = get_param(dstPorts(di), 'Parent');
                dstPos = get_param(dstBlk, 'Position');
                dstXleft = dstPos(1);  % left edge of dest block
                if srcXright <= dstXleft
                    nForward = nForward + 1;
                else
                    nBackward = nBackward + 1;
                end
            end
        end
    end

    totalEdges = nForward + nBackward;
    if totalEdges == 0, return; end

    forwardRatio = nForward / totalEdges;
    skip = (forwardRatio >= 0.80);
end

%% ===================================================================
%  PASS -1: ENFORCE INPORT/OUTPORT EDGE POSITIONS
%  ===================================================================

function enforcePortEdgePositions(blkPath)
%ENFORCEPORTEDGEPOSITIONS Move Inport blocks to left edge, Outport blocks to right edge.
%   HARD RULE: Inport blocks are always on the left, Outport blocks always on the right.
%   arrangeSystem often places them near their consumers, which violates signal-flow
%   convention and creates confusing backward-flowing lines.
%
%   Y placement: each port is placed at the Y coordinate of its first consumer
%   (for Inports) or source (for Outports), so lines are short and horizontal.

    % Find bounds of all non-port blocks to determine left/right edges
    allBlks = find_system(blkPath, 'SearchDepth', 1, 'Type', 'block');
    inportBlks = find_system(blkPath, 'SearchDepth', 1, 'BlockType', 'Inport');
    outportBlks = find_system(blkPath, 'SearchDepth', 1, 'BlockType', 'Outport');

    % Collect positions of non-port blocks to find diagram extent
    nonPortBlks = setdiff(allBlks, [inportBlks; outportBlks]);
    if isempty(nonPortBlks), return; end

    positions = zeros(numel(nonPortBlks), 4);
    for i = 1:numel(nonPortBlks)
        positions(i,:) = get_param(nonPortBlks{i}, 'Position');
    end
    xMin = min(positions(:,1));
    xMax = max(positions(:,3));

    % --- Place Inports on left edge at consumer Y ---
    nIn = numel(inportBlks);
    if nIn > 0
        targetYs = zeros(1, nIn);
        consumerXs = zeros(1, nIn);  % track leftmost consumer X per inport
        portNums = zeros(1, nIn);
        for i = 1:nIn
            portNums(i) = str2double(get_param(inportBlks{i}, 'Port'));
            % Find Y and X of first consumer (block this Inport feeds)
            ph = get_param(inportBlks{i}, 'PortHandles');
            targetY = NaN;
            consX = NaN;
            if ~isempty(ph.Outport)
                lineH = get_param(ph.Outport(1), 'Line');
                if lineH ~= -1
                    dstPorts = get_param(lineH, 'DstPortHandle');
                    if ~isempty(dstPorts) && dstPorts(1) ~= -1
                        dstPos = get_param(dstPorts(1), 'Position');
                        targetY = dstPos(2);  % Y of destination port
                        consX = dstPos(1);    % X of destination port
                    end
                end
            end
            targetYs(i) = targetY;
            consumerXs(i) = consX;
        end
        % Place inports so their output port is 30px left of the leftmost consumer.
        % Standard Inport width = 30. Output port is at right edge + ~5px.
        % So: inX + 30 + 5 + 30 = min(consumerXs)  =>  inX = min(consumerXs) - 65
        knownXs = consumerXs(~isnan(consumerXs));
        if isempty(knownXs)
            inX = xMin - 70;
        else
            inX = min(knownXs) - 65;
        end

        % For ports where consumer Y is unknown, use midpoint of known ones
        knownYs = targetYs(~isnan(targetYs));
        if isempty(knownYs)
            fallbackY = (min(positions(:,2)) + max(positions(:,4))) / 2;
        else
            fallbackY = mean(knownYs);
        end
        targetYs(isnan(targetYs)) = fallbackY;

        % Sort by TARGET Y (consumer position), not port number.
        % Ports must be placed top-to-bottom by where their consumers are,
        % regardless of port numbering. This avoids multi-turn lines.
        [sortedYs, sortIdx] = sort(targetYs);

        % Enforce minimum spacing on the Y-sorted order
        minSpacing = 30;
        for i = 2:nIn
            if sortedYs(i) - sortedYs(i-1) < minSpacing
                sortedYs(i) = sortedYs(i-1) + minSpacing;
            end
        end

        for i = 1:nIn
            blk = inportBlks{sortIdx(i)};
            % Standard Inport size: 30x14 (matches Simulink default)
            w = 30; h = 14;
            newY = sortedYs(i) - h/2;
            set_param(blk, 'Position', [inX, newY, inX+w, newY+h]);
            % Force orientation=right so output port faces right (signal flow)
            set_param(blk, 'Orientation', 'right');
        end
    end

    % --- Place Outports on right edge at source Y ---
    nOut = numel(outportBlks);
    if nOut > 0
        targetYs = zeros(1, nOut);
        sourceXs = zeros(1, nOut);  % track rightmost source X per outport
        portNums = zeros(1, nOut);
        for i = 1:nOut
            portNums(i) = str2double(get_param(outportBlks{i}, 'Port'));
            % Find Y and X of source (block feeding this Outport)
            pc = get_param(outportBlks{i}, 'PortConnectivity');
            targetY = NaN;
            srcX = NaN;
            if ~isempty(pc) && ~isempty(pc(1).SrcBlock) && pc(1).SrcBlock > 0
                srcPos = get_param(pc(1).SrcBlock, 'Position');
                targetY = (srcPos(2) + srcPos(4)) / 2;
                srcX = srcPos(3);  % right edge of source block
            end
            targetYs(i) = targetY;
            sourceXs(i) = srcX;
        end
        % Place outports so their input port is 30px right of the rightmost source.
        % Source X is the right edge of the source block (output port ~at that X).
        % Outport input port is at block left edge - ~5px offset.
        % So: sourceX + 30 + 5 = outX  =>  outX = max(sourceXs) + 35
        knownXs = sourceXs(~isnan(sourceXs));
        if isempty(knownXs)
            outX = xMax + 50;
        else
            outX = max(knownXs) + 35;
        end

        knownYs = targetYs(~isnan(targetYs));
        if isempty(knownYs)
            fallbackY = (min(positions(:,2)) + max(positions(:,4))) / 2;
        else
            fallbackY = mean(knownYs);
        end
        targetYs(isnan(targetYs)) = fallbackY;

        % Sort by TARGET Y (source position), not port number
        [sortedYs, sortIdx] = sort(targetYs);
        minSpacing = 30;
        for i = 2:nOut
            if sortedYs(i) - sortedYs(i-1) < minSpacing
                sortedYs(i) = sortedYs(i-1) + minSpacing;
            end
        end

        for i = 1:nOut
            blk = outportBlks{sortIdx(i)};
            % Standard Outport size: 30x14 (matches Simulink default)
            w = 30; h = 14;
            newY = sortedYs(i) - h/2;
            set_param(blk, 'Position', [outX, newY, outX+w, newY+h]);
            set_param(blk, 'Orientation', 'right');
        end
    end

    % --- Resolve overlaps between port blocks and other blocks ---
    % After placing Inports/Outports, check if they overlap any other block
    % in the same X zone. Push the non-port block away (up or down).
    portBlkPaths = [inportBlks(:); outportBlks(:)];
    allBlks = find_system(blkPath, 'SearchDepth', 1, 'Type', 'block');
    allBlks(strcmp(allBlks, blkPath)) = [];  % remove subsystem itself
    % Exclude port blocks from "other" set
    otherBlks = setdiff(allBlks, portBlkPaths);
    PAD = 10;  % minimum gap between port block and neighbor
    for pi = 1:numel(portBlkPaths)
        pPos = get_param(portBlkPaths{pi}, 'Position');
        for oi = 1:numel(otherBlks)
            oPos = get_param(otherBlks{oi}, 'Position');
            % Check overlap (with padding)
            if pPos(1) < oPos(3)+PAD && pPos(3) > oPos(1)-PAD && ...
               pPos(2) < oPos(4)+PAD && pPos(4) > oPos(2)-PAD
                % Overlap detected — push the other block away vertically
                pCenterY = (pPos(2) + pPos(4)) / 2;
                oCenterY = (oPos(2) + oPos(4)) / 2;
                oH = oPos(4) - oPos(2);
                if oCenterY <= pCenterY
                    % Other block is above or same — push it up
                    newTop = pPos(2) - PAD - oH;
                    set_param(otherBlks{oi}, 'Position', [oPos(1), newTop, oPos(3), newTop+oH]);
                else
                    % Other block is below — push it down
                    newTop = pPos(4) + PAD;
                    set_param(otherBlks{oi}, 'Position', [oPos(1), newTop, oPos(3), newTop+oH]);
                end
            end
        end
    end
end

%% ===================================================================
%  PASS 0: CHAIN ALIGNMENT
%  ===================================================================

function nMoved = alignMainChain(blkPath)
%ALIGNMAINCHAIN Detect the main signal chain and align it horizontally.
%   Finds the longest forward path from any Inport to any Outport using BFS.
%   Aligns all blocks on the chain to a single Y level (determined by the
%   first multi-input block on the chain, typically a Sum or Product junction).
%   Secondary inputs (Constants, single-output sources not on chain) are moved
%   above or below the chain with a short vertical stub.
%
%   Only moves blocks if they're >10px off the chain Y (avoids fighting with
%   arrangeSystem when layout is already close).

    nMoved = 0;
    srcTypes = {'Constant', 'Step', 'FromWorkspace', 'Clock'};

    % Find all Inport blocks (chain starting points)
    inports = find_system(blkPath, 'SearchDepth', 1, 'BlockType', 'Inport');
    if isempty(inports), return; end

    allBlocks = find_system(blkPath, 'SearchDepth', 1, 'Type', 'block');
    allBlocks = allBlocks(~strcmp(allBlocks, blkPath));
    if numel(allBlocks) < 3, return; end  % too simple to need chain alignment

    % BFS from each inport to find longest path to an Outport
    bestPath = {};
    bestLen = 0;
    bestHasIntegrator = false;

    for startIdx = 1:numel(inports)
        queue = {{inports{startIdx}}};
        while ~isempty(queue)
            curPath = queue{1};
            queue(1) = [];
            curBlk = curPath{end};

            ph = get_param(curBlk, 'PortHandles');
            extended = false;
            for op = 1:numel(ph.Outport)
                lineH = get_param(ph.Outport(op), 'Line');
                if lineH == -1, continue; end
                dstPorts = get_param(lineH, 'DstPortHandle');
                for dp = 1:numel(dstPorts)
                    if dstPorts(dp) == -1, continue; end
                    nextBlk = get_param(dstPorts(dp), 'Parent');
                    if ~startsWith(nextBlk, [blkPath '/']), continue; end
                    if any(strcmp(curPath, nextBlk)), continue; end
                    newPath = [curPath, {nextBlk}];
                    queue{end+1} = newPath; %#ok<AGROW>
                    extended = true;
                end
                if ~isempty(queue) && numel(queue) > 200
                    break;  % safety: limit BFS for large subsystems
                end
            end

            % Check if this path is the best
            pathLen = numel(curPath);
            hasInt = any(cellfun(@(b) strcmp(get_param(b,'BlockType'),'Integrator'), curPath));
            isBetter = pathLen > bestLen || ...
                       (pathLen == bestLen && hasInt && ~bestHasIntegrator);
            if isBetter
                bestLen = pathLen;
                bestPath = curPath;
                bestHasIntegrator = hasInt;
            end
        end
    end

    if bestLen < 3, return; end  % chain too short to matter

    % Determine chain Y: use the output Y of the first multi-input block on chain
    % (junction point where signals merge — this is the natural "signal level")
    chainY = [];
    for i = 1:numel(bestPath)
        ph = get_param(bestPath{i}, 'PortHandles');
        if numel(ph.Inport) >= 2 && ~isempty(ph.Outport)
            outPos = get_param(ph.Outport(1), 'Position');
            chainY = outPos(2);
            break;
        end
    end

    % Fallback: use the Y of the first Integrator on chain
    if isempty(chainY)
        for i = 1:numel(bestPath)
            if strcmp(get_param(bestPath{i}, 'BlockType'), 'Integrator')
                ph = get_param(bestPath{i}, 'PortHandles');
                if ~isempty(ph.Outport)
                    outPos = get_param(ph.Outport(1), 'Position');
                    chainY = outPos(2);
                    break;
                end
            end
        end
    end

    % Last fallback: median Y of chain blocks
    if isempty(chainY)
        ys = zeros(1, numel(bestPath));
        for i = 1:numel(bestPath)
            pos = get_param(bestPath{i}, 'Position');
            ys(i) = (pos(2) + pos(4)) / 2;
        end
        chainY = median(ys);
    end

    % Align chain blocks to chainY
    chainSet = containers.Map();
    for i = 1:numel(bestPath)
        chainSet(bestPath{i}) = true;
    end

    for i = 1:numel(bestPath)
        blk = bestPath{i};
        blkType = get_param(blk, 'BlockType');
        pos = get_param(blk, 'Position');
        ph = get_param(blk, 'PortHandles');

        % For Inport blocks (first on chain): align output to the DESTINATION
        % port it feeds (so the line is straight horizontal into the next block).
        if strcmp(blkType, 'Inport') && ~isempty(ph.Outport)
            lineH = get_param(ph.Outport(1), 'Line');
            if lineH ~= -1
                dstPorts = get_param(lineH, 'DstPortHandle');
                if ~isempty(dstPorts) && dstPorts(1) ~= -1
                    dstPortPos = get_param(dstPorts(1), 'Position');
                    srcPortPos = get_param(ph.Outport(1), 'Position');
                    dy = dstPortPos(2) - srcPortPos(2);
                    if abs(dy) > 3
                        newPos = pos + [0 dy 0 dy];
                        if ~wouldOverlapAny(newPos, blk, allBlocks, 5)
                            set_param(blk, 'Position', newPos);
                            nMoved = nMoved + 1;
                        end
                    end
                end
            end
            continue;
        end

        % For other chain blocks: align outport Y to chainY
        if ~isempty(ph.Outport)
            portY = get_param(ph.Outport(1), 'Position');
            portY = portY(2);
        elseif ~isempty(ph.Inport)
            portY = get_param(ph.Inport(1), 'Position');
            portY = portY(2);
        else
            continue;
        end

        dy = chainY - portY;
        if abs(dy) > 10  % only move if significant offset
            newPos = pos + [0 dy 0 dy];
            if ~wouldOverlapAny(newPos, blk, allBlocks, 5)
                set_param(blk, 'Position', newPos);
                nMoved = nMoved + 1;
            end
        end
    end

    % Move secondary inputs (Constants not on chain) above/below chain blocks
    % they feed. "Above" = 40px above the chain block's top edge.
    for i = 1:numel(allBlocks)
        blk = allBlocks{i};
        if chainSet.isKey(blk), continue; end  % skip chain blocks

        blkType = get_param(blk, 'BlockType');
        if ~ismember(blkType, srcTypes), continue; end

        ph = get_param(blk, 'PortHandles');
        if isempty(ph.Outport), continue; end
        lineH = get_param(ph.Outport(1), 'Line');
        if lineH == -1, continue; end
        dstPorts = get_param(lineH, 'DstPortHandle');
        if isempty(dstPorts) || dstPorts(1) == -1, continue; end

        % Find if this source feeds a chain block
        dstBlk = get_param(dstPorts(1), 'Parent');
        if ~chainSet.isKey(dstBlk), continue; end

        % Determine which side of the destination block this source should go:
        % If it feeds a port BELOW the block center → place BELOW (avoids crossing
        % the main chain line which enters from the left at/above center).
        % If it feeds a port AT or ABOVE center → place ABOVE.
        %
        % X placement: align with the chain block that PRECEDES the destination
        % (the block feeding port 1). This nestles the secondary input in the gap
        % between chain blocks rather than stacking it directly on the destination.
        dstPos = get_param(dstBlk, 'Position');
        srcPos = get_param(blk, 'Position');
        srcW = srcPos(3) - srcPos(1);
        srcH = srcPos(4) - srcPos(2);

        dstCenterY = (dstPos(2) + dstPos(4)) / 2;
        dstPortPos = get_param(dstPorts(1), 'Position');
        feedsBelow = dstPortPos(2) > dstCenterY;

        % Find the predecessor chain block (feeds port 1 of dstBlk)
        dstBlkPh = get_param(dstBlk, 'PortHandles');
        predX = dstPos(1);  % fallback: align with destination
        if numel(dstBlkPh.Inport) >= 1
            predLine = get_param(dstBlkPh.Inport(1), 'Line');
            if predLine ~= -1
                predBlkH = get_param(predLine, 'SrcBlockHandle');
                if predBlkH ~= -1
                    predPos = get_param(predBlkH, 'Position');
                    predX = predPos(1);  % align X with predecessor
                end
            end
        end

        newX = predX;
        if feedsBelow
            newY = dstPos(4) + 20;  % 20px gap below chain block
        else
            newY = dstPos(2) - 40 - srcH;  % 40px gap above chain block
        end
        newPos = [newX, newY, newX + srcW, newY + srcH];

        if ~wouldOverlapAny(newPos, blk, allBlocks, 5)
            set_param(blk, 'Position', newPos);
            nMoved = nMoved + 1;
        end
    end

    % Reroute lines after moves to clean up routing
    if nMoved > 0
        lines = find_system(blkPath, 'SearchDepth', 1, 'FindAll', 'on', 'Type', 'line');
        conns = zeros(0, 2);
        for j = 1:numel(lines)
            srcPort = get_param(lines(j), 'SrcPortHandle');
            dstPort = get_param(lines(j), 'DstPortHandle');
            if srcPort ~= -1 && ~isempty(dstPort)
                for k = 1:numel(dstPort)
                    if dstPort(k) ~= -1
                        conns(end+1, :) = [srcPort, dstPort(k)]; %#ok<AGROW>
                    end
                end
            end
        end
        delete_line(lines);
        for j = 1:size(conns, 1)
            try
                add_line(blkPath, conns(j,1), conns(j,2), 'autorouting', 'smart');
            catch
            end
        end
    end
end

%% ===================================================================
%  PASS 0b: FIX NAME-PORT OVERLAP
%  ===================================================================

function nFixed = fixNamePortOverlap(blkPath)
%FIXNAMEPORTOVERLAP Hide or flip block names that overlap with port lines.
%   Rules:
%     1. Sum/Product blocks: always hide name (signs/symbol visible on face)
%     2. Other blocks: if name is below and a port Y extends below block bottom,
%        or name is above and a port Y extends above block top → flip name side.
%        If BOTH sides have ports extending beyond → hide name.

    nFixed = 0;
    hideTypes = {'Sum', 'Product'};
    nameHeight = 12;  % approximate name text height in px

    allBlocks = find_system(blkPath, 'SearchDepth', 1, 'Type', 'block');
    allBlocks = allBlocks(~strcmp(allBlocks, blkPath));

    for i = 1:numel(allBlocks)
        blk = allBlocks{i};
        blkType = get_param(blk, 'BlockType');
        showName = get_param(blk, 'ShowName');
        if strcmp(showName, 'off'), continue; end  % already hidden

        % Rule 1: Sum/Product — always hide
        if ismember(blkType, hideTypes)
            set_param(blk, 'ShowName', 'off');
            nFixed = nFixed + 1;
            continue;
        end

        % Rule 2: Check if name area conflicts with port lines
        pos = get_param(blk, 'Position');
        namePlacement = get_param(blk, 'NamePlacement');
        ph = get_param(blk, 'PortHandles');

        % Check if any port extends below block bottom or above block top
        hasPortBelow = false;
        hasPortAbove = false;
        allPorts = [ph.Inport, ph.Outport];
        for p = 1:numel(allPorts)
            pPos = get_param(allPorts(p), 'Position');
            if pPos(2) > pos(4) + 3  % port Y below block bottom
                hasPortBelow = true;
            end
            if pPos(2) < pos(2) - 3  % port Y above block top
                hasPortAbove = true;
            end
        end

        if strcmp(namePlacement, 'normal') && hasPortBelow
            % Name below conflicts with port below
            if ~hasPortAbove
                set_param(blk, 'NamePlacement', 'alternate');  % flip to above
                nFixed = nFixed + 1;
            else
                set_param(blk, 'ShowName', 'off');  % both sides have ports
                nFixed = nFixed + 1;
            end
        elseif strcmp(namePlacement, 'alternate') && hasPortAbove
            % Name above conflicts with port above
            if ~hasPortBelow
                set_param(blk, 'NamePlacement', 'normal');  % flip to below
                nFixed = nFixed + 1;
            else
                set_param(blk, 'ShowName', 'off');  % both sides have ports
                nFixed = nFixed + 1;
            end
        end
    end
end

%% ===================================================================
%  PASS 2: MOVE SOURCES NEAR CONSUMERS (CONSERVATIVE)
%  ===================================================================

function nMoved = moveSourcesNearConsumers(blkPath)
%MOVESOURCESNEARCONSUMERS Nudge source blocks closer to the port they feed.
%   Only moves a source if it is more than 200px away from its consumer.
%   Places it to the left of the destination port, aligned vertically.

    srcTypes = {'Constant', 'Step', 'FromWorkspace'};
    srcGap = 20;
    distThreshold = 200;  % Only move if farther than this
    nMoved = 0;

    for t = 1:numel(srcTypes)
        srcBlocks = find_system(blkPath, 'SearchDepth', 1, 'BlockType', srcTypes{t});
        for si = 1:numel(srcBlocks)
            ph = get_param(srcBlocks{si}, 'PortHandles');
            if isempty(ph.Outport), continue; end

            lineH = get_param(ph.Outport(1), 'Line');
            if lineH == -1, continue; end

            dstPorts = get_param(lineH, 'DstPortHandle');
            if isempty(dstPorts) || dstPorts(1) == -1, continue; end

            % Get destination port position
            dstPortPos = get_param(dstPorts(1), 'Position');  % [x, y]
            dstBlkPos = get_param(get_param(dstPorts(1), 'Parent'), 'Position');

            % Get current source position
            srcPos = get_param(srcBlocks{si}, 'Position');
            srcCenterX = (srcPos(1) + srcPos(3)) / 2;
            srcCenterY = (srcPos(2) + srcPos(4)) / 2;

            % Measure distance from source center to destination port
            dist = sqrt((srcCenterX - dstPortPos(1))^2 + (srcCenterY - dstPortPos(2))^2);

            % Only move if significantly far away
            if dist > distThreshold
                w = srcPos(3) - srcPos(1);
                h = srcPos(4) - srcPos(2);
                newX = dstBlkPos(1) - w - srcGap;
                newY = dstPortPos(2) - h/2;
                set_param(srcBlocks{si}, 'Position', [newX, newY, newX+w, newY+h]);
                nMoved = nMoved + 1;
            end
        end
    end
end

%% ===================================================================
%  PASS 3: POSITION FAN-OUT TAPS ALONG TRUNK
%  ===================================================================

function [nMoved, movedBlocks] = positionFanoutTapsNearSource(blkPath)
%POSITIONFANOUTTAPSNEARSOURCE Position fan-out tap blocks above/below the trunk.
%   When a signal fans out to many destinations, auxiliary tap blocks
%   (single-input blocks that are NOT on the main forward chain) should
%   sit directly above or below the horizontal trunk line, at an X position
%   that creates a short vertical stub from the trunk.
%
%   Positioning rule:
%     - FORWARD taps (output goes rightward to consumer): place just LEFT
%       of the consumer, above or below the trunk
%     - FEEDBACK taps (output goes leftward): place at a natural X along
%       the trunk (between source and where the trunk reaches)
%
%   This creates clean perpendicular branches instead of long diagonals.

    nMoved = 0;
    movedBlocks = {};  % track which blocks were positioned by this pass
    vertOffset = 120;  % vertical distance above/below trunk for tap blocks
    leftGap = 30;      % horizontal gap when placing left of consumer

    allBlocks = find_system(blkPath, 'SearchDepth', 1, 'Type', 'block');
    allBlocks = allBlocks(~strcmp(allBlocks, blkPath));

    % Find source ports with high fan-out (3+ destinations) by checking each block's outports
    highFanoutPorts = [];  % port handles with 3+ destinations
    for bi = 1:numel(allBlocks)
        ph = get_param(allBlocks{bi}, 'PortHandles');
        for op = 1:numel(ph.Outport)
            lineH = get_param(ph.Outport(op), 'Line');
            if lineH == -1, continue; end
            dstPorts = get_param(lineH, 'DstPortHandle');
            nDst = sum(dstPorts ~= -1);
            if nDst >= 3
                highFanoutPorts(end+1) = ph.Outport(op); %#ok<AGROW>
            end
        end
    end

    % For each high-fan-out source port, reposition tap blocks
    for i = 1:numel(highFanoutPorts)
        sp = highFanoutPorts(i);
        srcBlk = get_param(sp, 'Parent');
        srcPos = get_param(srcBlk, 'Position');
        srcPortPos = get_param(sp, 'Position');  % [x, y] of the output port
        trunkY = srcPortPos(2);  % horizontal trunk Y level

        % Find all destination blocks via the line's DstPortHandle
        lineH = get_param(sp, 'Line');
        allDstPorts = get_param(lineH, 'DstPortHandle');
        dstBlocks = {};
        for k = 1:numel(allDstPorts)
            if allDstPorts(k) ~= -1
                dstBlocks{end+1} = get_param(allDstPorts(k), 'Parent'); %#ok<AGROW>
            end
        end

        % Identify "tap" blocks: single-input, NOT on the main forward chain
        tapBlocks = {};
        tapIsAbove = [];  % track placement: true=above trunk, false=below
        for j = 1:numel(dstBlocks)
            dstBlk = dstBlocks{j};
            dstPos = get_param(dstBlk, 'Position');
            dstPh = get_param(dstBlk, 'PortHandles');

            % Must have exactly 1 inport (single-input block)
            if numel(dstPh.Inport) ~= 1, continue; end

            % Must NOT be on the main forward chain
            % Heuristic: a forward-chain block feeds a multi-input block to its right
            isForward = false;
            if ~isempty(dstPh.Outport)
                outLine = get_param(dstPh.Outport(1), 'Line');
                if outLine ~= -1
                    outDst = get_param(outLine, 'DstPortHandle');
                    for od = 1:numel(outDst)
                        if outDst(od) == -1, continue; end
                        outDstBlk = get_param(outDst(od), 'Parent');
                        outDstPos = get_param(outDstBlk, 'Position');
                        outDstPh = get_param(outDstBlk, 'PortHandles');
                        if outDstPos(1) > dstPos(3) && numel(outDstPh.Inport) >= 2
                            isForward = true;
                            break;
                        end
                    end
                end
            end
            if isForward, continue; end

            % Only move blocks that are clearly MISPLACED:
            % - Behind source (X < srcPos(3) - signals can't flow backward without routing)
            % - Overlapping or very close to source's X column (crowding the fan-out point)
            dstCenterY = (dstPos(2) + dstPos(4)) / 2;
            isBehindSource = dstPos(3) <= srcPos(3) + 10;
            isCrowdingSource = dstPos(1) < srcPos(3) + 80 && ...
                abs(dstCenterY - trunkY) < 200;
            if ~isBehindSource && ~isCrowdingSource
                continue;  % Block is already forward of source with clearance — leave it
            end

            % This is a candidate tap block
            tapBlocks{end+1} = dstBlk; %#ok<AGROW>

            % Determine placement: above or below trunk
            % Use current Y as hint — preserve user's intent if already displaced
            if dstCenterY < trunkY
                tapIsAbove(end+1) = true; %#ok<AGROW>
            else
                tapIsAbove(end+1) = false; %#ok<AGROW>
            end
        end

        if isempty(tapBlocks), continue; end

        % Position each tap block in a GAP at its Y-band
        for j = 1:numel(tapBlocks)
            blk = tapBlocks{j};
            curPos = get_param(blk, 'Position');
            w = curPos(3) - curPos(1);
            h = curPos(4) - curPos(2);

            % Determine target Y position first (above or below trunk)
            % Above trunk: smaller offset (tap stays close, short vertical stub up)
            % Below trunk: larger offset (secondary rail below)
            if tapIsAbove(j)
                newY = trunkY - 40 - h;  % close above trunk
            else
                newY = trunkY + vertOffset;  % well below trunk (secondary rail)
            end
            tapYCenter = newY + h/2;

            % Build occupied X-ranges ONLY for blocks at similar Y level
            % (within 50px of the tap's target Y center)
            yBand = 50;
            occupiedRanges = zeros(0, 2);
            for bi = 1:numel(allBlocks)
                if any(strcmp(allBlocks{bi}, tapBlocks)), continue; end
                bp = get_param(allBlocks{bi}, 'Position');
                bpCenterY = (bp(2) + bp(4)) / 2;
                if abs(bpCenterY - tapYCenter) < yBand + (bp(4)-bp(2))/2
                    occupiedRanges(end+1, :) = [bp(1), bp(3)]; %#ok<AGROW>
                end
            end
            occupiedRanges = sortrows(occupiedRanges, 1);

            % Find consumer X for target positioning
            blkPh = get_param(blk, 'PortHandles');
            consumerX = [];
            if ~isempty(blkPh.Outport)
                outLine = get_param(blkPh.Outport(1), 'Line');
                if outLine ~= -1
                    outDst = get_param(outLine, 'DstPortHandle');
                    if ~isempty(outDst) && outDst(1) ~= -1
                        consBlk = get_param(outDst(1), 'Parent');
                        consPos2 = get_param(consBlk, 'Position');
                        consumerX = consPos2(1);
                    end
                end
            end

            if isempty(consumerX)
                targetX = srcPos(3) + 150;
            elseif tapIsAbove(j)
                % Above trunk: bias toward consumer (short output line)
                targetX = consumerX - w - 90;
            else
                % Below trunk: place past the first trunk-level block downstream of source.
                % This creates visual separation from the source column and lets the
                % signal flow along a "secondary rail" below the trunk.
                firstTrunkRight = srcPos(3);
                for fi = 1:size(occupiedRanges, 1)
                    % occupiedRanges is Y-band filtered, but we need trunk-level blocks.
                    % Use allBlocks to find first trunk-level block right of source.
                end
                % Search all blocks at trunk level for the first one past source
                for fi = 1:numel(allBlocks)
                    if any(strcmp(allBlocks{fi}, tapBlocks)), continue; end
                    bp = get_param(allBlocks{fi}, 'Position');
                    bpCenterY = (bp(2) + bp(4)) / 2;
                    % Trunk-level: within 80px of trunk Y
                    if abs(bpCenterY - trunkY) > 80, continue; end
                    % Must be right of source
                    if bp(1) <= srcPos(3), continue; end
                    % Track the rightmost edge of nearby trunk blocks
                    if bp(3) > firstTrunkRight && bp(3) < srcPos(3) + 300
                        firstTrunkRight = bp(3);
                    end
                end
                targetX = firstTrunkRight + 10;
            end

            % Find gaps in the Y-band occupied ranges
            minGapNeeded = w + 10;
            gaps = zeros(0, 2);
            prevRight = srcPos(3);
            for gi = 1:size(occupiedRanges, 1)
                gapStart = prevRight;
                gapEnd = occupiedRanges(gi, 1);
                if gapEnd - gapStart >= minGapNeeded
                    gaps(end+1, :) = [gapStart, gapEnd]; %#ok<AGROW>
                end
                prevRight = max(prevRight, occupiedRanges(gi, 2));
            end
            % Add a large trailing gap
            gaps(end+1, :) = [prevRight, prevRight + 500]; %#ok<AGROW>

            % Choose gap closest to targetX
            bestX = [];
            bestDist = inf;
            for gi = 1:size(gaps, 1)
                if gaps(gi, 1) < srcPos(3), continue; end
                gapCenter = (gaps(gi, 1) + gaps(gi, 2)) / 2;
                % Clamp gapCenter to targetX if gap is large enough
                candidateX = max(gaps(gi,1) + 5, min(targetX - w/2, gaps(gi,2) - w - 5));
                d = abs(candidateX + w/2 - targetX);
                if d < bestDist
                    bestDist = d;
                    bestX = candidateX;
                end
            end

            if isempty(bestX)
                bestX = srcPos(3) + 50;
            end

            newPos = [bestX, newY, bestX + w, newY + h];

            if ~wouldOverlapAny(newPos, blk, allBlocks, 5)
                set_param(blk, 'Position', newPos);
                movedBlocks{end+1} = blk; %#ok<AGROW>
                nMoved = nMoved + 1;
            end
        end
    end
end

%% ===================================================================
%  PASS 4: MOVE COMPUTATION BLOCKS NEAR CONSUMER
%  ===================================================================

function nMoved = moveComputationNearConsumer(blkPath, excludeBlocks)
%MOVECOMPUTATIONNEARCONSUMER Move single-in/single-out blocks near their consumer.
%   Blocks with exactly 1 inport and 1 outport (e.g., Math, Gain, Fcn) that
%   are far from their downstream consumer get moved to sit just left of it.
%   Principle: short branches, not long horizontal runs.
%   Only moves if distance from output to consumer > threshold and won't overlap.
%   Blocks in excludeBlocks (cell array of paths) are skipped.

    if nargin < 2, excludeBlocks = {}; end
    nMoved = 0;
    distThreshold = 200;
    gap = 20;

    allBlocks = find_system(blkPath, 'SearchDepth', 1, 'Type', 'block');
    allBlocks = allBlocks(~strcmp(allBlocks, blkPath));

    % Skip types that are sources, sinks, or multi-port by nature
    skipTypes = {'Inport', 'Outport', 'Constant', 'Step', 'FromWorkspace', ...
                 'Terminator', 'Ground', 'SubSystem', 'Integrator', 'Sum'};

    for i = 1:numel(allBlocks)
        blk = allBlocks{i};
        % Skip blocks already positioned by fanout pass
        if any(strcmp(blk, excludeBlocks)), continue; end
        blkType = get_param(blk, 'BlockType');
        if ismember(blkType, skipTypes), continue; end

        ph = get_param(blk, 'PortHandles');

        % Must have exactly 1 inport and 1 outport
        if numel(ph.Inport) ~= 1 || numel(ph.Outport) ~= 1
            continue;
        end

        % Find the consumer (downstream block)
        lineH = get_param(ph.Outport(1), 'Line');
        if lineH == -1, continue; end
        dstPorts = get_param(lineH, 'DstPortHandle');
        if isempty(dstPorts) || dstPorts(1) == -1, continue; end

        % Get consumer block position
        dstBlk = get_param(dstPorts(1), 'Parent');
        dstBlkPos = get_param(dstBlk, 'Position');
        dstPortPos = get_param(dstPorts(1), 'Position');

        % Get current block position
        curPos = get_param(blk, 'Position');
        w = curPos(3) - curPos(1);
        h = curPos(4) - curPos(2);

        % Measure distances
        xDistToConsumer = dstBlkPos(1) - curPos(3);  % right edge to consumer left

        % Check distance to source (upstream block)
        srcLineH = get_param(ph.Inport(1), 'Line');
        if srcLineH == -1, continue; end
        srcPort = get_param(srcLineH, 'SrcPortHandle');
        if srcPort == -1, continue; end
        srcBlk = get_param(srcPort, 'Parent');
        srcBlkPos = get_param(srcBlk, 'Position');
        xDistToSource = curPos(1) - srcBlkPos(3);  % left edge to source right

        % Only move if:
        %   1. Far from consumer (long horizontal run to close), OR
        %   2. Placed BEHIND its source (backward signal flow — always fix)
        isBackward = curPos(3) <= srcBlkPos(1);  % block's right edge <= source's left edge
        if ~isBackward && xDistToConsumer < distThreshold
            continue;  % forward and already near consumer — leave it
        end
        if ~isBackward && xDistToSource < 100
            continue;  % forward and near source — part of a visual branch rail
        end

        % New position: just left of the consumer, aligned with dest port Y
        newX = dstBlkPos(1) - w - gap;
        newY = dstPortPos(2) - h/2;
        newPos = [newX, newY, newX+w, newY+h];

        % Check overlap
        if ~wouldOverlapAny(newPos, blk, allBlocks, 5)
            set_param(blk, 'Position', newPos);
            nMoved = nMoved + 1;
        end
    end
end

function overlap = wouldOverlapAny(newPos, blkToMove, allBlocks, pad)
%WOULDOVERLAPANY Check if placing blkToMove at newPos overlaps any other block.
    overlap = false;
    a = [newPos(1)-pad, newPos(2)-pad, newPos(3)+pad, newPos(4)+pad];
    for i = 1:numel(allBlocks)
        if strcmp(allBlocks{i}, blkToMove), continue; end
        b = get_param(allBlocks{i}, 'Position');
        if a(1) < b(3) && a(3) > b(1) && a(2) < b(4) && a(4) > b(2)
            overlap = true;
            return;
        end
    end
end

%% ===================================================================
%  PASS 5: ALIGN CONNECTED BLOCKS
%  ===================================================================

function nAligned = alignConnectedBlocks(blkPath)
%ALIGNCONNECTEDBLOCKS Nudge single-connection block pairs to share Y.
%   Only moves a block if:
%     - Y offset between ports is 5-50px (small misalignment worth fixing)
%     - The block has at most 1 inport (leaf/simple block)
%     - Moving it won't overlap any existing block
%   Prefers moving the smaller block.

    nAligned = 0;
    yThreshMin = 5;
    yThreshMax = 50;
    overlapPad = 5;  % padding around blocks for overlap check

    % Collect all block positions for overlap checking
    allBlocks = find_system(blkPath, 'SearchDepth', 1, 'Type', 'block');
    allBlocks = allBlocks(~strcmp(allBlocks, blkPath));

    lines = find_system(blkPath, 'SearchDepth', 1, 'FindAll', 'on', 'Type', 'line');
    movedBlocks = containers.Map();

    for i = 1:numel(lines)
        try
            srcPort = get_param(lines(i), 'SrcPortHandle');
            dstPort = get_param(lines(i), 'DstPortHandle');
            if srcPort == -1, continue; end
            if isempty(dstPort) || (isscalar(dstPort) && dstPort == -1), continue; end
            if numel(dstPort) > 1, continue; end

            srcBlk = get_param(srcPort, 'Parent');
            dstBlk = get_param(dstPort(1), 'Parent');
            if strcmp(srcBlk, dstBlk), continue; end

            srcPh = get_param(srcBlk, 'PortHandles');
            dstPh = get_param(dstBlk, 'PortHandles');

            srcPortPos = get_param(srcPort, 'Position');
            dstPortPos = get_param(dstPort(1), 'Position');
            yOffset = abs(srcPortPos(2) - dstPortPos(2));
            xOffset = abs(srcPortPos(1) - dstPortPos(1));

            if yOffset < yThreshMin || yOffset > yThreshMax
                continue;
            end

            % Only align if it's a mostly-horizontal connection (xOffset > 2*yOffset)
            % Don't align vertical taps from trunk lines
            if xOffset < 2 * yOffset
                continue;
            end

            srcPos = get_param(srcBlk, 'Position');
            dstPos = get_param(dstBlk, 'Position');
            srcArea = (srcPos(3)-srcPos(1)) * (srcPos(4)-srcPos(2));
            dstArea = (dstPos(3)-dstPos(1)) * (dstPos(4)-dstPos(2));

            moved = false;
            if srcArea <= dstArea && ~movedBlocks.isKey(srcBlk) && numel(srcPh.Inport) <= 1
                dy = dstPortPos(2) - srcPortPos(2);
                newPos = srcPos + [0 dy 0 dy];
                if ~wouldOverlapAny(newPos, srcBlk, allBlocks, overlapPad)
                    set_param(srcBlk, 'Position', newPos);
                    movedBlocks(srcBlk) = true;
                    moved = true;
                end
            end
            if ~moved && ~movedBlocks.isKey(dstBlk) && numel(dstPh.Outport) <= 1
                dy = srcPortPos(2) - dstPortPos(2);
                newPos = dstPos + [0 dy 0 dy];
                if ~wouldOverlapAny(newPos, dstBlk, allBlocks, overlapPad)
                    set_param(dstBlk, 'Position', newPos);
                    movedBlocks(dstBlk) = true;
                    moved = true;
                end
            end
            if moved
                nAligned = nAligned + 1;
            end
        catch
        end
    end
end


%% ===================================================================
%  PASS 3: INSERT TERMINATORS
%  ===================================================================

function nTerms = insertTerminators(blkPath)
%INSERTTERMINATORS Add Terminator blocks on unconnected outports.

    nTerms = 0;
    allBlocks = find_system(blkPath, 'SearchDepth', 1, 'Type', 'block');
    allBlocks = allBlocks(~strcmp(allBlocks, blkPath));

    for i = 1:numel(allBlocks)
        blkType = get_param(allBlocks{i}, 'BlockType');
        % Don't add terminators to Outport blocks themselves
        if strcmp(blkType, 'Outport'), continue; end
        if strcmp(blkType, 'Terminator'), continue; end

        ph = get_param(allBlocks{i}, 'PortHandles');
        for op = 1:numel(ph.Outport)
            lineH = get_param(ph.Outport(op), 'Line');
            if lineH == -1
                % Unconnected outport — add Terminator
                % Place it to the right of the parent block (not just the port)
                blkPos = get_param(allBlocks{i}, 'Position');
                portPos = get_param(ph.Outport(op), 'Position');
                tW = 20; tH = 14;
                tX = max(portPos(1), blkPos(3)) + 15;  % clear of parent block
                tPos = [tX, portPos(2)-tH/2, tX+tW, portPos(2)+tH/2];

                termName = sprintf('Term_%d', nTerms+1);
                termPath = [blkPath '/' termName];
                try
                    add_block('built-in/Terminator', termPath, 'Position', tPos);
                    % Connect
                    termPh = get_param(termPath, 'PortHandles');
                    add_line(blkPath, ph.Outport(op), termPh.Inport(1), 'autorouting', 'smart');
                    nTerms = nTerms + 1;
                catch
                end
            end
        end
    end
end

%% ===================================================================
%  PASS 4: CLEAN DANGLING LINES
%  ===================================================================

function nCleaned = cleanDanglingLines(blkPath)
%CLEANDANGLINGLINES Delete lines with no source or no destination.

    nCleaned = 0;
    lines = find_system(blkPath, 'SearchDepth', 1, 'FindAll', 'on', 'Type', 'line');

    for i = 1:numel(lines)
        try
            srcPort = get_param(lines(i), 'SrcPortHandle');
            dstPort = get_param(lines(i), 'DstPortHandle');
            if srcPort == -1 || (isscalar(dstPort) && dstPort == -1)
                delete_line(lines(i));
                nCleaned = nCleaned + 1;
            end
        catch
            % Line may already be deleted (child of a branched line)
        end
    end
end

%% ===================================================================
%  PASS 1b: REORDER SUM SIGNS FOR STRAIGHT THROUGH-LINE
%  ===================================================================

function nReordered = reorderSumForStraightThrough(blkPath)
%REORDERSUMFORSTRAIGHTTHROUGHLINE Put the forward-chain signal on the middle port.
%   Rule 4: For a Sum block with 3 inputs on the forward chain, the main
%   signal (positive/driving) should arrive at the MIDDLE port. The middle
%   port's Y aligns with the outport Y, so the forward path becomes a
%   straight horizontal line through the Sum. Auxiliary (negative) inputs
%   arrive from top and bottom.
%
%   Detection: The "forward" input is the one whose source block's outport Y
%   is closest to the Sum block's center Y (most horizontally aligned).
%   If signs are already arranged with that input in the middle, skip.
%
%   Only acts on Sum blocks with exactly 3 inputs (the common case).
%   Does not touch 2-input or 4+ input Sums.

    nReordered = 0;
    sumBlocks = find_system(blkPath, 'SearchDepth', 1, 'BlockType', 'Sum');

    for si = 1:numel(sumBlocks)
        blk = sumBlocks{si};
        signs = get_param(blk, 'Inputs');

        % Only handle 3-input Sums with +/- signs (not spacer '|')
        signChars = signs(signs == '+' | signs == '-');
        if numel(signChars) ~= 3, continue; end

        ph = get_param(blk, 'PortHandles');
        if numel(ph.Inport) ~= 3, continue; end
        if isempty(ph.Outport), continue; end

        % Find the forward-chain input: the POSITIVE input whose source is most
        % horizontally aligned (smallest Y offset from Sum's outport Y).
        % Only positive inputs are candidates — negative inputs are auxiliary.
        outPortY = get_param(ph.Outport(1), 'Position');
        outPortY = outPortY(2);

        srcYOffsets = inf(1, 3);
        for ip = 1:3
            % Only consider positive inputs as forward candidates
            if signChars(ip) ~= '+', continue; end
            lineH = get_param(ph.Inport(ip), 'Line');
            if lineH == -1, continue; end
            srcPort = get_param(lineH, 'SrcPortHandle');
            if srcPort == -1, continue; end
            srcPos = get_param(srcPort, 'Position');
            srcYOffsets(ip) = abs(srcPos(2) - outPortY);
        end

        % The forward input is the positive one with smallest Y offset to output
        [~, fwdIdx] = min(srcYOffsets);

        % Is it already in the middle (port 2)?
        if fwdIdx == 2, continue; end

        % Reorder: put the forward signal's sign in position 2
        % Swap the sign at fwdIdx with the sign at position 2
        newSigns = signChars;
        newSigns(fwdIdx) = signChars(2);
        newSigns(2) = signChars(fwdIdx);

        % Also need to swap the actual line connections
        % Delete all 3 input lines, then reconnect in new order
        srcPorts = zeros(1, 3);
        for ip = 1:3
            lineH = get_param(ph.Inport(ip), 'Line');
            if lineH == -1
                srcPorts(ip) = -1;
            else
                srcPorts(ip) = get_param(lineH, 'SrcPortHandle');
            end
        end

        % Only proceed if all 3 inputs are connected
        if any(srcPorts == -1), continue; end

        % Delete all input lines
        for ip = 1:3
            lineH = get_param(ph.Inport(ip), 'Line');
            if lineH ~= -1
                try delete_line(lineH); catch, end
            end
        end

        % Reconnect with swapped order: port fwdIdx's source -> port 2,
        % port 2's source -> port fwdIdx
        newSrcOrder = [1, 2, 3];
        newSrcOrder(2) = fwdIdx;
        newSrcOrder(fwdIdx) = 2;

        % Refresh port handles after line deletion
        ph = get_param(blk, 'PortHandles');
        for ip = 1:3
            try
                add_line(blkPath, srcPorts(newSrcOrder(ip)), ph.Inport(ip), ...
                    'autorouting', 'smart');
            catch
            end
        end

        % Update signs
        set_param(blk, 'Inputs', char(newSigns));

        % After reorder, align Sum block so its middle inport Y matches the
        % forward source's outport Y. This eliminates the jog created by
        % putting the forward signal on the middle port.
        ph = get_param(blk, 'PortHandles');
        midPortY = get_param(ph.Inport(2), 'Position');
        midPortY = midPortY(2);
        fwdLine = get_param(ph.Inport(2), 'Line');
        if fwdLine ~= -1
            fwdSrcPort = get_param(fwdLine, 'SrcPortHandle');
            if fwdSrcPort ~= -1
                fwdSrcY = get_param(fwdSrcPort, 'Position');
                fwdSrcY = fwdSrcY(2);
                yShift = midPortY - fwdSrcY;
                if abs(yShift) > 3
                    blkPos = get_param(blk, 'Position');
                    newBlkPos = blkPos + [0, -yShift, 0, -yShift];
                    allBlks = find_system(blkPath, 'SearchDepth', 1, 'Type', 'block');
                    allBlks = allBlks(~strcmp(allBlks, blkPath));
                    if ~wouldOverlapAny(newBlkPos, blk, allBlks, 5)
                        set_param(blk, 'Position', newBlkPos);
                    end
                end
            end
        end

        nReordered = nReordered + 1;
    end
end

%% ===================================================================
%  PASS 8+9: ATOMIC REROUTE (single-dst smart + multi-dst comb)
%  ===================================================================

function [nRouted, nComb] = rerouteAllLines(blkPath)
%REROUTEALLLINES Atomic reroute pass — handles both single and multi-dst.
%   Iterates over all block outports (not find_system lines, which return
%   stale handles on branched trees). For each source port:
%     - 1 destination: delete + reconnect with smart autorouting
%     - 2 destinations: leave untouched (minimal benefit from reorder)
%     - 3+ destinations: delete tree, reconnect sorted by destination X
%       (comb pattern — sequential junctions along horizontal trunk)
%
%   By working port-by-port in a single pass, we avoid the stale-handle
%   problem that caused the previous two-pass approach to fail.

    nRouted = 0;
    nComb = 0;

    allBlocks = find_system(blkPath, 'SearchDepth', 1, 'Type', 'block');
    allBlocks = allBlocks(~strcmp(allBlocks, blkPath));

    for bi = 1:numel(allBlocks)
        ph = get_param(allBlocks{bi}, 'PortHandles');
        for op = 1:numel(ph.Outport)
            srcPort = ph.Outport(op);
            lineH = get_param(srcPort, 'Line');
            if lineH == -1, continue; end

            dstPorts = get_param(lineH, 'DstPortHandle');
            % Collect valid destinations
            validDst = dstPorts(dstPorts ~= -1);
            nDst = numel(validDst);

            if nDst == 0
                continue;
            end

            % Skip rerouting if existing line tree is already orthogonal.
            % This prevents reroute from fighting with alignment passes.
            if isLineTreeOrthogonal(lineH)
                continue;
            end

            if nDst == 1
                % Single destination — simple reroute for clean routing
                dst = validDst(1);
                try
                    delete_line(lineH);
                    add_line(blkPath, srcPort, dst, 'autorouting', 'smart');
                    nRouted = nRouted + 1;
                catch
                end
            elseif nDst == 2
                % Two destinations — descending X (farthest first = trunk)
                dst1 = validDst(1);
                dst2 = validDst(2);
                x1 = get_param(dst1, 'Position'); x1 = x1(1);
                x2 = get_param(dst2, 'Position'); x2 = x2(1);
                if x1 < x2
                    validDst = [dst2, dst1];  % farthest first
                end
                try
                    delete_line(lineH);
                    for d = 1:2
                        add_line(blkPath, srcPort, validDst(d), 'autorouting', 'smart');
                    end
                    nRouted = nRouted + 1;
                catch
                end
            else
                % 3+ destinations — two-level comb pattern.
                % 1. Smart autorouting with descending X order creates tree
                % 2. Post-process: shift below-rail vertical from source X
                %    to junction X, route below-trunk dests via shared rail
                srcPortPos = get_param(srcPort, 'Position');
                trunkY = srcPortPos(2);
                jnctX = srcPortPos(1) + 25;  % autorouter's first horizontal exit

                % Collect destination positions and classify above/below trunk
                dstX = zeros(1, nDst);
                dstY = zeros(1, nDst);
                for d = 1:nDst
                    pos = get_param(validDst(d), 'Position');
                    dstX(d) = pos(1);
                    dstY(d) = pos(2);
                end

                try
                    delete_line(lineH);
                catch
                end

                % Add all with smart autorouting in descending X order
                [~, sortIdx] = sort(dstX, 'descend');
                validDst = validDst(sortIdx);
                dstX = dstX(sortIdx);
                dstY = dstY(sortIdx);
                for d = 1:nDst
                    try
                        add_line(blkPath, srcPort, validDst(d), 'autorouting', 'smart');
                    catch
                    end
                end

                % Post-process: fix below-trunk routing to use shared rail
                % Below-trunk = any destination with inport Y > trunkY + 30
                belowDst = find(dstY > trunkY + 30);
                if ~isempty(belowDst)
                    % Below-rail Y: use the Y of the farthest-X below-trunk
                    % destination. That dest gets a straight horizontal from
                    % the rail; others get vertical stubs up/down from it.
                    [~, farthestBelowIdx] = max(dstX(belowDst));
                    belowRailY = dstY(belowDst(farthestBelowIdx));

                    % Multiple passes needed since fixing one segment may
                    % change what's findable for the next
                    for pass = 1:3
                        treeLines = find_system(blkPath, 'SearchDepth', 1, ...
                            'FindAll', 'on', 'Type', 'line');
                        for li = 1:numel(treeLines)
                            try
                                sp = get_param(treeLines(li), 'SrcPortHandle');
                                if sp ~= srcPort, continue; end
                                pts = get_param(treeLines(li), 'Points');
                                dp = get_param(treeLines(li), 'DstPortHandle');
                                if isempty(dp) || dp(1)==-1, continue; end
                                dPos = get_param(dp(1), 'Position');

                                % Fix 1: Vertical drop from source X
                                % [srcX,trunkY]->[srcX,belowY]
                                % → [srcX,trunkY]->[jnctX,trunkY]->[jnctX,belowY]
                                if size(pts,1)==2 && pts(1,1)==srcPortPos(1) && ...
                                   pts(1,2)==trunkY && pts(2,2) > trunkY+30
                                    set_param(treeLines(li), 'Points', ...
                                        [pts(1,1),trunkY; jnctX,trunkY; jnctX,pts(2,2)]);
                                    continue;
                                end

                                % Fix 2: Below-rail child segments starting at srcX
                                % Shift start X from srcX to jnctX
                                if size(pts,1)>=2 && pts(1,2) > trunkY+30 && ...
                                   pts(1,1)==srcPortPos(1)
                                    newPts = pts;
                                    newPts(1,1) = jnctX;
                                    if pts(2,1)==srcPortPos(1)
                                        newPts(2,1) = jnctX;
                                    end
                                    set_param(treeLines(li), 'Points', newPts);
                                    continue;
                                end

                                % Fix 3: Segments from junction that should route
                                % via below-rail (dest Y between trunk and below-rail,
                                % or at/below below-rail).
                                % NOTE: First point of a child segment is pinned to the
                                % branch point — must include it in Points array.
                                if pts(1,1)==jnctX && pts(1,2)==trunkY && ...
                                   dPos(2) > trunkY+30
                                    if dPos(2) <= belowRailY + 10
                                        % Dest near or at rail (e.g. ErrorSum above rail):
                                        % junction -> drop to rail -> horizontal -> up to dest
                                        set_param(treeLines(li), 'Points', ...
                                            [jnctX,trunkY; jnctX,belowRailY; dPos(1),belowRailY; dPos(1),dPos(2)]);
                                    else
                                        % Dest below rail (e.g. V2omega):
                                        % junction -> drop to rail -> drop to dest Y -> horizontal
                                        set_param(treeLines(li), 'Points', ...
                                            [jnctX,trunkY; jnctX,belowRailY; jnctX,dPos(2); dPos(1),dPos(2)]);
                                    end
                                    continue;
                                end

                                % Fix 4: Below-rail child with diagonal routing
                                % e.g. [jnctX,railY]->[otherX,dstY] where dstY > railY
                                % Keep first point at branch (pinned), add orthogonal path
                                if pts(1,1)==jnctX && pts(1,2)==belowRailY && ...
                                   dPos(2) > belowRailY+10
                                    set_param(treeLines(li), 'Points', ...
                                        [jnctX,belowRailY; jnctX,dPos(2); dPos(1),dPos(2)]);
                                    continue;
                                end

                                % Fix 5: Catch-all — any remaining diagonal segment
                                % If none of the above patterns matched, check if the
                                % segment has a diagonal and fix it with simple orthogonal
                                % routing: first point (pinned) -> vertical -> horizontal -> dest
                                hasDiag = false;
                                for si = 1:size(pts,1)-1
                                    if pts(si+1,1)~=pts(si,1) && pts(si+1,2)~=pts(si,2)
                                        hasDiag = true; break;
                                    end
                                end
                                if hasDiag
                                    startX = pts(1,1);
                                    startY = pts(1,2);
                                    if abs(dPos(2) - startY) <= 3
                                        % Nearly horizontal — just go straight
                                        set_param(treeLines(li), 'Points', ...
                                            [startX, startY; dPos(1), dPos(2)]);
                                    else
                                        % Vertical then horizontal
                                        set_param(treeLines(li), 'Points', ...
                                            [startX, startY; startX, dPos(2); dPos(1), dPos(2)]);
                                    end
                                    continue;
                                end
                            catch
                            end
                        end
                    end
                end
                nComb = nComb + 1;
            end
        end
    end
end

%% ===================================================================
%  PASS 10: FINAL ALIGNMENT FOR STRAIGHT LINES
%  ===================================================================

function nAligned = finalAlignForStraightLines(blkPath)
%FINALALIGNFORSTRAIGHTLINES Eliminate small vertical jogs after all other passes.
%   Runs AFTER routing to catch Y offsets introduced by earlier passes.
%   For each single-destination line where source outport Y differs from
%   destination inport Y by 5-50px, nudge the downstream block vertically
%   to make the connection perfectly horizontal.
%
%   Rules:
%     - Only fix small offsets (5-50px) — large offsets are intentional layout
%     - Only move blocks that won't overlap anything
%     - Prefer moving the DOWNSTREAM (destination) block
%     - Skip blocks with multiple inports connected to different Y levels
%       (moving them would fix one line but break another)
%     - After nudging, the connecting line becomes a straight horizontal

    nAligned = 0;
    yThreshMin = 5;
    yThreshMax = 50;
    overlapPad = 5;

    allBlocks = find_system(blkPath, 'SearchDepth', 1, 'Type', 'block');
    allBlocks = allBlocks(~strcmp(allBlocks, blkPath));

    movedBlocks = containers.Map();

    % Iterate over all blocks, checking each outport for single-dest lines
    for bi = 1:numel(allBlocks)
        ph = get_param(allBlocks{bi}, 'PortHandles');
        for op = 1:numel(ph.Outport)
            lineH = get_param(ph.Outport(op), 'Line');
            if lineH == -1, continue; end

            dstPorts = get_param(lineH, 'DstPortHandle');
            if isempty(dstPorts) || numel(dstPorts) ~= 1, continue; end
            if dstPorts(1) == -1, continue; end

            srcPortPos = get_param(ph.Outport(op), 'Position');
            dstPortPos = get_param(dstPorts(1), 'Position');

            yOffset = dstPortPos(2) - srcPortPos(2);  % signed: + means dst is below
            if abs(yOffset) < yThreshMin || abs(yOffset) > yThreshMax
                continue;
            end

            % Skip purely vertical taps (xDist near zero, large yOffset).
            % But KEEP adjacent blocks (xDist < 100) — those are exactly the
            % cases where a small Y offset creates an ugly short jog.
            xDist = abs(dstPortPos(1) - srcPortPos(1));
            if xDist < 5, continue; end  % truly vertical (same X column)

            dstBlk = get_param(dstPorts(1), 'Parent');
            if movedBlocks.isKey(dstBlk), continue; end

            % Skip if destination block has multiple inports at different Y levels
            % (moving it would fix this line but potentially break another)
            dstPh = get_param(dstBlk, 'PortHandles');
            dstIsMultiInport = false;
            if numel(dstPh.Inport) > 1
                inportYs = zeros(1, numel(dstPh.Inport));
                for ip = 1:numel(dstPh.Inport)
                    ipPos = get_param(dstPh.Inport(ip), 'Position');
                    inportYs(ip) = ipPos(2);
                end
                % If inports span > 10px, multiple signals at different heights
                if range(inportYs) > 10
                    dstIsMultiInport = true;
                end
            end

            if ~dstIsMultiInport
                % Nudge destination block by -yOffset (align its inport to source Y)
                dstPos = get_param(dstBlk, 'Position');
                newPos = dstPos + [0, -yOffset, 0, -yOffset];

                if ~wouldOverlapAny(newPos, dstBlk, allBlocks, overlapPad)
                    set_param(dstBlk, 'Position', newPos);
                    movedBlocks(dstBlk) = true;
                    nAligned = nAligned + 1;
                end
            else
                % Destination can't move (multi-inport). Try moving SOURCE instead.
                % Only move source if it has a single outport connection and
                % hasn't been moved already.
                srcBlk = allBlocks{bi};
                if movedBlocks.isKey(srcBlk), continue; end

                % Try moving source block to align its outport with dest inport.
                % Safe if moving won't break other connections significantly.
                srcBlk = allBlocks{bi};
                if movedBlocks.isKey(srcBlk), continue; end

                srcPos = get_param(srcBlk, 'Position');
                newPos = srcPos + [0, yOffset, 0, yOffset];

                if ~wouldOverlapAny(newPos, srcBlk, allBlocks, overlapPad)
                    set_param(srcBlk, 'Position', newPos);
                    movedBlocks(srcBlk) = true;
                    nAligned = nAligned + 1;
                end
            end
        end
    end
end

%% ===================================================================
%  HELPER: Check if a line tree is already fully orthogonal
%  ===================================================================

function tf = isLineTreeOrthogonal(lineH)
%ISLINETREEORTHOGONAL Returns true if all segments in the line tree are orthogonal.
    tf = true;
    try
        pts = get_param(lineH, 'Points');
        for j = 1:size(pts,1)-1
            if pts(j+1,1) ~= pts(j,1) && pts(j+1,2) ~= pts(j,2)
                tf = false;
                return;
            end
        end
        children = get_param(lineH, 'LineChildren');
        for ci = 1:numel(children)
            if ~isLineTreeOrthogonal(children(ci))
                tf = false;
                return;
            end
        end
    catch
        tf = false;
    end
end

%% ===================================================================
%  PASS 8b: REORDER INPORTS TO REDUCE LINE CROSSINGS
%  ===================================================================

function nReordered = reorderInportsForCrossings(blkPath)
%REORDERINPORTSFORCROSSINGS Reorder inports so forward lines enter top, feedback bottom.
%   For each block with >=2 connected inports where some sources are to the
%   left (forward) and some to the right (feedback), propose a reorder:
%     - Forward inputs sorted by source X (ascending) on top ports
%     - Feedback inputs sorted by source X (descending) on bottom ports
%   Only applies if the proposed order strictly reduces crossings.

    nReordered = 0;

    allBlocks = find_system(blkPath, 'SearchDepth', 1, 'Type', 'block');
    allBlocks = allBlocks(~strcmp(allBlocks, blkPath));

    for bi = 1:numel(allBlocks)
        blk = allBlocks{bi};
        ph = get_param(blk, 'PortHandles');
        nIn = numel(ph.Inport);
        if nIn < 2, continue; end

        % Classify each inport as forward or feedback based on source X
        blkPos = get_param(blk, 'Position');
        blkX = blkPos(1);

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
        if ~any(isFeedback) || all(isFeedback), continue; end

        % Count current crossings
        currentCrossings = countCrossingsLocal(isFeedback, srcXs);
        if currentCrossings == 0, continue; end

        % Propose new order: forward first (srcX ascending), feedback last (srcX descending)
        fwdIdx = find(~isFeedback);
        fbkIdx = find(isFeedback);
        [~, fwdSort] = sort(srcXs(fwdIdx), 'ascend');
        [~, fbkSort] = sort(srcXs(fbkIdx), 'descend');
        newOrder = [fwdIdx(fwdSort), fbkIdx(fbkSort)];

        % Count proposed crossings
        proposedCrossings = countCrossingsLocal(isFeedback(newOrder), srcXs(newOrder));
        if proposedCrossings >= currentCrossings, continue; end

        % --- Apply reorder ---

        % 1. Record source port handles for each current inport
        connSrcs = zeros(1, nIn);
        for p = 1:nIn
            lineH = get_param(ph.Inport(p), 'Line');
            connSrcs(p) = get_param(lineH, 'SrcPortHandle');
        end

        % 2. Delete inbound lines
        for p = 1:nIn
            lineH = get_param(ph.Inport(p), 'Line');
            if lineH ~= -1, delete_line(lineH); end
        end

        % 3. Reorder Inport blocks inside subsystem (if it's a subsystem)
        blkType = get_param(blk, 'BlockType');
        if strcmp(blkType, 'SubSystem')
            inportBlocks = find_system(blk, 'SearchDepth', 1, 'BlockType', 'Inport');
            if numel(inportBlocks) ~= nIn
                % Can't reorder safely — reconnect in original order
                ph = get_param(blk, 'PortHandles');
                for p = 1:nIn
                    try
                        add_line(blkPath, connSrcs(p), ph.Inport(p), 'autorouting', 'smart');
                    catch
                    end
                end
                continue;
            end

            % Build map: port number -> Inport block path
            portToBlock = cell(1, nIn);
            for b = 1:numel(inportBlocks)
                pNum = str2double(get_param(inportBlocks{b}, 'Port'));
                if pNum >= 1 && pNum <= nIn
                    portToBlock{pNum} = inportBlocks{b};
                end
            end
            if any(cellfun(@isempty, portToBlock))
                % Safety — reconnect original
                ph = get_param(blk, 'PortHandles');
                for p = 1:nIn
                    try
                        add_line(blkPath, connSrcs(p), ph.Inport(p), 'autorouting', 'smart');
                    catch
                    end
                end
                continue;
            end

            % Two-pass reassignment (offset by nIn to avoid duplicates)
            for b = 1:numel(inportBlocks)
                curPort = str2double(get_param(inportBlocks{b}, 'Port'));
                set_param(inportBlocks{b}, 'Port', num2str(curPort + nIn));
            end
            for newPos = 1:nIn
                oldPos = newOrder(newPos);
                set_param(portToBlock{oldPos}, 'Port', num2str(newPos));
            end

            % Restore block position (port reassignment can resize)
            set_param(blk, 'Position', blkPos);
        end

        % 4. Reconnect lines to new port positions
        ph = get_param(blk, 'PortHandles');
        for newPos = 1:nIn
            oldPos = newOrder(newPos);
            try
                add_line(blkPath, connSrcs(oldPos), ph.Inport(newPos), 'autorouting', 'smart');
            catch
            end
        end

        nReordered = nReordered + 1;
    end
end

function n = countCrossingsLocal(isFB, srcXs)
%COUNTCROSSINGSLOCAL Count line crossings for a given port ordering.
    n = 0;
    nPorts = numel(isFB);
    for a = 1:nPorts
        for b = a+1:nPorts
            if isFB(a) && ~isFB(b)
                % Feedback above forward: guaranteed crossing
                n = n + 1;
            elseif ~isFB(a) && ~isFB(b)
                % Two forward lines: cross if source order inverted
                if srcXs(a) > srcXs(b)
                    n = n + 1;
                end
            elseif isFB(a) && isFB(b)
                % Two feedback lines: cross if closer feedback above farther
                if srcXs(a) < srcXs(b)
                    n = n + 1;
                end
            end
        end
    end
end
