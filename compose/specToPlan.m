function plan = specToPlan(specInput)
%SPECTOPLAN Convert an enriched spec JSON into a validated plan struct.
%
%   plan = specToPlan(specFilePath)
%   plan = specToPlan(specStruct)
%
%   Reads an enriched xToSimV2 spec (JSON file or pre-loaded struct) that
%   includes a 'plan_decisions' section and converts it into the plan struct
%   format expected by buildModel(plan) / executePlan(plan).
%
%   The function automatically:
%     - Generates decision_path structs from builder type and reason
%     - Builds builder-specific .spec structs from the plan_decisions fields
%     - Creates .interface structs with externalInputs/externalOutputs
%     - Maps buses to plan.interfaces with proper element structs
%     - Maps wiring to plan.wiring with from_component/from_port/to_component/to_port
%
%   Input:
%     specInput - Either:
%       (a) A string/char path to a .json file containing the enriched spec
%       (b) A struct already loaded (e.g., from jsondecode)
%
%   Output:
%     plan - struct ready for buildModel(plan), with fields:
%       .name          - string, model name
%       .components    - struct array with .name, .builder, .spec,
%                        .decision_path, .interface
%       .wiring        - struct array with .from_component, .from_port,
%                        .to_component, .to_port, .type
%       .interfaces    - struct array with .name, .elements, .used_by
%       .solver        - string (optional, from plan_decisions)
%       .stopTime      - string (optional, from plan_decisions)
%
%   Example (from JSON file):
%     plan = specToPlan('Boeing737_enriched.json');
%     [mdl, result] = buildModel(plan);
%
%   Example (from struct):
%     spec = jsondecode(fileread('Boeing737_enriched.json'));
%     plan = specToPlan(spec);
%     [mdl, result] = buildModel(plan);
%
%   Example (minimal inline):
%     spec.model_name = 'TwoMass';
%     spec.plan_decisions.solver = 'ode45';
%     spec.plan_decisions.stopTime = '10';
%     spec.plan_decisions.components(1).name = 'Spring';
%     spec.plan_decisions.components(1).builder = 'odeBuilder';
%     spec.plan_decisions.components(1).equations = {'F = -k*(x1-x2) - b*(v1-v2)'};
%     spec.plan_decisions.components(1).params.k = 100;
%     spec.plan_decisions.components(1).params.b = 5;
%     spec.plan_decisions.components(1).ic = struct();
%     spec.plan_decisions.components(1).reason = '';
%     spec.plan_decisions.components(1).inputs = {'x1','x2','v1','v2'};
%     spec.plan_decisions.components(1).outputs = {'F'};
%     spec.plan_decisions.buses = [];
%     spec.plan_decisions.wiring = [];
%     plan = specToPlan(spec);
%
%   See also: buildModel, executePlan, validatePlan

%% Load spec from file or accept struct
if ischar(specInput) || isstring(specInput)
    specPath = char(specInput);
    if endsWith(specPath, '.json', 'IgnoreCase', true)
        if ~isfile(specPath)
            error('specToPlan:fileNotFound', 'Spec file not found: %s', specPath);
        end
        spec = jsondecode(fileread(specPath));
    else
        error('specToPlan:invalidInput', ...
            'String input must be a path ending in .json. Got: %s', specPath);
    end
elseif isstruct(specInput)
    spec = specInput;
else
    error('specToPlan:invalidInput', ...
        'Input must be a file path (string) or a struct. Got: %s', class(specInput));
end

%% Validate that plan_decisions exists
if ~isfield(spec, 'plan_decisions') || isempty(spec.plan_decisions)
    error('specToPlan:missingPlanDecisions', ...
        'Spec does not contain a plan_decisions section. Cannot generate plan.');
end
pd = spec.plan_decisions;

%% Extract model name
if isfield(spec, 'model_name') && ~isempty(spec.model_name)
    plan.name = spec.model_name;
elseif isfield(spec, 'name') && ~isempty(spec.name)
    plan.name = spec.name;
else
    plan.name = 'UntitledModel';
end

%% Solver and stop time
if isfield(pd, 'solver') && ~isempty(pd.solver)
    plan.solver = pd.solver;
else
    plan.solver = '';
end

if isfield(pd, 'stopTime') && ~isempty(pd.stopTime)
    plan.stopTime = pd.stopTime;
elseif isfield(pd, 'stop_time') && ~isempty(pd.stop_time)
    plan.stopTime = pd.stop_time;
else
    plan.stopTime = '';
end

%% Process components
if ~isfield(pd, 'components') || isempty(pd.components)
    error('specToPlan:noComponents', ...
        'plan_decisions.components is empty or missing.');
end

pdComps = pd.components;
% jsondecode may produce cell array (heterogeneous structs) or struct array
isCellComps = iscell(pdComps);
nComp = numel(pdComps);

% Pre-allocate component struct array with all required fields
emptyComp = struct('name', '', 'builder', '', 'spec', struct(), ...
    'decision_path', struct(), 'interface', struct());
planComps = repmat(emptyComp, 1, nComp);

for ci = 1:nComp
    if isCellComps
        c = pdComps{ci};
    else
        c = pdComps(ci);
    end

    % Name and builder
    planComps(ci).name = safeGetString(c, 'name', sprintf('Component%d', ci));
    planComps(ci).builder = safeGetString(c, 'builder', 'odeBuilder');

    % Build decision_path from builder type
    planComps(ci).decision_path = buildDecisionPath(c);

    % Build builder-specific spec
    planComps(ci).spec = buildSpec(c);

    % Build interface
    planComps(ci).interface = buildComponentInterface(c);
end

plan.components = planComps;

%% Process buses → plan.interfaces
if isfield(pd, 'buses') && ~isempty(pd.buses)
    pdBuses = pd.buses;
    isCellBuses = iscell(pdBuses);
    nBus = numel(pdBuses);

    emptyIface = struct('name', '', 'elements', [], 'used_by', {{}});
    planInterfaces = repmat(emptyIface, 1, nBus);

    for bi = 1:nBus
        if isCellBuses
            b = pdBuses{bi};
        else
            b = pdBuses(bi);
        end
        planInterfaces(bi).name = safeGetString(b, 'name', sprintf('Bus%d', bi));

        % Build elements struct array
        elemNames = safeGetCellStr(b, 'elements');
        nElem = numel(elemNames);
        if nElem > 0
            elemStruct = struct('name', elemNames{1}, 'type', 'double', 'dimensions', 1);
            elemStruct = repmat(elemStruct, 1, nElem);
            for ei = 1:nElem
                elemStruct(ei).name = elemNames{ei};
                elemStruct(ei).type = 'double';
                elemStruct(ei).dimensions = 1;
            end
            planInterfaces(bi).elements = elemStruct;
        else
            planInterfaces(bi).elements = struct('name', {}, 'type', {}, 'dimensions', {});
        end

        % Build used_by cell array: 'Component.out:BusName' for producers,
        % 'Component.in:BusName' for consumers
        usedBy = {};
        busName = planInterfaces(bi).name;

        producers = safeGetCellStr(b, 'producers');
        for pi = 1:numel(producers)
            usedBy{end+1} = sprintf('%s.out:%s', producers{pi}, busName); %#ok<AGROW>
        end

        consumers = safeGetCellStr(b, 'consumers');
        for ki = 1:numel(consumers)
            usedBy{end+1} = sprintf('%s.in:%s', consumers{ki}, busName); %#ok<AGROW>
        end

        planInterfaces(bi).used_by = usedBy;
    end

    plan.interfaces = planInterfaces;
else
    plan.interfaces = struct('name', {}, 'elements', {}, 'used_by', {});
end

%% Process wiring
if isfield(pd, 'wiring') && ~isempty(pd.wiring)
    pdWires = pd.wiring;
    isCellWires = iscell(pdWires);
    nWire = numel(pdWires);

    emptyWire = struct('from_component', '', 'from_port', '', ...
        'to_component', '', 'to_port', '', 'type', 'signal');
    planWiring = repmat(emptyWire, 1, nWire);

    for wi = 1:nWire
        if isCellWires
            w = pdWires{wi};
        else
            w = pdWires(wi);
        end

        % Support both 'from'/'from_component' naming conventions
        if isfield(w, 'from_component')
            planWiring(wi).from_component = w.from_component;
        elseif isfield(w, 'from')
            planWiring(wi).from_component = w.from;
        end

        if isfield(w, 'from_port')
            planWiring(wi).from_port = w.from_port;
        end

        if isfield(w, 'to_component')
            planWiring(wi).to_component = w.to_component;
        elseif isfield(w, 'to')
            planWiring(wi).to_component = w.to;
        end

        if isfield(w, 'to_port')
            planWiring(wi).to_port = w.to_port;
        end

        if isfield(w, 'type') && ~isempty(w.type)
            planWiring(wi).type = w.type;
        else
            planWiring(wi).type = 'signal';
        end
    end

    plan.wiring = planWiring;
else
    plan.wiring = struct('from_component', {}, 'from_port', {}, ...
        'to_component', {}, 'to_port', {}, 'type', {});
end

%% Process hierarchy (single-odeBuilder path: createHierarchy subsystem definitions)
if isfield(pd, 'hierarchy') && ~isempty(pd.hierarchy)
    pdHier = pd.hierarchy;
    isCellHier = iscell(pdHier);
    nSub = numel(pdHier);

    emptyHier = struct('name', '', 'equations', [], 'extras', {{}});
    planHierarchy = repmat(emptyHier, 1, nSub);

    for hi = 1:nSub
        if isCellHier
            h = pdHier{hi};
        else
            h = pdHier(hi);
        end
        planHierarchy(hi).name = safeGetString(h, 'name', sprintf('Subsystem%d', hi));
        if isfield(h, 'equations')
            eqs = h.equations;
            if iscell(eqs), eqs = cell2mat(eqs); end
            planHierarchy(hi).equations = eqs(:)';
        end
        planHierarchy(hi).extras = safeGetCellStr(h, 'extras');
    end
    plan.hierarchy = planHierarchy;
end

%% Process programmatic blocks (Phase 5: addProgrammaticBlocks)
if isfield(pd, 'programmatic') && ~isempty(pd.programmatic)
    pdProg = pd.programmatic;
    if iscell(pdProg)
        % Convert cell array of structs to struct array
        plan.programmatic = [pdProg{:}];
    else
        plan.programmatic = pdProg;
    end
end

%% Process signal flow order (for re-layout after programmatic blocks)
if isfield(pd, 'signalFlowOrder') && ~isempty(pd.signalFlowOrder)
    plan.signalFlowOrder = safeGetCellStr(pd, 'signalFlowOrder');
end
if isfield(pd, 'signalFlowSources') && ~isempty(pd.signalFlowSources)
    plan.signalFlowSources = pd.signalFlowSources;
end

%% Print summary
fprintf('\n=== specToPlan: "%s" ===\n', plan.name);
fprintf('  Components: %d\n', numel(plan.components));
for ci = 1:numel(plan.components)
    fprintf('    [%d] %s → %s (terminal: %s)\n', ci, ...
        plan.components(ci).name, plan.components(ci).builder, ...
        plan.components(ci).decision_path.tree_terminal_node);
end
fprintf('  Buses:      %d\n', numel(plan.interfaces));
fprintf('  Wiring:     %d connections\n', numel(plan.wiring));
if isfield(plan, 'hierarchy')
    fprintf('  Hierarchy:  %d subsystems (single-odeBuilder path)\n', numel(plan.hierarchy));
end
if isfield(plan, 'programmatic')
    fprintf('  Programmatic: %d blocks\n', numel(plan.programmatic));
end
if ~isempty(plan.solver)
    fprintf('  Solver:     %s\n', plan.solver);
end
if ~isempty(plan.stopTime)
    fprintf('  StopTime:   %s\n', plan.stopTime);
end
fprintf('  Ready for: buildModel(plan, ''Spec'', spec, ''OutputDir'', dir)\n\n');

end

%% ===================================================================
%  LOCAL HELPER FUNCTIONS
%  ===================================================================

%% ===== buildDecisionPath: Generate decision_path from builder type =====
function dp = buildDecisionPath(comp)
%BUILDDECISIONPATH Automatically generate the 14-field decision_path struct.

    builder = safeGetString(comp, 'builder', 'odeBuilder');
    reason = safeGetString(comp, 'reason', '');
    stdBlock = safeGetString(comp, 'standard_block', '');

    % Initialize all fields to defaults
    dp.is_empirical_data = false;
    dp.empirical_evidence = '';
    dp.is_standard_block = false;
    dp.standard_block_name = '';
    dp.findBlock_searched = true;
    dp.use_standard_block = false;
    dp.reject_standard_reason = '';
    dp.is_physical_network = false;
    dp.is_discrete_event = false;
    dp.is_pure_logic = false;
    dp.has_mode_switching = false;
    dp.has_tightly_coupled_conditionals = false;
    dp.conditional_description = '';
    dp.builder_selected = builder;
    dp.tree_terminal_node = '';

    % Set fields based on builder type
    switch builder
        case 'blocksetBuilder'
            if ~isempty(stdBlock)
                dp.is_standard_block = true;
                dp.standard_block_name = stdBlock;
                dp.use_standard_block = true;
                dp.tree_terminal_node = 'Branch 2';
            else
                % blocksetBuilder without a named standard block — still Branch 2
                dp.is_standard_block = true;
                dp.standard_block_name = safeGetString(comp, 'library', '');
                dp.use_standard_block = true;
                dp.tree_terminal_node = 'Branch 2';
            end

        case 'odeBuilder'
            dp.is_standard_block = false;
            dp.reject_standard_reason = reason;
            dp.tree_terminal_node = 'Branch 7';

        case 'stateflowBuilder'
            dp.is_pure_logic = true;
            dp.tree_terminal_node = 'Branch 5';
            if ~isempty(reason)
                dp.reject_standard_reason = reason;
            end

        case 'odeBuilder_cps'
            dp.has_mode_switching = true;
            dp.tree_terminal_node = 'Branch 6';
            if ~isempty(reason)
                dp.reject_standard_reason = reason;
            end

        case 'simscapeBuilder'
            dp.is_physical_network = true;
            dp.tree_terminal_node = 'Branch 3';
            if ~isempty(reason)
                dp.reject_standard_reason = reason;
            end

        case 'lookupTableBuilder'
            dp.is_empirical_data = true;
            dp.empirical_evidence = reason;
            dp.tree_terminal_node = 'Branch 1';

        case 'simeventsBuilder'
            dp.is_discrete_event = true;
            dp.tree_terminal_node = 'Branch 4';
            if ~isempty(reason)
                dp.reject_standard_reason = reason;
            end

        otherwise
            dp.tree_terminal_node = 'Branch 7';
            dp.reject_standard_reason = sprintf('Unknown builder "%s": %s', builder, reason);
    end
end

%% ===== buildSpec: Create builder-specific spec struct =====
function s = buildSpec(comp)
%BUILDSPEC Build the .spec sub-struct appropriate for the component's builder.

    builder = safeGetString(comp, 'builder', 'odeBuilder');

    switch builder
        case 'odeBuilder'
            s = buildOdeSpec(comp);

        case 'blocksetBuilder'
            s = buildBlocksetSpec(comp);

        case 'stateflowBuilder'
            s = buildStateflowSpec(comp);

        case 'odeBuilder_cps'
            s = buildCpsSpec(comp);

        case 'simscapeBuilder'
            s = buildSimscapeSpec(comp);

        case 'lookupTableBuilder'
            s = buildLookupSpec(comp);

        case 'simeventsBuilder'
            s = buildSimeventsSpec(comp);

        otherwise
            % Fallback: pass through any existing spec fields
            s = struct();
            if isfield(comp, 'spec')
                s = comp.spec;
            end
    end
end

%% ----- odeBuilder spec -----
function s = buildOdeSpec(comp)
    s = struct();

    % Equations: wrap each in quotes so odeBuilder's normalizeInput splits them
    % Format: '"eq1" "eq2" "eq3"'
    if isfield(comp, 'equations') && ~isempty(comp.equations)
        eqs = comp.equations;
        if iscell(eqs)
            quoted = cellfun(@(e) ['"' char(e) '"'], eqs, 'UniformOutput', false);
            s.equations = strjoin(quoted, ' ');
        elseif isstring(eqs) && numel(eqs) > 1
            quoted = arrayfun(@(e) ['"' char(e) '"'], eqs, 'UniformOutput', false);
            s.equations = strjoin(quoted, ' ');
        else
            s.equations = char(eqs);
        end
    else
        s.equations = '';
    end

    % Parameters
    if isfield(comp, 'params') && ~isempty(comp.params)
        s.params = comp.params;
    else
        s.params = struct();
    end

    % Initial conditions
    if isfield(comp, 'ic') && ~isempty(comp.ic)
        s.ic = comp.ic;
    else
        s.ic = struct();
    end
end

%% ----- blocksetBuilder spec -----
function s = buildBlocksetSpec(comp)
    s = struct();

    % Block name
    s.name = safeGetString(comp, 'name', '');

    % Library path
    if isfield(comp, 'library') && ~isempty(comp.library)
        s.library = comp.library;
    else
        s.library = '';
    end

    % Parameters
    if isfield(comp, 'params') && ~isempty(comp.params)
        s.parameters = comp.params;
    elseif isfield(comp, 'parameters') && ~isempty(comp.parameters)
        s.parameters = comp.parameters;
    else
        s.parameters = struct();
    end
end

%% ----- stateflowBuilder spec -----
function s = buildStateflowSpec(comp)
    s = struct();

    % States (stateflowBuilder requires spec.states)
    if isfield(comp, 'modes') && ~isempty(comp.modes)
        s.states = comp.modes;
    elseif isfield(comp, 'states') && ~isempty(comp.states)
        s.states = comp.states;
    else
        s.states = {};
    end

    % Initial state (required by stateflowBuilder — default to first state)
    if isfield(comp, 'initial') && ~isempty(comp.initial)
        s.initial = char(comp.initial);
    elseif isstruct(s.states) && numel(s.states) > 0
        s.initial = s.states(1).name;
    elseif iscell(s.states) && numel(s.states) > 0
        s.initial = char(s.states{1});
    else
        s.initial = '';
    end

    % Transitions
    if isfield(comp, 'transitions') && ~isempty(comp.transitions)
        s.transitions = comp.transitions;
    else
        s.transitions = {};
    end

    % Inputs and outputs for the Stateflow chart
    if isfield(comp, 'inputs') && ~isempty(comp.inputs)
        s.inputs = cellstr(comp.inputs);
    else
        s.inputs = {};
    end

    if isfield(comp, 'outputs') && ~isempty(comp.outputs)
        s.outputs = cellstr(comp.outputs);
    else
        s.outputs = {};
    end
end

%% ----- odeBuilder_cps spec -----
function s = buildCpsSpec(comp)
    s = struct();

    % Modes
    if isfield(comp, 'modes') && ~isempty(comp.modes)
        s.modes = comp.modes;
    else
        s.modes = {};
    end

    % Transitions
    if isfield(comp, 'transitions') && ~isempty(comp.transitions)
        s.transitions = comp.transitions;
    else
        s.transitions = {};
    end

    % Parameters
    if isfield(comp, 'params') && ~isempty(comp.params)
        s.params = comp.params;
    else
        s.params = struct();
    end

    % Outputs (state names to expose)
    if isfield(comp, 'outputs') && ~isempty(comp.outputs)
        s.outputs = cellstr(comp.outputs);
    else
        s.outputs = {};
    end

    % Inputs
    if isfield(comp, 'inputs') && ~isempty(comp.inputs)
        s.inputs = cellstr(comp.inputs);
    else
        s.inputs = {};
    end
end

%% ----- simscapeBuilder spec -----
function s = buildSimscapeSpec(comp)
    s = struct();

    s.name = safeGetString(comp, 'name', '');

    if isfield(comp, 'components') && ~isempty(comp.components)
        s.components = comp.components;
    end
    if isfield(comp, 'domain') && ~isempty(comp.domain)
        s.domain = comp.domain;
    end
    if isfield(comp, 'connections') && ~isempty(comp.connections)
        s.connections = comp.connections;
    end
    if isfield(comp, 'params') && ~isempty(comp.params)
        s.parameters = comp.params;
    end
end

%% ----- lookupTableBuilder spec -----
function s = buildLookupSpec(comp)
    s = struct();

    s.name = safeGetString(comp, 'name', '');

    if isfield(comp, 'breakpoints') && ~isempty(comp.breakpoints)
        s.breakpoints = comp.breakpoints;
    end
    if isfield(comp, 'table_data') && ~isempty(comp.table_data)
        s.table_data = comp.table_data;
    end
    if isfield(comp, 'description') && ~isempty(comp.description)
        s.description = comp.description;
    end
    if isfield(comp, 'params') && ~isempty(comp.params)
        s.parameters = comp.params;
    end
end

%% ----- simeventsBuilder spec -----
function s = buildSimeventsSpec(comp)
    s = struct();

    if isfield(comp, 'entities') && ~isempty(comp.entities)
        s.entities = comp.entities;
    end
    if isfield(comp, 'queues') && ~isempty(comp.queues)
        s.queues = comp.queues;
    end
    if isfield(comp, 'servers') && ~isempty(comp.servers)
        s.servers = comp.servers;
    end
    if isfield(comp, 'description') && ~isempty(comp.description)
        s.description = comp.description;
    end
end

%% ===== buildComponentInterface: Generate interface struct =====
function iface = buildComponentInterface(comp)
%BUILDCOMPONENTINTERFACE Build .interface with externalInputs/externalOutputs.

    iface = struct();

    % External inputs
    if isfield(comp, 'inputs') && ~isempty(comp.inputs)
        iface.externalInputs = cellstr(comp.inputs);
    else
        iface.externalInputs = {};
    end

    % External outputs
    if isfield(comp, 'outputs') && ~isempty(comp.outputs)
        iface.externalOutputs = cellstr(comp.outputs);
    else
        iface.externalOutputs = {};
    end
end

%% ===== safeGetString: Safely extract a string field with default =====
function val = safeGetString(s, fieldName, default)
%SAFEGETSTRING Get a string field from struct, returning default if missing/empty.

    if isfield(s, fieldName) && ~isempty(s.(fieldName))
        val = char(s.(fieldName));
    else
        val = default;
    end
end

%% ===== safeGetCellStr: Safely extract a cell array of strings =====
function vals = safeGetCellStr(s, fieldName)
%SAFEGETCELLSTR Get a cell array of strings from struct field.

    if ~isfield(s, fieldName) || isempty(s.(fieldName))
        vals = {};
        return;
    end

    raw = s.(fieldName);

    if iscell(raw)
        vals = cellfun(@char, raw, 'UniformOutput', false);
    elseif isstring(raw)
        vals = cellstr(raw);
    elseif ischar(raw)
        vals = {raw};
    else
        % Might be a column vector from jsondecode
        vals = cellstr(string(raw));
    end
end
