function [topMdl, result] = executePlan(plan, varargin)
%EXECUTEPLAN Top-level orchestrator for heterogeneous multi-builder models.
%
%   [topMdl, result] = executePlan(plan)
%   [topMdl, result] = executePlan(plan, Name, Value, ...)
%
%   Takes a system plan (struct describing components and wiring) and
%   automatically dispatches to the appropriate builders, builds each
%   component, extracts interfaces, then calls composeModel to wire
%   everything together.
%
%   This is the "System Plan Executor" — gap #4 in the xToSimV2 audit.
%   It enables fully autonomous heterogeneous builds (e.g., a car with
%   tire from blockset, battery from Simscape, lookup table for engine,
%   equations for body dynamics).
%
%   Input:
%     plan - struct with fields:
%       .name          - string, model name (e.g., 'full_vehicle')
%       .components    - struct array, one per component:
%           .name        - string, component logical name (e.g., 'Body')
%           .builder     - string: 'odeBuilder', 'simscapeBuilder',
%                          'blocksetBuilder', 'lookupTableBuilder',
%                          'odeBuilder_cps'
%           .spec        - builder-specific spec struct (see each builder)
%           .interface   - (optional) struct with:
%               .externalInputs  - cell of input names (for odeBuilder/cps)
%               .externalOutputs - cell of output names (for odeBuilder/cps)
%       .wiring        - struct array for composeModel:
%           .from_component - string
%           .from_port      - string
%           .to_component   - string
%           .to_port        - string
%           .type           - (optional) 'signal','conserving','auto'
%       .topInputs     - (optional) cell array of struct for TopInputs
%       .topOutputs    - (optional) cell array of struct for TopOutputs
%       .solver        - (optional) string, override solver
%       .stopTime      - (optional) string, simulation stop time
%       .busMode       - (optional) 'none','per_subsystem','grouped'
%       .validate      - (optional) logical, run post-composition check
%
%   Name-Value pairs:
%     'Strict'    - logical (default: true), fail on first builder error
%     'Verbose'   - logical (default: true), print progress
%     'DryRun'    - logical (default: false), validate plan without building
%     'Layout'    - logical (default: true), run layoutSignalFlow
%
%   Outputs:
%     topMdl  - string, name of composed model (loaded in Simulink)
%     result  - struct with:
%       .interfaces    - struct array of all component interfaces
%       .composeMeta   - output from composeModel
%       .buildLog      - struct array: .component, .builder, .status, .time, .error
%       .totalTime     - total execution time (seconds)
%       .warnings      - cell array of non-fatal issues
%       .success       - logical, overall success
%
%   Example:
%     plan.name = 'full_vehicle';
%     plan.components(1).name = 'Body';
%     plan.components(1).builder = 'odeBuilder';
%     plan.components(1).spec.equations = 'M \dot{v} = F_{tire} - b v';
%     plan.components(1).spec.params = struct('M',1500,'b',50);
%     plan.components(1).spec.ic = struct('v',0);
%     plan.components(1).interface.externalInputs = {'F_tire'};
%     plan.components(1).interface.externalOutputs = {'v'};
%
%     plan.components(2).name = 'Tire';
%     plan.components(2).builder = 'blocksetBuilder';
%     plan.components(2).spec.name = 'Tire';
%     plan.components(2).spec.library = 'vdynblks/Tires/Tire (Magic Formula)';
%     plan.components(2).spec.parameters = struct('FNOMIN',4000);
%
%     plan.wiring(1) = struct('from_component','Tire','from_port','Fy', ...
%         'to_component','Body','to_port','F_tire','type','signal');
%     plan.wiring(2) = struct('from_component','Body','from_port','v', ...
%         'to_component','Tire','to_port','slip_angle','type','signal');
%
%     [mdl, result] = executePlan(plan);
%
%   See also: composeModel, odeBuilder, simscapeBuilder, blocksetBuilder,
%             lookupTableBuilder, odeBuilder_cps, buildInterface

%% Parse inputs
p = inputParser;
p.addRequired('plan', @isstruct);
p.addParameter('Strict', true, @islogical);
p.addParameter('Verbose', true, @islogical);
p.addParameter('DryRun', false, @islogical);
p.addParameter('Layout', true, @islogical);
p.addParameter('Architecture', 'auto', @ischar);  % 'auto','on','off'
p.parse(plan, varargin{:});

strictMode = p.Results.Strict;
verbose = p.Results.Verbose;
dryRun = p.Results.DryRun;
doLayout = p.Results.Layout;
archMode = p.Results.Architecture;

tStart = tic;
topMdl = '';

%% Initialize result
result = struct();
result.interfaces = [];
result.composeMeta = struct();
result.buildLog = struct('component',{}, 'builder',{}, 'status',{}, 'time',{}, 'error',{});
result.totalTime = 0;
result.warnings = {};
result.success = false;
result.archModel = '';
result.archReport = struct();

%% Validate plan structure
if verbose, fprintf('\n=== executePlan: "%s" ===\n', plan.name); end

[valid, issues] = validatePlan(plan);
if ~valid
    for i = 1:numel(issues)
        fprintf('  ERROR: %s\n', issues{i});
    end
    if strictMode
        error('executePlan:invalidPlan', 'Plan validation failed (%d issues)', numel(issues));
    end
    result.warnings = [result.warnings, issues];
end

if dryRun
    fprintf('executePlan: DRY RUN — plan validated (%d components, %d wires)\n', ...
        numel(plan.components), numel(plan.wiring));
    result.success = valid;
    result.totalTime = toc(tStart);
    return;
end

%% Architecture generation (System Composer)
doArch = shouldGenerateArchitecture(plan, archMode);
if doArch
    if verbose, fprintf('\n--- Architecture Model ---\n'); end
    try
        archMdlObj = generateArchitecture(plan, 'Open', true, 'Position', true);
        result.archModel = archMdlObj.Name;
        if verbose
            fprintf('  Architecture model: %s (open for review)\n', archMdlObj.Name);
        end
    catch ME
        result.warnings{end+1} = sprintf('Architecture generation failed: %s', ME.message);
        if verbose, fprintf('  WARNING: %s\n', ME.message); end
    end
end

%% Phase 1: Build each component
nComp = numel(plan.components);
interfaces = struct('name',{}, 'builder',{}, 'model',{}, 'inputs',{}, ...
    'outputs',{}, 'conserving',{}, 'timestamp',{});

if verbose, fprintf('\n--- Phase 1: Building %d component(s) ---\n', nComp); end

for ci = 1:nComp
    comp = plan.components(ci);
    logEntry = struct('component', comp.name, 'builder', comp.builder, ...
        'status', 'pending', 'time', 0, 'error', '');
    tComp = tic;

    if verbose, fprintf('\n[%d/%d] Building "%s" with %s...\n', ci, nComp, comp.name, comp.builder); end

    try
        iface = buildComponent(comp, plan.name, verbose);
        logEntry.status = 'success';
        logEntry.time = toc(tComp);
        interfaces(end+1) = iface; %#ok<AGROW>

        if verbose
            fprintf('  OK: %d inputs, %d outputs, %d conserving (%.1fs)\n', ...
                numel(iface.inputs), numel(iface.outputs), numel(iface.conserving), logEntry.time);
        end

    catch ME
        logEntry.status = 'failed';
        logEntry.time = toc(tComp);
        logEntry.error = ME.message;

        if strictMode
            result.buildLog(end+1) = logEntry;
            result.totalTime = toc(tStart);
            error('executePlan:buildFailed', 'Component "%s" failed: %s', comp.name, ME.message);
        else
            fprintf('  FAILED: %s\n', ME.message);
            result.warnings{end+1} = sprintf('Component "%s" build failed: %s', comp.name, ME.message);
        end
    end

    result.buildLog(end+1) = logEntry;
end

% Check we have enough components to compose
nBuilt = sum(strcmp({result.buildLog.status}, 'success'));
if nBuilt < 2
    fprintf('executePlan: Only %d component(s) built successfully — cannot compose\n', nBuilt);
    result.interfaces = interfaces;
    result.totalTime = toc(tStart);
    return;
end

%% Phase 2: Compose model
if verbose, fprintf('\n--- Phase 2: Composing "%s" (%d components, %d wires) ---\n', ...
        plan.name, nBuilt, numel(plan.wiring)); end

% Build compose options
composeOpts = {};
if isfield(plan, 'solver') && ~isempty(plan.solver)
    composeOpts = [composeOpts, {'Solver', plan.solver}];
end
if isfield(plan, 'stopTime') && ~isempty(plan.stopTime)
    composeOpts = [composeOpts, {'StopTime', plan.stopTime}];
end
if isfield(plan, 'topInputs') && ~isempty(plan.topInputs)
    composeOpts = [composeOpts, {'TopInputs', plan.topInputs}];
end
if isfield(plan, 'topOutputs') && ~isempty(plan.topOutputs)
    composeOpts = [composeOpts, {'TopOutputs', plan.topOutputs}];
end
if isfield(plan, 'busMode') && ~isempty(plan.busMode)
    composeOpts = [composeOpts, {'BusMode', plan.busMode}];
end
composeOpts = [composeOpts, {'Layout', doLayout}];

try
    [topMdl, composeMeta] = composeModel(interfaces, plan.wiring, plan.name, composeOpts{:});
    result.composeMeta = composeMeta;

    if verbose
        fprintf('  Composed: %d connections, %d converters\n', ...
            composeMeta.n_connections, composeMeta.n_converters);
        if ~isempty(composeMeta.warnings)
            for w = 1:numel(composeMeta.warnings)
                fprintf('  WARNING: %s\n', composeMeta.warnings{w});
            end
        end
    end

catch ME
    result.totalTime = toc(tStart);
    error('executePlan:composeFailed', 'Composition failed: %s', ME.message);
end

%% Phase 3: Post-composition validation (optional)
doValidate = true;
if isfield(plan, 'validate')
    doValidate = plan.validate;
end

if doValidate
    if verbose, fprintf('\n--- Phase 3: Post-composition check ---\n'); end
    try
        % Verify all connections are satisfied
        verifyConnections(topMdl);
        if verbose, fprintf('  verifyConnections: PASS\n'); end
    catch ME
        result.warnings{end+1} = sprintf('verifyConnections: %s', ME.message);
        if verbose, fprintf('  verifyConnections: WARNING — %s\n', ME.message); end
    end

    % Smoke test: update diagram
    try
        eval(sprintf('%s([], [], [], ''compile'');', topMdl));
        eval(sprintf('%s([], [], [], ''term'');', topMdl));
        if verbose, fprintf('  Compile check: PASS\n'); end
    catch ME
        % Try simpler approach
        try
            set_param(topMdl, 'SimulationCommand', 'update');
            if verbose, fprintf('  Update diagram: PASS\n'); end
        catch ME2
            result.warnings{end+1} = sprintf('Compile check: %s', ME2.message);
            if verbose, fprintf('  Compile check: WARNING — %s\n', ME2.message); end
        end
    end
end

%% Architecture verification (post-build)
if doArch && ~isempty(result.archModel)
    if verbose, fprintf('\n--- Architecture Verification ---\n'); end
    try
        [archPass, archReport] = verifyArchitecture(topMdl, result.archModel);
        result.archReport = archReport;
        if ~archPass
            result.warnings{end+1} = sprintf('Architecture conformance: %s', archReport.summary);
        end
    catch ME
        result.warnings{end+1} = sprintf('Architecture verification failed: %s', ME.message);
        if verbose, fprintf('  WARNING: %s\n', ME.message); end
    end
end

%% Finalize
result.interfaces = interfaces;
result.totalTime = toc(tStart);
result.success = true;

if verbose
    fprintf('\n=== executePlan complete: "%s" (%.1fs) ===\n', plan.name, result.totalTime);
    fprintf('  Components: %d/%d built\n', nBuilt, nComp);
    fprintf('  Connections: %d wired\n', numel(plan.wiring));
    if ~isempty(result.archModel)
        fprintf('  Architecture: %s\n', result.archModel);
    end
    if ~isempty(result.warnings)
        fprintf('  Warnings: %d\n', numel(result.warnings));
    end
    fprintf('\n');
end

end

%% ===================================================================
%  LOCAL FUNCTIONS
%  ===================================================================

%% ===== validatePlan: Check plan structure before building =====
function [valid, issues] = validatePlan(plan)
    issues = {};

    % Required fields
    if ~isfield(plan, 'name') || isempty(plan.name)
        issues{end+1} = 'plan.name is required';
    end
    if ~isfield(plan, 'components') || isempty(plan.components)
        issues{end+1} = 'plan.components is required (non-empty)';
    end
    if ~isfield(plan, 'wiring')
        issues{end+1} = 'plan.wiring is required (can be empty struct array)';
    end

    if ~isfield(plan, 'components'), valid = false; return; end

    % Validate each component
    compNames = {};
    validBuilders = {'odeBuilder','simscapeBuilder','blocksetBuilder', ...
        'lookupTableBuilder','odeBuilder_cps','stateflowBuilder','simeventsBuilder'};

    for ci = 1:numel(plan.components)
        comp = plan.components(ci);
        prefix = sprintf('components(%d)', ci);

        if ~isfield(comp, 'name') || isempty(comp.name)
            issues{end+1} = sprintf('%s: .name is required', prefix); %#ok<AGROW>
        else
            if ismember(comp.name, compNames)
                issues{end+1} = sprintf('%s: duplicate name "%s"', prefix, comp.name); %#ok<AGROW>
            end
            compNames{end+1} = comp.name; %#ok<AGROW>
        end

        if ~isfield(comp, 'builder') || isempty(comp.builder)
            issues{end+1} = sprintf('%s: .builder is required', prefix); %#ok<AGROW>
        elseif ~ismember(comp.builder, validBuilders)
            issues{end+1} = sprintf('%s: unknown builder "%s"', prefix, comp.builder); %#ok<AGROW>
        end

        if ~isfield(comp, 'spec') || isempty(comp.spec)
            issues{end+1} = sprintf('%s: .spec is required', prefix); %#ok<AGROW>
        end
    end

    % Validate wiring references
    if isfield(plan, 'wiring') && ~isempty(plan.wiring)
        for wi = 1:numel(plan.wiring)
            w = plan.wiring(wi);
            prefix = sprintf('wiring(%d)', wi);
            if isfield(w, 'from_component') && ~ismember(w.from_component, compNames)
                issues{end+1} = sprintf('%s: from_component "%s" not in components', prefix, w.from_component); %#ok<AGROW>
            end
            if isfield(w, 'to_component') && ~ismember(w.to_component, compNames)
                issues{end+1} = sprintf('%s: to_component "%s" not in components', prefix, w.to_component); %#ok<AGROW>
            end
        end
    end

    valid = isempty(issues);
end

%% ===== buildComponent: Dispatch to appropriate builder =====
function iface = buildComponent(comp, systemName, verbose)
%BUILDCOMPONENT Build a single component and return its interface.
%
%   Dispatches to the correct builder based on comp.builder, then extracts
%   the interface using the appropriate buildXxxInterface wrapper.

    switch comp.builder
        case 'odeBuilder'
            iface = buildWithOdeBuilder(comp, verbose);

        case 'odeBuilder_cps'
            iface = buildWithCpsBuilder(comp, verbose);

        case 'simscapeBuilder'
            iface = buildWithSimscapeBuilder(comp, verbose);

        case 'blocksetBuilder'
            iface = buildWithBlocksetBuilder(comp, systemName, verbose);

        case 'lookupTableBuilder'
            iface = buildWithLookupTableBuilder(comp, systemName, verbose);

        case 'stateflowBuilder'
            iface = buildWithStateflowBuilder(comp, verbose);

        case 'simeventsBuilder'
            iface = buildWithSimeventsBuilder(comp, verbose);

        otherwise
            error('executePlan:unknownBuilder', 'Unknown builder: %s', comp.builder);
    end
end

%% ===== odeBuilder dispatch =====
function iface = buildWithOdeBuilder(comp, verbose)
    spec = comp.spec;

    % Required: equations string
    if isfield(spec, 'equations')
        eqStr = spec.equations;
    elseif isfield(spec, 'eqStr')
        eqStr = spec.eqStr;
    else
        error('executePlan:missingField', 'odeBuilder spec needs .equations or .eqStr');
    end

    % Model name: use component name (lowercase, sanitized)
    mdlName = matlab.lang.makeValidName(lower(comp.name));
    % Avoid shadowing MATLAB built-ins by appending '_mdl' if needed
    if ~isempty(which(mdlName)) && ~bdIsLoaded(mdlName)
        mdlName = [mdlName '_mdl'];
    end

    % Build odeBuilder opts
    opts = {};
    if isfield(spec, 'params') && ~isempty(spec.params)
        opts = [opts, {'Params', spec.params}];
    end
    if isfield(spec, 'ic') && ~isempty(spec.ic)
        opts = [opts, {'IC', spec.ic}];
    end
    if isfield(spec, 'logging')
        opts = [opts, {'Logging', spec.logging}];
    else
        opts = [opts, {'Logging', true}];
    end
    if isfield(spec, 'arrange')
        opts = [opts, {'Arrange', spec.arrange}];
    else
        opts = [opts, {'Arrange', true}];
    end

    % Close existing model if open
    if bdIsLoaded(mdlName)
        close_system(mdlName, 0);
    end

    % Call odeBuilder
    [~, ~, ~, ~] = odeBuilder(eqStr, mdlName, opts{:});

    % Extract interface
    ifaceOpts = {};
    if isfield(comp, 'interface')
        if isfield(comp.interface, 'externalInputs')
            ifaceOpts = [ifaceOpts, {'ExternalInputs', comp.interface.externalInputs}];
        end
        if isfield(comp.interface, 'externalOutputs')
            ifaceOpts = [ifaceOpts, {'ExternalOutputs', comp.interface.externalOutputs}];
        end
    end

    iface = buildOdeInterface(mdlName, comp.name, ifaceOpts{:});
end

%% ===== odeBuilder_cps dispatch =====
function iface = buildWithCpsBuilder(comp, verbose)
    spec = comp.spec;

    % Required: modes, transitions, params, outputs
    if ~isfield(spec, 'modes')
        error('executePlan:missingField', 'odeBuilder_cps spec needs .modes');
    end
    if ~isfield(spec, 'transitions')
        error('executePlan:missingField', 'odeBuilder_cps spec needs .transitions');
    end

    mdlName = matlab.lang.makeValidName(lower(comp.name));
    if ~isempty(which(mdlName)) && ~bdIsLoaded(mdlName)
        mdlName = [mdlName '_mdl'];
    end

    % Build CPS options
    cpsOpts = struct();
    if isfield(spec, 'inputs')
        cpsOpts.inputs = spec.inputs;
    end

    % Outputs (cell array of state names to expose)
    outputs = {};
    if isfield(spec, 'outputs')
        outputs = spec.outputs;
    end

    % Close existing model if open
    if bdIsLoaded(mdlName)
        close_system(mdlName, 0);
    end

    % Call odeBuilder_cps
    params = struct();
    if isfield(spec, 'params'), params = spec.params; end

    [~, ~] = odeBuilder_cps(spec.modes, spec.transitions, params, outputs, mdlName, cpsOpts);

    % Extract interface
    ifaceOpts = {};
    if isfield(comp, 'interface')
        if isfield(comp.interface, 'externalInputs')
            ifaceOpts = [ifaceOpts, {'ExternalInputs', comp.interface.externalInputs}];
        end
        if isfield(comp.interface, 'externalOutputs')
            ifaceOpts = [ifaceOpts, {'ExternalOutputs', comp.interface.externalOutputs}];
        end
    end

    iface = buildCpsInterface(mdlName, comp.name, ifaceOpts{:});
end

%% ===== simscapeBuilder dispatch =====
function iface = buildWithSimscapeBuilder(comp, verbose)
    spec = comp.spec;

    % Ensure spec has the component name
    if ~isfield(spec, 'name') || isempty(spec.name)
        spec.name = comp.name;
    end

    mdlName = matlab.lang.makeValidName(lower(comp.name));
    if ~isempty(which(mdlName)) && ~bdIsLoaded(mdlName)
        mdlName = [mdlName '_mdl'];
    end

    % Close existing model if open
    if bdIsLoaded(mdlName)
        close_system(mdlName, 0);
    end

    % simscapeBuilder options
    builderOpts = {'Embeddable', true};  % Always embeddable for composition
    if isfield(spec, 'exposePorts')
        builderOpts = [builderOpts, {'ExposePorts', spec.exposePorts}];
    end

    % Call simscapeBuilder
    [~, ~, info] = simscapeBuilder(spec, mdlName, builderOpts{:});

    % simscapeBuilder already returns interface in info.interface
    if isfield(info, 'interface') && ~isempty(info.interface)
        iface = info.interface;
    else
        % Fallback: build interface from model introspection
        iface = buildSimscapeInterfaceFallback(mdlName, comp.name);
    end
end

%% ===== blocksetBuilder dispatch =====
function iface = buildWithBlocksetBuilder(comp, systemName, verbose)
    spec = comp.spec;

    % Ensure spec has name
    if ~isfield(spec, 'name') || isempty(spec.name)
        spec.name = comp.name;
    end

    % blocksetBuilder needs a target model. Create temp model.
    mdlName = matlab.lang.makeValidName(lower(comp.name));
    if ~isempty(which(mdlName)) && ~bdIsLoaded(mdlName)
        mdlName = [mdlName '_mdl'];
    end
    if bdIsLoaded(mdlName)
        close_system(mdlName, 0);
    end
    new_system(mdlName);
    open_system(mdlName);

    % Call blocksetBuilder
    [blkPath, meta, ~] = blocksetBuilder(spec, mdlName);

    % Build interface from meta
    inputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, 'domain',{}, 'port_id',{});
    if isfield(meta, 'input_ports')
        for i = 1:numel(meta.input_ports)
            inputPorts(i).name = meta.input_ports(i).name;
            inputPorts(i).type = 'signal';
            inputPorts(i).unit = '';
            inputPorts(i).port_index = meta.input_ports(i).index;
            inputPorts(i).domain = '';
            inputPorts(i).port_id = '';
        end
    end

    outputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, 'domain',{}, 'port_id',{});
    if isfield(meta, 'output_ports')
        for i = 1:numel(meta.output_ports)
            outputPorts(i).name = meta.output_ports(i).name;
            outputPorts(i).type = 'signal';
            outputPorts(i).unit = '';
            outputPorts(i).port_index = meta.output_ports(i).index;
            outputPorts(i).domain = '';
            outputPorts(i).port_id = '';
        end
    end

    % Check for conserving (LConn/RConn) ports
    conserving = struct('name',{}, 'domain',{}, 'port_id',{}, 'direction',{});
    try
        ph = get_param(blkPath, 'PortHandles');
        if isfield(ph, 'LConn')
            for i = 1:numel(ph.LConn)
                conserving(end+1).name = sprintf('LConn%d', i); %#ok<AGROW>
                conserving(end).domain = '';
                conserving(end).port_id = sprintf('LConn%d', i);
                conserving(end).direction = 'bidirectional';
            end
        end
        if isfield(ph, 'RConn')
            for i = 1:numel(ph.RConn)
                conserving(end+1).name = sprintf('RConn%d', i); %#ok<AGROW>
                conserving(end).domain = '';
                conserving(end).port_id = sprintf('RConn%d', i);
                conserving(end).direction = 'bidirectional';
            end
        end
    catch
    end

    ports = struct('inputs', inputPorts, 'outputs', outputPorts, 'conserving', conserving);
    iface = buildInterface(comp.name, 'blocksetBuilder', mdlName, ports);
end

%% ===== lookupTableBuilder dispatch =====
function iface = buildWithLookupTableBuilder(comp, systemName, verbose)
    spec = comp.spec;

    % Ensure spec has name
    if ~isfield(spec, 'name') || isempty(spec.name)
        spec.name = comp.name;
    end

    % lookupTableBuilder needs a target model
    mdlName = matlab.lang.makeValidName(lower(comp.name));
    if ~isempty(which(mdlName)) && ~bdIsLoaded(mdlName)
        mdlName = [mdlName '_mdl'];
    end
    if bdIsLoaded(mdlName)
        close_system(mdlName, 0);
    end
    new_system(mdlName);
    open_system(mdlName);

    % Call lookupTableBuilder
    [blkPath, meta, ~] = lookupTableBuilder(spec, mdlName);

    % Build interface from meta
    inputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, 'domain',{}, 'port_id',{});
    if isfield(meta, 'input_ports')
        for i = 1:numel(meta.input_ports)
            inputPorts(i).name = meta.input_ports(i).name;
            inputPorts(i).type = 'signal';
            inputPorts(i).unit = '';
            inputPorts(i).port_index = meta.input_ports(i).index;
            inputPorts(i).domain = '';
            inputPorts(i).port_id = '';
        end
    end

    outputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, 'domain',{}, 'port_id',{});
    if isfield(meta, 'output_ports')
        for i = 1:numel(meta.output_ports)
            outputPorts(i).name = meta.output_ports(i).name;
            outputPorts(i).type = 'signal';
            outputPorts(i).unit = '';
            outputPorts(i).port_index = meta.output_ports(i).index;
            outputPorts(i).domain = '';
            outputPorts(i).port_id = '';
        end
    end

    ports = struct('inputs', inputPorts, 'outputs', outputPorts, ...
        'conserving', struct('name',{}, 'domain',{}, 'port_id',{}, 'direction',{}));
    iface = buildInterface(comp.name, 'lookupTableBuilder', mdlName, ports);
end

%% ===== simeventsBuilder dispatch =====
function iface = buildWithSimeventsBuilder(comp, verbose)
    spec = comp.spec;

    % Model name
    mdlName = matlab.lang.makeValidName(lower(comp.name));
    if ~isempty(which(mdlName)) && ~bdIsLoaded(mdlName)
        mdlName = [mdlName '_mdl'];
    end
    if bdIsLoaded(mdlName)
        close_system(mdlName, 0);
    end

    % Build options
    opts = {};
    if isfield(spec, 'stop_time')
        opts = [opts, {'StopTime', spec.stop_time}];
    end

    % Call simeventsBuilder
    [~, meta, ~] = simeventsBuilder(spec, mdlName, opts{:});

    % Return interface from meta
    iface = meta.interface;
end

%% ===== stateflowBuilder dispatch =====
function iface = buildWithStateflowBuilder(comp, verbose)
    spec = comp.spec;

    % Model name
    mdlName = matlab.lang.makeValidName(lower(comp.name));
    if ~isempty(which(mdlName)) && ~bdIsLoaded(mdlName)
        mdlName = [mdlName '_mdl'];
    end
    if bdIsLoaded(mdlName)
        close_system(mdlName, 0);
    end

    % Build options
    opts = {};
    if isfield(spec, 'sample_time')
        opts = [opts, {'SampleTime', spec.sample_time}];
    end

    % Call stateflowBuilder
    [~, meta, ~] = stateflowBuilder(spec, mdlName, opts{:});

    % Return interface from meta (stateflowBuilder already builds it)
    iface = meta.interface;
end

%% ===== Fallback: build Simscape interface from model =====
function iface = buildSimscapeInterfaceFallback(mdlName, compName)
    % Discover ports from the model when simscapeBuilder doesn't return interface
    inBlks = find_system(mdlName, 'SearchDepth', 1, 'BlockType', 'Inport');
    outBlks = find_system(mdlName, 'SearchDepth', 1, 'BlockType', 'Outport');

    inputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, 'domain',{}, 'port_id',{});
    for i = 1:numel(inBlks)
        inputPorts(i).name = get_param(inBlks{i}, 'Name');
        inputPorts(i).type = 'signal';
        inputPorts(i).unit = '';
        inputPorts(i).port_index = str2double(get_param(inBlks{i}, 'Port'));
        inputPorts(i).domain = '';
        inputPorts(i).port_id = '';
    end

    outputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, 'domain',{}, 'port_id',{});
    for i = 1:numel(outBlks)
        outputPorts(i).name = get_param(outBlks{i}, 'Name');
        outputPorts(i).type = 'signal';
        outputPorts(i).unit = '';
        outputPorts(i).port_index = str2double(get_param(outBlks{i}, 'Port'));
        outputPorts(i).domain = '';
        outputPorts(i).port_id = '';
    end

    % Check for Connection Ports (conserving)
    connPorts = find_system(mdlName, 'SearchDepth', 1, 'BlockType', 'PMIOPort');
    conserving = struct('name',{}, 'domain',{}, 'port_id',{}, 'direction',{});
    for i = 1:numel(connPorts)
        conserving(i).name = get_param(connPorts{i}, 'Name');
        conserving(i).domain = '';
        conserving(i).port_id = sprintf('LConn%d', i);
        conserving(i).direction = 'bidirectional';
    end

    ports = struct('inputs', inputPorts, 'outputs', outputPorts, 'conserving', conserving);
    iface = buildInterface(compName, 'simscapeBuilder', mdlName, ports);
end

%% ===== shouldGenerateArchitecture: Decide based on mode + plan =====
function doArch = shouldGenerateArchitecture(plan, mode)
%SHOULDGENERATEARCHITECTURE Decide whether to create System Composer model.
%   'on'   — always
%   'off'  — never
%   'auto' — if 4+ components, or cross-domain wiring, or hierarchy specified
    switch mode
        case 'on'
            doArch = true;
        case 'off'
            doArch = false;
        case 'auto'
            nComp = numel(plan.components);

            % Threshold: 4+ components
            if nComp >= 4
                doArch = true;
                return;
            end

            % Cross-domain wiring present
            if isfield(plan, 'wiring')
                for wi = 1:numel(plan.wiring)
                    if isfield(plan.wiring(wi), 'type')
                        t = plan.wiring(wi).type;
                        if contains(t, {'conserving', 'signal_to_conserving', 'conserving_to_signal'})
                            doArch = true;
                            return;
                        end
                    end
                end
            end

            % Hierarchy specified
            if isfield(plan, 'hierarchy') && ~isempty(plan.hierarchy)
                doArch = true;
                return;
            end

            % Multiple builder types used
            builders = {};
            for ci = 1:nComp
                builders{end+1} = plan.components(ci).builder; %#ok<AGROW>
            end
            if numel(unique(builders)) >= 3
                doArch = true;
                return;
            end

            doArch = false;
        otherwise
            doArch = false;
    end
end
