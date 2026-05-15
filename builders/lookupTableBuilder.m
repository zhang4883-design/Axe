function [blkPath, meta, info] = lookupTableBuilder(varargin)
%LOOKUPTABLEBUILDER Build Simulink Lookup Table blocks from data or expressions.
%
%   [blkPath, meta, info] = lookupTableBuilder(spec, mdl)
%   [blkPath, meta, info] = lookupTableBuilder(spec, mdl, Name, Value, ...)
%   info = lookupTableBuilder('info')
%
%   Creates 1-D, 2-D, or n-D Lookup Table blocks in a Simulink model from
%   breakpoint and table data. Handles empirical curves, engine maps, tire
%   data, efficiency maps, battery OCV curves, etc.
%
%   Mode 1: Info query
%     info = lookupTableBuilder('info')
%     Returns struct with .name, .description, .capabilities, .accepts
%
%   Mode 2: Build
%     [blkPath, meta, info] = lookupTableBuilder(spec, mdl, ...)
%
%   Inputs:
%     spec   - struct describing the lookup table:
%       .name         - string, block name (e.g., 'EngineTorqueMap')
%       .type         - '1D', '2D', or 'nD' (auto-detected if omitted)
%       .breakpoints  - cell array of breakpoint vectors:
%                         1D: {bp1}
%                         2D: {bp1, bp2}
%                         nD: {bp1, bp2, ..., bpN}
%       .tableData    - numeric array of output values:
%                         1D: vector (length = numel(bp1))
%                         2D: matrix (size = [numel(bp1), numel(bp2)])
%                         nD: N-D array
%       .inputNames   - cell array of input signal names
%                         e.g., {'slip_angle'} or {'speed_rpm', 'throttle'}
%       .outputName   - string, output signal name (e.g., 'lateral_force')
%       .outputUnit   - (optional) string, output unit (e.g., 'N', 'N-m')
%       .inputUnits   - (optional) cell array of input units
%       .interpMethod - (optional) 'Linear' (default), 'Nearest', 'Cubic spline'
%       .extrapMethod - (optional) 'Clip' (default), 'Linear'
%       .description  - (optional) string, block annotation
%       .subsystem    - (optional) string, target subsystem path
%                         If provided, block is placed inside this subsystem
%
%     mdl    - string, Simulink model name (must already exist or will be created)
%
%   Name-Value pairs:
%     'Position'   - [left top right bottom] block position (auto if omitted)
%     'DataSource' - 'inline' (default) or 'workspace'
%                    'inline': data embedded in block dialog
%                    'workspace': data stored in workspace variables
%     'VarPrefix'  - string prefix for workspace variables (default: spec.name)
%     'Connect'    - struct with .inputs (cell of source block/port) and
%                    .output (destination block/port) for auto-wiring
%
%   Outputs:
%     blkPath - full Simulink path to the created block
%     meta    - struct with metadata:
%       .block_path   - same as blkPath
%       .block_type   - 'Lookup_n-D'
%       .dimensions   - number of dimensions
%       .breakpoints  - copy of breakpoint data
%       .table_size   - size of table data
%       .input_ports  - struct array with .name, .index
%       .output_ports - struct array with .name, .index
%       .parameters   - struct of workspace variable names (if DataSource='workspace')
%     info    - build info struct (timing, warnings)
%
%   Example (1-D tire lateral force):
%     spec.name = 'TireLateralForce';
%     spec.breakpoints = {-15:1:15};  % slip angle in degrees
%     spec.tableData = 4000 * sind(linspace(-15,15,31));  % lateral force in N
%     spec.inputNames = {'slip_angle_deg'};
%     spec.outputName = 'Fy';
%     spec.outputUnit = 'N';
%     [blk, meta] = lookupTableBuilder(spec, 'tire_model');
%
%   Example (2-D engine torque map):
%     spec.name = 'EngineTorqueMap';
%     spec.breakpoints = {1000:500:6000, 0:0.1:1};  % RPM, throttle
%     spec.tableData = torqueMatrix;  % [11 x 11] matrix
%     spec.inputNames = {'engine_rpm', 'throttle'};
%     spec.outputName = 'torque_Nm';
%     [blk, meta] = lookupTableBuilder(spec, 'engine_model');
%
%   See also: odeBuilder, blocksetBuilder, addProgrammaticBlocks

%% Mode 1: Info query
if nargin == 1 && ischar(varargin{1}) && strcmp(varargin{1}, 'info')
    blkPath = struct();
    blkPath.name = 'lookupTableBuilder';
    blkPath.description = 'Builds Simulink Lookup Table blocks from breakpoint/table data';
    blkPath.capabilities = {'1D_lookup', '2D_lookup', 'nD_lookup', 'interpolation', ...
                            'empirical_data', 'engine_map', 'tire_curve', 'efficiency_map'};
    blkPath.accepts = {'breakpoint_table_data', 'curve_data', 'map_data'};
    blkPath.requires = {'breakpoints', 'tableData'};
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
p.addParameter('DataSource', 'inline', @ischar);
p.addParameter('VarPrefix', '', @ischar);
p.addParameter('Connect', struct(), @isstruct);
p.parse(varargin{:});

spec = p.Results.spec;
mdl = p.Results.mdl;
position = p.Results.Position;
dataSource = p.Results.DataSource;
varPrefix = p.Results.VarPrefix;
connectSpec = p.Results.Connect;

% Validate required fields
assert(isfield(spec, 'name'), 'lookupTableBuilder:missingField', 'spec.name is required');
assert(isfield(spec, 'breakpoints'), 'lookupTableBuilder:missingField', 'spec.breakpoints is required');
assert(isfield(spec, 'tableData'), 'lookupTableBuilder:missingField', 'spec.tableData is required');

if isempty(varPrefix)
    varPrefix = spec.name;
end

% Auto-detect dimension
nDims = numel(spec.breakpoints);
if isfield(spec, 'type')
    switch spec.type
        case '1D', expectedDims = 1;
        case '2D', expectedDims = 2;
        case 'nD', expectedDims = nDims;
        otherwise, expectedDims = nDims;
    end
    if expectedDims ~= nDims
        warnings{end+1} = sprintf('spec.type=%s but %d breakpoint vectors provided; using %d-D', ...
            spec.type, nDims, nDims);
    end
end

% Validate data dimensions
bpSizes = cellfun(@numel, spec.breakpoints);
expectedSize = bpSizes;
if nDims == 1
    if numel(spec.tableData) ~= bpSizes(1)
        error('lookupTableBuilder:sizeMismatch', ...
            'tableData length (%d) must match breakpoint length (%d)', ...
            numel(spec.tableData), bpSizes(1));
    end
elseif nDims == 2
    if ~isequal(size(spec.tableData), [bpSizes(1), bpSizes(2)])
        % Try transpose
        if isequal(size(spec.tableData), [bpSizes(2), bpSizes(1)])
            spec.tableData = spec.tableData';
            warnings{end+1} = 'Transposed tableData to match breakpoint dimensions';
        else
            error('lookupTableBuilder:sizeMismatch', ...
                'tableData size [%s] must match breakpoint sizes [%s]', ...
                num2str(size(spec.tableData)), num2str(expectedSize));
        end
    end
else
    if ~isequal(size(spec.tableData), bpSizes)
        error('lookupTableBuilder:sizeMismatch', ...
            'tableData size must match breakpoint sizes for n-D lookup');
    end
end

% Ensure model exists
if ~bdIsLoaded(mdl)
    try
        load_system(mdl);
    catch
        new_system(mdl);
        open_system(mdl);
    end
end

% Determine target path
if isfield(spec, 'subsystem') && ~isempty(spec.subsystem)
    targetPath = [mdl '/' spec.subsystem '/' spec.name];
    % Ensure subsystem exists
    subsysPath = [mdl '/' spec.subsystem];
    if isempty(find_system(mdl, 'SearchDepth', 1, 'Name', spec.subsystem))
        add_block('simulink/Ports & Subsystems/Subsystem', subsysPath);
        % Remove default content
        delete_line(subsysPath, 'In1/1', 'Out1/1');
        delete_block([subsysPath '/In1']);
        delete_block([subsysPath '/Out1']);
    end
else
    targetPath = [mdl '/' spec.name];
end

% Select block library path based on dimension
if nDims == 1
    libPath = 'simulink/Lookup Tables/1-D Lookup Table';
elseif nDims == 2
    libPath = 'simulink/Lookup Tables/2-D Lookup Table';
else
    libPath = 'simulink/Lookup Tables/n-D Lookup Table';
end

% Add the block
if isempty(position)
    blkPath = add_block(libPath, targetPath, 'MakeNameUnique', 'on');
    blkPath = getfullname(blkPath);
else
    blkPath = add_block(libPath, targetPath, 'Position', position, 'MakeNameUnique', 'on');
    blkPath = getfullname(blkPath);
end

% Configure data source and set parameters
if strcmp(dataSource, 'workspace')
    % Store data in workspace variables
    for d = 1:nDims
        bpVarName = sprintf('%s_bp%d', varPrefix, d);
        assignin('base', bpVarName, spec.breakpoints{d}(:)');
    end
    tableVarName = sprintf('%s_data', varPrefix);
    assignin('base', tableVarName, spec.tableData);

    % Set block to use workspace variables
    if nDims == 1
        set_param(blkPath, 'BreakpointsForDimension1', sprintf('%s_bp1', varPrefix));
        set_param(blkPath, 'Table', sprintf('%s_data', varPrefix));
    elseif nDims == 2
        set_param(blkPath, 'BreakpointsForDimension1', sprintf('%s_bp1', varPrefix));
        set_param(blkPath, 'BreakpointsForDimension2', sprintf('%s_bp2', varPrefix));
        set_param(blkPath, 'Table', sprintf('%s_data', varPrefix));
    else
        for d = 1:nDims
            set_param(blkPath, sprintf('BreakpointsForDimension%d', d), ...
                sprintf('%s_bp%d', varPrefix, d));
        end
        set_param(blkPath, 'NumberOfTableDimensions', num2str(nDims));
        set_param(blkPath, 'Table', sprintf('%s_data', varPrefix));
    end
else
    % Inline data in block dialog
    if nDims == 1
        set_param(blkPath, 'BreakpointsForDimension1', mat2str(spec.breakpoints{1}(:)'));
        set_param(blkPath, 'Table', mat2str(spec.tableData(:)'));
    elseif nDims == 2
        set_param(blkPath, 'BreakpointsForDimension1', mat2str(spec.breakpoints{1}(:)'));
        set_param(blkPath, 'BreakpointsForDimension2', mat2str(spec.breakpoints{2}(:)'));
        set_param(blkPath, 'Table', mat2str(spec.tableData));
    else
        for d = 1:nDims
            set_param(blkPath, sprintf('BreakpointsForDimension%d', d), ...
                mat2str(spec.breakpoints{d}(:)'));
        end
        set_param(blkPath, 'NumberOfTableDimensions', num2str(nDims));
        set_param(blkPath, 'Table', mat2str(spec.tableData));
    end
end

% Set interpolation/extrapolation methods
if isfield(spec, 'interpMethod') && ~isempty(spec.interpMethod)
    try
        set_param(blkPath, 'InterpMethod', spec.interpMethod);
    catch ME
        warnings{end+1} = sprintf('Could not set InterpMethod: %s', ME.message);
    end
end
if isfield(spec, 'extrapMethod') && ~isempty(spec.extrapMethod)
    try
        set_param(blkPath, 'ExtrapMethod', spec.extrapMethod);
    catch ME
        warnings{end+1} = sprintf('Could not set ExtrapMethod: %s', ME.message);
    end
end

% Add annotation/description
if isfield(spec, 'description') && ~isempty(spec.description)
    set_param(blkPath, 'Description', spec.description);
end

% Auto-wire connections if specified
if isfield(connectSpec, 'inputs') && ~isempty(connectSpec.inputs)
    parentSys = get_param(blkPath, 'Parent');
    blkName = get_param(blkPath, 'Name');
    for i = 1:numel(connectSpec.inputs)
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

% Build metadata
meta = struct();
meta.block_path = blkPath;
meta.block_type = 'Lookup_n-D';
meta.dimensions = nDims;
meta.breakpoints = spec.breakpoints;
meta.table_size = size(spec.tableData);
meta.input_ports = struct('name', {}, 'index', {});
for i = 1:nDims
    if isfield(spec, 'inputNames') && numel(spec.inputNames) >= i
        meta.input_ports(i).name = spec.inputNames{i};
    else
        meta.input_ports(i).name = sprintf('input_%d', i);
    end
    meta.input_ports(i).index = i;
end
meta.output_ports = struct('name', {}, 'index', {});
if isfield(spec, 'outputName')
    meta.output_ports(1).name = spec.outputName;
else
    meta.output_ports(1).name = spec.name;
end
meta.output_ports(1).index = 1;
if strcmp(dataSource, 'workspace')
    meta.parameters = struct();
    for d = 1:nDims
        meta.parameters.(sprintf('bp%d', d)) = sprintf('%s_bp%d', varPrefix, d);
    end
    meta.parameters.table = sprintf('%s_data', varPrefix);
end

% Traceability
meta.traceability = struct();
meta.traceability.builder = 'lookupTableBuilder';
meta.traceability.timestamp = datestr(now, 'yyyy-mm-dd HH:MM:SS');
if isfield(spec, 'source_equation')
    meta.traceability.source_equation = spec.source_equation;
end
if isfield(spec, 'recognized_model')
    meta.traceability.recognized_model = spec.recognized_model;
end

% Build standardized interface for composeModel
inputPortsIface = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, 'domain',{}, 'port_id',{});
for i = 1:numel(meta.input_ports)
    inputPortsIface(i).name = meta.input_ports(i).name;
    inputPortsIface(i).type = 'signal';
    inputPortsIface(i).unit = '';
    if isfield(spec, 'inputUnits') && numel(spec.inputUnits) >= i
        inputPortsIface(i).unit = spec.inputUnits{i};
    end
    inputPortsIface(i).port_index = meta.input_ports(i).index;
    inputPortsIface(i).domain = '';
    inputPortsIface(i).port_id = '';
end
outputPortsIface = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, 'domain',{}, 'port_id',{});
outputPortsIface(1).name = meta.output_ports(1).name;
outputPortsIface(1).type = 'signal';
outputPortsIface(1).unit = '';
if isfield(spec, 'outputUnit')
    outputPortsIface(1).unit = spec.outputUnit;
end
outputPortsIface(1).port_index = 1;
outputPortsIface(1).domain = '';
outputPortsIface(1).port_id = '';
ports = struct('inputs', inputPortsIface, 'outputs', outputPortsIface, ...
    'conserving', struct('name',{}, 'domain',{}, 'port_id',{}, 'direction',{}));
meta.interface = buildInterface(spec.name, 'lookupTableBuilder', mdl, ports);

% Build info
info = struct();
info.elapsed_s = toc(tStart);
info.warnings = warnings;
info.block_path = blkPath;
info.dimensions = nDims;
info.data_source = dataSource;

fprintf('lookupTableBuilder: Created %d-D lookup table "%s" (%s)\n', ...
    nDims, spec.name, blkPath);
if ~isempty(warnings)
    for w = 1:numel(warnings)
        fprintf('  WARNING: %s\n', warnings{w});
    end
end

end
