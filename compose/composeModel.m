function [topMdl, composeMeta] = composeModel(interfaces, wiring, modelName, varargin)
%COMPOSEMODEL Wire independently-built components into a top-level model.
%
%   [topMdl, composeMeta] = composeModel(interfaces, wiring, modelName)
%   [topMdl, composeMeta] = composeModel(interfaces, wiring, modelName, Name, Value, ...)
%
%   This is the top-level composer for mixed-builder models. It takes
%   components built by different builders (odeBuilder, simscapeBuilder,
%   blocksetBuilder, lookupTableBuilder) and wires them into a single
%   system model.
%
%   It handles:
%     - Copying each component as a subsystem
%     - Signal-to-signal wiring (direct add_line)
%     - Simulink-to-Simscape domain crossing (inserts Simulink-PS Converter)
%     - Simscape-to-Simulink domain crossing (inserts PS-Simulink Converter)
%     - Conserving-to-conserving wiring (physical connection lines)
%     - Solver Configuration for physical networks
%     - Top-level Inport/Outport for external access
%
%   Inputs:
%     interfaces - struct array from buildInterface(), one per component
%     wiring     - struct array defining connections:
%       .from_component - string, source component name
%       .from_port      - string, source port name
%       .to_component   - string, destination component name
%       .to_port        - string, destination port name
%       .type           - (optional) 'signal', 'conserving', or 'auto' (default: 'auto')
%                         'auto' infers type from interface port definitions
%     modelName  - string, name for the top-level model
%
%   Name-Value pairs:
%     'Solver'       - string (default: 'ode45'; uses 'ode23t' if Simscape present)
%     'StopTime'     - string (default: '10')
%     'TopInputs'    - cell array of struct: {struct('name','drive_cycle','component','DriveInput','port','speed_cmd')}
%                      Creates top-level Inport blocks wired to component inputs
%     'TopOutputs'   - cell array of struct: {struct('name','vehicle_speed','component','Body','port','vx')}
%                      Creates top-level Outport blocks wired to component outputs
%     'BusMode'      - 'none' (default), 'per_subsystem', or 'grouped'
%                      'per_subsystem': each subsystem outputs a bus of its signals
%                      'grouped': related signals grouped by function (forces, velocities, etc.)
%     'BusInfo'      - struct from architectureBuilder (default: empty)
%                      When provided, composeModel uses typed buses from the architecture:
%                      - Creates Simulink.Bus objects in base workspace
%                      - Inserts Bus Creator at source outputs (per portMapping)
%                      - Inserts Bus Selector at destination inputs
%                      - Routes single bus lines between subsystems
%                      This OVERRIDES BusMode when interfaces are available.
%     'Layout'       - logical (default: true), run layoutSignalFlow after wiring
%
%   Outputs:
%     topMdl      - string, name of the created model (open in Simulink)
%     composeMeta - struct with composition metadata:
%       .components      - struct array (name, builder, subsystem_path)
%       .connections     - struct array (from, to, type, converter_used)
%       .converters      - struct array of inserted converter blocks
%       .solver          - string, solver used
%       .has_simscape    - logical, whether physical network is present
%       .warnings        - cell array of warning messages
%
%   Example:
%     % After building components:
%     interfaces = [bodyIface, tireIface, engineIface, battIface];
%     wiring(1) = struct('from_component','Body', 'from_port','slip_angle', ...
%         'to_component','FrontTire', 'to_port','alpha', 'type','signal');
%     wiring(2) = struct('from_component','FrontTire', 'from_port','Fy', ...
%         'to_component','Body', 'to_port','Fy_tire', 'type','signal');
%     wiring(3) = struct('from_component','Battery', 'from_port','elec_pos', ...
%         'to_component','Motor', 'to_port','elec_pos', 'type','conserving');
%     [mdl, meta] = composeModel(interfaces, wiring, 'full_vehicle');
%
%   See also: buildInterface, layoutSignalFlow, createHierarchy

%% Parse inputs
p = inputParser;
p.addRequired('interfaces', @isstruct);
p.addRequired('wiring', @isstruct);
p.addRequired('modelName', @ischar);
p.addParameter('Solver', '', @ischar);
p.addParameter('StopTime', '10', @ischar);
p.addParameter('TopInputs', {}, @iscell);
p.addParameter('TopOutputs', {}, @iscell);
p.addParameter('BusMode', 'none', @ischar);
p.addParameter('BusInfo', struct(), @isstruct);
p.addParameter('Layout', true, @islogical);
p.parse(interfaces, wiring, modelName, varargin{:});

solverName = p.Results.Solver;
stopTime = p.Results.StopTime;
topInputs = p.Results.TopInputs;
topOutputs = p.Results.TopOutputs;
busMode = p.Results.BusMode;
archBusInfo = p.Results.BusInfo;
doLayout = p.Results.Layout;

% Check if architecture-driven buses are available
useArchBuses = isfield(archBusInfo, 'hasInterfaces') && archBusInfo.hasInterfaces;

warnings = {};
converters = struct('name',{}, 'type',{}, 'path',{}, 'from',{}, 'to',{});
connectionLog = struct('from',{}, 'to',{}, 'type',{}, 'converter',{});

%% Detect if Simscape is needed
hasSimscape = false;
for i = 1:numel(interfaces)
    if ~isempty(interfaces(i).conserving)
        hasSimscape = true;
        break;
    end
    if strcmp(interfaces(i).builder, 'simscapeBuilder')
        hasSimscape = true;
        break;
    end
end

% Auto-select solver
if isempty(solverName)
    if hasSimscape
        solverName = 'ode23t';  % DAE-capable
    else
        solverName = 'ode45';
    end
end

%% Create top-level model
if bdIsLoaded(modelName)
    close_system(modelName, 0);
end
new_system(modelName);
open_system(modelName);
set_param(modelName, 'Solver', solverName, 'StopTime', stopTime);

% ReturnWorkspaceOutputs for data access
set_param(modelName, 'ReturnWorkspaceOutputs', 'on');

fprintf('composeModel: Creating top-level model "%s"\n', modelName);

%% Copy each component as a subsystem
compMeta = struct('name',{}, 'builder',{}, 'subsystem_path',{}, 'model_source',{});
yPos = 50;
for i = 1:numel(interfaces)
    iface = interfaces(i);
    compName = iface.name;
    srcModel = iface.model;
    subsysPath = [modelName '/' compName];

    fprintf('  Copying "%s" (from %s, builder: %s)\n', compName, srcModel, iface.builder);

    % Ensure source model is loaded
    if ~bdIsLoaded(srcModel)
        try
            load_system(srcModel);
        catch ME
            warnings{end+1} = sprintf('Cannot load model "%s": %s', srcModel, ME.message); %#ok<AGROW>
            continue;
        end
    end

    % Create empty subsystem and copy contents
    add_block('built-in/SubSystem', subsysPath);
    % Remove default In1->Out1 content
    try
        delete_line([subsysPath], 'In1/1', 'Out1/1');
        delete_block([subsysPath '/In1']);
        delete_block([subsysPath '/Out1']);
    catch
        % Subsystem might already be empty
    end

    % Copy source model contents into the subsystem
    Simulink.BlockDiagram.copyContentsToSubSystem(srcModel, subsysPath);

    % Materialize interface ports: ensure Inport/Outport blocks exist inside
    % the subsystem so that the subsystem has indexed ports for wiring.
    materializePorts(subsysPath, iface, warnings);

    % Position the subsystem
    xPos = 200;
    set_param(subsysPath, 'Position', [xPos, yPos, xPos+150, yPos+80]);
    yPos = yPos + 120;

    % Record metadata
    compMeta(i).name = compName;
    compMeta(i).builder = iface.builder;
    compMeta(i).subsystem_path = subsysPath;
    compMeta(i).model_source = srcModel;
end

%% Add Solver Configuration if Simscape components present
if hasSimscape
    solverCfgPath = [modelName '/SolverConfig'];
    add_block('nesl_utility/Solver Configuration', solverCfgPath);
    set_param(solverCfgPath, 'Position', [50, 50, 100, 80]);
    % Will connect to first conserving port we encounter
    solverConnected = false;
end

%% Pre-compute bus-covered wires (skip in point-to-point wiring)
busSkipSet = false(1, numel(wiring));
if useArchBuses
    for pm = 1:numel(archBusInfo.portMapping)
        mapping = archBusInfo.portMapping(pm);
        if ~strcmp(mapping.direction, 'out'), continue; end

        % Find bus element names for this interface
        busDef = [];
        for bi = 1:numel(archBusInfo.buses)
            if strcmp(archBusInfo.buses(bi).name, mapping.interface)
                busDef = archBusInfo.buses(bi);
                break;
            end
        end
        if isempty(busDef), continue; end
        busElementNames = {busDef.elements.name};

        % Mark wires from this producer whose from_port is a bus element
        for w = 1:numel(wiring)
            if ~strcmp(wiring(w).from_component, mapping.component), continue; end
            fromPort = wiring(w).from_port;
            % Direct match
            if ismember(fromPort, busElementNames)
                busSkipSet(w) = true;
                continue;
            end
            % elementMap reverse lookup
            if ~isempty(fieldnames(mapping.elementMap))
                elemFields = fieldnames(mapping.elementMap);
                for ef = 1:numel(elemFields)
                    if strcmp(mapping.elementMap.(elemFields{ef}), fromPort)
                        busSkipSet(w) = true;
                        break;
                    end
                end
            end
        end
    end
    % Also mark wires with explicit type='bus' — these are bus-routed by definition
    for w = 1:numel(wiring)
        if isfield(wiring(w), 'type') && strcmp(wiring(w).type, 'bus')
            busSkipSet(w) = true;
        end
    end
    if any(busSkipSet)
        fprintf('  %d wire(s) will be handled via bus (skipping point-to-point)\n', sum(busSkipSet));
    end
end

%% Wire connections
fprintf('  Wiring %d connections...\n', numel(wiring));
for w = 1:numel(wiring)
    % Skip wires handled by bus routing
    if busSkipSet(w), continue; end

    conn = wiring(w);
    fromComp = conn.from_component;
    fromPort = conn.from_port;
    toComp = conn.to_component;
    toPort = conn.to_port;

    % Determine connection type
    if isfield(conn, 'type') && ~isempty(conn.type) && ~strcmp(conn.type, 'auto')
        connType = conn.type;
    else
        connType = inferConnectionType(interfaces, fromComp, fromPort, toComp, toPort);
    end

    switch connType
        case 'signal'
            % Direct Simulink signal connection
            ok = wireSignal(modelName, fromComp, fromPort, toComp, toPort, interfaces);
            if ok
                connectionLog(end+1) = struct('from', [fromComp '/' fromPort], ...
                    'to', [toComp '/' toPort], 'type', 'signal', 'converter', ''); %#ok<AGROW>
            else
                desc = getPortDescriptions(interfaces, fromComp, fromPort, toComp, toPort);
                warnings{end+1} = sprintf('Failed signal wire: %s/%s -> %s/%s%s', ...
                    fromComp, fromPort, toComp, toPort, desc); %#ok<AGROW>
            end

        case 'signal_to_conserving'
            % Insert Simulink-PS Converter
            [convPath, ok] = insertSL2PS(modelName, fromComp, fromPort, toComp, toPort, interfaces, w);
            if ok
                converters(end+1) = struct('name', get_param(convPath,'Name'), ...
                    'type', 'Simulink-PS', 'path', convPath, ...
                    'from', [fromComp '/' fromPort], 'to', [toComp '/' toPort]); %#ok<AGROW>
                connectionLog(end+1) = struct('from', [fromComp '/' fromPort], ...
                    'to', [toComp '/' toPort], 'type', 'signal_to_conserving', ...
                    'converter', convPath); %#ok<AGROW>
            else
                warnings{end+1} = sprintf('Failed SL->PS: %s/%s -> %s/%s', ...
                    fromComp, fromPort, toComp, toPort); %#ok<AGROW>
            end

        case 'conserving_to_signal'
            % Insert PS-Simulink Converter
            [convPath, ok] = insertPS2SL(modelName, fromComp, fromPort, toComp, toPort, interfaces, w);
            if ok
                converters(end+1) = struct('name', get_param(convPath,'Name'), ...
                    'type', 'PS-Simulink', 'path', convPath, ...
                    'from', [fromComp '/' fromPort], 'to', [toComp '/' toPort]); %#ok<AGROW>
                connectionLog(end+1) = struct('from', [fromComp '/' fromPort], ...
                    'to', [toComp '/' toPort], 'type', 'conserving_to_signal', ...
                    'converter', convPath); %#ok<AGROW>
            else
                warnings{end+1} = sprintf('Failed PS->SL: %s/%s -> %s/%s', ...
                    fromComp, fromPort, toComp, toPort); %#ok<AGROW>
            end

        case 'conserving'
            % Physical connection line (same domain)
            ok = wireConserving(modelName, fromComp, fromPort, toComp, toPort, interfaces);
            if ok
                connectionLog(end+1) = struct('from', [fromComp '/' fromPort], ...
                    'to', [toComp '/' toPort], 'type', 'conserving', 'converter', ''); %#ok<AGROW>
                % Connect solver to first conserving port if not done
                if hasSimscape && ~solverConnected
                    try
                        % Look up port_id from interfaces (same as wireConserving)
                        solverPortId = fromPort;
                        for si = 1:numel(interfaces)
                            if strcmp(interfaces(si).name, fromComp)
                                for sj = 1:numel(interfaces(si).conserving)
                                    if strcmp(interfaces(si).conserving(sj).name, fromPort)
                                        solverPortId = interfaces(si).conserving(sj).port_id;
                                        break;
                                    end
                                end
                                break;
                            end
                        end
                        add_line(modelName, 'SolverConfig/RConn1', ...
                            sprintf('%s/%s', fromComp, solverPortId), 'autorouting', 'smart');
                        solverConnected = true;
                    catch
                        % Will try again with another port
                    end
                end
            else
                warnings{end+1} = sprintf('Failed conserving wire: %s/%s -> %s/%s', ...
                    fromComp, fromPort, toComp, toPort); %#ok<AGROW>
            end

        case 'bus'
            % Bus-routed connection: handled by architecture bus logic (Step 2b above).
            % If we reach here, it means the bus pre-computation didn't mark it in busSkipSet.
            % Fall back to signal wiring (bus elements are scalar signals at the port level).
            ok = wireSignal(modelName, fromComp, fromPort, toComp, toPort, interfaces);
            if ok
                connectionLog(end+1) = struct('from', [fromComp '/' fromPort], ...
                    'to', [toComp '/' toPort], 'type', 'bus_fallback', 'converter', ''); %#ok<AGROW>
            else
                warnings{end+1} = sprintf('Bus wire (fallback) failed: %s/%s -> %s/%s', ...
                    fromComp, fromPort, toComp, toPort); %#ok<AGROW>
            end

        otherwise
            warnings{end+1} = sprintf('Unknown connection type "%s" for %s/%s -> %s/%s', ...
                connType, fromComp, fromPort, toComp, toPort); %#ok<AGROW>
    end
end

%% Add top-level inputs
% Use Constant blocks (standalone-playable) by default. If the TopInput
% struct has a .value field, use it; otherwise default to '0'.
for i = 1:numel(topInputs)
    ti = topInputs{i};
    inportPath = [modelName '/' ti.name];

    % Determine value
    if isfield(ti, 'value') && ~isempty(ti.value)
        constVal = ti.value;
    else
        constVal = '0';
    end

    % Add Constant block
    add_block('simulink/Sources/Constant', inportPath, ...
        'Value', constVal, 'Position', [50, 50+i*60, 100, 74+i*60]);

    % Find the target port index and wire
    portIdx = findPortIndex(interfaces, ti.component, ti.port, 'input');
    if portIdx > 0
        try
            add_line(modelName, [ti.name '/1'], ...
                sprintf('%s/%d', ti.component, portIdx), 'autorouting', 'smart');
        catch ME
            warnings{end+1} = sprintf('Cannot wire top input "%s": %s', ti.name, ME.message); %#ok<AGROW>
        end
    else
        warnings{end+1} = sprintf('Port "%s" not found on component "%s"', ti.port, ti.component); %#ok<AGROW>
    end
end

%% Add top-level outputs
for i = 1:numel(topOutputs)
    to = topOutputs{i};
    outportPath = [modelName '/' to.name];
    add_block('simulink/Sinks/Out1', outportPath);
    set_param(outportPath, 'Position', [600, 50+i*60, 630, 64+i*60]);

    % Find the source port index
    portIdx = findPortIndex(interfaces, to.component, to.port, 'output');
    if portIdx > 0
        try
            add_line(modelName, sprintf('%s/%d', to.component, portIdx), ...
                [to.name '/1'], 'autorouting', 'smart');
        catch ME
            warnings{end+1} = sprintf('Cannot wire top output "%s": %s', to.name, ME.message); %#ok<AGROW>
        end
    else
        warnings{end+1} = sprintf('Port "%s" not found on component "%s"', to.port, to.component); %#ok<AGROW>
    end
end

%% Architecture-driven bus creation (from architectureBuilder)
archBusResult = struct('buses',[], 'n_bundled',0, 'n_buses',0);
if useArchBuses
    fprintf('  Architecture-driven bus wiring (%d bus types, %d mappings)...\n', ...
        numel(archBusInfo.buses), numel(archBusInfo.portMapping));

    % Step 1: Define all bus objects in base workspace
    for bi = 1:numel(archBusInfo.buses)
        busName = archBusInfo.buses(bi).name;
        busObj = archBusInfo.buses(bi).busObject;
        assignin('base', busName, busObj);
        fprintf('    Bus "%s" -> base workspace (%d elements)\n', ...
            busName, archBusInfo.buses(bi).nElements);
    end

    % Step 2: Internalize Bus Creators inside producing subsystems
    nBusWired = 0;
    busPortIndices = struct();  % component -> busPortIdx (for Step 2b)
    for pm = 1:numel(archBusInfo.portMapping)
        mapping = archBusInfo.portMapping(pm);
        if ~strcmp(mapping.direction, 'out'), continue; end

        % Verify subsystem exists in this model
        subsysPath = [modelName '/' mapping.component];
        try
            get_param(subsysPath, 'Handle');
        catch
            fprintf('    WARNING: Component "%s" not in model, skipping bus\n', mapping.component);
            continue;
        end

        % Internalize Bus Creator inside the subsystem
        try
            [busPortIdx, ok] = internalizeBusOutput(modelName, mapping.component, archBusInfo, mapping);
            if ok
                nBusWired = nBusWired + 1;
                busPortIndices.(mapping.component) = busPortIdx;
            end
        catch ME
            warnings{end+1} = sprintf('internalizeBusOutput failed for %s: %s', ...
                mapping.component, ME.message); %#ok<AGROW>
        end
    end

    archBusResult.buses = archBusInfo.buses;
    archBusResult.n_buses = numel(archBusInfo.buses);
    archBusResult.n_bundled = nBusWired;

    % Step 2b: Wire bus lines from subsystem bus output to consumers via Bus Selector
    % For each internalized bus output, find all wiring entries where:
    %   - The source component matches the bus producer
    %   - The destination port name matches a bus element name (or via portMap)
    % Group consumers and insert one Bus Selector per consumer subsystem.
    busWiredPorts = struct('from_component',{}, 'from_port',{}, 'to_component',{}, 'to_port',{});

    for pm = 1:numel(archBusInfo.portMapping)
        mapping = archBusInfo.portMapping(pm);
        if ~strcmp(mapping.direction, 'out'), continue; end

        producerName = mapping.component;
        busInterface = mapping.interface;

        % Check that internalization succeeded for this producer
        if ~isfield(busPortIndices, producerName)
            continue;  % internalizeBusOutput failed for this component
        end
        busPortIdx = busPortIndices.(producerName);

        % Find bus element names for this interface
        busDef = [];
        for bi = 1:numel(archBusInfo.buses)
            if strcmp(archBusInfo.buses(bi).name, busInterface)
                busDef = archBusInfo.buses(bi);
                break;
            end
        end
        if isempty(busDef), continue; end
        busElementNames = {busDef.elements.name};

        % Scan wiring for connections FROM this producer that match bus elements
        % Group by destination component
        consumerMap = containers.Map();  % dstComp -> struct array of {busElement, inportName}

        for w = 1:numel(wiring)
            wire = wiring(w);
            if ~strcmp(wire.from_component, producerName), continue; end

            % Check if from_port matches a bus element (directly or via elementMap)
            fromPort = wire.from_port;
            matchedElement = '';

            % Direct match: from_port IS a bus element name
            if ismember(fromPort, busElementNames)
                matchedElement = fromPort;
            end

            % elementMap reverse lookup: bus_element -> builder_signal_name
            % If from_port matches a builder signal that maps to a bus element
            if isempty(matchedElement) && ~isempty(fieldnames(mapping.elementMap))
                elemFields = fieldnames(mapping.elementMap);
                for ef = 1:numel(elemFields)
                    if strcmp(mapping.elementMap.(elemFields{ef}), fromPort)
                        matchedElement = elemFields{ef};
                        break;
                    end
                end
            end

            if isempty(matchedElement), continue; end

            % Record this as a bus-carried wire
            dstComp = wire.to_component;
            dstPort = wire.to_port;

            if ~consumerMap.isKey(dstComp)
                consumerMap(dstComp) = struct('busElement',{}, 'inportName',{});
            end
            entries = consumerMap(dstComp);
            entries(end+1) = struct('busElement', matchedElement, 'inportName', dstPort); %#ok<AGROW>
            consumerMap(dstComp) = entries;

            % Mark this wire as handled by bus (skip in point-to-point wiring)
            busWiredPorts(end+1) = struct('from_component', producerName, ...
                'from_port', fromPort, 'to_component', dstComp, 'to_port', dstPort); %#ok<AGROW>
        end

        % Insert Bus Selector for each consumer and wire bus line from subsystem output
        consumers = consumerMap.keys();
        subsysPath = [modelName '/' producerName];
        subsysPH = get_param(subsysPath, 'PortHandles');

        for ci = 1:numel(consumers)
            dstComp = consumers{ci};
            selectedElements = consumerMap(dstComp);

            % Insert Bus Selector
            [bsPath, ok] = wireBusSelector(modelName, dstComp, archBusInfo, mapping, selectedElements);

            if ok && ~isempty(bsPath)
                % Wire bus line: Subsystem bus output port -> Bus Selector input
                try
                    bsPH = get_param(bsPath, 'PortHandles');
                    add_line(modelName, subsysPH.Outport(busPortIdx), bsPH.Inport(1), 'autorouting', 'smart');
                    fprintf('    Bus line: %s/%s (port %d) -> %s\n', ...
                        producerName, busInterface, busPortIdx, get_param(bsPath,'Name'));
                catch ME
                    warnings{end+1} = sprintf('Bus line failed %s -> %s: %s', ...
                        producerName, dstComp, ME.message); %#ok<AGROW>
                end
            end
        end
    end

    archBusResult.n_bus_selectors = numel(busWiredPorts);
    fprintf('    %d wire(s) handled via bus routing\n', numel(busWiredPorts));

    % Step 2c: Internalize Bus Selectors inside consuming subsystems (input side)
    nBusInputWired = 0;
    for pm = 1:numel(archBusInfo.portMapping)
        mapping = archBusInfo.portMapping(pm);
        if ~strcmp(mapping.direction, 'in'), continue; end

        % Verify subsystem exists in this model
        subsysPath = [modelName '/' mapping.component];
        try
            get_param(subsysPath, 'Handle');
        catch
            fprintf('    WARNING: Component "%s" not in model, skipping bus input\n', mapping.component);
            continue;
        end

        % Internalize Bus Selector inside the consuming subsystem
        try
            [busInPortIdx, ok] = internalizeBusInput(modelName, mapping.component, archBusInfo, mapping);
            if ok
                nBusInputWired = nBusInputWired + 1;
            end
        catch ME
            warnings{end+1} = sprintf('internalizeBusInput failed for %s: %s', ...
                mapping.component, ME.message); %#ok<AGROW>
        end
    end
    archBusResult.n_bus_inputs = nBusInputWired;
    fprintf('    %d bus input(s) internalized\n', nBusInputWired);

    % Step 3: Write bus definitions to model InitFcn
    busInitLines = {'% === Bus Definitions (from architectureBuilder) ==='};
    for bi = 1:numel(archBusInfo.buses)
        busDef = archBusInfo.buses(bi);
        busInitLines{end+1} = sprintf('%s = Simulink.Bus;', busDef.name); %#ok<AGROW>
        busInitLines{end+1} = sprintf('%s.Description = ''%s'';', busDef.name, ...
            sprintf('%s bus type (%d elements)', busDef.name, busDef.nElements)); %#ok<AGROW>
        busInitLines{end+1} = sprintf('%s.Elements = Simulink.BusElement.empty(0,%d);', ...
            busDef.name, busDef.nElements); %#ok<AGROW>
        for ei = 1:busDef.nElements
            elem = busDef.elements(ei);
            busInitLines{end+1} = sprintf('%s.Elements(%d) = Simulink.BusElement;', busDef.name, ei); %#ok<AGROW>
            busInitLines{end+1} = sprintf('%s.Elements(%d).Name = ''%s'';', busDef.name, ei, elem.name); %#ok<AGROW>
            if ~isscalar(elem.dimensions) || elem.dimensions ~= 1
                busInitLines{end+1} = sprintf('%s.Elements(%d).Dimensions = [%s];', ...
                    busDef.name, ei, num2str(elem.dimensions)); %#ok<AGROW>
            end
            if ~strcmp(elem.type, 'double')
                busInitLines{end+1} = sprintf('%s.Elements(%d).DataType = ''%s'';', ...
                    busDef.name, ei, elem.type); %#ok<AGROW>
            end
        end
        busInitLines{end+1} = ''; %#ok<AGROW>
    end

    existingInit = get_param(modelName, 'InitFcn');
    busInitStr = strjoin(busInitLines, newline);
    if isempty(existingInit)
        set_param(modelName, 'InitFcn', busInitStr);
    else
        set_param(modelName, 'InitFcn', [existingInit newline newline busInitStr]);
    end
    fprintf('    Bus definitions written to InitFcn\n');
end

%% Bus bundling (legacy path — only when no architecture buses)
busInfo = struct('buses',[], 'n_bundled',0, 'n_buses',0);
if ~useArchBuses && ~strcmp(busMode, 'none') && numel(connectionLog) >= 6
    try
        busInfo = bundleIntoBuses(modelName, interfaces, connectionLog, busMode);
    catch ME
        warnings{end+1} = sprintf('Bus bundling failed: %s', ME.message); %#ok<AGROW>
    end
end

%% Layout — hierarchical: each subsystem first, then top level
if doLayout
    % Pass 1: Layout each subsystem's internals based on builder type
    allSubs = find_system(modelName, 'SearchDepth', 1, 'BlockType', 'SubSystem');
    allSubs = allSubs(~strcmp(allSubs, modelName));  % exclude top level
    for si = 1:numel(allSubs)
        subPath = allSubs{si};
        try
            % Determine builder type from compMeta if available
            subName = get_param(subPath, 'Name');
            builderType = '';
            for ci = 1:numel(compMeta)
                if isfield(compMeta(ci), 'name') && strcmp(compMeta(ci).name, subName)
                    if isfield(compMeta(ci), 'builder')
                        builderType = compMeta(ci).builder;
                    end
                    break;
                end
            end

            % Layout: arrangeSystem as baseline, then beautifyFlat to polish.
            % arrangeSystem provides left-to-right signal flow structure.
            % beautifyFlat (steps 2-10) nudges for straight lines, comb routing, etc.
            Simulink.BlockDiagram.arrangeSystem(subPath, 'FullLayout', 'true');
            if any(strcmp(builderType, {'odeBuilder', 'odeBuilder_cps'}))
                beautifyFlat(subPath, 'Recurse', false, 'Verbose', false, 'Baseline', false);
            end
        catch
            % If layout fails on a subsystem, try basic arrangeSystem
            try
                Simulink.BlockDiagram.arrangeSystem(subPath);
            catch
            end
        end
    end

    % Pass 2: Top-level layout using layoutSignalFlow (signal-flow ordering)
    try
        % Derive signal-flow chain from wiring via topological sort
        compNames = {};
        for ci = 1:numel(compMeta)
            if isfield(compMeta(ci), 'name') && ~isempty(compMeta(ci).name)
                compNames{end+1} = compMeta(ci).name; %#ok<AGROW>
            end
        end
        chain = topoSortFromWiring(wiring, compNames);
        layoutSignalFlow(modelName, chain, []);
    catch
        % Fallback to basic arrangeSystem if layoutSignalFlow fails
        try
            Simulink.BlockDiagram.arrangeSystem(modelName);
        catch
        end
        warnings{end+1} = 'layoutSignalFlow failed; used arrangeSystem fallback';
    end
end

%% Build output metadata
topMdl = modelName;
composeMeta = struct();
composeMeta.components = compMeta;
composeMeta.connections = connectionLog;
composeMeta.converters = converters;
composeMeta.solver = solverName;
composeMeta.has_simscape = hasSimscape;
composeMeta.warnings = warnings;
composeMeta.n_components = numel(interfaces);
composeMeta.n_connections = numel(connectionLog);
composeMeta.n_converters = numel(converters);
composeMeta.bus_mode = busMode;
composeMeta.bus_info = busInfo;
composeMeta.arch_bus_info = archBusResult;
composeMeta.used_arch_buses = useArchBuses;

fprintf('composeModel: Done. %d components, %d connections, %d converters.\n', ...
    numel(interfaces), numel(connectionLog), numel(converters));
if ~isempty(warnings)
    fprintf('  Warnings:\n');
    for w = 1:numel(warnings)
        fprintf('    %s\n', warnings{w});
    end
end

end

%% ===== Local: Infer connection type from interfaces =====
function connType = inferConnectionType(interfaces, fromComp, fromPort, toComp, toPort)
    fromType = findPortType(interfaces, fromComp, fromPort, 'output');
    toType = findPortType(interfaces, toComp, toPort, 'input');

    % Check conserving ports too
    if isempty(fromType)
        fromType = findPortType(interfaces, fromComp, fromPort, 'conserving');
    end
    if isempty(toType)
        toType = findPortType(interfaces, toComp, toPort, 'conserving');
    end

    % Default to signal if not found
    if isempty(fromType), fromType = 'signal'; end
    if isempty(toType), toType = 'signal'; end

    if strcmp(fromType, 'signal') && strcmp(toType, 'signal')
        connType = 'signal';
    elseif strcmp(fromType, 'signal') && strcmp(toType, 'conserving')
        connType = 'signal_to_conserving';
    elseif strcmp(fromType, 'conserving') && strcmp(toType, 'signal')
        connType = 'conserving_to_signal';
    elseif strcmp(fromType, 'conserving') && strcmp(toType, 'conserving')
        connType = 'conserving';
    else
        connType = 'signal';  % fallback
    end
end

%% ===== Local: Find port type from interfaces =====
function pType = findPortType(interfaces, compName, portName, direction)
    pType = '';
    for i = 1:numel(interfaces)
        if ~strcmp(interfaces(i).name, compName)
            continue;
        end
        switch direction
            case 'input'
                for j = 1:numel(interfaces(i).inputs)
                    if strcmp(interfaces(i).inputs(j).name, portName)
                        pType = interfaces(i).inputs(j).type;
                        return;
                    end
                end
            case 'output'
                for j = 1:numel(interfaces(i).outputs)
                    if strcmp(interfaces(i).outputs(j).name, portName)
                        pType = interfaces(i).outputs(j).type;
                        return;
                    end
                end
            case 'conserving'
                for j = 1:numel(interfaces(i).conserving)
                    if strcmp(interfaces(i).conserving(j).name, portName)
                        pType = 'conserving';
                        return;
                    end
                end
        end
    end
end

%% ===== Local: Find port index on a component =====
function idx = findPortIndex(interfaces, compName, portName, direction)
    idx = 0;
    for i = 1:numel(interfaces)
        if ~strcmp(interfaces(i).name, compName)
            continue;
        end
        switch direction
            case 'input'
                for j = 1:numel(interfaces(i).inputs)
                    if strcmp(interfaces(i).inputs(j).name, portName)
                        idx = interfaces(i).inputs(j).port_index;
                        return;
                    end
                end
            case 'output'
                for j = 1:numel(interfaces(i).outputs)
                    if strcmp(interfaces(i).outputs(j).name, portName)
                        idx = interfaces(i).outputs(j).port_index;
                        return;
                    end
                end
        end
    end
end

%% ===== Local: Get port descriptions for diagnostics =====
function desc = getPortDescriptions(interfaces, fromComp, fromPort, toComp, toPort)
%GETPORTDESCRIPTIONS Return description suffix for failed wire diagnostics.
    desc = '';
    fromDesc = '';
    toDesc = '';
    for k = 1:numel(interfaces)
        if strcmp(interfaces(k).name, fromComp)
            for p = 1:numel(interfaces(k).outputs)
                if strcmp(interfaces(k).outputs(p).name, fromPort)
                    if isfield(interfaces(k).outputs, 'description')
                        fromDesc = interfaces(k).outputs(p).description;
                    end
                    break;
                end
            end
        end
        if strcmp(interfaces(k).name, toComp)
            for p = 1:numel(interfaces(k).inputs)
                if strcmp(interfaces(k).inputs(p).name, toPort)
                    if isfield(interfaces(k).inputs, 'description')
                        toDesc = interfaces(k).inputs(p).description;
                    end
                    break;
                end
            end
        end
    end
    if ~isempty(fromDesc) || ~isempty(toDesc)
        desc = sprintf(' [src: "%s" -> dst: "%s"]', fromDesc, toDesc);
    end
end

%% ===== Local: Wire signal connection =====
function ok = wireSignal(modelName, fromComp, fromPort, toComp, toPort, interfaces)
    ok = false;
    fromIdx = findPortIndex(interfaces, fromComp, fromPort, 'output');
    toIdx = findPortIndex(interfaces, toComp, toPort, 'input');
    if fromIdx == 0 || toIdx == 0
        return;
    end
    try
        add_line(modelName, sprintf('%s/%d', fromComp, fromIdx), ...
            sprintf('%s/%d', toComp, toIdx), 'autorouting', 'smart');
        ok = true;
    catch
        ok = false;
    end
end

%% ===== Local: Insert Simulink-PS Converter =====
function [convPath, ok] = insertSL2PS(modelName, fromComp, fromPort, toComp, toPort, interfaces, idx)
    convPath = '';
    ok = false;
    convName = sprintf('SL2PS_%d', idx);
    convPath = [modelName '/' convName];

    try
        add_block('nesl_utility/Simulink-PS Converter', convPath);

        % Wire: source output -> converter input (Simulink signal)
        fromIdx = findPortIndex(interfaces, fromComp, fromPort, 'output');
        if fromIdx > 0
            add_line(modelName, sprintf('%s/%d', fromComp, fromIdx), ...
                sprintf('%s/1', convName), 'autorouting', 'smart');
        end

        % Wire: converter output (physical) -> destination conserving port
        % This requires the destination to have a Connection Port exposed
        % For now, connect to the named port on the subsystem
        toIface = [];
        for i = 1:numel(interfaces)
            if strcmp(interfaces(i).name, toComp)
                toIface = interfaces(i);
                break;
            end
        end
        if ~isempty(toIface)
            % Find conserving port info
            for j = 1:numel(toIface.conserving)
                if strcmp(toIface.conserving(j).name, toPort)
                    portId = toIface.conserving(j).port_id;
                    add_line(modelName, [convName '/RConn1'], ...
                        sprintf('%s/%s', toComp, portId), 'autorouting', 'smart');
                    ok = true;
                    return;
                end
            end
        end
        % Fallback: try as input port index
        toIdx = findPortIndex(interfaces, toComp, toPort, 'input');
        if toIdx > 0
            add_line(modelName, [convName '/RConn1'], ...
                sprintf('%s/%d', toComp, toIdx), 'autorouting', 'smart');
            ok = true;
        end
    catch
        ok = false;
    end
end

%% ===== Local: Insert PS-Simulink Converter =====
function [convPath, ok] = insertPS2SL(modelName, fromComp, fromPort, toComp, toPort, interfaces, idx)
    convPath = '';
    ok = false;
    convName = sprintf('PS2SL_%d', idx);
    convPath = [modelName '/' convName];

    try
        add_block('nesl_utility/PS-Simulink Converter', convPath);

        % Wire: source conserving port -> converter input (physical signal)
        fromIface = [];
        for i = 1:numel(interfaces)
            if strcmp(interfaces(i).name, fromComp)
                fromIface = interfaces(i);
                break;
            end
        end
        if ~isempty(fromIface)
            for j = 1:numel(fromIface.conserving)
                if strcmp(fromIface.conserving(j).name, fromPort)
                    portId = fromIface.conserving(j).port_id;
                    add_line(modelName, sprintf('%s/%s', fromComp, portId), ...
                        [convName '/LConn1'], 'autorouting', 'smart');
                    break;
                end
            end
        end

        % Wire: converter output (Simulink signal) -> destination input
        toIdx = findPortIndex(interfaces, toComp, toPort, 'input');
        if toIdx > 0
            add_line(modelName, sprintf('%s/1', convName), ...
                sprintf('%s/%d', toComp, toIdx), 'autorouting', 'smart');
            ok = true;
        end
    catch
        ok = false;
    end
end

%% ===== Local: Wire conserving connection =====
function ok = wireConserving(modelName, fromComp, fromPort, toComp, toPort, interfaces)
    ok = false;

    % Find port IDs from interfaces
    fromPortId = '';
    toPortId = '';

    for i = 1:numel(interfaces)
        if strcmp(interfaces(i).name, fromComp)
            for j = 1:numel(interfaces(i).conserving)
                if strcmp(interfaces(i).conserving(j).name, fromPort)
                    fromPortId = interfaces(i).conserving(j).port_id;
                    break;
                end
            end
        end
        if strcmp(interfaces(i).name, toComp)
            for j = 1:numel(interfaces(i).conserving)
                if strcmp(interfaces(i).conserving(j).name, toPort)
                    toPortId = interfaces(i).conserving(j).port_id;
                    break;
                end
            end
        end
    end

    if isempty(fromPortId) || isempty(toPortId)
        return;
    end

    try
        add_line(modelName, sprintf('%s/%s', fromComp, fromPortId), ...
            sprintf('%s/%s', toComp, toPortId), 'autorouting', 'smart');
        ok = true;
    catch
        ok = false;
    end
end

%% ===== Local: Materialize interface ports inside subsystem =====
function materializePorts(subsysPath, iface, warnings)
%MATERIALIZEPORTS Ensure subsystem has Inport/Outport blocks matching the interface.
%   For each declared interface input, find or create an Inport block inside
%   the subsystem, wired to the appropriate internal block.
%   For each declared output, find or create an Outport block.
%
%   Handles different builder patterns:
%     - odeBuilder: inputs are Constant blocks (replace with Inport),
%                   outputs are Integrators (tap output and wire to Outport)
%     - blocksetBuilder: contains a SubSystem block (e.g., PID Controller)
%                        inputs wire to that block's inports, outputs from its outports
%     - lookupTableBuilder: lookup block has indexed inports/outports
%                           (add Inport/Outport and wire to lookup block)
%     - simscapeBuilder: already has Outport blocks from PS2SL conversion
%                        (just verify they exist)
%
%   Uses the optional 'internal_name' field on interface ports to resolve
%   naming mismatches between LLM-chosen interface names and builder's
%   internal block names (e.g., interface 'Ft_drive' maps to odeBuilder's 'Ft' Constant).

    %% Check existing ports
    existingIn = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Inport');
    existingOut = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport');

    %% Materialize INPUTS
    for ip = 1:numel(iface.inputs)
        portName = iface.inputs(ip).name;
        portIdx = ip;  % sequential

        % Resolve internal name (builder's actual block name)
        if isfield(iface.inputs, 'internal_name') && ~isempty(iface.inputs(ip).internal_name)
            internalName = iface.inputs(ip).internal_name;
        else
            internalName = portName;
        end

        % Check if Inport already exists with this name
        alreadyExists = false;
        for e = 1:numel(existingIn)
            if strcmp(get_param(existingIn{e}, 'Name'), portName)
                alreadyExists = true;
                break;
            end
        end
        if alreadyExists, continue; end

        % Strategy 1: Find Constant block by u_ prefix (odeBuilder Option D pattern)
        INPUT_PREFIX = 'u_';
        constBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Constant', 'Name', [INPUT_PREFIX internalName]);
        if isempty(constBlks) && ~strcmp(internalName, portName)
            constBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Constant', 'Name', [INPUT_PREFIX portName]);
        end
        % Fallback: try unprefixed names (legacy models without u_ prefix)
        if isempty(constBlks)
            constBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Constant', 'Name', internalName);
        end
        if isempty(constBlks)
            constBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Constant', 'Name', [internalName '1']);
        end
        if isempty(constBlks) && ~strcmp(internalName, portName)
            constBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Constant', 'Name', portName);
            if isempty(constBlks)
                constBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Constant', 'Name', [portName '1']);
            end
        end

        if ~isempty(constBlks)
            % Replace Constant with Inport: save connections, delete, add Inport, rewire
            constPath = constBlks{1};
            constPH = get_param(constPath, 'PortHandles');
            constPos = get_param(constPath, 'Position');

            % Save all outgoing connections
            dstPorts = [];
            if ~isempty(constPH.Outport)
                lh = get_param(constPH.Outport(1), 'Line');
                if lh ~= -1
                    dstPorts = get_param(lh, 'DstPortHandle');
                    delete_line(lh);
                end
            end

            % Delete Constant, add Inport at same position
            delete_block(constPath);
            inPath = [subsysPath '/' portName];
            add_block('simulink/Sources/In1', inPath, 'Position', constPos);
            set_param(inPath, 'Port', num2str(portIdx));

            % Rewire to all original destinations
            inPH = get_param(inPath, 'PortHandles');
            for d = 1:numel(dstPorts)
                if dstPorts(d) ~= -1
                    try
                        add_line(subsysPath, inPH.Outport(1), dstPorts(d));
                    catch
                    end
                end
            end
            continue;
        end

        % Add Inport block (no matching Constant found)
        inPath = [subsysPath '/' portName];
        add_block('simulink/Sources/In1', inPath, ...
            'Position', [50, 50+ip*60, 80, 64+ip*60]);
        set_param(inPath, 'Port', num2str(portIdx));

        % Strategy 2: Wire Inport to Stateflow Chart (odeBuilder_cps)
        sfChartBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'SubSystem');
        chartWired = false;
        for sci = 1:numel(sfChartBlks)
            try
                sfType = get_param(sfChartBlks{sci}, 'SFBlockType');
                if strcmp(sfType, 'Chart')
                    chartName = get_param(sfChartBlks{sci}, 'Name');
                    chartPH = get_param(sfChartBlks{sci}, 'PortHandles');
                    if portIdx <= numel(chartPH.Inport)
                        add_line(subsysPath, [portName '/1'], ...
                            sprintf('%s/%d', chartName, portIdx), 'autorouting', 'smart');
                        chartWired = true;
                    end
                    break;
                end
            catch
            end
        end
        if chartWired, continue; end

        % Strategy 3: Wire to lookup block input (lookupTableBuilder)
        lutBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Lookup_n-D');
        if ~isempty(lutBlks)
            lutName = get_param(lutBlks{1}, 'Name');
            try
                add_line(subsysPath, [portName '/1'], ...
                    sprintf('%s/%d', lutName, ip), 'autorouting', 'smart');
            catch
            end
            continue;
        end

        % Strategy 4: Wire to generic SubSystem block (blocksetBuilder)
        % blocksetBuilder creates a model with a single SubSystem block inside.
        % Find it by internal_name or as the sole SubSystem in the component.
        subBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'SubSystem');
        % Exclude subsystems that are the subsysPath itself
        subBlks = subBlks(~strcmp(subBlks, subsysPath));
        targetSub = '';
        if ~isempty(internalName)
            % Find by internal name
            for si = 1:numel(subBlks)
                if strcmp(get_param(subBlks{si}, 'Name'), internalName)
                    targetSub = subBlks{si};
                    break;
                end
            end
        end
        if isempty(targetSub) && numel(subBlks) == 1
            % Only one SubSystem inside — must be the blocksetBuilder's block
            targetSub = subBlks{1};
        end
        if ~isempty(targetSub)
            targetName = get_param(targetSub, 'Name');
            targetPH = get_param(targetSub, 'PortHandles');
            % Find first unconnected inport on the target, or use portIdx
            targetPortIdx = min(portIdx, numel(targetPH.Inport));
            if targetPortIdx > 0
                % Check if this port is already connected
                existLine = get_param(targetPH.Inport(targetPortIdx), 'Line');
                if existLine == -1
                    try
                        add_line(subsysPath, [portName '/1'], ...
                            sprintf('%s/%d', targetName, targetPortIdx), 'autorouting', 'smart');
                    catch
                    end
                end
            end
        end
    end

    %% Materialize OUTPUTS
    for op = 1:numel(iface.outputs)
        portName = iface.outputs(op).name;
        portIdx = op;

        % Resolve internal name
        if isfield(iface.outputs, 'internal_name') && ~isempty(iface.outputs(op).internal_name)
            internalName = iface.outputs(op).internal_name;
        else
            internalName = portName;
        end

        % Check if Outport already exists with this name (or _out suffix variant)
        alreadyExists = false;
        for e = 1:numel(existingOut)
            eName = get_param(existingOut{e}, 'Name');
            if strcmp(eName, portName) || strcmp(eName, internalName)
                alreadyExists = true;
                break;
            elseif strcmp(eName, [portName '_out']) || strcmp(eName, [portName 'out'])
                % Rename legacy-suffixed Outport to clean name
                set_param(existingOut{e}, 'Name', portName);
                alreadyExists = true;
                break;
            end
        end
        if alreadyExists, continue; end

        % Strategy 1: Find Integrator by internal name (odeBuilder)
        intBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Integrator', 'Name', internalName);
        if isempty(intBlks)
            intBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Integrator', 'Name', [internalName '1']);
        end
        if isempty(intBlks) && ~strcmp(internalName, portName)
            % Fallback: try interface name
            intBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Integrator', 'Name', portName);
            if isempty(intBlks)
                intBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Integrator', 'Name', [portName '1']);
            end
        end
        if ~isempty(intBlks)
            intPath = intBlks{1};
            intPH = get_param(intPath, 'PortHandles');
            intPos = get_param(intPath, 'Position');

            % Add Outport to the right of the integrator (clean name)
            outBlkName = portName;
            outPath = [subsysPath '/' outBlkName];
            % If name collides with an internal block, rename that block
            try
                get_param(outPath, 'Handle');
                set_param(outPath, 'Name', [outBlkName '_int']);
            catch
            end
            outPath = [subsysPath '/' outBlkName];
            add_block('simulink/Sinks/Out1', outPath, ...
                'Position', [intPos(3)+60, intPos(2), intPos(3)+90, intPos(4)]);
            set_param(outPath, 'Port', num2str(portIdx));

            % Wire from integrator output (branch if already connected)
            outPH = get_param(outPath, 'PortHandles');
            try
                add_line(subsysPath, intPH.Outport(1), outPH.Inport(1));
            catch
                try
                    add_line(subsysPath, intPH.Outport(1), outPH.Inport(1), 'autorouting', 'smart');
                catch
                end
            end
            continue;
        end

        % Strategy 2: Find ToWorkspace with matching name (simscapeBuilder)
        twBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'ToWorkspace');
        twFound = false;
        for tw = 1:numel(twBlks)
            twName = get_param(twBlks{tw}, 'VariableName');
            if strcmp(twName, portName) || strcmp(twName, internalName) || ...
               contains(twName, portName) || contains(twName, internalName)
                % Find the source of this ToWorkspace and branch to an Outport
                twPH = get_param(twBlks{tw}, 'PortHandles');
                lh = get_param(twPH.Inport(1), 'Line');
                if lh ~= -1
                    srcPort = get_param(lh, 'SrcPortHandle');
                    if srcPort ~= -1
                        outPath = [subsysPath '/' portName];
                        add_block('simulink/Sinks/Out1', outPath, ...
                            'Position', [400, 50+op*60, 430, 64+op*60]);
                        set_param(outPath, 'Port', num2str(portIdx));
                        outPH = get_param(outPath, 'PortHandles');
                        try
                            add_line(subsysPath, srcPort, outPH.Inport(1), 'autorouting', 'smart');
                        catch
                        end
                        twFound = true;
                    end
                end
                break;
            end
        end
        if twFound, continue; end

        % Strategy 3: Wire from lookup block output (lookupTableBuilder)
        lutBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Lookup_n-D');
        if ~isempty(lutBlks)
            outCheck = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', portName);
            if isempty(outCheck)
                lutName = get_param(lutBlks{1}, 'Name');
                outPath = [subsysPath '/' portName];
                add_block('simulink/Sinks/Out1', outPath, ...
                    'Position', [400, 50+op*60, 430, 64+op*60]);
                set_param(outPath, 'Port', num2str(portIdx));
                try
                    add_line(subsysPath, sprintf('%s/1', lutName), ...
                        [portName '/1'], 'autorouting', 'smart');
                catch
                end
            end
            continue;
        end

        % Strategy 4: Wire from generic SubSystem output (blocksetBuilder)
        subBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'SubSystem');
        subBlks = subBlks(~strcmp(subBlks, subsysPath));
        targetSub = '';
        if ~isempty(internalName)
            for si = 1:numel(subBlks)
                if strcmp(get_param(subBlks{si}, 'Name'), internalName)
                    targetSub = subBlks{si};
                    break;
                end
            end
        end
        if isempty(targetSub) && numel(subBlks) == 1
            targetSub = subBlks{1};
        end
        if ~isempty(targetSub)
            targetName = get_param(targetSub, 'Name');
            targetPH = get_param(targetSub, 'PortHandles');
            targetPortIdx = min(portIdx, numel(targetPH.Outport));
            if targetPortIdx > 0
                outPath = [subsysPath '/' portName];
                add_block('simulink/Sinks/Out1', outPath, ...
                    'Position', [400, 50+op*60, 430, 64+op*60]);
                set_param(outPath, 'Port', num2str(portIdx));
                outPH = get_param(outPath, 'PortHandles');
                try
                    add_line(subsysPath, targetPH.Outport(targetPortIdx), outPH.Inport(1), 'autorouting', 'smart');
                catch
                end
            end
        end
    end

    %% Auto-discover: sweep remaining u_ prefixed Constants not covered by interface
    % This catches undeclared inputs that odeBuilder created but the plan didn't list
    INPUT_PREFIX = 'u_';
    allConsts = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Constant');
    nextPortIdx = numel(find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Inport')) + 1;
    for ci = 1:numel(allConsts)
        constName = get_param(allConsts{ci}, 'Name');
        if ~startsWith(constName, INPUT_PREFIX)
            continue;  % parameter or literal — leave it
        end
        % Strip prefix to get variable name
        varName = constName(numel(INPUT_PREFIX)+1:end);

        % Replace with Inport
        constPath = allConsts{ci};
        constPH = get_param(constPath, 'PortHandles');
        constPos = get_param(constPath, 'Position');

        dstPorts = [];
        if ~isempty(constPH.Outport)
            lh = get_param(constPH.Outport(1), 'Line');
            if lh ~= -1
                dstPorts = get_param(lh, 'DstPortHandle');
                delete_line(lh);
            end
        end

        delete_block(constPath);
        inPath = [subsysPath '/' varName];
        % Avoid name collision
        if ~isempty(find_system(subsysPath, 'SearchDepth', 1, 'Name', varName))
            inPath = [subsysPath '/' varName '_in'];
        end
        add_block('simulink/Sources/In1', inPath, 'Position', constPos);
        set_param(inPath, 'Port', num2str(nextPortIdx));
        nextPortIdx = nextPortIdx + 1;

        inPH = get_param(inPath, 'PortHandles');
        for d = 1:numel(dstPorts)
            if dstPorts(d) ~= -1
                try
                    add_line(subsysPath, inPH.Outport(1), dstPorts(d));
                catch
                end
            end
        end

        warnings{end+1} = sprintf('Auto-discovered undeclared input "%s" in %s (was u_%s Constant)', ...
            varName, get_param(subsysPath, 'Name'), varName); %#ok<AGROW>
    end
end

%% ===== Local: Topological sort from wiring =====
function chain = topoSortFromWiring(wiring, compNames)
%TOPOSORTFROMWIRING Derive signal-flow order from wiring connections.
%   Uses Kahn's algorithm (BFS topological sort) on the directed graph
%   implied by wiring. Components with no incoming edges appear first.

    nComp = numel(compNames);
    % Build adjacency: adj(i,j)=1 means comp i feeds comp j
    adj = zeros(nComp);
    for wi = 1:numel(wiring)
        fromIdx = find(strcmp(compNames, wiring(wi).from_component), 1);
        toIdx = find(strcmp(compNames, wiring(wi).to_component), 1);
        if ~isempty(fromIdx) && ~isempty(toIdx) && fromIdx ~= toIdx
            adj(fromIdx, toIdx) = 1;
        end
    end

    % Kahn's algorithm
    inDegree = sum(adj, 1);  % column sums = in-degree
    queue = find(inDegree == 0);
    chain = {};
    visited = false(1, nComp);

    while ~isempty(queue)
        node = queue(1);
        queue(1) = [];
        chain{end+1} = compNames{node}; %#ok<AGROW>
        visited(node) = true;
        % Remove edges from this node
        for j = 1:nComp
            if adj(node, j)
                adj(node, j) = 0;
                inDegree(j) = inDegree(j) - 1;
                if inDegree(j) == 0 && ~visited(j)
                    queue(end+1) = j; %#ok<AGROW>
                end
            end
        end
    end

    % Append any remaining (cycles or disconnected) in original order
    for ci = 1:nComp
        if ~visited(ci)
            chain{end+1} = compNames{ci}; %#ok<AGROW>
        end
    end
end
