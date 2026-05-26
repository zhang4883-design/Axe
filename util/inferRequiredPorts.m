function portContract = inferRequiredPorts(plan)
%INFERREQUIREDPORTS Derive per-component port requirements from plan.wiring.
%
%   portContract = inferRequiredPorts(plan)
%
%   Scans plan.wiring to determine what each component MUST expose as inputs
%   and outputs. Returns a struct keyed by component name.
%
%   This is the single source of truth for external connectivity. Builders
%   don't decide their own interfaces — wiring does.
%
%   Input:
%     plan - the plan struct (must have .components and .wiring)
%
%   Output:
%     portContract - struct array (one per component) with fields:
%       .name           - string, component name
%       .requiredInputs - cell array of port names this component must accept
%       .requiredOutputs- cell array of port names this component must produce
%       .inputSources   - struct array: .port, .from_component, .from_port
%       .outputSinks    - struct array: .port, .to_component, .to_port
%
%   Example:
%     pc = inferRequiredPorts(plan);
%     % pc(4).name = 'AeroCoefficients'
%     % pc(4).requiredInputs = {'rho','V_body','de','da','dr'}
%     % pc(4).requiredOutputs = {'Cx'}
%
%   See also: reconcilePorts, validatePlan, executePlan

%% Initialize output — one entry per component
nComp = numel(plan.components);
portContract = struct('name',{}, 'requiredInputs',{}, 'requiredOutputs',{}, ...
    'inputSources',{}, 'outputSinks',{});

for i = 1:nComp
    portContract(i).name = plan.components(i).name;
    portContract(i).requiredInputs = {};
    portContract(i).requiredOutputs = {};
    portContract(i).inputSources = struct('port',{}, 'from_component',{}, 'from_port',{});
    portContract(i).outputSinks = struct('port',{}, 'to_component',{}, 'to_port',{});
end

%% Build lookup map: component name -> index
nameMap = containers.Map();
for i = 1:nComp
    nameMap(plan.components(i).name) = i;
end

%% Scan wiring
for w = 1:numel(plan.wiring)
    wire = plan.wiring(w);
    fromComp = wire.from_component;
    fromPort = wire.from_port;
    toComp = wire.to_component;
    toPort = wire.to_port;

    % Source component must produce fromPort as output
    if nameMap.isKey(fromComp)
        idx = nameMap(fromComp);
        if ~ismember(fromPort, portContract(idx).requiredOutputs)
            portContract(idx).requiredOutputs{end+1} = fromPort;
        end
        % Record sink
        entry = struct('port', fromPort, 'to_component', toComp, 'to_port', toPort);
        portContract(idx).outputSinks(end+1) = entry;
    end

    % Destination component must accept toPort as input
    if nameMap.isKey(toComp)
        idx = nameMap(toComp);
        if ~ismember(toPort, portContract(idx).requiredInputs)
            portContract(idx).requiredInputs{end+1} = toPort;
        end
        % Record source
        entry = struct('port', toPort, 'from_component', fromComp, 'from_port', fromPort);
        portContract(idx).inputSources(end+1) = entry;
    end
end

end
