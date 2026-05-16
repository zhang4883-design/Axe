function [mdl, meta, info] = simscapeBuilder(varargin)
%SIMSCAPEBUILDER Build Simscape physical network models from component specs.
%
%   [mdl, meta, info] = simscapeBuilder(spec, modelName)
%   [mdl, meta, info] = simscapeBuilder(spec, modelName, Name, Value, ...)
%   info = simscapeBuilder('info')
%
%   Creates Simscape models with physical connections (across/through variables).
%   Supports single-domain and multi-domain models (e.g., electromechanical).
%
%   Mode 1: Info query
%     info = simscapeBuilder('info')
%
%   Mode 2: Build
%     [mdl, meta, info] = simscapeBuilder(spec, modelName, ...)
%
%   Inputs:
%     spec      - struct describing the physical network:
%       .domain       - string: 'electrical', 'rotational', 'translational', 'thermal'
%                       (primary domain; used as fallback for single-domain reference)
%       .components   - struct array, one per physical element:
%           .name       - string, block instance name (e.g., 'R1', 'EMC')
%           .library    - string, full Simscape library path
%           .parameters - struct of parameter name-value pairs (case-sensitive!)
%           .nodes      - (legacy) cell array of 2 node names: {'+_node', '-_node'}
%                         Mapped to block terminals as: LConn1=+, RConn1=-
%           .ports      - (new) struct mapping port IDs to node names, e.g.:
%                         struct('LConn1','node_a','LConn2','node_b',
%                                'RConn1','node_c','RConn2','node_d')
%                         When present, .ports takes precedence over .nodes.
%       .sources      - (optional) struct array:
%           .name       - string, source block name
%           .library    - string, source library path
%           .parameters - struct of parameters
%           .nodes      - cell array of 2 node names (legacy) OR .ports struct
%           .ports      - (optional) struct mapping port IDs to nodes
%           .input      - (optional) string, Simulink signal name for controlled source
%       .sensors      - (optional) struct array:
%           .name       - string, sensor block name
%           .library    - string, sensor library path
%           .nodes      - (legacy) cell array of 2 node names: {'+_node', '-_node'}
%                         Legacy mapping: LConn1=+, RConn1=PS output, RConn2=-
%           .ports      - (optional) struct mapping conserving port IDs to nodes
%           .ps_ports   - (optional) cell array of port IDs that are Physical Signal
%                         outputs, e.g., {'RConn2','RConn3'}
%           .output     - string (single output) or cell array of strings (one per ps_port)
%       .references   - (optional) struct array for multi-domain models:
%           .domain     - string identifying the domain
%           .node       - string, which node this reference connects to
%           .library    - (optional) explicit library path; if omitted, inferred from .domain
%       .ground_node  - (optional, legacy) string, node for single reference (default: 'gnd')
%       .description  - (optional) string
%       .source_equations - (optional) cell array of original equations
%       .recognized_model - (optional) string
%
%     modelName - string, name for the Simulink model
%
%   Name-Value pairs:
%     'Solver'      - string (default: 'ode23t')
%     'StopTime'    - string (default: '10')
%     'Logging'     - logical (default: true)
%     'Layout'      - logical (default: true)
%     'Embeddable'  - logical (default: false). When true, adds Connection Port
%                     blocks at the subsystem boundary so the model can be embedded
%                     in a larger system via composeModel. Exposes conserving ports.
%     'ExposePorts' - cell array of node names to expose as Connection Ports
%                     (default: {} = expose reference nodes only)
%
%   Key Implementation Details:
%     - Uses CONNECTION LABELS as node hubs (unlimited connections per label)
%     - All wiring uses NAME-BASED add_line (e.g., 'R1/LConn1', 'node_n1/LConn1')
%     - Multi-port blocks: use .ports struct for explicit port-to-node mapping
%     - Two-terminal elements (legacy): LConn1=+ terminal, RConn1=- terminal
%     - Sensor legacy ports: LConn1=+ terminal, RConn1=PS output, RConn2=- terminal
%     - Multi-domain: use spec.references array for one reference per domain
%     - Parameter names are case-sensitive (often lowercase in Simscape blocks)
%     - Solver Configuration connects to first reference node
%     - Signal logging via DataLogging on PS-SL converter outputs (access via simOut.logsout)
%
%   Example (single-domain RLC circuit — legacy format):
%     spec.domain = 'electrical';
%     spec.components(1) = struct('name','R1', ...
%         'library','fl_lib/Electrical/Electrical Elements/Resistor', ...
%         'parameters',struct('R','100'), 'nodes',{{'n1','n2'}});
%     spec.components(2) = struct('name','L1', ...
%         'library','fl_lib/Electrical/Electrical Elements/Inductor', ...
%         'parameters',struct('L','0.01'), 'nodes',{{'n2','n3'}});
%     spec.components(3) = struct('name','C1', ...
%         'library','fl_lib/Electrical/Electrical Elements/Capacitor', ...
%         'parameters',struct('C','1e-6'), 'nodes',{{'n3','gnd'}});
%     spec.sources(1) = struct('name','Vs', ...
%         'library','fl_lib/Electrical/Electrical Sources/DC Voltage Source', ...
%         'parameters',struct('v0','12'), 'nodes',{{'n1','gnd'}}, 'input','');
%     spec.sensors(1) = struct('name','Vc_sensor', ...
%         'library','fl_lib/Electrical/Electrical Sensors/Voltage Sensor', ...
%         'nodes',{{'n3','gnd'}}, 'output','Vc');
%     spec.ground_node = 'gnd';
%     [mdl, meta] = simscapeBuilder(spec, 'rlc_circuit');
%
%   Example (multi-domain — .ports format with transducer):
%     spec.domain = 'electrical';
%     % Two-terminal elements use .nodes (legacy):
%     spec.components(1) = struct('name','R1', ...
%         'library','fl_lib/Electrical/Electrical Elements/Resistor', ...
%         'parameters',struct('R','10'), ...
%         'nodes',{{'elec_in','n2'}}, 'ports',struct());
%     % Multi-port transducer uses .ports (explicit mapping):
%     spec.components(2) = struct('name','EMC1', ...
%         'library','fl_lib/Electrical/Electrical Elements/Translational Electromechanical Converter', ...
%         'parameters',struct('K','5'), 'nodes',{{}}, ...
%         'ports',struct('LConn1','n2','RConn1','elec_gnd', ...
%                        'LConn2','mech_gnd','RConn2','mech_body'));
%     % Single-port element (Mass has implicit inertial reference):
%     spec.components(3) = struct('name','M1', ...
%         'library','fl_lib/Mechanical/Translational Elements/Mass', ...
%         'parameters',struct('mass','1'), ...
%         'nodes',{{}}, 'ports',struct('LConn1','mech_body'));
%     % Multi-domain references (one per domain):
%     spec.references(1) = struct('domain','electrical','node','elec_gnd','library','');
%     spec.references(2) = struct('domain','translational','node','mech_gnd','library','');
%     [mdl, meta] = simscapeBuilder(spec, 'multi_domain_model');
%
%   See also: odeBuilder, blocksetBuilder, lookupTableBuilder

%% Mode 1: Info query
if nargin == 1 && ischar(varargin{1}) && strcmp(varargin{1}, 'info')
    mdl = struct();
    mdl.name = 'simscapeBuilder';
    mdl.description = 'Builds Simscape physical network models (electrical, mechanical, thermal, hydraulic, multi-domain)';
    mdl.capabilities = {'electrical_circuits', 'mechanical_rotational', ...
                        'mechanical_translational', 'thermal_networks', ...
                        'hydraulic_systems', 'mixed_domain', ...
                        'multi_domain_transducers', ...
                        'physical_connections', 'energy_based_modeling'};
    mdl.accepts = {'component_netlist', 'circuit_spec', 'physical_network'};
    mdl.requires = {'domain', 'components'};
    mdl.domains = {'electrical', 'rotational', 'translational', 'thermal', 'hydraulic'};
    meta = []; info = [];
    return;
end

%% Mode 2: Build
tStart = tic;
warnings = {};

% Parse inputs
p = inputParser;
p.addRequired('spec', @isstruct);
p.addRequired('modelName', @ischar);
p.addParameter('Solver', 'ode23t', @ischar);
p.addParameter('StopTime', '10', @ischar);
p.addParameter('Logging', true, @islogical);
p.addParameter('Layout', true, @islogical);
p.addParameter('Embeddable', false, @islogical);
p.addParameter('ExposePorts', {}, @iscell);
p.parse(varargin{:});

spec = p.Results.spec;
modelName = p.Results.modelName;
solverName = p.Results.Solver;
stopTime = p.Results.StopTime;
doLogging = p.Results.Logging;
doLayout = p.Results.Layout;
embeddable = p.Results.Embeddable;
exposePorts = p.Results.ExposePorts;

% Validate
assert(isfield(spec, 'domain'), 'simscapeBuilder:missingField', 'spec.domain is required');
assert(isfield(spec, 'components'), 'simscapeBuilder:missingField', 'spec.components is required');
if ~isfield(spec, 'sources'), spec.sources = []; end
if ~isfield(spec, 'sensors'), spec.sensors = []; end
if ~isfield(spec, 'ground_node'), spec.ground_node = 'gnd'; end

% Synthesize spec.references from ground_node if not provided (backward compat)
if ~isfield(spec, 'references') || isempty(spec.references)
    spec.references = struct('domain', spec.domain, 'node', spec.ground_node, 'library', '');
end

%% License check
if ~license('test', 'Simscape')
    mdl = '';
    meta = struct('fallback', true, 'missing_toolbox', 'Simscape', ...
        'recommendation', 'odeBuilder', ...
        'message', 'Simscape not licensed. Use odeBuilder with equivalent ODEs.');
    if isfield(spec, 'source_equations')
        meta.source_equations = spec.source_equations;
    end
    info = struct('elapsed_s', toc(tStart), 'fallback', true, ...
        'warnings', {{'Simscape not licensed'}});
    fprintf('simscapeBuilder: Simscape not licensed. Returning fallback.\n');
    return;
end

%% Create model
if bdIsLoaded(modelName)
    close_system(modelName, 0);
end
new_system(modelName);
open_system(modelName);

%% Collect all unique nodes
allNodes = collectAllNodes(spec);
uniqueNodes = unique(allNodes);

% Remove PS-input pseudo-nodes: controlled sources with .ports may map the PS
% input port (RConn1 by default in R2025b) to a pseudo-node name that is NOT
% a conserving node. These must NOT get Connection Labels.
psNodes = {};
if ~isempty(spec.sources)
    for si = 1:numel(spec.sources)
        src = spec.sources(si);
        if isfield(src, 'input') && ~isempty(src.input)
            % Determine which port is the PS input
            if isfield(src, 'ps_input_port') && ~isempty(src.ps_input_port)
                psPort = src.ps_input_port;
            else
                psPort = 'RConn1';  % R2025b default for controlled sources
            end
            % If .ports maps that port to a node name, exclude it
            if isfield(src, 'ports') && isstruct(src.ports) && isfield(src.ports, psPort)
                psNodes{end+1} = src.ports.(psPort); %#ok<AGROW>
            end
        end
    end
end
if ~isempty(psNodes)
    uniqueNodes = setdiff(uniqueNodes, psNodes);
end
fprintf('simscapeBuilder: %d unique nodes: {%s}\n', numel(uniqueNodes), strjoin(uniqueNodes, ', '));

%% Add infrastructure: Solver Configuration + References + Connection Labels
% Solver Configuration
add_block('nesl_utility/Solver Configuration', [modelName '/Solver_Configuration'], ...
    'Position', [50, 30, 150, 70]);

% Connection Label strategy: Simscape Connection Labels only allow ONE physical
% line per LConn port. To connect N blocks to the same node, we need N separate
% Connection Label blocks that share the same 'label' string. Simscape treats
% all labels with the same string as electrically equivalent (same node).
%
% We create labels on-the-fly via connectToNode() helper, using a counter
% (labelCounter) to ensure unique block names.
labelCounter = containers.Map('KeyType','char','ValueType','double');
yLabel = 200;

% Add domain-specific references (one per spec.references entry)
for r = 1:numel(spec.references)
    ref = spec.references(r);
    if isempty(ref.library) || strcmp(ref.library, '')
        refLib = getDomainReference(ref.domain);
    else
        refLib = ref.library;
    end
    refName = sprintf('Reference_%s', matlab.lang.makeValidName(ref.domain));
    % Avoid duplicate names if same domain appears twice
    if r > 1
        refName = sprintf('%s_%d', refName, r);
    end
    add_block(refLib, [modelName '/' refName], ...
        'Position', [50, yLabel, 100, yLabel+40]);
    yLabel = yLabel + 60;

    % Connect reference to its node via Connection Label
    [labelCounter, yLabel] = connectToNode(modelName, refName, 'LConn1', ref.node, labelCounter, yLabel, warnings);
    fprintf('  Reference [%s] -> node_%s\n', ref.domain, ref.node);
end

% Connect Solver Configuration to first reference node
[labelCounter, yLabel] = connectToNode(modelName, 'Solver_Configuration', 'RConn1', spec.references(1).node, labelCounter, yLabel, warnings);
fprintf('  Solver Configuration -> node_%s\n', spec.references(1).node);

%% Add components and wire to nodes
compMeta = struct('name', {}, 'block_path', {}, 'nodes', {}, 'ports', {});
yPos = 200;
for i = 1:numel(spec.components)
    comp = spec.components(i);
    blkPath = [modelName '/' comp.name];
    try
        add_block(comp.library, blkPath, 'Position', [250, yPos, 350, yPos+60]);
    catch ME
        warnings{end+1} = sprintf('Cannot add "%s": %s', comp.name, ME.message); %#ok<AGROW>
        yPos = yPos + 80;
        continue;
    end
    setSimscapeParams(blkPath, comp.parameters, comp.name, warnings);

    % Wire: dispatch between .ports (explicit) and .nodes (legacy 2-terminal)
    if isfield(comp, 'ports') && isstruct(comp.ports) && ~isempty(fieldnames(comp.ports))
        [labelCounter, yLabel] = wireByPorts(modelName, comp.name, comp.ports, labelCounter, yLabel, warnings);
    elseif isfield(comp, 'nodes') && ~isempty(comp.nodes)
        [labelCounter, yLabel] = wireTwoTerminal(modelName, comp.name, comp.nodes, labelCounter, yLabel, warnings);
    end

    compMeta(end+1).name = comp.name; %#ok<AGROW>
    compMeta(end).block_path = blkPath;
    if isfield(comp, 'nodes'), compMeta(end).nodes = comp.nodes; end
    if isfield(comp, 'ports'), compMeta(end).ports = comp.ports; end
    yPos = yPos + 80;
end

%% Add sources and wire
srcMeta = struct('name', {}, 'block_path', {}, 'input', {});
for i = 1:numel(spec.sources)
    src = spec.sources(i);
    blkPath = [modelName '/' src.name];
    try
        add_block(src.library, blkPath, 'Position', [250, yPos, 350, yPos+80]);
    catch ME
        warnings{end+1} = sprintf('Cannot add source "%s": %s', src.name, ME.message); %#ok<AGROW>
        yPos = yPos + 100;
        continue;
    end
    setSimscapeParams(blkPath, src.parameters, src.name, warnings);

    % Controlled source: identify which port is the PS input (to exclude from conserving wiring)
    hasControlInput = isfield(src, 'input') && ~isempty(src.input);
    psInputPort = '';
    if hasControlInput
        % In R2025b, all controlled sources (voltage, current, force, torque) use:
        %   LConn1 = conserving + terminal
        %   RConn1 = Physical Signal input (PS)
        %   RConn2 = conserving - terminal
        % Allow override via spec field .ps_input_port if block differs.
        if isfield(src, 'ps_input_port') && ~isempty(src.ps_input_port)
            psInputPort = src.ps_input_port;
        else
            psInputPort = 'RConn1';
        end
    end

    % Wire: dispatch between .ports and .nodes (skip PS input port for controlled sources)
    if isfield(src, 'ports') && isstruct(src.ports) && ~isempty(fieldnames(src.ports))
        portsToWire = src.ports;
        if ~isempty(psInputPort) && isfield(portsToWire, psInputPort)
            portsToWire = rmfield(portsToWire, psInputPort);
        end
        if ~isempty(fieldnames(portsToWire))
            [labelCounter, yLabel] = wireByPorts(modelName, src.name, portsToWire, labelCounter, yLabel, warnings);
        end
    elseif isfield(src, 'nodes') && ~isempty(src.nodes)
        % Legacy 2-terminal: LConn1=+, RConn1=-
        % For controlled sources, legacy .nodes maps to conserving terminals only:
        %   nodes{1} -> LConn1 (+ terminal), nodes{2} -> RConn2 (- terminal)
        if hasControlInput && numel(src.nodes) >= 2
            [labelCounter, yLabel] = wireControlledSourceLegacy(modelName, src.name, src.nodes, labelCounter, yLabel, warnings);
        else
            [labelCounter, yLabel] = wireTwoTerminal(modelName, src.name, src.nodes, labelCounter, yLabel, warnings);
        end
    end

    % Controlled source: add Simulink-PS converter + Inport, wire to PS input port
    if hasControlInput
        convName = [src.input '_SL2PS'];
        add_block('nesl_utility/Simulink-PS Converter', [modelName '/' convName], ...
            'Position', [100, yPos+10, 180, yPos+40]);
        add_block('simulink/Sources/In1', [modelName '/' src.input], ...
            'Position', [30, yPos+15, 60, yPos+35]);
        add_line(modelName, [src.input '/1'], [convName '/1'], 'autorouting', 'smart');
        % Connect PS converter output to source PS input port (RConn1 by default)
        try
            add_line(modelName, [convName '/RConn1'], [src.name '/' psInputPort]);
        catch ME2
            warnings{end+1} = sprintf('Cannot wire %s controlled input: %s', src.name, ME2.message); %#ok<AGROW>
        end
    end

    srcMeta(end+1).name = src.name; %#ok<AGROW>
    srcMeta(end).block_path = blkPath;
    srcMeta(end).input = '';
    if isfield(src, 'input'), srcMeta(end).input = src.input; end
    yPos = yPos + 100;
end

%% Add sensors and wire
senMeta = struct('name', {}, 'block_path', {}, 'output', {});
for i = 1:numel(spec.sensors)
    sen = spec.sensors(i);
    blkPath = [modelName '/' sen.name];
    try
        add_block(sen.library, blkPath, 'Position', [450, yPos, 550, yPos+80]);
    catch ME
        warnings{end+1} = sprintf('Cannot add sensor "%s": %s', sen.name, ME.message); %#ok<AGROW>
        yPos = yPos + 100;
        continue;
    end

    % Wire conserving (physical) ports
    if isfield(sen, 'ports') && isstruct(sen.ports) && ~isempty(fieldnames(sen.ports))
        [labelCounter, yLabel] = wireByPorts(modelName, sen.name, sen.ports, labelCounter, yLabel, warnings);
    elseif isfield(sen, 'nodes') && ~isempty(sen.nodes)
        [labelCounter, yLabel] = wireSensorLegacy(modelName, sen.name, sen.nodes, labelCounter, yLabel, warnings);
    end

    % Determine PS output ports and names
    if isfield(sen, 'ps_ports') && ~isempty(sen.ps_ports)
        % Explicit multi-PS-output sensor
        ps_ports = sen.ps_ports;
        if iscell(sen.output)
            outputNames = sen.output;
        else
            outputNames = {sen.output};
        end
    else
        % Legacy: single PS output on RConn1
        ps_ports = {'RConn1'};
        if iscell(sen.output)
            outputNames = sen.output;
        else
            outputNames = {sen.output};
        end
    end

    % Create PS-Simulink converters and logging for each PS output
    for p = 1:numel(ps_ports)
        if p <= numel(outputNames)
            outName = outputNames{p};
        else
            outName = sprintf('%s_out%d', sen.name, p);
        end
        createPSOutput(modelName, sen.name, ps_ports{p}, outName, doLogging, yPos, warnings);
        yPos = yPos + 50;
    end

    senMeta(end+1).name = sen.name; %#ok<AGROW>
    senMeta(end).block_path = blkPath;
    senMeta(end).output = outputNames;
    yPos = yPos + 60;
end

%% Configure solver
set_param(modelName, 'Solver', solverName);
set_param(modelName, 'StopTime', stopTime);
set_param(modelName, 'SignalLogging', 'on');  % Consistent with odeBuilder

%% Layout
if doLayout
    try
        Simulink.BlockDiagram.arrangeSystem(modelName);
    catch ME
        warnings{end+1} = sprintf('Auto-arrange failed: %s', ME.message);
    end
end

%% Save
save_system(modelName);
fprintf('simscapeBuilder: Model "%s" created (%d components, %d sources, %d sensors)\n', ...
    modelName, numel(spec.components), numel(spec.sources), numel(spec.sensors));

%% Build outputs
mdl = modelName;
meta = struct();
meta.model_name = modelName;
meta.domain = spec.domain;
meta.components = compMeta;
meta.sensors = senMeta;
meta.sources = srcMeta;
meta.nodes = uniqueNodes;
meta.references = spec.references;
meta.fallback = false;
meta.traceability = struct();
meta.traceability.builder = 'simscapeBuilder';
meta.traceability.timestamp = datestr(now, 'yyyy-mm-dd HH:MM:SS');
if isfield(spec, 'source_equations')
    meta.traceability.source_equations = spec.source_equations;
end
if isfield(spec, 'recognized_model')
    meta.traceability.recognized_model = spec.recognized_model;
end
if isfield(spec, 'description')
    meta.traceability.description = spec.description;
end

%% Embeddable mode: add Connection Port blocks for conserving ports
if embeddable
    meta.embeddable = true;
    meta.connection_ports = addConnectionPorts(modelName, spec, exposePorts, warnings);
    fprintf('  Embeddable mode: added %d connection port(s)\n', numel(meta.connection_ports));
else
    meta.embeddable = false;
    meta.connection_ports = {};
end

%% Build standardized interface (for composeModel)
meta.interface = buildSimscapeInterface(modelName, spec, meta, doLogging);

info = struct();
info.elapsed_s = toc(tStart);
info.warnings = warnings;
info.n_components = numel(spec.components);
info.n_sources = numel(spec.sources);
info.n_sensors = numel(spec.sensors);
info.n_nodes = numel(uniqueNodes);
info.n_references = numel(spec.references);
info.solver = solverName;
info.fallback = false;
info.embeddable = embeddable;

if ~isempty(warnings)
    fprintf('  Warnings:\n');
    for w = 1:numel(warnings)
        fprintf('    %s\n', warnings{w});
    end
end
end

%% ===== Local: Collect all nodes from spec =====
function allNodes = collectAllNodes(spec)
    allNodes = {};
    % From components
    for i = 1:numel(spec.components)
        comp = spec.components(i);
        if isfield(comp, 'ports') && isstruct(comp.ports) && ~isempty(fieldnames(comp.ports))
            vals = struct2cell(comp.ports);
            allNodes = [allNodes, vals(:)']; %#ok<AGROW>
        elseif isfield(comp, 'nodes') && ~isempty(comp.nodes)
            allNodes = [allNodes, comp.nodes(:)']; %#ok<AGROW>
        end
    end
    % From sources
    if ~isempty(spec.sources)
        for i = 1:numel(spec.sources)
            src = spec.sources(i);
            if isfield(src, 'ports') && isstruct(src.ports) && ~isempty(fieldnames(src.ports))
                vals = struct2cell(src.ports);
                allNodes = [allNodes, vals(:)']; %#ok<AGROW>
            elseif isfield(src, 'nodes') && ~isempty(src.nodes)
                allNodes = [allNodes, src.nodes(:)']; %#ok<AGROW>
            end
        end
    end
    % From sensors (conserving ports only)
    if ~isempty(spec.sensors)
        for i = 1:numel(spec.sensors)
            sen = spec.sensors(i);
            if isfield(sen, 'ports') && isstruct(sen.ports) && ~isempty(fieldnames(sen.ports))
                vals = struct2cell(sen.ports);
                allNodes = [allNodes, vals(:)']; %#ok<AGROW>
            elseif isfield(sen, 'nodes') && ~isempty(sen.nodes)
                allNodes = [allNodes, sen.nodes(:)']; %#ok<AGROW>
            end
        end
    end
    % From references
    if isfield(spec, 'references')
        for i = 1:numel(spec.references)
            allNodes{end+1} = spec.references(i).node; %#ok<AGROW>
        end
    end
end

%% ===== Local: Connect a block port to a named node via Connection Label =====
function [labelCounter, yLabel] = connectToNode(modelName, blockName, portId, nodeName, labelCounter, yLabel, warnings)
%CONNECTTONODE Wire blockName/portId to a Connection Label for nodeName.
%   Creates a NEW Connection Label block each time (one label per connection).
%   All labels for the same node share the same 'label' string, so Simscape
%   treats them as the same physical node.
    labelStr = ['node_' matlab.lang.makeValidName(nodeName)];

    % Generate unique block name: node_<name>_1, node_<name>_2, ...
    if labelCounter.isKey(labelStr)
        cnt = labelCounter(labelStr) + 1;
    else
        cnt = 1;
    end
    labelCounter(labelStr) = cnt;

    labelBlkName = sprintf('%s_%d', labelStr, cnt);
    labelBlkPath = [modelName '/' labelBlkName];

    try
        add_block('nesl_utility/Connection Label', labelBlkPath, ...
            'Position', [50, yLabel, 120, yLabel+20]);
        set_param(labelBlkPath, 'label', labelStr);
        yLabel = yLabel + 30;

        add_line(modelName, [blockName '/' portId], [labelBlkName '/LConn1']);
    catch ME
        warnings{end+1} = sprintf('%s/%s->%s: %s', blockName, portId, labelStr, ME.message); %#ok<SETNU>
    end
end

%% ===== Local: Wire controlled source legacy (LConn1=+, RConn2=-) =====
function [labelCounter, yLabel] = wireControlledSourceLegacy(modelName, blockName, nodes, labelCounter, yLabel, warnings)
    % Controlled sources in R2025b: LConn1=+, RConn1=PS input, RConn2=-
    % Legacy .nodes = {'+_node', '-_node'} maps to LConn1 and RConn2 (skip RConn1)
    if numel(nodes) >= 1
        [labelCounter, yLabel] = connectToNode(modelName, blockName, 'LConn1', nodes{1}, labelCounter, yLabel, warnings);
    end
    if numel(nodes) >= 2
        [labelCounter, yLabel] = connectToNode(modelName, blockName, 'RConn2', nodes{2}, labelCounter, yLabel, warnings);
    end
end

%% ===== Local: Wire by explicit port mapping =====
function [labelCounter, yLabel] = wireByPorts(modelName, blockName, ports, labelCounter, yLabel, warnings)
    portNames = fieldnames(ports);
    for k = 1:numel(portNames)
        portId = portNames{k};       % e.g., 'LConn1'
        nodeName = ports.(portId);   % e.g., 'elec_in'
        [labelCounter, yLabel] = connectToNode(modelName, blockName, portId, nodeName, labelCounter, yLabel, warnings);
    end
end

%% ===== Local: Wire two-terminal element (legacy) =====
function [labelCounter, yLabel] = wireTwoTerminal(modelName, blockName, nodes, labelCounter, yLabel, warnings)
    % Two-terminal elements: LConn1=+ terminal, RConn1=- terminal
    if numel(nodes) >= 1
        [labelCounter, yLabel] = connectToNode(modelName, blockName, 'LConn1', nodes{1}, labelCounter, yLabel, warnings);
    end
    if numel(nodes) >= 2
        [labelCounter, yLabel] = connectToNode(modelName, blockName, 'RConn1', nodes{2}, labelCounter, yLabel, warnings);
    end
end

%% ===== Local: Wire sensor legacy (LConn1=+, RConn2=-) =====
function [labelCounter, yLabel] = wireSensorLegacy(modelName, sensorName, nodes, labelCounter, yLabel, warnings)
    % Sensors (legacy): LConn1=+ terminal, RConn1=PS measurement, RConn2=- terminal
    if numel(nodes) >= 1
        [labelCounter, yLabel] = connectToNode(modelName, sensorName, 'LConn1', nodes{1}, labelCounter, yLabel, warnings);
    end
    if numel(nodes) >= 2
        [labelCounter, yLabel] = connectToNode(modelName, sensorName, 'RConn2', nodes{2}, labelCounter, yLabel, warnings);
    end
end

%% ===== Local: Create PS-Simulink output chain =====
function createPSOutput(modelName, sensorName, psPort, outputName, doLogging, yPos, warnings)
    % Add PS-Simulink Converter
    convName = [outputName '_PS2SL'];
    add_block('nesl_utility/PS-Simulink Converter', [modelName '/' convName], ...
        'Position', [600, yPos+20, 680, yPos+50]);
    try
        add_line(modelName, [sensorName '/' psPort], [convName '/LConn1']);
    catch ME
        warnings{end+1} = sprintf('%s/%s->%s: %s', sensorName, psPort, convName, ME.message); %#ok<SETNU>
    end

    % Add Outport
    add_block('simulink/Sinks/Out1', [modelName '/' outputName], ...
        'Position', [730, yPos+50, 760, yPos+70]);
    try
        lineH = add_line(modelName, [convName '/1'], [outputName '/1'], 'autorouting', 'smart');
        % Enable signal logging on the converter output (consistent with odeBuilder)
        if doLogging
            convBlk = [modelName '/' convName];
            convPH = get_param(convBlk, 'PortHandles');
            set_param(convPH.Outport(1), 'DataLogging', 'on');
            set_param(convPH.Outport(1), 'DataLoggingName', outputName);
            set_param(convPH.Outport(1), 'DataLoggingNameMode', 'Custom');
        end
    catch ME
        warnings{end+1} = sprintf('%s outport wiring: %s', outputName, ME.message); %#ok<SETNU>
    end
end

%% ===== Local: Domain reference block =====
function refLib = getDomainReference(domain)
    switch lower(domain)
        case 'electrical'
            refLib = 'fl_lib/Electrical/Electrical Elements/Electrical Reference';
        case 'rotational'
            refLib = 'fl_lib/Mechanical/Rotational Elements/Mechanical Rotational Reference';
        case 'translational'
            refLib = 'fl_lib/Mechanical/Translational Elements/Mechanical Translational Reference';
        case 'thermal'
            refLib = 'fl_lib/Thermal/Thermal Elements/Thermal Reference';
        case 'hydraulic'
            refLib = 'fl_lib/Hydraulic/Hydraulic Elements/Hydraulic Reference';
        otherwise
            refLib = 'fl_lib/Electrical/Electrical Elements/Electrical Reference';
    end
end

%% ===== Local: Set Simscape block parameters =====
function setSimscapeParams(blkPath, parameters, elemName, warnings)
    if isempty(parameters) || isempty(fieldnames(parameters)), return; end
    paramFields = fieldnames(parameters);
    for pIdx = 1:numel(paramFields)
        pName = paramFields{pIdx};
        pVal = parameters.(pName);
        try
            if isnumeric(pVal)
                set_param(blkPath, pName, num2str(pVal));
            else
                set_param(blkPath, pName, char(pVal));
            end
        catch ME
            warnings{end+1} = sprintf('Cannot set %s.%s: %s', elemName, pName, ME.message); %#ok<SETNU>
        end
    end
end

%% ===== Local: Add Connection Port blocks for embeddable mode =====
function connPorts = addConnectionPorts(modelName, spec, exposePorts, warnings)
%ADDCONNECTIONPORTS Add Connection Port blocks at subsystem boundary.
%   When a Simscape model will be embedded as a subsystem in a larger model,
%   it needs Connection Port blocks to expose conserving ports externally.
%
%   exposePorts - cell array of node names to expose (empty = expose all
%                 reference nodes + any nodes listed in spec.expose)
    connPorts = {};

    % Determine which nodes to expose
    if ~isempty(exposePorts)
        nodesToExpose = exposePorts;
    elseif isfield(spec, 'expose') && ~isempty(spec.expose)
        nodesToExpose = spec.expose;
    else
        % Default: expose reference nodes (ground connections)
        nodesToExpose = {};
        for i = 1:numel(spec.references)
            nodesToExpose{end+1} = spec.references(i).node; %#ok<AGROW>
        end
    end

    % Add a Connection Port block for each exposed node
    portIdx = 0;
    yBase = 400;  % position below main content
    for i = 1:numel(nodesToExpose)
        nodeName = nodesToExpose{i};
        nodeLabel = ['node_' matlab.lang.makeValidName(nodeName)];

        % For the Connection Port, create a new Connection Label with the same
        % label string and wire the port to it (same one-label-per-connection pattern)
        portIdx = portIdx + 1;
        portName = ['Port_' matlab.lang.makeValidName(nodeName)];
        portPath = [modelName '/' portName];
        portLabelName = [nodeLabel '_port'];

        try
            add_block('nesl_utility/Connection Port', portPath, ...
                'Position', [50, yBase + portIdx*50, 80, yBase + portIdx*50 + 20], ...
                'Side', 'Left');
            % Add a Connection Label for the port and wire to it
            add_block('nesl_utility/Connection Label', [modelName '/' portLabelName], ...
                'Position', [100, yBase + portIdx*50, 170, yBase + portIdx*50 + 20]);
            set_param([modelName '/' portLabelName], 'label', nodeLabel);
            add_line(modelName, [portName '/RConn1'], [portLabelName '/LConn1']);
            connPorts{end+1} = struct('name', portName, 'node', nodeName, ...
                'port_id', sprintf('LConn%d', portIdx)); %#ok<AGROW>
        catch ME
            warnings{end+1} = sprintf('Cannot add connection port for "%s": %s', ...
                nodeName, ME.message); %#ok<SETNU>
        end
    end
end

%% ===== Local: Build standardized interface for composeModel =====
function iface = buildSimscapeInterface(modelName, spec, meta, doLogging)
%BUILDSIMSCAPEINTERFACE Generate buildInterface-compatible struct.
%   Extracts signal inputs (from controlled sources), signal outputs
%   (from sensors), and conserving ports (from exposed connection ports).

    % Signal inputs: controlled sources have Simulink signal inputs
    inputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, ...
        'domain',{}, 'port_id',{});
    if ~isempty(spec.sources)
        inIdx = 0;
        for i = 1:numel(spec.sources)
            if isfield(spec.sources(i), 'input') && ~isempty(spec.sources(i).input)
                inIdx = inIdx + 1;
                inputPorts(inIdx).name = spec.sources(i).input;
                inputPorts(inIdx).type = 'signal';
                inputPorts(inIdx).unit = '';
                inputPorts(inIdx).port_index = inIdx;
                inputPorts(inIdx).domain = '';
                inputPorts(inIdx).port_id = '';
            end
        end
    end

    % Signal outputs: sensor PS-Simulink outputs become Outports
    outputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, ...
        'domain',{}, 'port_id',{});
    if ~isempty(spec.sensors)
        outIdx = 0;
        for i = 1:numel(spec.sensors)
            sen = spec.sensors(i);
            if isfield(sen, 'output') && ~isempty(sen.output)
                if iscell(sen.output)
                    for k = 1:numel(sen.output)
                        outIdx = outIdx + 1;
                        outputPorts(outIdx).name = sen.output{k};
                        outputPorts(outIdx).type = 'signal';
                        outputPorts(outIdx).unit = '';
                        outputPorts(outIdx).port_index = outIdx;
                        outputPorts(outIdx).domain = '';
                        outputPorts(outIdx).port_id = '';
                    end
                else
                    outIdx = outIdx + 1;
                    outputPorts(outIdx).name = sen.output;
                    outputPorts(outIdx).type = 'signal';
                    outputPorts(outIdx).unit = '';
                    outputPorts(outIdx).port_index = outIdx;
                    outputPorts(outIdx).domain = '';
                    outputPorts(outIdx).port_id = '';
                end
            end
        end
    end

    % Conserving ports: from embeddable connection ports
    conservingPorts = struct('name',{}, 'domain',{}, 'port_id',{}, 'direction',{});
    if isfield(meta, 'connection_ports') && ~isempty(meta.connection_ports)
        for i = 1:numel(meta.connection_ports)
            cp = meta.connection_ports{i};
            conservingPorts(i).name = cp.node;
            % Infer domain from reference node
            conservingPorts(i).domain = inferDomainForNode(cp.node, spec);
            conservingPorts(i).port_id = cp.port_id;
            conservingPorts(i).direction = 'bidirectional';
        end
    end

    % Assemble using buildInterface
    ports = struct();
    ports.inputs = inputPorts;
    ports.outputs = outputPorts;
    ports.conserving = conservingPorts;

    % Use spec.name as the interface component name if provided,
    % otherwise fall back to the model file name. This allows
    % composeModel wiring plans to reference a logical component name
    % (e.g., 'RCcircuit') that differs from the underlying model file.
    if isfield(spec, 'name') && ~isempty(spec.name)
        compName = spec.name;
    else
        compName = modelName;
    end

    iface = buildInterface(compName, 'simscapeBuilder', modelName, ports);
end

%% ===== Local: Infer domain for a node =====
function domain = inferDomainForNode(nodeName, spec)
    domain = spec.domain;  % default to primary domain
    if isfield(spec, 'references')
        for i = 1:numel(spec.references)
            if strcmp(spec.references(i).node, nodeName)
                domain = spec.references(i).domain;
                return;
            end
        end
    end
end
