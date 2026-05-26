function [busPortIdx, success] = internalizeBusInput(modelName, subsysName, busInfo, portMapping)
%INTERNALIZEBUSINPUT Create a bus input port on a subsystem that receives assembled signals.
%
%   [busPortIdx, success] = internalizeBusInput(modelName, subsysName, busInfo, portMapping)
%
%   The input-side complement to internalizeBusOutput. This function restructures
%   a subsystem so it receives a single typed bus input instead of N individual Inports:
%     1. Finds Inport blocks inside the subsystem matching bus elements
%     2. Captures what each Inport feeds (destination ports)
%     3. Deletes those individual Inport blocks
%     4. Adds a single typed Bus Inport (named after the interface)
%     5. Adds a Bus Selector INSIDE the subsystem
%     6. Wires Bus Selector outputs to the original destinations
%
%   Result: the subsystem presents ONE typed bus input port instead of N individual ports.
%
%   Pattern created:
%     Inside subsystem:
%       [Inport: ForcesAndMoments] ──bus──► [Bus Selector] ─┬─ Fx ──► consumer1
%                                                           ├─ Fy ──► consumer2
%                                                           └─ ... ──► ...
%
%     Top level:
%       [Bus Creator] ──bus──► Subsystem/ForcesAndMoments
%
%   Inputs:
%     modelName   - string, top-level model name
%     subsysName  - string, name of the consuming subsystem
%     busInfo     - struct from architectureBuilder (.buses, .portMapping)
%     portMapping - struct for this specific port mapping:
%         .component    'Dynamics_6DOF'
%         .port         'forces'
%         .direction    'in'
%         .interface    'ForcesAndMoments'
%         .elementMap   struct: interface_elem -> builder_signal_name
%
%   Outputs:
%     busPortIdx - integer, the input port index on the subsystem for the bus
%     success    - logical, true if all elements wired inside
%
%   See also: internalizeBusOutput, wireBusCreator, composeModel

success = false;
busPortIdx = 0;

%% Find the bus definition
busIdx = 0;
for i = 1:numel(busInfo.buses)
    if strcmp(busInfo.buses(i).name, portMapping.interface)
        busIdx = i;
        break;
    end
end
if busIdx == 0
    fprintf('internalizeBusInput: Interface "%s" not found in busInfo\n', portMapping.interface);
    return;
end

busDef = busInfo.buses(busIdx);
nElements = busDef.nElements;
elements = busDef.elements;

%% Resolve element names to Inport block names inside subsystem
elementMap = portMapping.elementMap;
hasMap = ~isempty(fieldnames(elementMap));

subsysPath = [modelName '/' subsysName];

% For each bus element, find the corresponding Inport block inside the subsystem
inportBlkPaths = cell(1, nElements);   % full path to each Inport block
destHandles = cell(1, nElements);      % port handles of what each Inport feeds

for e = 1:nElements
    elemName = elements(e).name;

    % Resolve to builder signal name
    if hasMap && isfield(elementMap, elemName)
        builderName = elementMap.(elemName);
    else
        builderName = elemName;
    end

    % Find Inport block inside subsystem
    inBlk = findInportBlock(subsysPath, builderName);

    if isempty(inBlk)
        fprintf('  internalizeBusInput: No Inport "%s" found in %s for bus element "%s"\n', ...
            builderName, subsysName, elemName);
        return;  % Abort — can't partially internalize
    end

    inportBlkPaths{e} = inBlk;

    % Find what this Inport feeds (the destination ports)
    ph = get_param(inBlk, 'PortHandles');
    outLine = get_param(ph.Outport(1), 'Line');
    if outLine ~= -1
        destHandles{e} = get_param(outLine, 'DstPortHandle');
    else
        destHandles{e} = [];
    end
end

%% Determine position for Bus Selector (center-left of existing inputs)
positions = zeros(nElements, 4);
for e = 1:nElements
    positions(e,:) = get_param(inportBlkPaths{e}, 'Position');
end
bsX = min(positions(:,1)) + 50;
bsY = min(positions(:,2));
bsHeight = max(80, nElements * 25);

%% Delete the individual Inport blocks (disconnect lines first)
for e = 1:nElements
    % Get the line going OUT of the Inport and delete it
    ph = get_param(inportBlkPaths{e}, 'PortHandles');
    outLine = get_param(ph.Outport(1), 'Line');
    if outLine ~= -1
        delete_line(outLine);
    end
    % Delete the Inport block
    delete_block(inportBlkPaths{e});
end

%% Add single bus Inport
inportName = portMapping.interface;
inportPath = [subsysPath '/' inportName];
inPos = [bsX-80, bsY+bsHeight/2-7, bsX-50, bsY+bsHeight/2+7];
add_block('simulink/Sources/In1', inportPath, 'Position', inPos);
set_param(inportPath, 'OutDataTypeStr', ['Bus: ' portMapping.interface]);

%% Add Bus Selector inside the subsystem
bsName = [portMapping.interface '_Selector'];
bsPath = [subsysPath '/' bsName];

elemNamesList = strjoin({elements.name}, ',');
add_block('simulink/Signal Routing/Bus Selector', bsPath, ...
    'Position', [bsX, bsY, bsX+5, bsY+bsHeight]);
set_param(bsPath, 'OutputSignals', elemNamesList);

% Wire Inport → Bus Selector
add_line(subsysPath, ...
    get_param(inportPath, 'PortHandles').Outport(1), ...
    get_param(bsPath, 'PortHandles').Inport(1), ...
    'autorouting', 'smart');

%% Wire Bus Selector outputs to original destinations
bsPH = get_param(bsPath, 'PortHandles');
wiresOK = 0;

for e = 1:nElements
    dstPorts = destHandles{e};
    if isempty(dstPorts)
        % Inport had no connections — still count as success
        wiresOK = wiresOK + 1;
        continue;
    end

    for d = 1:numel(dstPorts)
        try
            lh = add_line(subsysPath, bsPH.Outport(e), dstPorts(d), 'autorouting', 'smart');
            set_param(lh, 'Name', elements(e).name);
        catch ME
            fprintf('  internalizeBusInput: Cannot wire element "%s" from Bus Selector: %s\n', ...
                elements(e).name, ME.message);
        end
    end
    wiresOK = wiresOK + 1;
end

%% Renumber remaining Inport blocks so indices are sequential
allInBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Inport');
for i = 1:numel(allInBlks)
    set_param(allInBlks{i}, 'Port', num2str(i));
end

% The bus Inport index
busPortIdx = str2double(get_param(inportPath, 'Port'));

success = (wiresOK == nElements);
if success
    fprintf('internalizeBusInput: %s ← internal [%s] bus input (port %d, %d/%d elements)\n', ...
        subsysName, portMapping.interface, busPortIdx, wiresOK, nElements);
else
    fprintf('internalizeBusInput: PARTIAL — %s ← [%s] (%d/%d elements)\n', ...
        subsysName, portMapping.interface, wiresOK, nElements);
end

end

%% ===== Local: Find Inport block by name =====
function blkPath = findInportBlock(subsysPath, builderName)
%FINDINPORTBLOCK Find Inport block inside subsystem by name.
    blkPath = '';

    % Exact match
    blks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Inport', 'Name', builderName);
    if ~isempty(blks), blkPath = blks{1}; return; end

    % Try with _in suffix
    blks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Inport', 'Name', [builderName '_in']);
    if ~isempty(blks), blkPath = blks{1}; return; end

    % Case-insensitive fallback
    allInBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Inport');
    for i = 1:numel(allInBlks)
        blkName = get_param(allInBlks{i}, 'Name');
        if strcmpi(blkName, builderName)
            blkPath = allInBlks{i};
            return;
        end
    end
end
