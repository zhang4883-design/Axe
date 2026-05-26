function [blkPath, meta, info] = blocksetBuilder(varargin)
%BLOCKSETBUILDER Build Simulink model components using built-in domain blocks.
%
%   [blkPath, meta, info] = blocksetBuilder(spec, mdl)
%   [blkPath, meta, info] = blocksetBuilder(spec, mdl, Name, Value, ...)
%   info = blocksetBuilder('info')
%
%   Adds validated built-in blocks from Simulink, Simscape, Vehicle Dynamics
%   Blockset, Powertrain Blockset, Aerospace Blockset, etc. to a model.
%   Handles parameter mapping, port discovery, and traceability from source
%   equations to built-in block implementations.
%
%   The builder first verifies the block library exists and the license is
%   available, then maps user-provided parameters to block dialog parameters,
%   and returns port metadata for downstream wiring.
%
%   Mode 1: Info query
%     info = blocksetBuilder('info')
%     Returns struct with .name, .description, .capabilities, .accepts
%
%   Mode 2: Build
%     [blkPath, meta, info] = blocksetBuilder(spec, mdl, ...)
%
%   Inputs:
%     spec   - struct describing the component:
%       .name           - string, block instance name (e.g., 'FrontTire')
%       .library        - string, full Simulink library path
%                         e.g., 'vdynblks/Tires/Tire (Magic Formula)'
%                         Use findBlock() to discover library paths.
%       .parameters     - struct of parameter name-value pairs to set on the block
%                         Field names must match block dialog parameter names.
%                         Use getBlockInfo() to discover valid parameters.
%       .paramMapping   - (optional) struct mapping source names to block params:
%                           .source_param: name from paper/equation
%                           .block_param: block dialog parameter name
%                           .conversion: (optional) string expression for unit/value conversion
%                         Example: struct('source_param','C_alpha', ...
%                                        'block_param','LYKA', ...
%                                        'conversion','C_alpha / 1000')
%       .inputNames     - (optional) cell array of input port signal names
%       .outputNames    - (optional) cell array of output port signal names
%       .subsystem      - (optional) string, target subsystem path
%       .description    - (optional) string, block annotation
%       .source_equation - (optional) string, original equation from paper
%       .recognized_model - (optional) string, classified model type
%       .reason         - (optional) string, why built-in block was chosen
%       .alternative    - (optional) string, what would be used if exact repro needed
%
%     mdl    - string, Simulink model name
%
%   Name-Value pairs:
%     'Position'     - [left top right bottom] block position (auto if omitted)
%     'CheckLicense' - logical (default: true), verify toolbox license before adding
%     'Connect'      - struct with .inputs and .output for auto-wiring
%     'Validate'     - logical (default: true), run validateBlock before adding
%
%   Outputs:
%     blkPath - full Simulink path to the created block
%     meta    - struct with metadata:
%       .block_path    - same as blkPath
%       .block_type    - block type string
%       .library       - source library path
%       .input_ports   - struct array with .name, .index, .dimensions
%       .output_ports  - struct array with .name, .index, .dimensions
%       .parameters    - struct of parameter values as set
%       .param_mapping - copy of paramMapping (traceability)
%       .traceability  - struct with source_equation, recognized_model, reason, etc.
%       .license       - string, required toolbox license
%     info    - build info struct (timing, warnings, license_check)
%
%   Example (Vehicle Dynamics Blockset tire):
%     spec.name = 'FrontLeftTire';
%     spec.library = 'vdynblks/Tires/Tire (Magic Formula)';
%     spec.parameters = struct('FNOMIN', 4000, 'UNLOADED_RADIUS', 0.3);
%     spec.source_equation = 'Fy = D*sin(C*atan(B*alpha - E*(B*alpha - atan(B*alpha))))';
%     spec.recognized_model = 'Pacejka Magic Formula';
%     spec.reason = 'Standard tire model; validated VDX block preferred for vehicle sim';
%     [blk, meta] = blocksetBuilder(spec, 'vehicle_model');
%
%   Example (Simscape battery):
%     spec.name = 'BatteryPack';
%     spec.library = 'ee_lib/Sources/Battery';
%     spec.parameters = struct('V_nom', 48, 'AH', 100, 'R_int', 0.01);
%     spec.source_equation = 'V = V_oc(SOC) - I*R_int';
%     spec.recognized_model = 'Equivalent circuit battery model';
%     [blk, meta] = blocksetBuilder(spec, 'ev_model');
%
%   Example (Aerospace Blockset):
%     spec.name = 'AtmosphereModel';
%     spec.library = 'aerolibatmos/COESA Atmosphere Model';
%     spec.parameters = struct('model_type', 'Profile');
%     [blk, meta] = blocksetBuilder(spec, 'aircraft_model');
%
%   See also: odeBuilder, lookupTableBuilder, findBlock, getBlockInfo, validateBlock

%% Mode 1: Info query
if nargin == 1 && ischar(varargin{1}) && strcmp(varargin{1}, 'info')
    blkPath = struct();
    blkPath.name = 'blocksetBuilder';
    blkPath.description = 'Adds validated built-in domain blocks (Simscape, VDX, Powertrain, Aero, etc.)';
    blkPath.capabilities = { ...
        % Base Simulink — continuous dynamics
        'transport_delay', 'variable_delay', 'transfer_function', ...
        'state_space', 'pid_controller', 'pade_delay', ...
        'first_order_lag', 'second_order_system', 'zero_pole', ...
        % Base Simulink — discontinuities
        'saturation', 'dead_zone', 'rate_limiter', 'backlash', ...
        'quantizer', 'coulomb_friction', 'relay', 'wrap_to_zero', ...
        % Base Simulink — discrete
        'unit_delay', 'discrete_transfer_fcn', 'discrete_state_space', ...
        'discrete_filter', 'zero_order_hold', ...
        % Domain blocksets
        'tire_models', 'engine_models', 'battery_models', ...
        'motor_models', 'vehicle_body', 'suspension', ...
        'drivetrain', 'atmosphere', 'actuators', ...
        'hydraulics', 'thermal', 'electrical_machines'};
    blkPath.accepts = {'library_path', 'component_spec', 'recognized_equation'};
    blkPath.requires = {'library', 'name'};
    blkPath.discovery_tools = {'findBlock', 'getBlockInfo', 'validateBlock'};
    blkPath.design_principle = 'Use blocksetBuilder whenever the LLM RECOGNIZES an equation as mapping to a known Simulink block. Use odeBuilder only when the equation does NOT map to any known block.';
    meta = []; info = [];
    return;
end

%% Mode 2: Build
tStart = tic;
warnings = {};

% Parse inputs
p = inputParser;
p.addRequired('spec', @isstruct);
p.addRequired('mdl', @ischar);
p.addParameter('Position', [], @isnumeric);
p.addParameter('CheckLicense', true, @islogical);
p.addParameter('Connect', struct(), @isstruct);
p.addParameter('Validate', true, @islogical);
p.parse(varargin{:});

spec = p.Results.spec;
mdl = p.Results.mdl;
position = p.Results.Position;
checkLicense = p.Results.CheckLicense;
connectSpec = p.Results.Connect;
doValidate = p.Results.Validate;

% Validate required fields
assert(isfield(spec, 'name'), 'blocksetBuilder:missingField', 'spec.name is required');
assert(isfield(spec, 'library'), 'blocksetBuilder:missingField', 'spec.library is required');

if ~isfield(spec, 'parameters')
    spec.parameters = struct();
end

%% License check
licenseInfo = '';
if checkLicense
    [licOk, licName] = checkToolboxLicense(spec.library);
    if ~licOk
        % Graceful fallback: return recommendation to use odeBuilder instead
        fprintf('blocksetBuilder: Toolbox "%s" not available. Returning fallback.\n', licName);
        blkPath = '';
        meta = struct();
        meta.fallback = true;
        meta.missing_toolbox = licName;
        meta.library_requested = spec.library;
        meta.recommendation = 'odeBuilder';
        meta.message = sprintf('Toolbox "%s" not licensed. Use odeBuilder with the original equation.', licName);
        if isfield(spec, 'source_equation')
            meta.source_equation = spec.source_equation;
        end
        if isfield(spec, 'alternative')
            meta.alternative = spec.alternative;
        end
        info = struct();
        info.elapsed_s = toc(tStart);
        info.fallback = true;
        info.missing_toolbox = licName;
        info.warnings = {sprintf('Toolbox "%s" not available — falling back', licName)};
        return;
    end
    licenseInfo = licName;
end

%% Pre-validate block
if doValidate
    paramNames = fieldnames(spec.parameters);
    [valOk, valMsg] = validateBlock(spec.library, spec.parameters);
    if ~valOk
        warnings{end+1} = sprintf('validateBlock warning: %s', valMsg);
        fprintf('blocksetBuilder WARNING: %s\n', valMsg);
        fprintf('  Proceeding anyway — block may need manual parameter adjustment.\n');
    end
end

%% Ensure model exists
if ~bdIsLoaded(mdl)
    try
        load_system(mdl);
    catch
        new_system(mdl);
        open_system(mdl);
    end
end

%% Determine target path
if isfield(spec, 'subsystem') && ~isempty(spec.subsystem)
    targetPath = [mdl '/' spec.subsystem '/' spec.name];
    % Ensure subsystem exists
    subsysPath = [mdl '/' spec.subsystem];
    blks = find_system(mdl, 'SearchDepth', 1, 'Name', spec.subsystem);
    if isempty(blks)
        add_block('simulink/Ports & Subsystems/Subsystem', subsysPath);
        delete_line(subsysPath, 'In1/1', 'Out1/1');
        delete_block([subsysPath '/In1']);
        delete_block([subsysPath '/Out1']);
    end
else
    targetPath = [mdl '/' spec.name];
end

%% Add the block
try
    if isempty(position)
        blkHandle = add_block(spec.library, targetPath, 'MakeNameUnique', 'on');
    else
        blkHandle = add_block(spec.library, targetPath, 'Position', position, 'MakeNameUnique', 'on');
    end
    blkPath = getfullname(blkHandle);
catch ME
    % Graceful fallback: block library not available (not installed, wrong path, etc.)
    fprintf('blocksetBuilder: Cannot add block "%s" from "%s": %s\n', ...
        spec.name, spec.library, ME.message);
    fprintf('  Returning fallback recommendation.\n');
    blkPath = '';
    meta = struct();
    meta.fallback = true;
    meta.missing_block = spec.library;
    meta.error_message = ME.message;
    meta.recommendation = 'odeBuilder';
    meta.message = sprintf('Block "%s" unavailable. Use odeBuilder with the original equation.', spec.library);
    if isfield(spec, 'source_equation')
        meta.source_equation = spec.source_equation;
    end
    if isfield(spec, 'alternative')
        meta.alternative = spec.alternative;
    end
    info = struct();
    info.elapsed_s = toc(tStart);
    info.fallback = true;
    info.missing_block = spec.library;
    info.warnings = warnings;
    % Close model if we created it empty
    try close_system(mdl, 0); catch; end
    return;
end

%% Set parameters
paramFields = fieldnames(spec.parameters);
setParams = struct();
for i = 1:numel(paramFields)
    pName = paramFields{i};
    pVal = spec.parameters.(pName);
    try
        if isnumeric(pVal)
            set_param(blkPath, pName, num2str(pVal));
        elseif ischar(pVal) || isstring(pVal)
            set_param(blkPath, pName, char(pVal));
        elseif islogical(pVal)
            if pVal
                set_param(blkPath, pName, 'on');
            else
                set_param(blkPath, pName, 'off');
            end
        end
        setParams.(pName) = pVal;
    catch ME
        warnings{end+1} = sprintf('Could not set parameter "%s": %s', pName, ME.message);
    end
end

%% Add description/annotation
if isfield(spec, 'description') && ~isempty(spec.description)
    set_param(blkPath, 'Description', spec.description);
end

%% Discover port information
portHandles = get_param(blkPath, 'PortHandles');
nInputs = numel(portHandles.Inport);
nOutputs = numel(portHandles.Outport);

% Also check for physical connection ports (Simscape)
nLConn = 0; nRConn = 0;
if isfield(portHandles, 'LConn')
    nLConn = numel(portHandles.LConn);
end
if isfield(portHandles, 'RConn')
    nRConn = numel(portHandles.RConn);
end

%% Auto-wire connections if specified
if isfield(connectSpec, 'inputs') && ~isempty(connectSpec.inputs)
    parentSys = get_param(blkPath, 'Parent');
    blkName = get_param(blkPath, 'Name');
    for i = 1:min(numel(connectSpec.inputs), nInputs)
        if ~isempty(connectSpec.inputs{i})
            try
                add_line(parentSys, connectSpec.inputs{i}, ...
                    sprintf('%s/%d', blkName, i), 'autorouting', 'smart');
            catch ME
                warnings{end+1} = sprintf('Could not wire input %d: %s', i, ME.message);
            end
        end
    end
end
if isfield(connectSpec, 'output') && ~isempty(connectSpec.output)
    parentSys = get_param(blkPath, 'Parent');
    blkName = get_param(blkPath, 'Name');
    try
        add_line(parentSys, sprintf('%s/1', blkName), ...
            connectSpec.output, 'autorouting', 'smart');
    catch ME
        warnings{end+1} = sprintf('Could not wire output: %s', ME.message);
    end
end

%% Build metadata
meta = struct();
meta.block_path = blkPath;
meta.block_type = get_param(blkPath, 'BlockType');
meta.library = spec.library;

% Input ports
meta.input_ports = struct('name', {}, 'index', {}, 'description', {});
for i = 1:nInputs
    if isfield(spec, 'inputNames') && numel(spec.inputNames) >= i
        meta.input_ports(i).name = spec.inputNames{i};
    else
        meta.input_ports(i).name = sprintf('in_%d', i);
    end
    meta.input_ports(i).index = i;
    if isfield(spec, 'inputDescriptions') && numel(spec.inputDescriptions) >= i
        meta.input_ports(i).description = spec.inputDescriptions{i};
    else
        meta.input_ports(i).description = '';
    end
end

% Output ports
meta.output_ports = struct('name', {}, 'index', {}, 'description', {});
for i = 1:nOutputs
    if isfield(spec, 'outputNames') && numel(spec.outputNames) >= i
        meta.output_ports(i).name = spec.outputNames{i};
    else
        meta.output_ports(i).name = sprintf('out_%d', i);
    end
    meta.output_ports(i).index = i;
    if isfield(spec, 'outputDescriptions') && numel(spec.outputDescriptions) >= i
        meta.output_ports(i).description = spec.outputDescriptions{i};
    else
        meta.output_ports(i).description = '';
    end
end

% Physical ports (Simscape)
if nLConn > 0 || nRConn > 0
    meta.physical_ports = struct();
    meta.physical_ports.left = nLConn;
    meta.physical_ports.right = nRConn;
    meta.is_simscape = true;
else
    meta.is_simscape = false;
end

% Parameters
meta.parameters = setParams;

% Parameter mapping (traceability)
if isfield(spec, 'paramMapping')
    meta.param_mapping = spec.paramMapping;
end

% Traceability
meta.traceability = struct();
meta.traceability.builder = 'blocksetBuilder';
meta.traceability.timestamp = datestr(now, 'yyyy-mm-dd HH:MM:SS');
if isfield(spec, 'source_equation')
    meta.traceability.source_equation = spec.source_equation;
end
if isfield(spec, 'recognized_model')
    meta.traceability.recognized_model = spec.recognized_model;
end
if isfield(spec, 'reason')
    meta.traceability.reason = spec.reason;
end
if isfield(spec, 'alternative')
    meta.traceability.alternative = spec.alternative;
end
meta.traceability.license = licenseInfo;

% Build info
info = struct();
info.elapsed_s = toc(tStart);
info.warnings = warnings;
info.block_path = blkPath;
info.n_inputs = nInputs;
info.n_outputs = nOutputs;
info.n_physical_ports = nLConn + nRConn;
info.license_check = checkLicense;
info.license_name = licenseInfo;
info.params_set = numel(fieldnames(setParams));
info.params_failed = numel(paramFields) - numel(fieldnames(setParams));

%% Build standardized interface for composeModel
inputPortsIface = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, 'domain',{}, 'port_id',{}, 'description',{});
for i = 1:numel(meta.input_ports)
    inputPortsIface(i).name = meta.input_ports(i).name;
    inputPortsIface(i).type = 'signal';
    inputPortsIface(i).unit = '';
    inputPortsIface(i).port_index = meta.input_ports(i).index;
    inputPortsIface(i).domain = '';
    inputPortsIface(i).port_id = '';
    if isfield(meta.input_ports, 'description') && ~isempty(meta.input_ports(i).description)
        inputPortsIface(i).description = meta.input_ports(i).description;
    else
        inputPortsIface(i).description = '';
    end
end
outputPortsIface = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, 'domain',{}, 'port_id',{}, 'description',{});
for i = 1:numel(meta.output_ports)
    outputPortsIface(i).name = meta.output_ports(i).name;
    outputPortsIface(i).type = 'signal';
    outputPortsIface(i).unit = '';
    outputPortsIface(i).port_index = meta.output_ports(i).index;
    outputPortsIface(i).domain = '';
    outputPortsIface(i).port_id = '';
    if isfield(meta.output_ports, 'description') && ~isempty(meta.output_ports(i).description)
        outputPortsIface(i).description = meta.output_ports(i).description;
    else
        outputPortsIface(i).description = '';
    end
end
conservingIface = struct('name',{}, 'domain',{}, 'port_id',{}, 'direction',{});
if meta.is_simscape
    % Simscape block: expose physical ports as conserving
    portNames = {};
    if nLConn > 0
        for lp = 1:nLConn
            portNames{end+1} = sprintf('LConn%d', lp); %#ok<AGROW>
        end
    end
    if nRConn > 0
        for rp = 1:nRConn
            portNames{end+1} = sprintf('RConn%d', rp); %#ok<AGROW>
        end
    end
    for cp = 1:numel(portNames)
        conservingIface(cp).name = [spec.name '_' portNames{cp}];
        conservingIface(cp).domain = '';  % unknown without probing
        conservingIface(cp).port_id = portNames{cp};
        conservingIface(cp).direction = 'bidirectional';
    end
end
ports = struct('inputs', inputPortsIface, 'outputs', outputPortsIface, ...
    'conserving', conservingIface);
meta.interface = buildInterface(spec.name, 'blocksetBuilder', mdl, ports);

fprintf('blocksetBuilder: Added "%s" from "%s" (%d in, %d out)\n', ...
    spec.name, spec.library, nInputs, nOutputs);
if ~isempty(warnings)
    for w = 1:numel(warnings)
        fprintf('  WARNING: %s\n', warnings{w});
    end
end

end

%% ===== Local helper: Check toolbox license =====
function [ok, licName] = checkToolboxLicense(libraryPath)
%CHECKTOOLBOXLICENSE Determine required toolbox and check availability.
%   Maps library path prefixes to toolbox license feature names.

ok = true;
licName = 'Simulink';

% Map library prefixes to license feature names
licenseMap = {
    'vdynblks',         'Vehicle_Dynamics_Blockset',  'Vehicle Dynamics Blockset'
    'autoblks',         'Vehicle_Dynamics_Blockset',  'Vehicle Dynamics Blockset'
    'ee_lib',           'Simscape_Electrical',        'Simscape Electrical'
    'fl_lib',           'Simscape_Fluids',            'Simscape Fluids'
    'simscape',         'Simscape',                   'Simscape'
    'nesl_utility',     'Simscape',                   'Simscape'
    'sm_lib',           'Simscape_Multibody',         'Simscape Multibody'
    'sdl_lib',          'Simscape_Driveline',         'Simscape Driveline'
    'aerolib',          'Aerospace_Blockset',         'Aerospace Blockset'
    'aaborig',          'Aerospace_Blockset',         'Aerospace Blockset'
    'powerlib',         'Simscape_Electrical',        'Simscape Electrical'
    'robotics',         'Robotics_System_Toolbox',    'Robotics System Toolbox'
    'commblks',         'Communications_Toolbox',     'Communications Toolbox'
    'dspblks',          'Signal_Processing_Toolbox',  'Signal Processing Toolbox'
    'ptblks',           'Powertrain_Blockset',        'Powertrain Blockset'
};

% Check which toolbox is needed
for i = 1:size(licenseMap, 1)
    if startsWith(libraryPath, licenseMap{i, 1})
        licName = licenseMap{i, 3};
        featureName = licenseMap{i, 2};
        ok = license('test', featureName);
        return;
    end
end

% Default: if it starts with 'simulink/', it's base Simulink (always available)
if startsWith(libraryPath, 'simulink/')
    ok = true;
    licName = 'Simulink';
    return;
end

% Unknown library — try to load it
try
    load_system(strtok(libraryPath, '/'));
    ok = true;
    licName = 'Unknown (loaded successfully)';
catch
    ok = false;
    licName = sprintf('Unknown (cannot load: %s)', strtok(libraryPath, '/'));
end

end
