function iface = buildCpsInterface(mdl, componentName, varargin)
%BUILDCPSINTERFACE Generate a standardized interface from an odeBuilder_cps model.
%
%   iface = buildCpsInterface(mdl, componentName)
%   iface = buildCpsInterface(mdl, componentName, 'ExternalInputs', {'F_ext'})
%
%   Introspects an odeBuilder_cps-built model (Stateflow chart with
%   SimulinkBasedStates) to discover its inputs and outputs, then calls
%   buildInterface to produce the standard port contract for composeModel.
%
%   This is a post-build wrapper: call it AFTER odeBuilder_cps has finished.
%
%   Inputs:
%     mdl           - string, name of the odeBuilder_cps model (must be loaded)
%     componentName - string, logical name for this component in composition
%                     (e.g., 'BouncingBall', 'Clutch')
%
%   Name-Value pairs:
%     'ExternalInputs' - cell array of variable names that should be treated
%                        as dynamic inputs from other components (default: {}).
%                        These are variables that exist as Constant blocks
%                        outside the chart which in composition will be driven
%                        by other subsystems.
%     'ExternalOutputs' - cell array of output names to expose (default: all
%                         chart outputs). Use to filter which outputs appear
%                         in the interface.
%
%   Output:
%     iface - standardized interface struct (from buildInterface):
%       .name       - componentName
%       .builder    - 'odeBuilder_cps'
%       .model      - mdl
%       .inputs     - struct array of signal inputs
%       .outputs    - struct array of signal outputs
%       .conserving - empty (CPS models are signal-domain only)
%       .timestamp  - creation time
%
%   Notes:
%     - Existing Inport blocks (chart inputs) are always included as inputs
%     - Chart outputs (Stateflow Output data) become signal outputs
%     - ExternalInputs identifies Constant blocks to promote to inputs
%     - The output names strip the '_out' suffix that odeBuilder_cps adds
%       to chart output data (e.g., chart data 'v_out' -> interface 'v')
%
%   Example:
%     opts.inputs = {'F_ext'};
%     [mdl, chart] = odeBuilder_cps(modes, trans, params, {'v','y'}, 'ball', opts);
%     iface = buildCpsInterface('ball', 'BouncingBall');
%     % iface.inputs  = [struct('name','F_ext','port_index',1,...)]
%     % iface.outputs = [struct('name','v','port_index',1,...),
%     %                  struct('name','y','port_index',2,...)]
%
%   See also: odeBuilder_cps, buildOdeInterface, buildInterface, composeModel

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
assert(bdIsLoaded(mdl), 'buildCpsInterface:notLoaded', 'Model "%s" is not loaded', mdl);

%% Discover inputs from Stateflow chart Input data
% odeBuilder_cps declares chart-level Input data (Scope='Input') for each
% signal in opts.inputs. These create input ports on the chart block.
% Also check for model-level Inport blocks (fallback).
inputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, 'domain',{}, 'port_id',{});
idx = 0;

% Primary: discover from Stateflow chart Input data
chartBlks = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');
chartFound = false;
for ci = 1:numel(chartBlks)
    try
        sfType = get_param(chartBlks{ci}, 'SFBlockType');
        if strcmp(sfType, 'Chart')
            rt = sfroot;
            chartObj = rt.find('-isa', 'Stateflow.Chart', '-and', 'Path', chartBlks{ci});
            if ~isempty(chartObj)
                chartInputs = chartObj.find('-isa', 'Stateflow.Data', '-and', 'Scope', 'Input');
                for i = 1:numel(chartInputs)
                    idx = idx + 1;
                    inputPorts(idx).name = chartInputs(i).Name;
                    inputPorts(idx).type = 'signal';
                    inputPorts(idx).unit = '';
                    inputPorts(idx).port_index = chartInputs(i).Port;
                    inputPorts(idx).domain = '';
                    inputPorts(idx).port_id = '';
                end
                chartFound = true;
            end
            break;
        end
    catch
    end
end

% Fallback: model-level Inport blocks (if no chart found)
if ~chartFound
    inportBlks = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Inport');
    for i = 1:numel(inportBlks)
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
end

%% Add ExternalInputs (Constant blocks outside the chart)
for i = 1:numel(extInputs)
    varName = extInputs{i};
    constBlks = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Constant', 'Name', varName);
    if isempty(constBlks)
        warning('buildCpsInterface:notFound', ...
            'ExternalInput "%s" not found as Constant block in %s', varName, mdl);
        continue;
    end
    idx = idx + 1;
    inputPorts(idx).name = varName;
    inputPorts(idx).type = 'signal';
    inputPorts(idx).unit = '';
    inputPorts(idx).port_index = idx;
    inputPorts(idx).domain = '';
    inputPorts(idx).port_id = '';
end

%% Discover chart outputs
% odeBuilder_cps creates chart outputs named '<state>_out' and wires them
% to ToWorkspace blocks named 'log_<state>'. The chart has output ports
% corresponding to each declared output.
outputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, 'domain',{}, 'port_id',{});
outIdx = 0;

if chartFound
    % Reuse chartObj from input discovery above
    chartData = chartObj.find('-isa', 'Stateflow.Data', '-and', 'Scope', 'Output');
    for i = 1:numel(chartData)
        outDataName = chartData(i).Name;
        % Strip '_out' suffix for cleaner interface names
        portName = regexprep(outDataName, '_out$', '');
        % Filter by ExternalOutputs if specified
        if ~isempty(extOutputs) && ~ismember(portName, extOutputs)
            continue;
        end
        outIdx = outIdx + 1;
        outputPorts(outIdx).name = portName;
        outputPorts(outIdx).type = 'signal';
        outputPorts(outIdx).unit = '';
        outputPorts(outIdx).port_index = outIdx;
        outputPorts(outIdx).domain = '';
        outputPorts(outIdx).port_id = '';
    end
else
    % Fallback: discover outputs from ToWorkspace blocks (log_<name>)
    twBlks = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'ToWorkspace');
    for i = 1:numel(twBlks)
        twName = get_param(twBlks{i}, 'Name');
        % odeBuilder_cps names them 'log_<state>'
        if startsWith(twName, 'log_')
            portName = twName(5:end);  % strip 'log_' prefix
            if ~isempty(extOutputs) && ~ismember(portName, extOutputs)
                continue;
            end
            outIdx = outIdx + 1;
            outputPorts(outIdx).name = portName;
            outputPorts(outIdx).type = 'signal';
            outputPorts(outIdx).unit = '';
            outputPorts(outIdx).port_index = outIdx;
            outputPorts(outIdx).domain = '';
            outputPorts(outIdx).port_id = '';
        end
    end
end

%% Build standardized interface
ports = struct('inputs', inputPorts, 'outputs', outputPorts, ...
    'conserving', struct('name',{}, 'domain',{}, 'port_id',{}, 'direction',{}));

iface = buildInterface(componentName, 'odeBuilder_cps', mdl, ports);

%% Print summary
fprintf('buildCpsInterface: %s (%s)\n', componentName, mdl);
if ~isempty(inputPorts)
    fprintf('  Inputs (%d): %s\n', numel(inputPorts), strjoin({inputPorts.name}, ', '));
else
    fprintf('  Inputs (0): none\n');
end
if ~isempty(outputPorts)
    fprintf('  Outputs (%d): %s\n', numel(outputPorts), strjoin({outputPorts.name}, ', '));
else
    fprintf('  Outputs (0): none\n');
end

end
