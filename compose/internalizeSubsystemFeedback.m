function nFixed = internalizeSubsystemFeedback(mdl, subName)
%INTERNALIZESUBSYSTEMFEEDBACK Remove self-feedback Inports from a subsystem.
%   nFixed = internalizeSubsystemFeedback(mdl, subName)
%
%   After createSubsystem, a subsystem may have Inports whose external
%   source is the SAME subsystem's Outport (self-feedback through the top
%   level). These should be internal wires. This function detects them,
%   rewires the integrator output directly to the internal consumers, and
%   deletes the Inport block and external feedback line.
%
%   Also handles logging-only feedback (an Inport that only feeds a
%   ToWorkspace block for a signal computed in the same subsystem).
%
%   Inputs:
%     mdl     — model name (must be loaded)
%     subName — subsystem name (e.g., 'FluxLinkage')
%
%   Output:
%     nFixed  — number of self-feedback Inports internalized
%
%   Example:
%     nFixed = internalizeSubsystemFeedback('my_model', 'FluxLinkage');

subPath = [mdl '/' subName];
nFixed = 0;

% Validate subsystem exists
r = validateHandles(mdl, {subName});
if ~r.ok
    return;  % warning already issued by validateHandles
end

% Get subsystem port handles at the top level
subPH = get_param(subPath, 'PortHandles');
nInports = numel(subPH.Inport);

% Build map: Outport number -> struct with internal source block name + port
outports = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Outport');
outSrcMap = containers.Map('KeyType', 'double', 'ValueType', 'any');
for i = 1:numel(outports)
    portNum = str2double(get_param(outports{i}, 'Port'));
    pc = get_param(outports{i}, 'PortConnectivity');
    if ~isempty(pc(1).SrcBlock) && pc(1).SrcBlock > 0
        srcInfo.name = get_param(pc(1).SrcBlock, 'Name');
        srcInfo.port = pc(1).SrcPort + 1;  % 0-based to 1-based
        outSrcMap(portNum) = srcInfo;
    end
end

% Scan Inports in reverse order (so port renumbering doesn't affect earlier ports)
inports = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Inport');

% Build list of self-feedback Inports
fbList = [];
for i = 1:numel(inports)
    portNum = str2double(get_param(inports{i}, 'Port'));
    inName = get_param(inports{i}, 'Name');

    % Check external source: does this Inport's external line come from
    % the same subsystem's Outport?
    if portNum > nInports
        continue;  % safety: port number exceeds actual ports
    end

    extLine = get_param(subPH.Inport(portNum), 'Line');
    if extLine == -1
        continue;  % unconnected
    end

    srcPH = get_param(extLine, 'SrcPortHandle');
    if srcPH == -1
        continue;
    end

    srcBlk = get_param(srcPH, 'Parent');
    srcPort = get_param(srcPH, 'PortNumber');
    parts = strsplit(srcBlk, '/');
    srcBlkName = parts{end};

    % Self-feedback: external source is the same subsystem
    if strcmp(srcBlkName, subName)
        % --- Guard: check if this Outport also feeds OTHER subsystems ---
        % If the same output port serves both self-feedback AND cross-subsystem
        % consumers, do NOT internalize — the Outport must stay external.
        hasOtherConsumers = false;
        if srcPort <= numel(subPH.Outport)
            outLine = get_param(subPH.Outport(srcPort), 'Line');
            if outLine ~= -1
                dstHandles = get_param(outLine, 'DstPortHandle');
                for dp = 1:numel(dstHandles)
                    if dstHandles(dp) == -1, continue; end
                    dstBlk = get_param(dstHandles(dp), 'Parent');
                    dstParts = strsplit(dstBlk, '/');
                    dstBlkName = dstParts{end};
                    if ~strcmp(dstBlkName, subName)
                        hasOtherConsumers = true;
                        break;
                    end
                end
            end
        end
        fb.portNum = portNum;
        fb.inportPath = inports{i};
        fb.inportName = inName;
        fb.extLine = extLine;
        fb.srcOutPort = srcPort;
        fb.hasOtherConsumers = hasOtherConsumers;

        % Find the internal block that produces this Outport
        if outSrcMap.isKey(srcPort)
            srcInfo = outSrcMap(srcPort);
            fb.intSrcBlock = srcInfo.name;
            fb.intSrcPort = srcInfo.port;
        else
            fb.intSrcBlock = '';
            fb.intSrcPort = 1;
        end

        fbList = [fbList, fb]; %#ok<AGROW>
    end
end

if isempty(fbList)
    fprintf('internalizeSubsystemFeedback: %s — no self-feedback found.\n', subName);
    return;
end

% Process in reverse port order to avoid renumbering issues
[~, sortIdx] = sort([fbList.portNum], 'descend');
fbList = fbList(sortIdx);

for k = 1:numel(fbList)
    fb = fbList(k);
    ipPath = fb.inportPath;

    if isempty(fb.intSrcBlock)
        builderConfig('warn', sprintf('cannot find internal source for %s port %d, skipping', ...
            fb.inportName, fb.portNum));
        continue;
    end

    % Find all internal destination blocks of this Inport
    pc = get_param(ipPath, 'PortConnectivity');
    dstBlocks = {};
    dstPorts = [];
    for j = 1:numel(pc)
        if ~isempty(pc(j).DstBlock)
            for d = 1:numel(pc(j).DstBlock)
                if pc(j).DstBlock(d) > 0
                    dstBlocks{end+1} = get_param(pc(j).DstBlock(d), 'Name'); %#ok<AGROW>
                    dstPorts(end+1) = pc(j).DstPort(d) + 1; %#ok<AGROW> 0-based to 1-based
                end
            end
        end
    end

    % Step 1: Delete internal line from Inport
    ipPH = get_param(ipPath, 'PortHandles');
    intLine = get_param(ipPH.Outport(1), 'Line');
    if intLine ~= -1
        delete_line(intLine);
    end

    % Step 2: Wire internal source block to each destination
    for d = 1:numel(dstBlocks)
        try
            add_line(subPath, [fb.intSrcBlock '/' num2str(fb.intSrcPort)], ...
                [dstBlocks{d} '/' num2str(dstPorts(d))], ...
                'autorouting', 'smart');
        catch me
            builderConfig('warn', sprintf('could not wire %s/1 -> %s/%d: %s', ...
                fb.intSrcBlock, dstBlocks{d}, dstPorts(d), me.message));
        end
    end

    % Step 3: Delete external feedback line (only if no other consumers)
    % If the output also feeds other subsystems, we must NOT delete the
    % external line — it's a branched line serving cross-subsystem consumers.
    % Deleting the Inport block (Step 4) removes the branch; ghost line
    % cleanup (cleanupHierarchy Step 7) catches any dangling remnants.
    if ~fb.hasOtherConsumers
        subPH = get_param(subPath, 'PortHandles');
        try
            currPortNum = str2double(get_param(ipPath, 'Port'));
            if currPortNum <= numel(subPH.Inport)
                extL = get_param(subPH.Inport(currPortNum), 'Line');
                if extL ~= -1
                    delete_line(extL);
                end
            end
        catch
            % Block may already be gone; skip
        end
    end

    % Step 4: Delete the Inport block
    delete_block(ipPath);

    nFixed = nFixed + 1;
    if fb.hasOtherConsumers
        fprintf('  internalized (kept outport for cross-sub): %s/%s (was port %d, src: %s)\n', ...
            subName, fb.inportName, fb.portNum, fb.intSrcBlock);
    else
        fprintf('  internalized: %s/%s (was port %d, src: %s)\n', ...
            subName, fb.inportName, fb.portNum, fb.intSrcBlock);
    end
end

fprintf('internalizeSubsystemFeedback: %s — internalized %d self-feedback Inports.\n', ...
    subName, nFixed);
end
