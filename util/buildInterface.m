function iface = buildInterface(name, builder, modelName, ports)
%BUILDINTERFACE Create a standardized interface struct for cross-builder composition.
%
%   iface = buildInterface(name, builder, modelName, ports)
%
%   Every builder calls this at the end to produce a common interface format
%   that composeModel can consume. This is the "port contract" between
%   independently-built components.
%
%   Inputs:
%     name      - string, component name (e.g., 'VehicleBody', 'Battery')
%     builder   - string, which builder made it ('odeBuilder', 'simscapeBuilder', etc.)
%     modelName - string, Simulink model name containing the component
%     ports     - struct with fields:
%       .inputs     - (optional) struct array of input port descriptors:
%           .name          - signal name (e.g., 'Fx_tire')
%           .type          - 'signal' (Simulink) or 'conserving' (Simscape physical)
%           .unit          - string (e.g., 'N', 'V', 'm/s')
%           .port_index    - integer, port number on the block/subsystem
%           .domain        - (conserving only) 'electrical', 'translational', 'rotational', 'thermal', 'hydraulic'
%           .port_id       - (conserving only) 'LConn1', 'RConn2', etc.
%           .internal_name - (optional) builder's actual block name inside the model
%                            For odeBuilder: the Constant block name (e.g., 'Ft' when interface name is 'Ft_drive')
%                            For blocksetBuilder: the SubSystem block name (e.g., 'PID Controller')
%                            If empty, materializePorts uses .name for block search.
%           .description   - (optional) short phrase describing signal purpose
%                            e.g., 'body-frame velocity vector [u,v,w] (m/s)'
%                            Used for diagnostics and LLM-guided wiring decisions.
%       .outputs    - (optional) struct array of output port descriptors:
%           (same fields as inputs, internal_name maps to Integrator/Outport block name)
%       .conserving - (optional) struct array of exposed conserving ports:
%           .name       - port label (e.g., 'elec_pos', 'mech_shaft')
%           .domain     - physical domain string
%           .port_id    - connection port ID on the subsystem boundary
%           .direction  - 'bidirectional' (default for conserving)
%
%   Output:
%     iface - standardized interface struct with fields:
%       .name       - component name
%       .builder    - builder that created it
%       .model      - model name
%       .inputs     - struct array (signal inputs)
%       .outputs    - struct array (signal outputs)
%       .conserving - struct array (physical conserving ports)
%       .timestamp  - when this interface was created
%
%   Example (odeBuilder component with internal_name mapping):
%     ports.inputs = struct('name',{'Ft_drive','Fb_brake'}, 'type',{'signal','signal'}, ...
%         'unit',{'N','N'}, 'port_index',{1,2}, 'domain',{'',''}, 'port_id',{'',''}, ...
%         'internal_name',{'Ft','Fb'});  % odeBuilder's Constant block names
%     ports.outputs = struct('name',{'velocity','position'}, 'type',{'signal','signal'}, ...
%         'unit',{'m/s','m'}, 'port_index',{1,2}, 'domain',{'',''}, 'port_id',{'',''}, ...
%         'internal_name',{'v','x'});    % odeBuilder's Integrator block names
%     iface = buildInterface('VehicleBody', 'odeBuilder', 'body_mdl', ports);
%
%   Example (simscapeBuilder component with conserving ports exposed):
%     ports.inputs = struct('name',{'V_cmd'}, 'type',{'signal'}, ...
%         'unit',{'V'}, 'port_index',{1}, 'domain',{''}, 'port_id',{''});
%     ports.outputs = struct('name',{'I_out','SOC'}, 'type',{'signal','signal'}, ...
%         'unit',{'A','-'}, 'port_index',{1,2}, 'domain',{'',''}, 'port_id',{'',''});
%     ports.conserving = struct('name',{'elec_pos','elec_neg'}, ...
%         'domain',{'electrical','electrical'}, ...
%         'port_id',{'LConn1','RConn1'}, 'direction',{'bidirectional','bidirectional'});
%     iface = buildInterface('Battery', 'simscapeBuilder', 'batt_mdl', ports);
%
%   See also: composeModel, simscapeBuilder, odeBuilder, blocksetBuilder

%% Validate inputs
assert(ischar(name) || isstring(name), 'buildInterface:badInput', 'name must be a string');
assert(ischar(builder) || isstring(builder), 'buildInterface:badInput', 'builder must be a string');
assert(ischar(modelName) || isstring(modelName), 'buildInterface:badInput', 'modelName must be a string');
assert(isstruct(ports), 'buildInterface:badInput', 'ports must be a struct');

%% Build interface
iface = struct();
iface.name = char(name);
iface.builder = char(builder);
iface.model = char(modelName);
iface.timestamp = datestr(now, 'yyyy-mm-dd HH:MM:SS');

%% Process signal inputs
if isfield(ports, 'inputs') && ~isempty(ports.inputs)
    iface.inputs = normalizePortArray(ports.inputs, 'input');
else
    iface.inputs = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, ...
        'domain',{}, 'port_id',{}, 'internal_name',{}, 'description',{});
end

%% Process signal outputs
if isfield(ports, 'outputs') && ~isempty(ports.outputs)
    iface.outputs = normalizePortArray(ports.outputs, 'output');
else
    iface.outputs = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, ...
        'domain',{}, 'port_id',{}, 'internal_name',{}, 'description',{});
end

%% Process conserving ports
if isfield(ports, 'conserving') && ~isempty(ports.conserving)
    iface.conserving = normalizeConservingArray(ports.conserving);
else
    iface.conserving = struct('name',{}, 'domain',{}, 'port_id',{}, 'direction',{});
end

end

%% ===== Local: Normalize signal port array =====
function arr = normalizePortArray(raw, direction)
    nPorts = numel(raw);
    arr = struct('name',cell(1,nPorts), 'type',cell(1,nPorts), ...
        'unit',cell(1,nPorts), 'port_index',cell(1,nPorts), ...
        'domain',cell(1,nPorts), 'port_id',cell(1,nPorts), ...
        'internal_name',cell(1,nPorts), 'description',cell(1,nPorts));

    for i = 1:nPorts
        % Name (required)
        if isfield(raw, 'name') && numel(raw) >= i
            arr(i).name = char(raw(i).name);
        else
            arr(i).name = sprintf('%s_%d', direction, i);
        end

        % Type (default: signal)
        if isfield(raw, 'type') && ~isempty(raw(i).type)
            arr(i).type = char(raw(i).type);
        else
            arr(i).type = 'signal';
        end

        % Unit (default: empty)
        if isfield(raw, 'unit') && ~isempty(raw(i).unit)
            arr(i).unit = char(raw(i).unit);
        else
            arr(i).unit = '';
        end

        % Port index (default: i)
        if isfield(raw, 'port_index') && ~isempty(raw(i).port_index)
            arr(i).port_index = raw(i).port_index;
        else
            arr(i).port_index = i;
        end

        % Domain (for conserving type only)
        if isfield(raw, 'domain') && ~isempty(raw(i).domain)
            arr(i).domain = char(raw(i).domain);
        else
            arr(i).domain = '';
        end

        % Port ID (for conserving type only)
        if isfield(raw, 'port_id') && ~isempty(raw(i).port_id)
            arr(i).port_id = char(raw(i).port_id);
        else
            arr(i).port_id = '';
        end

        % Internal name (optional: builder's block name inside the model)
        if isfield(raw, 'internal_name') && ~isempty(raw(i).internal_name)
            arr(i).internal_name = char(raw(i).internal_name);
        else
            arr(i).internal_name = '';
        end

        % Description (optional: short phrase describing signal purpose)
        if isfield(raw, 'description') && ~isempty(raw(i).description)
            arr(i).description = char(raw(i).description);
        else
            arr(i).description = '';
        end
    end
end

%% ===== Local: Normalize conserving port array =====
function arr = normalizeConservingArray(raw)
    nPorts = numel(raw);
    arr = struct('name',cell(1,nPorts), 'domain',cell(1,nPorts), ...
        'port_id',cell(1,nPorts), 'direction',cell(1,nPorts));

    for i = 1:nPorts
        % Name (required)
        arr(i).name = char(raw(i).name);

        % Domain (required)
        if isfield(raw, 'domain') && ~isempty(raw(i).domain)
            arr(i).domain = char(raw(i).domain);
        else
            arr(i).domain = 'unknown';
        end

        % Port ID
        if isfield(raw, 'port_id') && ~isempty(raw(i).port_id)
            arr(i).port_id = char(raw(i).port_id);
        else
            arr(i).port_id = sprintf('LConn%d', i);
        end

        % Direction (always bidirectional for conserving)
        if isfield(raw, 'direction') && ~isempty(raw(i).direction)
            arr(i).direction = char(raw(i).direction);
        else
            arr(i).direction = 'bidirectional';
        end
    end
end
