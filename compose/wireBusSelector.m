function [busSelectorPath, success] = wireBusSelector(modelName, dstSubsys, busInfo, portMapping, selectedElements)
%WIREBUSSELECTOR Insert Bus Selector at subsystem input using busInfo and portMapping.
%
%   [busSelectorPath, success] = wireBusSelector(modelName, dstSubsys, busInfo, portMapping, selectedElements)
%
%   For a given subsystem that consumes signals from a bus, this function:
%     1. Adds a Bus Selector block at the top level BEFORE the subsystem
%     2. Configures it to select the requested elements from the bus
%     3. Wires Bus Selector outputs to the subsystem's corresponding inports
%
%   This creates the pattern:
%     BusSignal ──► [Bus Selector] ─┬─ element1 ──► Subsystem/inport1
%                                   ├─ element2 ──► Subsystem/inport2
%                                   └─ element3 ──► Subsystem/inport3
%
%   Inputs:
%     modelName        - string, top-level model name
%     dstSubsys        - string, name of the consuming subsystem
%     busInfo          - struct from architectureBuilder (.buses, .portMapping)
%     portMapping      - struct for the source port mapping:
%         .component    source component name (producer)
%         .port         bus port name
%         .interface    bus type name (e.g., 'AircraftState')
%     selectedElements - struct array mapping bus elements to subsystem inports:
%         .busElement   - string, element name in bus (e.g., 'p')
%         .inportName   - string, inport name on consumer subsystem (e.g., 'p')
%                         If empty, assumes identity (busElement == inportName)
%
%   Outputs:
%     busSelectorPath - string, full path to inserted Bus Selector block
%     success         - logical, true if all elements wired successfully
%
%   Example:
%     sel = struct('busElement',{'p','q','r','theta','phi'}, ...
%                  'inportName',{'p','q','r','theta','phi'});
%     [bsPath, ok] = wireBusSelector('Boeing737', 'FlightController', busInfo, pm, sel);
%
%   See also: wireBusCreator, architectureBuilder, composeModel

success = false;
busSelectorPath = '';

%% Find the bus definition
busIdx = 0;
for i = 1:numel(busInfo.buses)
    if strcmp(busInfo.buses(i).name, portMapping.interface)
        busIdx = i;
        break;
    end
end
if busIdx == 0
    fprintf('wireBusSelector: Interface "%s" not found in busInfo\n', portMapping.interface);
    return;
end

busDef = busInfo.buses(busIdx);
nSelected = numel(selectedElements);

%% Validate selected elements exist in bus definition
validElements = {busDef.elements.name};
for e = 1:nSelected
    if ~ismember(selectedElements(e).busElement, validElements)
        fprintf('  WARNING: Element "%s" not in bus "%s"\n', ...
            selectedElements(e).busElement, portMapping.interface);
    end
end

%% Add Bus Selector block
bsName = [dstSubsys '_' portMapping.interface '_Selector'];
busSelectorPath = [modelName '/' bsName];

% Position: to the left of the destination subsystem
dstPath = [modelName '/' dstSubsys];
try
    dstPos = get_param(dstPath, 'Position');
catch
    fprintf('wireBusSelector: Cannot find subsystem "%s"\n', dstSubsys);
    return;
end
bsX = dstPos(1) - 80;
bsY = dstPos(2);
bsHeight = max(80, nSelected * 20);

try
    add_block('simulink/Signal Routing/Bus Selector', busSelectorPath, ...
        'Position', [bsX, bsY, bsX+10, bsY+bsHeight]);
    % Configure output signals
    outputSignals = strjoin({selectedElements.busElement}, ',');
    set_param(busSelectorPath, 'OutputSignals', outputSignals);
catch ME
    fprintf('wireBusSelector: Cannot add Bus Selector: %s\n', ME.message);
    return;
end

%% Wire Bus Selector outputs to subsystem inports
bsPH = get_param(busSelectorPath, 'PortHandles');
wiresOK = 0;

for e = 1:nSelected
    % Determine target inport name
    if isfield(selectedElements(e), 'inportName') && ~isempty(selectedElements(e).inportName)
        targetInport = selectedElements(e).inportName;
    else
        targetInport = selectedElements(e).busElement;
    end

    % Find the inport index on the destination subsystem
    dstInBlks = find_system(dstPath, 'SearchDepth', 1, 'BlockType', 'Inport', 'Name', targetInport);
    if isempty(dstInBlks)
        fprintf('  WARNING: Inport "%s" not found in %s\n', targetInport, dstSubsys);
        continue;
    end
    dstPortIdx = str2double(get_param(dstInBlks{1}, 'Port'));

    try
        % Wire from Bus Selector output e to subsystem inport dstPortIdx
        dstSubPH = get_param(dstPath, 'PortHandles');
        if dstPortIdx <= numel(dstSubPH.Inport)
            % Check if already connected
            existLine = get_param(dstSubPH.Inport(dstPortIdx), 'Line');
            if existLine ~= -1
                delete_line(existLine);
            end
            add_line(modelName, ...
                sprintf('%s/%d', bsName, e), ...
                sprintf('%s/%d', dstSubsys, dstPortIdx), ...
                'autorouting', 'smart');
            wiresOK = wiresOK + 1;
        end
    catch ME
        fprintf('  WARNING: Cannot wire %s/%d to %s/%d: %s\n', ...
            bsName, e, dstSubsys, dstPortIdx, ME.message);
    end
end

success = (wiresOK == nSelected);
if success
    fprintf('wireBusSelector: [%s] → %s (%d/%d elements wired)\n', ...
        portMapping.interface, dstSubsys, wiresOK, nSelected);
else
    fprintf('wireBusSelector: PARTIAL — [%s] → %s (%d/%d elements wired)\n', ...
        portMapping.interface, dstSubsys, wiresOK, nSelected);
end

end
