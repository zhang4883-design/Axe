function [busPortIdx, success] = internalizeBusOutput(modelName, subsysName, busInfo, portMapping)
%INTERNALIZEBUSOUTPUT Move Bus Creator inside the subsystem so the bus IS the interface.
%
%   [busPortIdx, success] = internalizeBusOutput(modelName, subsysName, busInfo, portMapping)
%
%   Instead of adding an external Bus Creator at the top level (wireBusCreator approach),
%   this function restructures the subsystem internals:
%     1. Finds Outport blocks that correspond to bus elements
%     2. Captures what signal drives each Outport
%     3. Deletes those individual Outport blocks
%     4. Adds a Bus Creator INSIDE the subsystem
%     5. Wires the source signals → Bus Creator inputs
%     6. Adds a single Outport block (named after the interface)
%
%   Result: the subsystem presents ONE typed bus output port instead of N individual ports.
%
%   Pattern created:
%     Inside subsystem:
%       ...integrators/blocks...  ─┬─ sig_u ──► [Bus Creator] ──► [Outport: AircraftState]
%                                  ├─ sig_v ──►
%                                  └─ ...    ──►
%
%     Top level:
%       Subsystem/AircraftState ──bus──► [Bus Selector] → consumer
%
%   Inputs:
%     modelName   - string, top-level model name
%     subsysName  - string, name of the producing subsystem
%     busInfo     - struct from architectureBuilder (.buses, .portMapping)
%     portMapping - struct for this specific port mapping:
%         .component    'RigidBody6DoF'
%         .port         'state'
%         .direction    'out'
%         .interface    'AircraftState'
%         .elementMap   struct: interface_elem -> builder_signal_name
%
%   Outputs:
%     busPortIdx - integer, the output port index on the subsystem for the bus
%     success    - logical, true if all elements wired inside
%
%   See also: wireBusSelector, composeModel, architectureBuilder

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
    fprintf('internalizeBusOutput: Interface "%s" not found in busInfo\n', portMapping.interface);
    return;
end

busDef = busInfo.buses(busIdx);
nElements = busDef.nElements;
elements = busDef.elements;

%% Resolve element names to Outport block names inside subsystem
elementMap = portMapping.elementMap;
hasMap = ~isempty(fieldnames(elementMap));

subsysPath = [modelName '/' subsysName];

% For each bus element, find the corresponding Outport block inside the subsystem
outportBlkPaths = cell(1, nElements);   % full path to each Outport block
sourceHandles = zeros(1, nElements);    % port handle of what feeds each Outport

for e = 1:nElements
    elemName = elements(e).name;

    % Resolve to builder signal name
    if hasMap && isfield(elementMap, elemName)
        builderName = elementMap.(elemName);
    else
        builderName = elemName;
    end

    % Find Outport block inside subsystem — try multiple naming conventions
    outBlk = findOutportBlock(subsysPath, builderName);

    if isempty(outBlk)
        fprintf('  internalizeBusOutput: No Outport "%s" found in %s for bus element "%s"\n', ...
            builderName, subsysName, elemName);
        return;  % Abort — can't partially internalize
    end

    outportBlkPaths{e} = outBlk;

    % Find what drives this Outport (the source signal)
    ph = get_param(outBlk, 'PortHandles');
    inLine = get_param(ph.Inport(1), 'Line');
    if inLine == -1
        fprintf('  internalizeBusOutput: Outport "%s" in %s has no source signal\n', ...
            builderName, subsysName);
        return;
    end
    sourceHandles(e) = get_param(inLine, 'SrcPortHandle');
end

%% Determine position for Bus Creator (center-right of existing outputs)
positions = zeros(nElements, 4);
for e = 1:nElements
    positions(e,:) = get_param(outportBlkPaths{e}, 'Position');
end
bcX = max(positions(:,3)) + 60;
bcY = min(positions(:,2));
bcHeight = max(80, nElements * 25);

%% Delete the individual Outport blocks (disconnect lines first)
for e = 1:nElements
    % Get the line going INTO the Outport and delete it
    ph = get_param(outportBlkPaths{e}, 'PortHandles');
    inLine = get_param(ph.Inport(1), 'Line');
    if inLine ~= -1
        delete_line(inLine);
    end
    % Delete the Outport block
    delete_block(outportBlkPaths{e});
end

%% Add Bus Creator inside the subsystem
bcName = [portMapping.interface '_Creator'];
bcPath = [subsysPath '/' bcName];

add_block('simulink/Signal Routing/Bus Creator', bcPath, ...
    'Inputs', num2str(nElements), ...
    'Position', [bcX, bcY, bcX+10, bcY+bcHeight]);
set_param(bcPath, 'OutDataTypeStr', ['Bus: ' portMapping.interface]);

%% Wire source signals to Bus Creator inputs
bcPH = get_param(bcPath, 'PortHandles');
wiresOK = 0;

for e = 1:nElements
    try
        lh = add_line(subsysPath, sourceHandles(e), bcPH.Inport(e), 'autorouting', 'smart');
        % Name the signal with the bus element name
        set_param(lh, 'Name', elements(e).name);
        wiresOK = wiresOK + 1;
    catch ME
        fprintf('  internalizeBusOutput: Cannot wire element "%s" to Bus Creator: %s\n', ...
            elements(e).name, ME.message);
    end
end

%% Add single Outport block after Bus Creator
outportName = portMapping.interface;
outportPath = [subsysPath '/' outportName];
outPos = [bcX+60, bcY+bcHeight/2-7, bcX+90, bcY+bcHeight/2+7];
add_block('simulink/Sinks/Out1', outportPath, 'Position', outPos);

% Wire Bus Creator output → Outport
add_line(subsysPath, bcPH.Outport(1), ...
    get_param(outportPath, 'PortHandles').Inport(1), 'autorouting', 'smart');

%% Renumber remaining Outport blocks so indices are sequential
% Find all remaining Outport blocks and re-assign Port numbers
allOutBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport');
for i = 1:numel(allOutBlks)
    set_param(allOutBlks{i}, 'Port', num2str(i));
end

% The bus Outport is the last one — find its index
busPortIdx = str2double(get_param(outportPath, 'Port'));

success = (wiresOK == nElements);
if success
    fprintf('internalizeBusOutput: %s → internal [%s] bus output (port %d, %d/%d elements)\n', ...
        subsysName, portMapping.interface, busPortIdx, wiresOK, nElements);
else
    fprintf('internalizeBusOutput: PARTIAL — %s → [%s] (%d/%d elements)\n', ...
        subsysName, portMapping.interface, wiresOK, nElements);
end

end

%% ===== Local: Find Outport block by name with fuzzy matching =====
function blkPath = findOutportBlock(subsysPath, builderName)
%FINDOUTPORTBLOCK Find Outport block inside subsystem using odeBuilder naming conventions.
    blkPath = '';

    % Exact match
    blks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', builderName);
    if ~isempty(blks), blkPath = blks{1}; return; end

    % Try _out suffix
    blks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', [builderName '_out']);
    if ~isempty(blks), blkPath = blks{1}; return; end

    % Try out suffix (no underscore)
    blks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', [builderName 'out']);
    if ~isempty(blks), blkPath = blks{1}; return; end

    % odeBuilder: numeric suffix before _out (e.g., u -> u1_out)
    blks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', [builderName '1_out']);
    if ~isempty(blks), blkPath = blks{1}; return; end

    % odeBuilder with LaTeX escape (e.g., phi -> \phi1_out)
    blks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', ['\' builderName '1_out']);
    if ~isempty(blks), blkPath = blks{1}; return; end

    % Fallback: regex search all outports
    allOutBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport');
    for i = 1:numel(allOutBlks)
        blkName = get_param(allOutBlks{i}, 'Name');
        pat = ['^\\?' regexptranslate('escape', builderName) '\d*(_out|out)?$'];
        if ~isempty(regexp(blkName, pat, 'once'))
            blkPath = allOutBlks{i};
            return;
        end
    end
end
