function iface = buildOdeInterface(mdl, componentName, varargin)
%BUILDODEINTERFACE Generate a standardized interface from an odeBuilder model.
%
%   iface = buildOdeInterface(mdl, componentName)
%   iface = buildOdeInterface(mdl, componentName, 'ExternalInputs', {'F','T_load'})
%
%   Introspects an odeBuilder-built model to discover its signal inputs
%   and outputs, then calls buildInterface to produce the standard port
%   contract for composeModel.
%
%   This is a post-build wrapper: call it AFTER odeBuilder has finished.
%   odeBuilder's native output is [c, m, cellEq, info], which is optimized
%   for createHierarchy. This function bridges to the composeModel world.
%
%   Inputs:
%     mdl           - string, name of the odeBuilder model (must be loaded)
%     componentName - string, logical name for this component in composition
%                     (e.g., 'VehicleBody', 'MotorPlant')
%
%   Name-Value pairs:
%     'ExternalInputs' - cell array of variable names that should be treated
%                        as dynamic inputs from other components (default: {}).
%                        These are variables that odeBuilder created as Constant
%                        blocks but which in composition will be driven by other
%                        subsystems (forces, torques, voltages, etc.).
%                        The LLM decides which are external based on physics.
%     'ExternalOutputs' - cell array of state/algebraic variable names to
%                         expose as outputs (default: all states + all outports).
%                         Use this to expose only specific signals.
%
%   Output:
%     iface - standardized interface struct (from buildInterface):
%       .name       - componentName
%       .builder    - 'odeBuilder'
%       .model      - mdl
%       .inputs     - struct array of signal inputs
%       .outputs    - struct array of signal outputs
%       .conserving - empty (odeBuilder produces signal-domain models only)
%       .timestamp  - creation time
%
%   Notes:
%     - Existing Inport blocks are always included as inputs
%     - ExternalInputs identifies Constant blocks that will become Inports
%       during composition (composeModel replaces Constant -> Inport + wire)
%     - Outputs include: (1) explicit Outport blocks (algebraic vars), and
%       (2) Integrator blocks (state variables)
%     - The output list represents what the model CAN expose after
%       createHierarchy wraps it in a subsystem
%
%   Example:
%     [c, m, cellEq, info] = odeBuilder(eqStr, 'my_plant', 'Params', p, 'IC', ic);
%     iface = buildOdeInterface('my_plant', 'PlantDynamics', ...
%         'ExternalInputs', {'F', 'T_load'});
%     % iface.inputs  = [struct('name','F','port_index',1,...),
%     %                  struct('name','T_load','port_index',2,...)]
%     % iface.outputs = [struct('name','x','port_index',1,...),
%     %                  struct('name','v','port_index',2,...)]
%
%   See also: odeBuilder, buildInterface, composeModel, createHierarchy

%% Parse inputs
p = inputParser;
p.addRequired('mdl', @ischar);
p.addRequired('componentName', @ischar);
p.addParameter('ExternalInputs', {}, @iscell);
p.addParameter('ExternalOutputs', {}, @iscell);
p.parse(mdl, componentName, varargin{:});

extInputs = p.Results.ExternalInputs;
extOutputs = p.Results.ExternalOutputs;

%% Validate
assert(bdIsLoaded(mdl), 'buildOdeInterface:notLoaded', 'Model "%s" is not loaded', mdl);

%% Discover existing Inport blocks (inputs to the model)
inportBlks = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Inport');
nExistingInputs = numel(inportBlks);

inputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, 'domain',{}, 'port_id',{});
idx = 0;
for i = 1:nExistingInputs
    blkName = get_param(inportBlks{i}, 'Name');
    portNum = str2double(get_param(inportBlks{i}, 'Port'));
    idx = idx + 1;
    inputPorts(idx).name = blkName;
    inputPorts(idx).type = 'signal';
    inputPorts(idx).unit = '';
    inputPorts(idx).port_index = portNum;
    inputPorts(idx).domain = '';
    inputPorts(idx).port_id = '';
end

%% Add ExternalInputs (Constant blocks that will become dynamic inputs)
% These are variables like 'F', 'T_load' that odeBuilder made as Constant
% blocks but which will be driven by other components in composition.
for i = 1:numel(extInputs)
    varName = extInputs{i};
    % Verify the Constant block exists
    constBlks = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Constant', 'Name', varName);
    if isempty(constBlks)
        % Try with suffix (odeBuilder appends '1' sometimes)
        constBlks = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Constant', 'Name', [varName '1']);
        if isempty(constBlks)
            warning('buildOdeInterface:notFound', ...
                'ExternalInput "%s" not found as Constant block in %s', varName, mdl);
            continue;
        end
    end
    idx = idx + 1;
    inputPorts(idx).name = varName;
    inputPorts(idx).type = 'signal';
    inputPorts(idx).unit = '';
    inputPorts(idx).port_index = idx;  % sequential after existing inports
    inputPorts(idx).domain = '';
    inputPorts(idx).port_id = '';
end

%% Discover Outport blocks (explicit algebraic outputs)
outportBlks = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Outport');
nOutports = numel(outportBlks);

outputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, 'domain',{}, 'port_id',{});
outIdx = 0;
for i = 1:nOutports
    blkName = get_param(outportBlks{i}, 'Name');
    portNum = str2double(get_param(outportBlks{i}, 'Port'));
    % Filter by ExternalOutputs if specified.
    % odeBuilder appends 'out' suffix to algebraic output ports (e.g., Fxt -> Fxtout),
    % so also check if the name with 'out' stripped matches extOutputs.
    if ~isempty(extOutputs)
        baseName = regexprep(blkName, 'out$', '');  % strip trailing 'out'
        if ~ismember(blkName, extOutputs) && ~ismember(baseName, extOutputs)
            continue;
        end
        % Use the matched extOutputs name for a cleaner interface
        if ismember(baseName, extOutputs)
            blkName = baseName;
        end
    end
    outIdx = outIdx + 1;
    outputPorts(outIdx).name = blkName;
    outputPorts(outIdx).type = 'signal';
    outputPorts(outIdx).unit = '';
    outputPorts(outIdx).port_index = outIdx;
    outputPorts(outIdx).domain = '';
    outputPorts(outIdx).port_id = '';
end

%% Discover Integrator blocks (state outputs)
intBlks = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Integrator');
nStates = numel(intBlks);

for i = 1:nStates
    blkName = get_param(intBlks{i}, 'Name');
    % Filter by ExternalOutputs if specified.
    % odeBuilder appends '1' to state names (e.g., V1 -> V11), so also
    % check if blkName with trailing '1' removed matches extOutputs.
    if ~isempty(extOutputs)
        baseName = regexprep(blkName, '1$', '');  % strip trailing '1'
        if ~ismember(blkName, extOutputs) && ~ismember(baseName, extOutputs)
            continue;
        end
        % Use the matched extOutputs name for the port (cleaner interface)
        if ismember(baseName, extOutputs)
            blkName = baseName;
        end
    end
    outIdx = outIdx + 1;
    outputPorts(outIdx).name = blkName;
    outputPorts(outIdx).type = 'signal';
    outputPorts(outIdx).unit = '';
    outputPorts(outIdx).port_index = outIdx;
    outputPorts(outIdx).domain = '';
    outputPorts(outIdx).port_id = '';
end

%% Build standardized interface
ports = struct('inputs', inputPorts, 'outputs', outputPorts, ...
    'conserving', struct('name',{}, 'domain',{}, 'port_id',{}, 'direction',{}));

iface = buildInterface(componentName, 'odeBuilder', mdl, ports);

%% Print summary
fprintf('buildOdeInterface: %s (%s)\n', componentName, mdl);
if ~isempty(inputPorts)
    fprintf('  Inputs (%d): %s\n', numel(inputPorts), strjoin({inputPorts.name}, ', '));
else
    fprintf('  Inputs (0): none\n');
end
if nOutports > 0
    outNames = {};
    for oi = 1:numel(outputPorts)
        outNames{end+1} = outputPorts(oi).name; %#ok<AGROW>
    end
    fprintf('  Outputs (%d): %s\n', numel(outputPorts), strjoin(outNames, ', '));
else
    if ~isempty(outputPorts)
        outNames = {};
        for oi = 1:numel(outputPorts)
            outNames{end+1} = outputPorts(oi).name; %#ok<AGROW>
        end
        fprintf('  Outputs (%d, states): %s\n', numel(outputPorts), strjoin(outNames, ', '));
    else
        fprintf('  Outputs (0): none\n');
    end
end

end
