function [busCreatorPath, success] = wireBusCreator(modelName, subsysName, busInfo, portMapping)
%WIREBUSCREATOR Insert Bus Creator at subsystem output using busInfo and portMapping.
%
%   [busCreatorPath, success] = wireBusCreator(modelName, subsysName, busInfo, portMapping)
%
%   For a given subsystem that produces a bus-typed output, this function:
%     1. Identifies which interface (bus type) the subsystem outputs
%     2. Finds or creates individual Outport blocks for each bus element
%     3. Adds a Bus Creator block at the top level AFTER the subsystem
%     4. Wires subsystem outputs to Bus Creator inputs
%     5. Names each Bus Creator input signal per the interface definition
%
%   This creates the pattern:
%     Subsystem/element1 ─┐
%     Subsystem/element2 ─┼─ [Bus Creator] ─── BusSignal ──► consumer
%     Subsystem/element3 ─┘
%
%   Inputs:
%     modelName   - string, top-level model name
%     subsysName  - string, name of the producing subsystem
%     busInfo     - struct from architectureBuilder (.buses, .portMapping)
%     portMapping - struct for this specific port:
%         .component    'Boeing737'
%         .port         'state'
%         .direction    'out'
%         .interface    'AircraftState'
%         .elementMap   struct: interface_elem -> builder_signal_name
%                       e.g., struct('pos','X_ned', 'vel','V_body', ...)
%                       If empty, assumes identity mapping (element name = signal name)
%
%   Outputs:
%     busCreatorPath - string, full path to inserted Bus Creator block
%     success        - logical, true if all elements wired successfully
%
%   Example:
%     pm = busInfo.portMapping(1);  % Boeing737.out:state -> AircraftState
%     [bcPath, ok] = wireBusCreator('AirportSim', 'Boeing737', busInfo, pm);
%
%   See also: architectureBuilder, createBusFromInterface, composeModel

success = false;
busCreatorPath = '';

%% Find the bus definition for this interface
busIdx = 0;
for i = 1:numel(busInfo.buses)
    if strcmp(busInfo.buses(i).name, portMapping.interface)
        busIdx = i;
        break;
    end
end
if busIdx == 0
    fprintf('wireBusCreator: Interface "%s" not found in busInfo\n', portMapping.interface);
    return;
end

busDef = busInfo.buses(busIdx);
nElements = busDef.nElements;
elements = busDef.elements;

%% Resolve element names to subsystem output port names
% elementMap maps interface_element_name -> builder_signal_name (Outport name in subsystem)
elementMap = portMapping.elementMap;
hasMap = ~isempty(fieldnames(elementMap));

subsysPath = [modelName '/' subsysName];

% Get current outport handles on the subsystem at top level
subsysPH = get_param(subsysPath, 'PortHandles');
nOutports = numel(subsysPH.Outport);

% For each bus element, find the corresponding subsystem outport index
outportIndices = zeros(1, nElements);  % index into subsystem outports
outportNames = cell(1, nElements);     % resolved signal names

for e = 1:nElements
    elemName = elements(e).name;

    % Resolve to builder signal name
    if hasMap && isfield(elementMap, elemName)
        builderName = elementMap.(elemName);
    else
        builderName = elemName;  % identity mapping
    end
    outportNames{e} = builderName;

    % Find outport block inside subsystem with this name
    outBlk = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', builderName);
    if isempty(outBlk)
        % Try common suffixes
        outBlk = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', [builderName '_out']);
    end
    if isempty(outBlk)
        outBlk = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', [builderName 'out']);
    end
    if isempty(outBlk)
        % odeBuilder naming: adds numeric suffix before _out (e.g., u -> u1_out)
        outBlk = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', [builderName '1_out']);
    end
    if isempty(outBlk)
        % odeBuilder with LaTeX escape prefix (e.g., phi -> \phi1_out)
        outBlk = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', ['\' builderName '1_out']);
    end
    if isempty(outBlk)
        % Fallback: regex search all outports for prefix match
        allOutBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport');
        for ob = 1:numel(allOutBlks)
            blkName = get_param(allOutBlks{ob}, 'Name');
            % Match: builderName followed by optional digits and optional _out/out suffix
            pat = ['^\\?' regexptranslate('escape', builderName) '\d*(_out|out)?$'];
            if ~isempty(regexp(blkName, pat, 'once'))
                outBlk = allOutBlks(ob);
                break;
            end
        end
    end

    if ~isempty(outBlk)
        outportIndices(e) = str2double(get_param(outBlk{1}, 'Port'));
    else
        fprintf('  WARNING: No Outport "%s" found in %s for bus element "%s"\n', ...
            builderName, subsysName, elemName);
    end
end

%% Add Bus Creator block at top level
bcName = [subsysName '_' portMapping.interface '_Creator'];
busCreatorPath = [modelName '/' bcName];

% Position: to the right of the subsystem
subsysPos = get_param(subsysPath, 'Position');
bcX = subsysPos(3) + 60;
bcY = subsysPos(2);
bcHeight = max(80, nElements * 20);

try
    add_block('simulink/Signal Routing/Bus Creator', busCreatorPath, ...
        'Inputs', num2str(nElements), ...
        'Position', [bcX, bcY, bcX+10, bcY+bcHeight]);
    % Set bus type
    set_param(busCreatorPath, 'OutDataTypeStr', ['Bus: ' portMapping.interface]);
catch ME
    fprintf('wireBusCreator: Cannot add Bus Creator: %s\n', ME.message);
    return;
end

%% Wire subsystem outports to Bus Creator inputs
bcPH = get_param(busCreatorPath, 'PortHandles');
wiresOK = 0;

for e = 1:nElements
    portIdx = outportIndices(e);
    if portIdx == 0 || portIdx > nOutports
        fprintf('  WARNING: Element "%s" — outport index %d invalid (subsys has %d outports)\n', ...
            elements(e).name, portIdx, nOutports);
        continue;
    end

    try
        % Wire from subsystem outport to Bus Creator input
        lh = add_line(modelName, ...
            sprintf('%s/%d', subsysName, portIdx), ...
            sprintf('%s/%d', bcName, e), ...
            'autorouting', 'smart');
        % Name the signal with the interface element name
        set_param(lh, 'Name', elements(e).name);
        wiresOK = wiresOK + 1;
    catch ME
        fprintf('  WARNING: Cannot wire %s/%d to Bus Creator input %d: %s\n', ...
            subsysName, portIdx, e, ME.message);
    end
end

success = (wiresOK == nElements);
if success
    fprintf('wireBusCreator: %s → [%s] (%d/%d elements wired)\n', ...
        subsysName, portMapping.interface, wiresOK, nElements);
else
    fprintf('wireBusCreator: PARTIAL — %s → [%s] (%d/%d elements wired)\n', ...
        subsysName, portMapping.interface, wiresOK, nElements);
end

end
