function nMerged = deduplicateInports(mdl, subName)
%DEDUPLICATEINPORTS Merge Inports fed by the same external source.
%   nMerged = deduplicateInports(mdl, subName)
%
%   After createSubsystem, multiple Inports may be created for the same
%   external signal (when the signal fans out to multiple internal blocks).
%   This function detects Inports that share the same external source port
%   and merges them: keeps one, rewires consumers of the duplicates to the
%   keeper, deletes duplicates.
%
%   Inputs:
%     mdl     — model name (must be loaded)
%     subName — subsystem name (e.g., 'CurrentAlgebra')
%
%   Output:
%     nMerged — number of duplicate Inports removed
%
%   Usage:
%     nMerged = deduplicateInports('my_model', 'CurrentAlgebra');

subPath = [mdl '/' subName];
nMerged = 0;

% Get subsystem port handles at parent level
subPH = get_param(subPath, 'PortHandles');
nPorts = numel(subPH.Inport);

if nPorts <= 1
    return;
end

% Build map: external source port handle -> list of Inport indices
srcToInports = containers.Map('KeyType', 'double', 'ValueType', 'any');

for p = 1:nPorts
    lh = get_param(subPH.Inport(p), 'Line');
    if lh == -1, continue; end
    srcP = get_param(lh, 'SrcPortHandle');
    if srcP == -1, continue; end
    srcKey = double(srcP);
    if srcToInports.isKey(srcKey)
        srcToInports(srcKey) = [srcToInports(srcKey), p];
    else
        srcToInports(srcKey) = p;
    end
end

% === Pass 1: Internal rewiring only (no block deletions) ===
% Rewire internal consumers of each duplicate to the keeper Inport.
% This is safe — deleting internal lines doesn't change port numbers.
% Block paths and names are captured now for use in Pass 2.
allKeys = srcToInports.keys;
toDeleteInfo = {};  % cell of structs: .blkPath, .origPort, .name, .keepIdx

for k = 1:numel(allKeys)
    ports = srcToInports(allKeys{k});
    if numel(ports) <= 1, continue; end

    % Keep the lowest port number, delete the rest
    keepIdx = ports(1);
    delIdxs = ports(2:end);

    % Find the keeper Inport block inside the subsystem
    keepBlk = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Inport', ...
        'Port', num2str(keepIdx));
    if isempty(keepBlk), continue; end
    keepPH = get_param(keepBlk{1}, 'PortHandles');
    keepOutH = keepPH.Outport(1);

    for d = 1:numel(delIdxs)
        delBlk = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Inport', ...
            'Port', num2str(delIdxs(d)));
        if isempty(delBlk), continue; end
        delBlkPath = delBlk{1};
        delName = get_param(delBlkPath, 'Name');

        % Rewire internal consumers to the keeper (no port renumbering)
        delPH = get_param(delBlkPath, 'PortHandles');
        delLine = get_param(delPH.Outport(1), 'Line');

        if delLine ~= -1
            dstPorts = get_param(delLine, 'DstPortHandle');
            delete_line(delLine);
            for j = 1:numel(dstPorts)
                if dstPorts(j) ~= -1
                    try
                        add_line(subPath, keepOutH, dstPorts(j), 'autorouting', 'smart');
                    catch  % port may already be connected
                    end
                end
            end
        end

        toDeleteInfo{end+1} = struct('blkPath', delBlkPath, ...
            'origPort', delIdxs(d), 'name', delName, ...
            'keepIdx', keepIdx); %#ok<AGROW>
    end
end

% === Pass 2: Delete duplicate blocks in REVERSE port order ===
% Deleting highest-numbered ports first prevents Simulink's auto-renumbering
% from scrambling the port indices of not-yet-deleted blocks.  When port N
% is deleted, only ports > N get renumbered downward — ports < N are
% untouched.  Processing descending guarantees each block's path is still
% valid and its current port number maps to the correct external line.
if ~isempty(toDeleteInfo)
    origPorts = cellfun(@(r) r.origPort, toDeleteInfo);
    [~, sortIdx] = sort(origPorts, 'descend');
    toDeleteInfo = toDeleteInfo(sortIdx);

    for i = 1:numel(toDeleteInfo)
        delBlkPath = toDeleteInfo{i}.blkPath;

        % Re-read CURRENT port number (may differ from original after
        % earlier deletions in this pass shifted numbers down)
        currPort = str2double(get_param(delBlkPath, 'Port'));
        subPH = get_param(subPath, 'PortHandles');
        if currPort <= numel(subPH.Inport)
            extLine = get_param(subPH.Inport(currPort), 'Line');
            if extLine ~= -1
                delete_line(extLine);
            end
        end

        delete_block(delBlkPath);
        nMerged = nMerged + 1;
        fprintf('  dedup %s: merged port %d (%s) into port %d\n', ...
            subName, toDeleteInfo{i}.origPort, toDeleteInfo{i}.name, ...
            toDeleteInfo{i}.keepIdx);
    end
end

% Renumber ports sequentially
remInps = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Inport');
for i = 1:numel(remInps)
    set_param(remInps{i}, 'Port', num2str(i));
end

if nMerged > 0
    fprintf('deduplicateInports: %s — removed %d duplicates (%d -> %d inports)\n', ...
        subName, nMerged, nPorts, numel(remInps));
end

end
