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
%       - Above-trunk dests (Y < trunkY): branch UP from junction, then right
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

%% Pass 1: Baseline layout via arrangeSystem
if doBaseline
    try
        Simulink.BlockDiagram.arrangeSystem(blkPath);
    catch
    end
end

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
nAligned = alignConnectedBlocks(blkPath);

%% Pass 8+9: Atomic reroute — single-dst lines get smart routing,
%%           multi-dst (3+) lines get comb-pattern routing (X-sorted add_line order)
[nRouted, nComb] = rerouteAllLines(blkPath);

%% Pass 10: Final alignment — eliminate small vertical jogs introduced by earlier passes.
%  Earlier passes (source moving, fanout positioning, computation moving) can shift
%  blocks and create small Y offsets (5-50px) between connected ports that should be
%  straight horizontal lines. This FINAL pass sweeps all single-dest lines and nudges
%  the downstream block to align its inport Y with the source outport Y.
%  Rule: straight horizontal lines are ALWAYS preferred over lines with small bends.
nFinalAlign = finalAlignForStraightLines(blkPath);

if verbose
    fprintf('beautifyFlat: %s — sumReorder %d, moved %d sources, %d fanout taps, %d compute, aligned %d, +%d terminators, cleaned %d lines, routed %d, comb %d, final-align %d.\n', ...
        blkPath, nSumReorder, nMoved, nFanout, nCompMoved, nAligned, nTerms, nCleaned, nRouted, nComb, nFinalAlign);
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

        % Find the forward-chain input: the one whose source is most
        % horizontally aligned (smallest Y offset from Sum's outport Y)
        outPortY = get_param(ph.Outport(1), 'Position');
        outPortY = outPortY(2);

        srcYOffsets = inf(1, 3);
        for ip = 1:3
            lineH = get_param(ph.Inport(ip), 'Line');
            if lineH == -1, continue; end
            srcPort = get_param(lineH, 'SrcPortHandle');
            if srcPort == -1, continue; end
            srcPos = get_param(srcPort, 'Position');
            srcYOffsets(ip) = abs(srcPos(2) - outPortY);
        end

        % The forward input is the one with smallest Y offset to output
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
            elseif nDst == 1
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
            if numel(dstPh.Inport) > 1
                inportYs = zeros(1, numel(dstPh.Inport));
                for ip = 1:numel(dstPh.Inport)
                    ipPos = get_param(dstPh.Inport(ip), 'Position');
                    inportYs(ip) = ipPos(2);
                end
                % If inports span > 10px, multiple signals at different heights
                if range(inportYs) > 10, continue; end
            end

            % Nudge destination block by -yOffset (align its inport to source Y)
            dstPos = get_param(dstBlk, 'Position');
            newPos = dstPos + [0, -yOffset, 0, -yOffset];

            if ~wouldOverlapAny(newPos, dstBlk, allBlocks, overlapPad)
                set_param(dstBlk, 'Position', newPos);
                movedBlocks(dstBlk) = true;
                nAligned = nAligned + 1;
            end
        end
    end
end
