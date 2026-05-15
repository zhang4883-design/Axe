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
p.addParameter('Layout', true, @islogical);
p.parse(interfaces, wiring, modelName, varargin{:});

solverName = p.Results.Solver;
stopTime = p.Results.StopTime;
topInputs = p.Results.TopInputs;
topOutputs = p.Results.TopOutputs;
busMode = p.Results.BusMode;
doLayout = p.Results.Layout;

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

%% Wire connections
fprintf('  Wiring %d connections...\n', numel(wiring));
for w = 1:numel(wiring)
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
                warnings{end+1} = sprintf('Failed signal wire: %s/%s -> %s/%s', ...
                    fromComp, fromPort, toComp, toPort); %#ok<AGROW>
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
                        add_line(modelName, 'SolverConfig/RConn1', ...
                            sprintf('%s/%s', fromComp, fromPort), 'autorouting', 'smart');
                        solverConnected = true;
                    catch
                        % Will try again with another port
                    end
                end
            else
                warnings{end+1} = sprintf('Failed conserving wire: %s/%s -> %s/%s', ...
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

%% Bus bundling (if requested and threshold met)
busInfo = struct('buses',[], 'n_bundled',0, 'n_buses',0);
if ~strcmp(busMode, 'none') && numel(connectionLog) >= 6
    try
        busInfo = bundleIntoBuses(modelName, interfaces, connectionLog, busMode);
    catch ME
        warnings{end+1} = sprintf('Bus bundling failed: %s', ME.message); %#ok<AGROW>
    end
end

%% Layout
if doLayout
    try
        % Use Simulink auto-arrange as a starting point
        Simulink.BlockDiagram.arrangeSystem(modelName);
    catch
        warnings{end+1} = 'Auto-arrange failed; manual layout may be needed';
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
%     - lookupTableBuilder: lookup block has indexed inports/outports
%                           (add Inport/Outport and wire to lookup block)
%     - simscapeBuilder: already has Outport blocks from PS2SL conversion
%                        (just verify they exist)

    %% Check existing ports
    existingIn = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Inport');
    existingOut = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport');

    %% Materialize INPUTS
    for ip = 1:numel(iface.inputs)
        portName = iface.inputs(ip).name;
        portIdx = ip;  % sequential

        % Check if Inport already exists with this name
        alreadyExists = false;
        for e = 1:numel(existingIn)
            if strcmp(get_param(existingIn{e}, 'Name'), portName)
                alreadyExists = true;
                break;
            end
        end
        if alreadyExists, continue; end

        % For odeBuilder: find Constant block with this name, replace with Inport
        constBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Constant', 'Name', portName);
        if isempty(constBlks)
            % Try with '1' suffix (odeBuilder naming)
            constBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Constant', 'Name', [portName '1']);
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
        else
            % Add Inport block
            inPath = [subsysPath '/' portName];
            add_block('simulink/Sources/In1', inPath, ...
                'Position', [50, 50+ip*60, 80, 64+ip*60]);
            set_param(inPath, 'Port', num2str(portIdx));

            % For odeBuilder_cps: wire Inport to chart's input port
            % The chart block has unconnected input ports from Stateflow Input data.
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

            % For lookupTableBuilder: wire to lookup block input
            if ~chartWired
                lutBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Lookup_n-D');
                if ~isempty(lutBlks) && ip <= numel(iface.inputs)
                    lutName = get_param(lutBlks{1}, 'Name');
                    try
                        add_line(subsysPath, [portName '/1'], ...
                            sprintf('%s/%d', lutName, ip), 'autorouting', 'smart');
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

        % Check if Outport already exists with this name
        alreadyExists = false;
        for e = 1:numel(existingOut)
            if strcmp(get_param(existingOut{e}, 'Name'), portName)
                alreadyExists = true;
                break;
            end
        end
        if alreadyExists, continue; end

        % For odeBuilder: find Integrator with this name, tap its output
        % odeBuilder appends '1' to state names (e.g., V1 -> V11), so also
        % try with the '1' suffix appended.
        intBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Integrator', 'Name', portName);
        if isempty(intBlks)
            intBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Integrator', 'Name', [portName '1']);
        end
        if ~isempty(intBlks)
            intPath = intBlks{1};
            intPH = get_param(intPath, 'PortHandles');
            intPos = get_param(intPath, 'Position');

            % Add Outport to the right of the integrator (use _out suffix to avoid name collision)
            outBlkName = [portName '_out'];
            outPath = [subsysPath '/' outBlkName];
            add_block('simulink/Sinks/Out1', outPath, ...
                'Position', [intPos(3)+60, intPos(2), intPos(3)+90, intPos(4)]);
            set_param(outPath, 'Port', num2str(portIdx));

            % Wire from integrator output
            outPH = get_param(outPath, 'PortHandles');
            try
                add_line(subsysPath, intPH.Outport(1), outPH.Inport(1));
            catch
                % May already have a line from integrator; branch it
                try
                    add_line(subsysPath, intPH.Outport(1), outPH.Inport(1), 'autorouting', 'smart');
                catch
                end
            end
            continue;
        end

        % For simscapeBuilder: output is already a ToWorkspace/Outport pattern
        % Check if there's a matching output signal name
        twBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'ToWorkspace');
        for tw = 1:numel(twBlks)
            twName = get_param(twBlks{tw}, 'VariableName');
            if contains(twName, portName)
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
                    end
                end
                break;
            end
        end

        % For lookupTableBuilder: wire lookup output to Outport
        if isempty(intBlks)
            lutBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Lookup_n-D');
            if ~isempty(lutBlks)
                % Check if outport already added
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
            end
        end
    end
end
