function [mdl, meta, info] = stateflowBuilder(varargin)
%STATEFLOWBUILDER Build Stateflow state machine models from spec structs.
%
%   [mdl, meta, info] = stateflowBuilder(spec, modelName)
%   [mdl, meta, info] = stateflowBuilder(spec, modelName, Name, Value, ...)
%   info = stateflowBuilder('info')
%
%   Creates pure discrete state machines using Stateflow charts.
%   NOT for hybrid/CPS systems with ODEs per state — use odeBuilder_cps for that.
%   This builder is for: control logic, mode managers, protocol FSMs,
%   sequencers, supervisory controllers, fault detection state machines.
%
%   Mode 1: Info query
%     info = stateflowBuilder('info')
%
%   Mode 2: Build
%     [mdl, meta, info] = stateflowBuilder(spec, modelName, ...)
%
%   Inputs:
%     spec - struct describing the state machine:
%       .states       - struct array, one per state:
%           .name       - string, state name (valid MATLAB identifier)
%           .entry      - (optional) string, entry action(s) e.g. 'gear=1; mode=0;'
%           .during     - (optional) string, during action(s)
%           .exit       - (optional) string, exit action(s)
%           .parent     - (optional) string, parent state name for hierarchy
%       .transitions  - struct array:
%           .from       - string, source state name ('' for default transition)
%           .to         - string, destination state name
%           .guard      - (optional) string, condition e.g. 'speed > 5'
%           .action     - (optional) string, transition action
%           .event      - (optional) string, triggering event name
%           .order      - (optional) integer, evaluation order (lower = first)
%       .inputs       - cell array of input names, OR struct array:
%           .name       - string
%           .type       - (optional) string, MATLAB type (default: 'double')
%           .size       - (optional) string, dimensions (default: '1')
%       .outputs      - cell array of output names, OR struct array:
%           .name       - string
%           .type       - (optional) string (default: 'double')
%           .size       - (optional) string (default: '1')
%           .initial    - (optional) string, initial value (default: '0')
%       .initial      - string, name of the default/initial state
%       .local_data   - (optional) struct array of local variables:
%           .name       - string
%           .type       - (optional) string (default: 'double')
%           .initial    - (optional) string (default: '0')
%       .events       - (optional) struct array:
%           .name       - string
%           .scope      - 'Input' or 'Local'
%       .description  - (optional) string
%       .sample_time  - (optional) string (default: '-1' = inherited)
%
%     modelName - string, name for the Simulink model
%
%   Name-Value pairs:
%     'SampleTime'   - string (default: '-1'), chart sample time
%                      Use '-1' for inherited, '0.01' for 100Hz discrete, etc.
%     'ChartUpdate'  - string (default: 'DISCRETE'), 'DISCRETE' or 'INHERITED'
%     'StopTime'     - string (default: '10')
%     'Layout'       - logical (default: true), auto-position states
%     'ActionLanguage' - string (default: 'MATLAB'), 'MATLAB' or 'C'
%
%   Outputs:
%     mdl  - string, model name
%     meta - struct with:
%       .model_name     - string
%       .chart_path     - string, path to chart block
%       .states         - struct array with .name, .handle
%       .n_states       - integer
%       .n_transitions  - integer
%       .inputs         - cell array of input names
%       .outputs        - cell array of output names
%       .interface      - buildInterface-compatible struct
%     info - struct with:
%       .elapsed_s  - double
%       .warnings   - cell array of warning strings
%
%   Example:
%     spec.states(1) = struct('name','Off', 'entry','led=0;', 'during','', 'exit','', 'parent','');
%     spec.states(2) = struct('name','On', 'entry','led=1;', 'during','', 'exit','', 'parent','');
%     spec.transitions(1) = struct('from','', 'to','Off', 'guard','', 'action','', 'event','', 'order',1);
%     spec.transitions(2) = struct('from','Off', 'to','On', 'guard','button==1', 'action','', 'event','', 'order',1);
%     spec.transitions(3) = struct('from','On', 'to','Off', 'guard','button==0', 'action','', 'event','', 'order',1);
%     spec.inputs = {'button'};
%     spec.outputs = struct('name','led', 'type','double', 'size','1', 'initial','0');
%     spec.initial = 'Off';
%     [mdl, meta] = stateflowBuilder(spec, 'led_toggle');
%
%   See also: odeBuilder_cps, odeBuilder, blocksetBuilder

%% Mode 1: Info query
if nargin == 1 && ischar(varargin{1}) && strcmp(varargin{1}, 'info')
    mdl = struct();
    mdl.name = 'stateflowBuilder';
    mdl.description = 'Builds pure Stateflow state machines (discrete logic, FSMs, mode managers, supervisory control)';
    mdl.capabilities = {'finite_state_machines', 'mode_logic', 'supervisory_control', ...
                        'protocol_fsm', 'fault_detection', 'sequencers', ...
                        'hierarchical_states', 'temporal_logic', 'event_driven'};
    mdl.accepts = {'state_machine_spec', 'fsm_spec', 'mode_logic_spec'};
    mdl.requires = {'states', 'transitions', 'initial'};
    mdl.distinction = 'Pure discrete logic only. For hybrid systems with ODEs per state, use odeBuilder_cps.';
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
p.addParameter('SampleTime', '-1', @ischar);
p.addParameter('ChartUpdate', 'DISCRETE', @ischar);
p.addParameter('StopTime', '10', @ischar);
p.addParameter('Layout', true, @islogical);
p.addParameter('ActionLanguage', 'MATLAB', @ischar);
p.parse(varargin{:});

spec = p.Results.spec;
modelName = p.Results.modelName;
sampleTime = p.Results.SampleTime;
chartUpdate = p.Results.ChartUpdate;
stopTime = p.Results.StopTime;
doLayout = p.Results.Layout;
actionLang = p.Results.ActionLanguage;

% Override sample time from spec if provided
if isfield(spec, 'sample_time') && ~isempty(spec.sample_time)
    sampleTime = spec.sample_time;
end

% Validate required fields
assert(isfield(spec, 'states') && ~isempty(spec.states), ...
    'stateflowBuilder:missingField', 'spec.states is required');
assert(isfield(spec, 'transitions') && ~isempty(spec.transitions), ...
    'stateflowBuilder:missingField', 'spec.transitions is required');
assert(isfield(spec, 'initial') && ~isempty(spec.initial), ...
    'stateflowBuilder:missingField', 'spec.initial is required');

% Defaults
if ~isfield(spec, 'inputs'), spec.inputs = {}; end
if ~isfield(spec, 'outputs'), spec.outputs = {}; end
if ~isfield(spec, 'local_data'), spec.local_data = []; end
if ~isfield(spec, 'events'), spec.events = []; end

%% Create model
if bdIsLoaded(modelName)
    close_system(modelName, 0);
end
new_system(modelName);
open_system(modelName);

% Chart name = modelName or 'StateMachine' if model has other blocks
chartName = 'StateMachine';
chartPath = [modelName '/' chartName];

fprintf('stateflowBuilder: Creating "%s" (%d states, %d transitions)\n', ...
    modelName, numel(spec.states), numel(spec.transitions));

%% Add Stateflow chart block
add_block('sflib/Chart', chartPath);
rt = sfroot;
ch = rt.find('-isa', 'Stateflow.Chart', '-and', 'Path', chartPath);

% Configure chart properties
ch.ChartUpdate = chartUpdate;
if strcmp(chartUpdate, 'DISCRETE') && ~strcmp(sampleTime, '-1')
    ch.SampleTime = sampleTime;
end
ch.ActionLanguage = actionLang;

%% Add input data
inputNames = normalizeDataSpec(spec.inputs);
for i = 1:numel(inputNames)
    inp = inputNames(i);
    d = Stateflow.Data(ch);
    d.Name = inp.name;
    d.Scope = 'Input';
    if ~isempty(inp.type)
        d.DataType = inp.type;
    end
    if ~isempty(inp.size)
        d.Props.Array.Size = inp.size;
    end
    fprintf('  Input: %s (%s)\n', inp.name, inp.type);
end

%% Add output data
outputNames = normalizeDataSpec(spec.outputs);
for i = 1:numel(outputNames)
    outp = outputNames(i);
    d = Stateflow.Data(ch);
    d.Name = outp.name;
    d.Scope = 'Output';
    if ~isempty(outp.type)
        d.DataType = outp.type;
    end
    if ~isempty(outp.size)
        d.Props.Array.Size = outp.size;
    end
    if ~isempty(outp.initial)
        d.Props.InitialValue = outp.initial;
    end
    fprintf('  Output: %s (%s, init=%s)\n', outp.name, outp.type, outp.initial);
end

%% Add local data
if ~isempty(spec.local_data)
    for i = 1:numel(spec.local_data)
        ld = spec.local_data(i);
        d = Stateflow.Data(ch);
        d.Name = ld.name;
        d.Scope = 'Local';
        if isfield(ld, 'type') && ~isempty(ld.type)
            d.DataType = ld.type;
        end
        if isfield(ld, 'initial') && ~isempty(ld.initial)
            d.Props.InitialValue = ld.initial;
        end
        fprintf('  Local: %s\n', ld.name);
    end
end

%% Add events
if ~isempty(spec.events)
    for i = 1:numel(spec.events)
        ev = spec.events(i);
        e = Stateflow.Event(ch);
        e.Name = ev.name;
        if isfield(ev, 'scope') && ~isempty(ev.scope)
            e.Scope = ev.scope;
        else
            e.Scope = 'Local';
        end
        fprintf('  Event: %s (%s)\n', ev.name, e.Scope);
    end
end

%% Add states
stateHandles = containers.Map();
parentStates = containers.Map();  % track hierarchy

% First pass: identify parent states
hasHierarchy = false;
for i = 1:numel(spec.states)
    if isfield(spec.states(i), 'parent') && ~isempty(spec.states(i).parent)
        hasHierarchy = true;
        break;
    end
end

% Create parent states first (states that ARE parents)
if hasHierarchy
    % Identify which states are referenced as parents
    parentNames = {};
    for i = 1:numel(spec.states)
        if isfield(spec.states(i), 'parent') && ~isempty(spec.states(i).parent)
            pName = spec.states(i).parent;
            if ~ismember(pName, parentNames)
                parentNames{end+1} = pName; %#ok<AGROW>
            end
        end
    end

    % Create parent states first
    for i = 1:numel(spec.states)
        st = spec.states(i);
        if ismember(st.name, parentNames)
            sObj = createStateObj(ch, st);
            stateHandles(st.name) = sObj;
            parentStates(st.name) = sObj;
        end
    end

    % Create child states (with parent set)
    for i = 1:numel(spec.states)
        st = spec.states(i);
        if ~stateHandles.isKey(st.name)
            if isfield(st, 'parent') && ~isempty(st.parent) && parentStates.isKey(st.parent)
                parentObj = parentStates(st.parent);
                sObj = createStateObj(parentObj, st);
            else
                sObj = createStateObj(ch, st);
            end
            stateHandles(st.name) = sObj;
        end
    end
else
    % Flat: create all states in chart
    for i = 1:numel(spec.states)
        st = spec.states(i);
        sObj = createStateObj(ch, st);
        stateHandles(st.name) = sObj;
    end
end

fprintf('  States created: %d\n', stateHandles.Count);

%% Add transitions
nTrans = 0;
nDefault = 0;

for i = 1:numel(spec.transitions)
    tr = spec.transitions(i);

    % Build label string: [event][guard]{action}
    labelStr = buildTransitionLabel(tr);

    if isempty(tr.from) || strcmp(tr.from, '')
        % Default transition (no source)
        if ~stateHandles.isKey(tr.to)
            warnings{end+1} = sprintf('Default transition: dest "%s" not found', tr.to); %#ok<AGROW>
            continue;
        end
        tObj = Stateflow.Transition(ch);
        tObj.Destination = stateHandles(tr.to);
        tObj.DestinationOClock = 9;

        % Position the source endpoint to the left of destination
        destPos = stateHandles(tr.to).Position;
        tObj.SourceEndPoint = [destPos(1) - 40, destPos(2) + destPos(4)/2];
        tObj.MidPoint = [destPos(1) - 20, destPos(2) + destPos(4)/2];

        if ~isempty(labelStr)
            tObj.LabelString = labelStr;
        end
        nDefault = nDefault + 1;
    else
        % Regular transition
        if ~stateHandles.isKey(tr.from)
            warnings{end+1} = sprintf('Transition %d: source "%s" not found', i, tr.from); %#ok<AGROW>
            continue;
        end
        if ~stateHandles.isKey(tr.to)
            warnings{end+1} = sprintf('Transition %d: dest "%s" not found', i, tr.to); %#ok<AGROW>
            continue;
        end

        tObj = Stateflow.Transition(ch);
        tObj.Source = stateHandles(tr.from);
        tObj.Destination = stateHandles(tr.to);
        tObj.LabelString = labelStr;

        nTrans = nTrans + 1;
    end
end

fprintf('  Transitions: %d regular + %d default\n', nTrans, nDefault);

%% Layout states
if doLayout
    layoutStates(stateHandles, spec, hasHierarchy);
end

%% Add Inport/Outport blocks and wire to chart
% This makes the model usable with external input and composable via composeModel.
yIn = 50;
for i = 1:numel(inputNames)
    inpName = inputNames(i).name;
    add_block('simulink/Sources/In1', [modelName '/' inpName], ...
        'Position', [30, yIn, 60, yIn+20]);
    add_line(modelName, [inpName '/1'], [chartName '/' num2str(i)], 'autorouting', 'smart');
    yIn = yIn + 50;
end

yOut = 50;
for i = 1:numel(outputNames)
    outName = outputNames(i).name;
    add_block('simulink/Sinks/Out1', [modelName '/' outName], ...
        'Position', [400, yOut, 430, yOut+20]);
    add_line(modelName, [chartName '/' num2str(i)], [outName '/1'], 'autorouting', 'smart');
    yOut = yOut + 50;
end

%% Configure model
set_param(modelName, 'Solver', 'FixedStepDiscrete');
if ~strcmp(sampleTime, '-1')
    set_param(modelName, 'FixedStep', sampleTime);
else
    set_param(modelName, 'FixedStep', '0.01');
end
set_param(modelName, 'StopTime', stopTime);

%% Save
save_system(modelName);
fprintf('stateflowBuilder: Model "%s" saved.\n', modelName);

%% Build outputs
mdl = modelName;

% Meta
meta = struct();
meta.model_name = modelName;
meta.chart_path = chartPath;
meta.n_states = numel(spec.states);
meta.n_transitions = numel(spec.transitions);
meta.inputs = {inputNames.name};
meta.outputs = {outputNames.name};
meta.states = struct('name', {spec.states.name});
meta.fallback = false;
meta.traceability = struct();
meta.traceability.builder = 'stateflowBuilder';
meta.traceability.timestamp = datestr(now, 'yyyy-mm-dd HH:MM:SS');
if isfield(spec, 'description')
    meta.traceability.description = spec.description;
end

% Build standardized interface (for composeModel)
meta.interface = buildStateflowInterface(modelName, chartName, inputNames, outputNames);

% Info
info = struct();
info.elapsed_s = toc(tStart);
info.warnings = warnings;
info.n_states = numel(spec.states);
info.n_transitions = nTrans + nDefault;
info.chart_update = chartUpdate;
info.sample_time = sampleTime;
info.has_hierarchy = hasHierarchy;

if ~isempty(warnings)
    fprintf('  Warnings:\n');
    for w = 1:numel(warnings)
        fprintf('    %s\n', warnings{w});
    end
end

end

%% ===================================================================
%  LOCAL FUNCTIONS
%  ===================================================================

function sObj = createStateObj(parent, st)
%CREATESTATEOBJ Create a Stateflow.State with label from spec entry.
    sObj = Stateflow.State(parent);
    sObj.Name = st.name;

    % Build label string: Name\nentry: ...\nduring: ...\nexit: ...
    label = st.name;

    hasEntry = isfield(st, 'entry') && ~isempty(st.entry);
    hasDuring = isfield(st, 'during') && ~isempty(st.during);
    hasExit = isfield(st, 'exit') && ~isempty(st.exit);

    if hasEntry
        label = sprintf('%s\nentry: %s', label, st.entry);
    end
    if hasDuring
        label = sprintf('%s\nduring: %s', label, st.during);
    end
    if hasExit
        label = sprintf('%s\nexit: %s', label, st.exit);
    end

    sObj.LabelString = label;
end

function labelStr = buildTransitionLabel(tr)
%BUILDTRANSITIONLABEL Construct transition label from guard/action/event.
%   Format: event[guard]{action}
    parts = {};

    % Event trigger
    if isfield(tr, 'event') && ~isempty(tr.event)
        parts{end+1} = tr.event;
    end

    % Guard condition
    if isfield(tr, 'guard') && ~isempty(tr.guard)
        parts{end+1} = sprintf('[%s]', tr.guard);
    end

    % Transition action
    if isfield(tr, 'action') && ~isempty(tr.action)
        parts{end+1} = sprintf('{%s}', tr.action);
    end

    labelStr = strjoin(parts, '');
end

function dataSpecs = normalizeDataSpec(raw)
%NORMALIZEDATASPEC Convert inputs/outputs to uniform struct array.
%   Accepts: cell array of names, or struct array with .name/.type/.size/.initial
    if isempty(raw)
        dataSpecs = struct('name',{}, 'type',{}, 'size',{}, 'initial',{});
        return;
    end

    if iscell(raw)
        % Cell array of names
        dataSpecs = struct('name',{}, 'type',{}, 'size',{}, 'initial',{});
        for i = 1:numel(raw)
            dataSpecs(i).name = raw{i};
            dataSpecs(i).type = 'double';
            dataSpecs(i).size = '1';
            dataSpecs(i).initial = '0';
        end
    elseif isstruct(raw)
        dataSpecs = struct('name',{}, 'type',{}, 'size',{}, 'initial',{});
        for i = 1:numel(raw)
            dataSpecs(i).name = raw(i).name;
            if isfield(raw(i), 'type') && ~isempty(raw(i).type)
                dataSpecs(i).type = raw(i).type;
            else
                dataSpecs(i).type = 'double';
            end
            if isfield(raw(i), 'size') && ~isempty(raw(i).size)
                dataSpecs(i).size = raw(i).size;
            else
                dataSpecs(i).size = '1';
            end
            if isfield(raw(i), 'initial') && ~isempty(raw(i).initial)
                dataSpecs(i).initial = raw(i).initial;
            else
                dataSpecs(i).initial = '0';
            end
        end
    else
        dataSpecs = struct('name',{}, 'type',{}, 'size',{}, 'initial',{});
    end
end

function layoutStates(stateHandles, spec, hasHierarchy)
%LAYOUTSTATES Position states in a readable layout.
%   Uses a grid for flat machines, or nested positioning for hierarchical.

    nStates = double(stateHandles.Count);
    stateNames = stateHandles.keys();

    if ~hasHierarchy
        % Flat layout: arrange in a grid (prefer wide)
        nCols = ceil(sqrt(nStates * 1.5));  % wider than tall
        nRows = ceil(nStates / nCols);

        stateWidth = 140;
        stateHeight = 80;
        xSpacing = 200;
        ySpacing = 150;
        baseX = 80;
        baseY = 80;

        % Put initial state at top-left
        ordered = {};
        if isfield(spec, 'initial') && stateHandles.isKey(spec.initial)
            ordered{1} = spec.initial;
        end
        for i = 1:numel(stateNames)
            if ~ismember(stateNames{i}, ordered)
                ordered{end+1} = stateNames{i}; %#ok<AGROW>
            end
        end

        for i = 1:numel(ordered)
            if ~stateHandles.isKey(ordered{i}), continue; end
            sObj = stateHandles(ordered{i});
            col = mod(i-1, nCols);
            row = floor((i-1) / nCols);
            x = baseX + col * xSpacing;
            y = baseY + row * ySpacing;
            sObj.Position = [x, y, stateWidth, stateHeight];
        end
    else
        % Hierarchical: hierarchy is determined by POSITION CONTAINMENT.
        % Children must be positioned within the parent's bounding box
        % in CHART coordinates (not relative).
        stateWidth = 140;
        stateHeight = 80;
        childWidth = 120;
        childHeight = 60;
        childPadX = 30;
        childPadY = 60;  % leave room for parent label at top
        childSpacing = 20;

        % Identify top-level states and children
        topLevel = {};
        childrenMap = containers.Map();
        for i = 1:numel(spec.states)
            st = spec.states(i);
            if ~isfield(st, 'parent') || isempty(st.parent)
                topLevel{end+1} = st.name; %#ok<AGROW>
            else
                if ~childrenMap.isKey(st.parent)
                    childrenMap(st.parent) = {};
                end
                ch = childrenMap(st.parent);
                ch{end+1} = st.name; %#ok<AGROW>
                childrenMap(st.parent) = ch;
            end
        end

        % Order: initial state first among top-level
        if isfield(spec, 'initial') && ismember(spec.initial, topLevel)
            topLevel = [{spec.initial}, setdiff(topLevel, {spec.initial}, 'stable')];
        end

        % Position top-level states in a horizontal row
        x = 80;
        y = 80;
        for i = 1:numel(topLevel)
            name = topLevel{i};
            if ~stateHandles.isKey(name), continue; end
            sObj = stateHandles(name);

            if childrenMap.isKey(name)
                % Parent state: compute size from children
                nChild = numel(childrenMap(name));
                pw = 2*childPadX + nChild*(childWidth + childSpacing) - childSpacing;
                ph = childPadY + childHeight + childPadX;
                pw = max(pw, stateWidth);
                sObj.Position = [x, y, pw, ph];

                % Position children in CHART coordinates INSIDE parent box
                childNames = childrenMap(name);
                cx = x + childPadX;
                cy = y + childPadY;
                for ci = 1:numel(childNames)
                    if stateHandles.isKey(childNames{ci})
                        cObj = stateHandles(childNames{ci});
                        cObj.Position = [cx, cy, childWidth, childHeight];
                        cx = cx + childWidth + childSpacing;
                    end
                end
                x = x + pw + 60;
            else
                sObj.Position = [x, y, stateWidth, stateHeight];
                x = x + stateWidth + 60;
            end
        end
    end
end

function iface = buildStateflowInterface(modelName, chartName, inputSpecs, outputSpecs)
%BUILDSTATEFLOWINTERFACE Generate buildInterface-compatible struct.
    inputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, ...
        'domain',{}, 'port_id',{});
    for i = 1:numel(inputSpecs)
        inputPorts(i).name = inputSpecs(i).name;
        inputPorts(i).type = 'signal';
        inputPorts(i).unit = '';
        inputPorts(i).port_index = i;
        inputPorts(i).domain = '';
        inputPorts(i).port_id = '';
    end

    outputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, ...
        'domain',{}, 'port_id',{});
    for i = 1:numel(outputSpecs)
        outputPorts(i).name = outputSpecs(i).name;
        outputPorts(i).type = 'signal';
        outputPorts(i).unit = '';
        outputPorts(i).port_index = i;
        outputPorts(i).domain = '';
        outputPorts(i).port_id = '';
    end

    ports = struct();
    ports.inputs = inputPorts;
    ports.outputs = outputPorts;
    ports.conserving = struct('name',{}, 'domain',{}, 'port_id',{}, 'direction',{});

    iface = buildInterface(chartName, 'stateflowBuilder', modelName, ports);
end
