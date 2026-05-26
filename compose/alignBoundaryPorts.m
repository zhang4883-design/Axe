function nAligned = alignBoundaryPorts(mdl)
%ALIGNBOUNDARYPORTS Reorder subsystem port numbers to minimize line crossings.
%   nAligned = alignBoundaryPorts(mdl)
%
%   For each pair of adjacent subsystems connected by 2+ wires, renumbers
%   the downstream subsystem's Inport blocks so their port order matches
%   the upstream's Outport order. This makes lines go straight across
%   instead of crossing.
%
%   Algorithm:
%     1. Find all subsystem pairs connected by >=2 wires
%     2. For each pair, get the mapping: src.out(k) → dst.in(j)
%     3. Renumber dst Inports so that signal from src.out(k) enters dst.in(k)
%     4. Rewire external lines to preserve correct connectivity
%
%   Must be called AFTER composition/wiring but BEFORE beautifyFlat
%   (since beautifyFlat's enforcePortEdgePositions uses consumer Y which
%   is independent of port number).
%
%   Input:
%     mdl — loaded Simulink model name
%
%   Output:
%     nAligned — number of subsystem pairs that were reordered
%
%   Example:
%     alignBoundaryPorts('induction_motor_dq');

nAligned = 0;

% Find all subsystems at top level
subs = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');
if numel(subs) < 2, return; end

% Build connection map: for each pair (src_sub, dst_sub), collect wires
% Wire = struct with src_outport_num, dst_inport_num
pairs = struct('src', {}, 'dst', {}, 'wires', {});

for si = 1:numel(subs)
    srcSub = subs{si};
    srcPH = get_param(srcSub, 'PortHandles');
    srcName = get_param(srcSub, 'Name');

    for oi = 1:numel(srcPH.Outport)
        ln = get_param(srcPH.Outport(oi), 'Line');
        if ln == -1, continue; end
        dstPorts = get_param(ln, 'DstPortHandle');
        for di = 1:numel(dstPorts)
            if dstPorts(di) == -1, continue; end
            dstBlk = get_param(dstPorts(di), 'Parent');
            % Only interested in subsystem-to-subsystem connections
            if ~strcmp(get_param(dstBlk, 'BlockType'), 'SubSystem')
                continue;
            end
            dstName = get_param(dstBlk, 'Name');
            dstPortNum = get_param(dstPorts(di), 'PortNumber');

            % Find or create pair entry
            pairIdx = 0;
            for pi = 1:numel(pairs)
                if strcmp(pairs(pi).src, srcName) && strcmp(pairs(pi).dst, dstName)
                    pairIdx = pi;
                    break;
                end
            end
            if pairIdx == 0
                pairs(end+1).src = srcName; %#ok<AGROW>
                pairs(end).dst = dstName;
                pairs(end).wires = [];
                pairIdx = numel(pairs);
            end
            w.src_port = oi;
            w.dst_port = dstPortNum;
            pairs(pairIdx).wires = [pairs(pairIdx).wires, w];
        end
    end
end

% Process pairs with 2+ wires
for pi = 1:numel(pairs)
    wires = pairs(pi).wires;
    if numel(wires) < 2, continue; end

    srcName = pairs(pi).src;
    dstName = pairs(pi).dst;
    dstSub = [mdl '/' dstName];

    % Get total inport count on destination
    dstInports = find_system(dstSub, 'SearchDepth', 1, 'BlockType', 'Inport');
    nDstPorts = numel(dstInports);

    % How many of dst's inports come from this source?
    nWires = numel(wires);
    srcPorts = [wires.src_port];
    dstPorts = [wires.dst_port];

    % Check if already aligned (no crossings)
    crossings = countCrossings(srcPorts, dstPorts);
    if crossings == 0
        continue;  % already optimal
    end

    % Compute desired mapping: sort by src_port order
    [~, sortIdx] = sort(srcPorts);
    sortedDstPorts = dstPorts(sortIdx);

    % Desired new port numbers for the connected inports:
    % The inport currently at dst_port(sortIdx(k)) should become port k
    % (matching the source's top-to-bottom order)
    %
    % But we need to handle the case where dst has MORE inports than
    % wires from this source. Unconnected ports fill remaining slots.

    if nWires == nDstPorts
        % All inports come from this source — full reorder
        % New assignment: signal from src.out(sortedSrc(k)) gets port k
        newPortNums = zeros(1, nDstPorts);
        for k = 1:nWires
            % Wire k (sorted by src port) should be at dst port position k
            oldDstPort = sortedDstPorts(k);
            newPortNums(oldDstPort) = k;
        end
    else
        % Partial — only reorder the subset connected to this source
        % Assign new port numbers: use positions 1..nWires for connected ports
        % Push unconnected ports to nWires+1..nDstPorts
        connectedDstPorts = sort(dstPorts);
        unconnectedPorts = setdiff(1:nDstPorts, dstPorts);

        % New assignment for connected ports (sorted by source order)
        newPortNums = zeros(1, nDstPorts);
        availableSlots = sort([connectedDstPorts, unconnectedPorts]);
        % Connected ports get the lowest slots (matching src order)
        for k = 1:nWires
            oldDstPort = sortedDstPorts(k);
            newPortNums(oldDstPort) = k;
        end
        % Unconnected ports get remaining slots
        remainingSlots = setdiff(1:nDstPorts, 1:nWires);
        for k = 1:numel(unconnectedPorts)
            newPortNums(unconnectedPorts(k)) = remainingSlots(k);
        end
    end

    % Check if renumbering actually changes anything
    if isequal(newPortNums, 1:nDstPorts)
        continue;
    end

    % Verify it's a valid permutation
    if numel(unique(newPortNums)) ~= nDstPorts || any(newPortNums < 1) || any(newPortNums > nDstPorts)
        fprintf('  alignBoundaryPorts: SKIP %s→%s (invalid permutation)\n', srcName, dstName);
        continue;
    end

    % Check that reordering actually reduces crossings
    newSrcPorts = srcPorts(sortIdx);
    newCrossings = countCrossings(newSrcPorts, 1:nWires);
    if newCrossings >= crossings
        continue;  % reordering doesn't help
    end

    % === Apply the renumbering ===
    % Save dst block position — Simulink's autorouter can resize/move it
    savedDstPos = get_param(dstSub, 'Position');

    % Step 1: Record external connections to each dst inport
    dstSubPH = get_param(dstSub, 'PortHandles');
    extConnections = cell(1, nDstPorts);  % extConnections{portNum} = srcPortHandle
    for ip = 1:numel(dstSubPH.Inport)
        ln = get_param(dstSubPH.Inport(ip), 'Line');
        if ln ~= -1
            extConnections{ip} = get_param(ln, 'SrcPortHandle');
        else
            extConnections{ip} = -1;
        end
    end

    % Step 2: Delete all external lines into dst
    for ip = 1:numel(dstSubPH.Inport)
        ln = get_param(dstSubPH.Inport(ip), 'Line');
        if ln ~= -1
            try delete_line(ln); catch; end
        end
    end

    % Step 3: Renumber internal Inport blocks
    % Simulink auto-swaps when you set a port number that's already taken.
    % So we can directly assign final port numbers in descending order
    % (highest first avoids conflicts with blocks we haven't moved yet).

    % Build lookup: originalPortNum → block path
    blkByOrigPort = cell(1, nDstPorts);
    for i = 1:numel(dstInports)
        pn = str2double(get_param(dstInports{i}, 'Port'));
        blkByOrigPort{pn} = dstInports{i};
    end

    % Apply new port numbers from highest to lowest target slot
    % When we set block X to port N, Simulink auto-bumps whatever was at N.
    % By going high-to-low, bumped blocks get pushed to higher numbers
    % that we haven't assigned yet — no conflicts.
    [~, applyOrder] = sort(newPortNums, 'descend');
    for idx = 1:numel(applyOrder)
        origPort = applyOrder(idx);
        desiredPort = newPortNums(origPort);
        blk = blkByOrigPort{origPort};
        if ~isempty(blk)
            set_param(blk, 'Port', num2str(desiredPort));
        end
    end

    % Step 4: Reconnect external lines using the NEW port numbering
    % After renumbering, dstSubPH.Inport handles may have changed order
    dstSubPH = get_param(dstSub, 'PortHandles');  % refresh
    for oldPort = 1:nDstPorts
        srcPortH = extConnections{oldPort};
        if isequal(srcPortH, -1) || srcPortH == -1, continue; end
        newPort = newPortNums(oldPort);
        try
            add_line(mdl, srcPortH, dstSubPH.Inport(newPort), 'autorouting', 'smart');
        catch ME
            fprintf('  alignBoundaryPorts: rewire failed port %d→%d: %s\n', ...
                oldPort, newPort, ME.message);
        end
    end

    % Step 5: Restore dst block position (autorouter may have moved it)
    set_param(dstSub, 'Position', savedDstPos);

    nAligned = nAligned + 1;
    fprintf('alignBoundaryPorts: %s→%s reordered (%d→%d crossings)\n', ...
        srcName, dstName, crossings, newCrossings);
end

if nAligned > 0
    fprintf('alignBoundaryPorts: aligned %d pair(s)\n', nAligned);
end

end

%% =========================================================================
function n = countCrossings(srcPorts, dstPorts)
%COUNTCROSSINGS Count line crossings between two port sequences.
%   A crossing occurs when wire i goes from src(i) to dst(i) and
%   wire j goes from src(j) to dst(j), and the relative order flips:
%   (src(i) < src(j)) XOR (dst(i) < dst(j))

n = 0;
nWires = numel(srcPorts);
for i = 1:nWires
    for j = i+1:nWires
        if (srcPorts(i) < srcPorts(j)) ~= (dstPorts(i) < dstPorts(j))
            n = n + 1;
        end
    end
end
end
