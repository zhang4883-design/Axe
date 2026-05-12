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
srcGap   = 10;      % vertical gap between source and port
srcW     = 50;      % source block width
srcH     = 20;      % source block height

% === Step 1: Position subsystems left-to-right ===
xPos = xStart;
subPositions = containers.Map();  % name -> [left top right bottom]

for i = 1:numel(subsystemOrder)
    sName = subsystemOrder{i};
    blkPath = [mdl '/' sName];

    if ~exist_block(blkPath)
        fprintf('layoutSignalFlow: block %s not found, skipping.\n', sName);
        continue;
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
srcTypes = {'Constant', 'Step', 'FromWorkspace'};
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

        % Place source to the left of consumer, aligned with port
        srcX = cPos(1) - srcW - srcGap;
        % Determine vertical position from port or use center
        ph = get_param(blkPath, 'PortHandles');
        if ~isempty(ph.Outport)
            lineH = get_param(ph.Outport(1), 'Line');
            if lineH ~= -1
                dstPorts = get_param(lineH, 'DstPortHandle');
                if ~isempty(dstPorts) && dstPorts(1) ~= -1
                    portPos = get_param(dstPorts(1), 'Position');
                    srcY = portPos(2) - srcH/2;
                    set_param(blkPath, 'Position', [srcX, srcY, srcX+srcW, srcY+srcH]);
                    continue;
                end
            end
        end
        % Fallback: center vertically on consumer
        cy = (cPos(2) + cPos(4)) / 2;
        if isfield(src, 'position') && strcmp(src.position, 'above')
            srcY = cPos(2) - srcGap - srcH;
        else
            srcY = cy - srcH/2;
        end
        set_param(blkPath, 'Position', [srcX, srcY, srcX+srcW, srcY+srcH]);
    end
else
    % Auto-detect source blocks (Constants, Steps, FromWorkspace) and place
    % them near their consumer subsystems
    for t = 1:numel(srcTypes)
        srcBlocks = find_system(mdl, 'SearchDepth', 1, 'BlockType', srcTypes{t});
        for si = 1:numel(srcBlocks)
            ph = get_param(srcBlocks{si}, 'PortHandles');
            if isempty(ph.Outport), continue; end
            lineH = get_param(ph.Outport(1), 'Line');
            if lineH == -1, continue; end
            dstPorts = get_param(lineH, 'DstPortHandle');
            if isempty(dstPorts) || dstPorts(1) == -1, continue; end
            % Find which subsystem this feeds
            dstBlk = get_param(dstPorts(1), 'Parent');
            [~, dstName] = fileparts(dstBlk);
            if subPositions.isKey(dstName)
                cPos = subPositions(dstName);
                portPos = get_param(dstPorts(1), 'Position');
                srcX = cPos(1) - srcW - srcGap;
                srcY = portPos(2) - srcH/2;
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
% yet. Now that Steps 3c-3d have moved everything, re-sweep sources using
% the ACTUAL destination block's current position for X alignment (not the
% declared consumer). This handles chains like: src -> orphan -> chain_block.
if ~isempty(sources)
    for i = 1:numel(sources)
        src = sources(i);
        blkPath = [mdl '/' src.name];
        if ~exist_block(blkPath), continue; end

        % Trace the actual line destination to get correct positions
        ph = get_param(blkPath, 'PortHandles');
        if ~isempty(ph.Outport)
            lineH = get_param(ph.Outport(1), 'Line');
            if lineH ~= -1
                dstPorts = get_param(lineH, 'DstPortHandle');
                if ~isempty(dstPorts) && dstPorts(1) ~= -1
                    % Use ACTUAL destination block for X (not declared consumer)
                    dstBlkPath = get_param(dstPorts(1), 'Parent');
                    dstPos = get_param(dstBlkPath, 'Position');
                    portPos = get_param(dstPorts(1), 'Position');
                    srcX = dstPos(1) - srcW - srcGap;
                    srcY = portPos(2) - srcH/2;
                    set_param(blkPath, 'Position', [srcX, srcY, srcX+srcW, srcY+srcH]);
                    continue;
                end
            end
        end
        % Fallback: use declared consumer position
        if subPositions.isKey(src.consumer)
            cPos = subPositions(src.consumer);
        elseif exist_block([mdl '/' src.consumer])
            cPos = get_param([mdl '/' src.consumer], 'Position');
        else
            continue;
        end
        cy = (cPos(2) + cPos(4)) / 2;
        if isfield(src, 'position') && strcmp(src.position, 'above')
            srcY = cPos(2) - srcGap - srcH;
        else
            srcY = cy - srcH/2;
        end
        srcX = cPos(1) - srcW - srcGap;
        set_param(blkPath, 'Position', [srcX, srcY, srcX+srcW, srcY+srcH]);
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

% === Step 5: Arrange subsystem internals ===
for i = 1:numel(subsystemOrder)
    sName = subsystemOrder{i};
    blkPath = [mdl '/' sName];
    if exist_block(blkPath)
        try
            Simulink.BlockDiagram.arrangeSystem(blkPath);
        catch  % may fail on empty or virtual subsystems
        end
    end
end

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

% === Step 7: Auto-arrange top level ===
try
    Simulink.BlockDiagram.arrangeSystem(mdl);
catch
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
