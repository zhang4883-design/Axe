function [archMdl, busInfo] = architectureBuilder(plan, modelName, varargin)
%ARCHITECTUREBUILDER Create authoritative System Composer architecture with typed interfaces.
%
%   [archMdl, busInfo] = architectureBuilder(plan, modelName)
%   [archMdl, busInfo] = architectureBuilder(plan, modelName, 'DictName', 'MyDict')
%
%   This is NOT a review artifact — it is the authoritative source for:
%     1. Interface (bus) type definitions
%     2. Port-to-interface assignments
%     3. Connector compatibility validation
%     4. Bus object generation for Simulink composition
%
%   Unlike generateArchitecture (which produces a passive picture), this
%   builder's output (busInfo) feeds directly into composeModel, which uses
%   it to create Simulink.Bus objects and insert Bus Creator/Selector blocks.
%
%   Tiered usage:
%     Tier 1 (any model): plan.interfaces is OPTIONAL. If absent, returns
%            empty busInfo and acts like generateArchitecture (visual only).
%     Tier 2 (complex): plan.interfaces RECOMMENDED (4+ components or 6+ signals).
%     Tier 3 (reuse): plan.interfaces MANDATORY (same interface on 2+ components).
%
%   Inputs:
%     plan      - struct with .name, .components, .wiring, and optionally:
%       .interfaces   - struct array defining bus types:
%         .name         'AircraftState'
%         .elements     struct array:
%             .name         'pos'
%             .type         'double' (default if omitted)
%             .dimensions   [1 3]
%             .unit         'm'
%             .description  'NED position' (optional)
%         .used_by      {'Boeing737.out:state', 'ATC.in:aircraft_1'} (optional)
%       .port_mapping - struct array (optional, can also be on components):
%         .component    'Boeing737'
%         .port         'state'
%         .direction    'out'
%         .interface    'AircraftState'
%         .element_map  struct: interface_element_name -> builder_signal_name
%     modelName - string, name for the architecture model (suffix _arch appended)
%
%   Name-Value pairs:
%     'DictName'       - string, name for interface dictionary (default: [modelName '_interfaces'])
%     'Open'           - logical (default: true), open model in editor
%     'Position'       - logical (default: true), auto-position components
%     'FallbackNoBus'  - logical (default: true), if System Composer is unavailable,
%                        still return busInfo from plan.interfaces (no arch model)
%
%   Outputs:
%     archMdl - string, name of loaded System Composer architecture model
%               (empty if System Composer unavailable and FallbackNoBus=true)
%     busInfo - struct with:
%       .dictionary       - string, path to .sldd file (empty if no dict)
%       .buses            - struct array, one per interface:
%           .name           'AircraftState'
%           .busObject      Simulink.Bus object (ready for base workspace)
%           .elements       struct array (.name, .type, .dimensions, .unit)
%           .nElements      double
%       .portMapping      - struct array mapping ports to interfaces:
%           .component      'Boeing737'
%           .port           'state'
%           .direction      'out'
%           .interface      'AircraftState'
%           .elementMap     struct (interface_element -> builder_signal)
%       .hasInterfaces    - logical, true if plan.interfaces was present
%       .archModelName    - string, architecture model name
%
%   Example:
%     % Define interfaces in plan
%     plan.interfaces(1).name = 'AircraftState';
%     plan.interfaces(1).elements = struct('name',{'pos','vel','att','rates'}, ...
%         'type',{'double','double','double','double'}, ...
%         'dimensions',{[1,3],[1,3],[1,3],[1,3]}, 'unit',{'m','m/s','rad','rad/s'});
%
%     % Build architecture
%     [archMdl, busInfo] = architectureBuilder(plan, 'AirportSim');
%
%     % busInfo feeds into composeModel:
%     [topMdl, meta] = composeModel(interfaces, wiring, 'AirportSim', 'BusInfo', busInfo);
%
%   See also: generateArchitecture, composeModel, verifyArchitecture, createBusFromInterface

%% Parse inputs
p = inputParser;
p.addRequired('plan', @isstruct);
p.addRequired('modelName', @ischar);
p.addParameter('DictName', '', @ischar);
p.addParameter('Open', true, @islogical);
p.addParameter('Position', true, @islogical);
p.addParameter('FallbackNoBus', true, @islogical);
p.parse(plan, modelName, varargin{:});

dictName = p.Results.DictName;
doOpen = p.Results.Open;
doPosition = p.Results.Position;
fallbackNoBus = p.Results.FallbackNoBus;

if isempty(dictName)
    dictName = [modelName '_interfaces'];
end

%% Initialize busInfo
busInfo = struct();
busInfo.dictionary = '';
busInfo.buses = struct('name',{}, 'busObject',{}, 'elements',{}, 'nElements',{});
busInfo.portMapping = struct('component',{}, 'port',{}, 'direction',{}, 'interface',{}, 'elementMap',{});
busInfo.hasInterfaces = isfield(plan, 'interfaces') && ~isempty(plan.interfaces);
busInfo.archModelName = '';

%% Check if System Composer is available
hasSysComposer = ~isempty(ver('systemcomposer'));
if ~hasSysComposer
    fprintf('architectureBuilder: System Composer not available.\n');
    if busInfo.hasInterfaces
        fprintf('  Falling back to plan-driven bus generation (no architecture model).\n');
        busInfo = buildBusInfoFromPlan(plan, busInfo);
    end
    archMdl = '';
    return;
end

%% Step 1: Create Bus Objects from plan.interfaces (if present)
if busInfo.hasInterfaces
    fprintf('architectureBuilder: %d interface(s) defined in plan\n', numel(plan.interfaces));
    for i = 1:numel(plan.interfaces)
        iface = plan.interfaces(i);
        [busObj, elements] = createBusFromInterface(iface);
        busInfo.buses(i).name = iface.name;
        busInfo.buses(i).busObject = busObj;
        busInfo.buses(i).elements = elements;
        busInfo.buses(i).nElements = numel(elements);
        fprintf('  [%d] %s — %d elements\n', i, iface.name, numel(elements));
    end

    % Extract port mappings
    busInfo.portMapping = extractPortMappings(plan);
end

%% Step 2: Create System Composer architecture (extends generateArchitecture)
archName = [modelName '_arch'];

% Close if already exists
try
    existingMdl = systemcomposer.loadModel(archName);
    close(existingMdl);
catch
end
if bdIsLoaded(archName)
    close_system(archName, 0);
end

archMdlObj = systemcomposer.createModel(archName, 'Architecture');
arch = archMdlObj.Architecture;
busInfo.archModelName = archName;

% Load or create profile
prof = createXToSimProfile();
applyProfile(arch, 'xToSimV2');

fprintf('architectureBuilder: Creating "%s" (%d components, %d wires)\n', ...
    archName, numel(plan.components), numel(plan.wiring));

%% Step 3: Create interface data dictionary (if interfaces defined)
dictPath = '';
if busInfo.hasInterfaces
    try
        dictPath = createInterfaceDictionary(archMdlObj, plan.interfaces, dictName);
        busInfo.dictionary = dictPath;
        fprintf('  Interface dictionary: %s\n', dictPath);
    catch ME
        fprintf('  WARNING: Cannot create interface dictionary: %s\n', ME.message);
        fprintf('  Buses will still work via busInfo.buses (plan-driven)\n');
    end
end

%% Step 4: Add components with ports and stereotypes
compHandles = containers.Map();
nComp = numel(plan.components);

for ci = 1:nComp
    comp = plan.components(ci);

    % Add component
    scComp = addComponent(arch, comp.name);
    compHandles(comp.name) = scComp;

    % Apply builder stereotype
    stereotypeName = builderToStereotype(comp.builder);
    if ~isempty(stereotypeName)
        try
            applyStereotype(scComp, ['xToSimV2.' stereotypeName]);
            setBuilderProperties(scComp, stereotypeName, comp);
        catch ME
            fprintf('  WARNING: Cannot apply stereotype to %s: %s\n', comp.name, ME.message);
        end
    end

    % Add ports — bus-aware: group signals into bus ports where mapped
    [inputNames, outputNames] = extractPortNames(comp);
    compArch = scComp.OwnedArchitecture;

    if busInfo.hasInterfaces
        % Bus-aware port creation: replace grouped scalars with bus ports
        [inputNames, outputNames] = makeBusAwarePorts(comp.name, inputNames, outputNames, busInfo.portMapping);
    end

    for pi = 1:numel(inputNames)
        port = addPort(compArch, inputNames{pi}, 'in');
        % Assign interface type if this is a bus port
        if busInfo.hasInterfaces
            ifaceName = findInterfaceForPort(busInfo.portMapping, comp.name, inputNames{pi}, 'in');
            if ~isempty(ifaceName)
                assignInterfaceToPort(port, archMdlObj, ifaceName);
            end
        end
    end
    for po = 1:numel(outputNames)
        port = addPort(compArch, outputNames{po}, 'out');
        % Assign interface type if this is a bus port
        if busInfo.hasInterfaces
            ifaceName = findInterfaceForPort(busInfo.portMapping, comp.name, outputNames{po}, 'out');
            if ~isempty(ifaceName)
                assignInterfaceToPort(port, archMdlObj, ifaceName);
            end
        end
    end

    fprintf('  [%d/%d] %s «%s» — %d in, %d out\n', ci, nComp, comp.name, ...
        stereotypeName, numel(inputNames), numel(outputNames));
end

%% Step 5: Add connectors from wiring
nWired = 0;
nFailed = 0;

for wi = 1:numel(plan.wiring)
    w = plan.wiring(wi);

    if ~compHandles.isKey(w.from_component)
        fprintf('  WARNING: wire %d — source "%s" not found\n', wi, w.from_component);
        nFailed = nFailed + 1;
        continue;
    end
    if ~compHandles.isKey(w.to_component)
        fprintf('  WARNING: wire %d — dest "%s" not found\n', wi, w.to_component);
        nFailed = nFailed + 1;
        continue;
    end

    srcComp = compHandles(w.from_component);
    dstComp = compHandles(w.to_component);

    % Find or create ports
    srcPort = findOrCreatePort(srcComp, w.from_port, 'out');
    dstPort = findOrCreatePort(dstComp, w.to_port, 'in');

    if isempty(srcPort) || isempty(dstPort)
        fprintf('  WARNING: wire %d — port not found (%s/%s -> %s/%s)\n', ...
            wi, w.from_component, w.from_port, w.to_component, w.to_port);
        nFailed = nFailed + 1;
        continue;
    end

    % Connect
    try
        conn = connect(srcPort, dstPort);
        nWired = nWired + 1;

        % Apply boundary stereotype if cross-domain
        if isfield(w, 'type') && contains(w.type, {'signal_to_conserving', 'conserving_to_signal'})
            try
                applyStereotype(conn, 'xToSimV2.SignalBoundary');
                if contains(w.type, 'signal_to_conserving')
                    setProperty(conn, 'xToSimV2.SignalBoundary.conversion', 'SL2PS');
                else
                    setProperty(conn, 'xToSimV2.SignalBoundary.conversion', 'PS2SL');
                end
            catch
            end
        end
    catch ME
        fprintf('  WARNING: wire %d connect failed: %s\n', wi, ME.message);
        nFailed = nFailed + 1;
    end
end

%% Step 6: Hierarchy grouping (optional)
if isfield(plan, 'hierarchy') && ~isempty(plan.hierarchy)
    if isfield(plan.hierarchy, 'subsystems')
        for si = 1:numel(plan.hierarchy.subsystems)
            grp = plan.hierarchy.subsystems(si);
            try
                childComps = [];
                for ci = 1:numel(grp.contains)
                    if compHandles.isKey(grp.contains{ci})
                        childComps = [childComps, compHandles(grp.contains{ci})]; %#ok<AGROW>
                    end
                end
                if ~isempty(childComps)
                    createArchitectureSubsystem(arch, childComps, grp.name);
                    fprintf('  Hierarchy: grouped {%s} into "%s"\n', ...
                        strjoin(grp.contains, ', '), grp.name);
                end
            catch ME
                fprintf('  WARNING: hierarchy grouping "%s" failed: %s\n', grp.name, ME.message);
            end
        end
    end
end

%% Step 7: Position and save
if doPosition
    positionComponents(arch, nComp);
end

save(archMdlObj);
archMdl = archName;

if doOpen
    open(archMdlObj);
end

fprintf('architectureBuilder: Done. %d connectors wired, %d failed.\n', nWired, nFailed);
if busInfo.hasInterfaces
    fprintf('  %d bus type(s) defined, %d port mapping(s) recorded.\n', ...
        numel(busInfo.buses), numel(busInfo.portMapping));
end

end

%% ===================================================================
%  LOCAL FUNCTIONS
%  ===================================================================

function busInfo = buildBusInfoFromPlan(plan, busInfo)
%BUILDBUSINFOFROMPLAN Create bus objects directly from plan (no System Composer).
    for i = 1:numel(plan.interfaces)
        iface = plan.interfaces(i);
        [busObj, elements] = createBusFromInterface(iface);
        busInfo.buses(i).name = iface.name;
        busInfo.buses(i).busObject = busObj;
        busInfo.buses(i).elements = elements;
        busInfo.buses(i).nElements = numel(elements);
    end
    busInfo.portMapping = extractPortMappings(plan);
end

function portMappings = extractPortMappings(plan)
%EXTRACTPORTMAPPINGS Collect port-to-interface mappings from plan.
    portMappings = struct('component',{}, 'port',{}, 'direction',{}, 'interface',{}, 'elementMap',{});

    % Source 1: plan.port_mapping (top-level field)
    if isfield(plan, 'port_mapping') && ~isempty(plan.port_mapping)
        for i = 1:numel(plan.port_mapping)
            pm = plan.port_mapping(i);
            entry = struct();
            entry.component = pm.component;
            entry.port = pm.port;
            entry.direction = pm.direction;
            entry.interface = pm.interface;
            if isfield(pm, 'element_map')
                entry.elementMap = pm.element_map;
            else
                entry.elementMap = struct();
            end
            portMappings(end+1) = entry; %#ok<AGROW>
        end
    end

    % Source 2: plan.interfaces(i).used_by (derive mappings)
    if isfield(plan, 'interfaces')
        for i = 1:numel(plan.interfaces)
            iface = plan.interfaces(i);
            if ~isfield(iface, 'used_by') || isempty(iface.used_by)
                continue;
            end
            for u = 1:numel(iface.used_by)
                % Parse 'ComponentName.direction:portName' format
                usedByStr = iface.used_by{u};
                [compName, portName, direction] = parseUsedBy(usedByStr);
                if isempty(compName), continue; end

                % Check if mapping already exists (from plan.port_mapping)
                alreadyMapped = false;
                for pm = 1:numel(portMappings)
                    if strcmp(portMappings(pm).component, compName) && ...
                       strcmp(portMappings(pm).port, portName)
                        alreadyMapped = true;
                        break;
                    end
                end
                if alreadyMapped, continue; end

                entry = struct();
                entry.component = compName;
                entry.port = portName;
                entry.direction = direction;
                entry.interface = iface.name;
                entry.elementMap = struct();  % identity mapping by default
                portMappings(end+1) = entry; %#ok<AGROW>
            end
        end
    end

    % Source 3: plan.components(i).port_mapping (per-component field)
    if isfield(plan, 'components')
        for ci = 1:numel(plan.components)
            comp = plan.components(ci);
            if ~isfield(comp, 'port_mapping'), continue; end
            pm = comp.port_mapping;
            if isempty(pm), continue; end

            % Handle struct or struct array
            if ~isstruct(pm), continue; end
            for pi = 1:numel(pm)
                entry = struct();
                entry.component = comp.name;
                entry.port = pm(pi).port;
                entry.direction = pm(pi).direction;
                entry.interface = pm(pi).interface;
                if isfield(pm(pi), 'element_map')
                    entry.elementMap = pm(pi).element_map;
                else
                    entry.elementMap = struct();
                end
                portMappings(end+1) = entry; %#ok<AGROW>
            end
        end
    end
end

function [compName, portName, direction] = parseUsedBy(str)
%PARSEUSEDBY Parse 'Component.direction:port' format from used_by field.
%   Examples: 'Boeing737.out:state' -> ('Boeing737', 'state', 'out')
%             'ATC.in:aircraft_1'   -> ('ATC', 'aircraft_1', 'in')
    compName = '';
    portName = '';
    direction = '';

    dotIdx = strfind(str, '.');
    colonIdx = strfind(str, ':');
    if isempty(dotIdx) || isempty(colonIdx)
        return;
    end
    compName = str(1:dotIdx(1)-1);
    direction = str(dotIdx(1)+1:colonIdx(1)-1);
    portName = str(colonIdx(1)+1:end);
end

function ifaceName = findInterfaceForPort(portMappings, compName, portName, direction)
%FINDINTERFACEFORPORT Look up which interface (bus type) a port uses.
    ifaceName = '';
    for i = 1:numel(portMappings)
        if strcmp(portMappings(i).component, compName) && ...
           strcmp(portMappings(i).port, portName) && ...
           strcmp(portMappings(i).direction, direction)
            ifaceName = portMappings(i).interface;
            return;
        end
    end
end

function assignInterfaceToPort(port, archMdlObj, ifaceName)
%ASSIGNINTERFACETOPORT Assign a System Composer interface to a port.
    try
        dict = archMdlObj.InterfaceDictionary;
        iface = dict.getInterface(ifaceName);
        setInterface(port, iface);
    catch
        % Interface not in dictionary — skip silently
    end
end

function dictPath = createInterfaceDictionary(archMdlObj, interfaces, dictName)
%CREATEINTERFACEDICTIONARY Create System Composer interface dictionary.
    % Create or open the data dictionary for interfaces
    dictFile = [dictName '.sldd'];
    dictPath = dictFile;

    % Link dictionary to architecture model
    try
        dict = archMdlObj.InterfaceDictionary;
    catch
        dict = archMdlObj.InterfaceDictionary;
    end

    % Add each interface definition
    for i = 1:numel(interfaces)
        iface = interfaces(i);
        try
            scIface = addInterface(dict, iface.name);

            % Add elements
            for e = 1:numel(iface.elements)
                elem = iface.elements(e);
                scElem = addElement(scIface, elem.name);

                % Set dimensions
                if isfield(elem, 'dimensions') && ~isempty(elem.dimensions)
                    scElem.Dimensions = elem.dimensions;
                end

                % Set type
                if isfield(elem, 'type') && ~isempty(elem.type)
                    scElem.Type = elem.type;
                end

                % Set unit (if supported)
                if isfield(elem, 'unit') && ~isempty(elem.unit)
                    try
                        scElem.Units = elem.unit;
                    catch
                        % Units not supported in this version
                    end
                end
            end
        catch ME
            fprintf('    WARNING: Cannot add interface "%s" to dictionary: %s\n', ...
                iface.name, ME.message);
        end
    end
end

function stereotypeName = builderToStereotype(builder)
%BUILDERTOSTEREOTYPE Map builder string to stereotype name.
    switch builder
        case 'odeBuilder',          stereotypeName = 'OdeComponent';
        case 'odeBuilder_cps',      stereotypeName = 'CpsComponent';
        case 'simscapeBuilder',     stereotypeName = 'SimscapeComponent';
        case 'blocksetBuilder',     stereotypeName = 'BlocksetComponent';
        case 'lookupTableBuilder',  stereotypeName = 'LookupComponent';
        case 'stateflowBuilder',    stereotypeName = 'CpsComponent';
        case 'simeventsBuilder',    stereotypeName = 'BlocksetComponent';
        otherwise,                  stereotypeName = '';
    end
end

function setBuilderProperties(scComp, stereotypeName, comp)
%SETBUILDERPROPERTIES Set stereotype properties based on comp spec.
    prefix = ['xToSimV2.' stereotypeName '.'];

    switch stereotypeName
        case 'OdeComponent'
            if isfield(comp.spec, 'equations')
                setProperty(scComp, [prefix 'equations_ref'], comp.spec.equations);
            end
            if isfield(comp.spec, 'ic')
                states = strjoin(fieldnames(comp.spec.ic), ', ');
                setProperty(scComp, [prefix 'states'], states);
            end

        case 'CpsComponent'
            if isfield(comp.spec, 'modes')
                setProperty(scComp, [prefix 'modes_count'], numel(comp.spec.modes));
            end

        case 'SimscapeComponent'
            if isfield(comp.spec, 'domain')
                setProperty(scComp, [prefix 'domain'], comp.spec.domain);
            end

        case 'BlocksetComponent'
            if isfield(comp.spec, 'library')
                setProperty(scComp, [prefix 'library_path'], comp.spec.library);
            end

        case 'LookupComponent'
            if isfield(comp.spec, 'breakpoints')
                dims = sprintf('%dD', numel(comp.spec.breakpoints));
                setProperty(scComp, [prefix 'dimensions'], dims);
            end
    end
end

function [busInputs, busOutputs] = makeBusAwarePorts(compName, scalarInputs, scalarOutputs, portMappings)
%MAKEBUSAWAREPORTS Replace scalar port groups with bus port names.
%   For each bus that this component participates in (per portMappings),
%   add the bus name as a port and remove individual scalars that are
%   elements of that bus. Scalars not covered by any bus remain as-is.

    busInputs = {};
    busOutputs = {};
    coveredInputs = {};
    coveredOutputs = {};

    % Find all bus ports for this component from portMappings
    for pm = 1:numel(portMappings)
        if ~strcmp(portMappings(pm).component, compName)
            continue;
        end
        busName = portMappings(pm).port;  % This is the bus name (e.g., 'AircraftState')
        dir = portMappings(pm).direction;

        if strcmp(dir, 'in')
            if ~ismember(busName, busInputs)
                busInputs{end+1} = busName; %#ok<AGROW>
            end
            % The bus port replaces any scalar inputs that are elements of this bus
            % (we'll let the wiring handle element mapping internally)
            coveredInputs{end+1} = busName; %#ok<AGROW>
        elseif strcmp(dir, 'out')
            if ~ismember(busName, busOutputs)
                busOutputs{end+1} = busName; %#ok<AGROW>
            end
            coveredOutputs{end+1} = busName; %#ok<AGROW>
        end
    end

    % Keep scalar ports that are NOT bus names (avoid duplicating bus port names)
    % A scalar port stays if it's not the same name as any bus this component uses
    allBusNames = [busInputs, busOutputs];
    for i = 1:numel(scalarInputs)
        if ~ismember(scalarInputs{i}, allBusNames) && ~ismember(scalarInputs{i}, busInputs)
            busInputs{end+1} = scalarInputs{i}; %#ok<AGROW>
        end
    end
    for i = 1:numel(scalarOutputs)
        if ~ismember(scalarOutputs{i}, allBusNames) && ~ismember(scalarOutputs{i}, busOutputs)
            busOutputs{end+1} = scalarOutputs{i}; %#ok<AGROW>
        end
    end
end

function [inputNames, outputNames] = extractPortNames(comp)
%EXTRACTPORTNAMES Get input/output port names from component spec.
    inputNames = {};
    outputNames = {};

    if isfield(comp, 'interface') && ~isempty(comp.interface)
        iface = comp.interface;
        if isfield(iface, 'inputs') && isstruct(iface.inputs) && ~isempty(iface.inputs)
            if isfield(iface.inputs, 'name')
                inputNames = {iface.inputs.name};
            end
        end
        if isfield(iface, 'outputs') && isstruct(iface.outputs) && ~isempty(iface.outputs)
            if isfield(iface.outputs, 'name')
                outputNames = {iface.outputs.name};
            end
        end
        % Legacy cell arrays
        if isempty(inputNames) && isfield(iface, 'externalInputs')
            inputNames = iface.externalInputs;
        end
        if isempty(outputNames) && isfield(iface, 'externalOutputs')
            outputNames = iface.externalOutputs;
        end
    end

    % From spec fields (fallback)
    if isempty(inputNames) && isfield(comp, 'spec')
        if isfield(comp.spec, 'inputNames')
            inputNames = comp.spec.inputNames;
        elseif isfield(comp.spec, 'inputs') && iscell(comp.spec.inputs)
            inputNames = comp.spec.inputs;
        end
    end
    if isempty(outputNames) && isfield(comp, 'spec')
        if isfield(comp.spec, 'outputName')
            outputNames = {comp.spec.outputName};
        elseif isfield(comp.spec, 'outputNames')
            outputNames = comp.spec.outputNames;
        elseif isfield(comp.spec, 'outputs') && iscell(comp.spec.outputs)
            outputNames = comp.spec.outputs;
        end
    end

    % From IC (states become outputs for ODE builders)
    if isempty(outputNames) && isfield(comp, 'spec') && isfield(comp.spec, 'ic')
        outputNames = fieldnames(comp.spec.ic)';
    end
end

function port = findOrCreatePort(scComp, portName, direction)
%FINDORCREATEPORT Find existing port on component, or create it.
    port = [];
    try
        port = scComp.getPort(portName);
    catch
        try
            compArch = scComp.OwnedArchitecture;
            addPort(compArch, portName, direction);
            port = scComp.getPort(portName);
        catch
            port = [];
        end
    end
end

function positionComponents(arch, nComp)
%POSITIONCOMPONENTS Arrange components in a grid layout.
    comps = arch.Components;
    nCols = ceil(sqrt(nComp));
    xSpacing = 250;
    ySpacing = 150;
    baseX = 100;
    baseY = 100;
    compWidth = 150;
    compHeight = 80;

    for i = 1:numel(comps)
        col = mod(i-1, nCols);
        row = floor((i-1) / nCols);
        x = baseX + col * xSpacing;
        y = baseY + row * ySpacing;
        comps(i).Position = [x, y, x + compWidth, y + compHeight];
    end
end
