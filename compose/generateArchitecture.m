function archMdl = generateArchitecture(plan, varargin)
%GENERATEARCHITECTURE Create a System Composer architecture model from a plan.
%
%   archMdl = generateArchitecture(plan)
%   archMdl = generateArchitecture(plan, 'Open', true)
%
%   Converts an executePlan-format plan struct into a System Composer
%   architecture model with:
%     - One component per plan.components entry
%     - Stereotypes applied per builder type (from xToSimV2 profile)
%     - Typed ports (inputs/outputs) on each component
%     - Connectors matching plan.wiring
%     - Hierarchy grouping if plan.hierarchy is specified
%
%   This is the "design review" artifact: the user sees the system
%   architecture visually before committing to a multi-minute build.
%
%   Input:
%     plan - struct (same format as executePlan input):
%       .name          - model name
%       .components    - struct array with .name, .builder, .spec, .interface
%       .wiring        - struct array with .from_component, .from_port, etc.
%       .hierarchy     - (optional) struct with .subsystems (grouping)
%
%   Name-Value pairs:
%     'Open'       - logical (default: true), open model in editor
%     'Position'   - logical (default: true), auto-position components
%
%   Output:
%     archMdl - systemcomposer.arch.Model object
%
%   Example:
%     plan = struct('name','my_system', 'components',comps, 'wiring',wires);
%     archMdl = generateArchitecture(plan);
%     % User reviews the architecture in System Composer editor
%     % Then: [topMdl, result] = executePlan(plan);
%
%   See also: executePlan, verifyArchitecture, createXToSimProfile

%% Parse inputs
p = inputParser;
p.addRequired('plan', @isstruct);
p.addParameter('Open', true, @islogical);
p.addParameter('Position', true, @islogical);
p.parse(plan, varargin{:});

doOpen = p.Results.Open;
doPosition = p.Results.Position;

%% Ensure profile is loaded
prof = createXToSimProfile();

%% Create architecture model
archName = [plan.name '_arch'];

% Idempotency: close and delete if already exists (from prior run)
try
    existingMdl = systemcomposer.loadModel(archName);
    close(existingMdl);
catch
end
if bdIsLoaded(archName)
    close_system(archName, 0);
end
% Remove stale .slx to prevent createModel from erroring on existing file
archFile = which([archName '.slx']);
if ~isempty(archFile)
    delete(archFile);
    fprintf('generateArchitecture: Removed stale %s (idempotent recreate)\n', archFile);
end

archMdl = systemcomposer.createModel(archName, 'Architecture');
arch = archMdl.Architecture;
applyProfile(arch, 'xToSimV2');

fprintf('generateArchitecture: Creating "%s" (%d components, %d wires)\n', ...
    archName, numel(plan.components), numel(plan.wiring));

%% Add components with ports and stereotypes
compHandles = containers.Map();  % name -> component handle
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

    % Add ports from interface spec or from spec fields
    [inputNames, outputNames] = extractPortNames(comp);
    compArch = scComp.OwnedArchitecture;

    for pi = 1:numel(inputNames)
        addPort(compArch, inputNames{pi}, 'in');
    end
    for po = 1:numel(outputNames)
        addPort(compArch, outputNames{po}, 'out');
    end

    fprintf('  [%d/%d] %s «%s» — %d in, %d out\n', ci, nComp, comp.name, ...
        stereotypeName, numel(inputNames), numel(outputNames));
end

%% Add connectors from wiring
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

%% Hierarchy grouping (optional)
if isfield(plan, 'hierarchy') && ~isempty(plan.hierarchy)
    if isfield(plan.hierarchy, 'subsystems')
        for si = 1:numel(plan.hierarchy.subsystems)
            grp = plan.hierarchy.subsystems(si);
            % Create a subsystem component and move children into it
            % System Composer supports this via createArchitectureSubsystem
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

%% Position components (simple grid layout)
if doPosition
    positionComponents(arch, nComp);
end

%% Save and open
save(archMdl);

if doOpen
    open(archMdl);
end

fprintf('generateArchitecture: Done. %d connectors wired, %d failed.\n', nWired, nFailed);

end

%% ===================================================================
%  LOCAL FUNCTIONS
%  ===================================================================

function stereotypeName = builderToStereotype(builder)
%BUILDERTOSTEREOTYPE Map builder string to stereotype name.
    switch builder
        case 'odeBuilder',          stereotypeName = 'OdeComponent';
        case 'odeBuilder_cps',      stereotypeName = 'CpsComponent';
        case 'simscapeBuilder',     stereotypeName = 'SimscapeComponent';
        case 'blocksetBuilder',     stereotypeName = 'BlocksetComponent';
        case 'lookupTableBuilder',  stereotypeName = 'LookupComponent';
        case 'stateflowBuilder',    stereotypeName = 'CpsComponent';  % reuse CPS stereotype for FSMs
        case 'simeventsBuilder',    stereotypeName = 'BlocksetComponent';  % reuse Blockset for DES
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
            if isfield(comp.spec, 'components') && isstruct(comp.spec.components)
                % Extract node names from port specs
                nodes = {};
                for c = 1:numel(comp.spec.components)
                    if isfield(comp.spec.components(c), 'ports')
                        pf = fieldnames(comp.spec.components(c).ports);
                        for pfi = 1:numel(pf)
                            nodes{end+1} = comp.spec.components(c).ports.(pf{pfi}); %#ok<AGROW>
                        end
                    end
                end
                nodes = unique(nodes);
                setProperty(scComp, [prefix 'topology_nodes'], strjoin(nodes, ', '));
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
            if isfield(comp.spec, 'data_source')
                setProperty(scComp, [prefix 'data_source'], comp.spec.data_source);
            end
    end
end

function [inputNames, outputNames] = extractPortNames(comp)
%EXTRACTPORTNAMES Get input/output port names from component spec.
%   Accepts multiple conventions so the LLM uses ONE interface format:
%     1. buildInterface struct array: comp.interface.inputs(i).name (preferred)
%     2. Legacy cell array: comp.interface.externalInputs (backwards-compat)
%     3. Spec fields: comp.spec.inputNames, comp.spec.outputNames
%     4. IC-derived: fieldnames(comp.spec.ic) as outputs (odeBuilder)
    inputNames = {};
    outputNames = {};

    if isfield(comp, 'interface') && ~isempty(comp.interface)
        iface = comp.interface;

        % Format 1: buildInterface struct array (.inputs/.outputs with .name field)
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

        % Format 2: legacy cell arrays (externalInputs/externalOutputs)
        if isempty(inputNames) && isfield(iface, 'externalInputs')
            inputNames = iface.externalInputs;
        end
        if isempty(outputNames) && isfield(iface, 'externalOutputs')
            outputNames = iface.externalOutputs;
        end
    end

    % Format 3: from spec fields (fallback)
    if isempty(inputNames) && isfield(comp, 'spec')
        if isfield(comp.spec, 'inputNames')
            inputNames = comp.spec.inputNames;
        end
    end
    if isempty(outputNames) && isfield(comp, 'spec')
        if isfield(comp.spec, 'outputName')
            outputNames = {comp.spec.outputName};
        end
        if isempty(outputNames) && isfield(comp.spec, 'outputNames')
            outputNames = comp.spec.outputNames;
        end
    end

    % Format 4: from IC (states become outputs for ODE builders)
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
        % Port doesn't exist — create it
        try
            compArch = scComp.OwnedArchitecture;
            newPort = addPort(compArch, portName, direction);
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
