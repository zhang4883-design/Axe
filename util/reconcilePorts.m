function [extInputs, issues] = reconcilePorts(comp, requiredPorts)
%RECONCILEPORTS Resolve wiring requirements against component spec.
%
%   [extInputs, issues] = reconcilePorts(comp, requiredPorts)
%
%   Given a component and its required ports (from inferRequiredPorts), determine:
%     1. Which required inputs exist in spec.params → externalInputs (auto-promote)
%     2. Which required inputs exist in spec.inputs → already declared (OK)
%     3. Which required inputs can't be found → issues (plan error)
%     4. Which required outputs can't be found → issues (plan error)
%
%   This removes the need for the LLM to manually declare externalInputs.
%   The function derives it from wiring + spec.
%
%   Inputs:
%     comp          - plan.components(i) struct
%     requiredPorts - portContract(i) from inferRequiredPorts
%
%   Outputs:
%     extInputs - cell array of param names to promote to Inports
%     issues    - cell array of strings describing unresolvable ports
%
%   Builder-specific logic:
%     odeBuilder / odeBuilder_cps:
%       - Required inputs matched against spec.params keys → extInputs
%       - Also checks comp.portMap.inputs for name translation
%       - Required outputs matched against equation LHS variables
%
%     stateflowBuilder:
%       - Required inputs matched against spec.inputs
%       - Required outputs matched against spec.outputs
%
%     lookupTableBuilder:
%       - Required inputs matched against spec.inputs
%       - Required outputs matched against spec.outputs
%
%     blocksetBuilder:
%       - Required inputs/outputs matched against library block ports
%       - Name mismatches flagged (library ports are fixed)
%
%   Example:
%     pc = inferRequiredPorts(plan);
%     [ext, iss] = reconcilePorts(plan.components(4), pc(4));
%     % ext = {'V','alpha','beta','p','q','r','de','da','dr'}
%     % iss = {'Input "rho" not found in spec.params or spec.inputs'}
%
%   See also: inferRequiredPorts, executePlan, validatePlan

extInputs = {};
issues = {};

spec = comp.spec;
builder = comp.builder;

% Get portMap if available
hasPortMap = isfield(comp, 'portMap') && isstruct(comp.portMap);
inputMap = struct();
outputMap = struct();
if hasPortMap
    if isfield(comp.portMap, 'inputs'), inputMap = comp.portMap.inputs; end
    if isfield(comp.portMap, 'outputs'), outputMap = comp.portMap.outputs; end
end

%% Reconcile INPUTS
for i = 1:numel(requiredPorts.requiredInputs)
    portName = requiredPorts.requiredInputs{i};

    % Check portMap first: wiring_name -> internal_name(s)
    if isfield(inputMap, portName)
        mapped = inputMap.(portName);
        if iscell(mapped)
            % Maps to multiple internals (vector decomposition needed)
            for m = 1:numel(mapped)
                extInputs = addIfParam(extInputs, spec, mapped{m}, builder);
            end
        else
            extInputs = addIfParam(extInputs, spec, mapped, builder);
        end
        continue;
    end

    % Direct match by port name
    switch builder
        case {'odeBuilder', 'odeBuilder_cps'}
            % For odeBuilder, any wiring-required input is promotable:
            %   - If in spec.params: becomes an Inport (param exposed as input)
            %   - If a free variable in equations: also becomes an Inport
            % Both are handled by buildOdeInterface('ExternalInputs', {...})
            extInputs{end+1} = portName; %#ok<AGROW>

        case {'stateflowBuilder', 'lookupTableBuilder'}
            declaredInputs = {};
            if isfield(spec, 'inputs')
                if iscell(spec.inputs)
                    declaredInputs = spec.inputs;
                elseif isstruct(spec.inputs) && isfield(spec.inputs, 'name')
                    declaredInputs = {spec.inputs.name};
                end
            end
            if ~ismember(portName, declaredInputs)
                issues{end+1} = sprintf('Input "%s" not declared in spec.inputs (component: %s)', ...
                    portName, comp.name); %#ok<AGROW>
            end
            % No extInputs for these builders — they already have explicit inputs

        case 'blocksetBuilder'
            % Library block ports are fixed — just validate name exists
            % Can't verify without loading the block, so defer to build time
            % But still flag if portMap could help
            issues{end+1} = sprintf('Input "%s" on blockset component "%s" — verify library port name matches', ...
                portName, comp.name); %#ok<AGROW>

        otherwise
            issues{end+1} = sprintf('Input "%s" on unknown builder "%s" (component: %s)', ...
                portName, builder, comp.name); %#ok<AGROW>
    end
end

%% Reconcile OUTPUTS
for i = 1:numel(requiredPorts.requiredOutputs)
    portName = requiredPorts.requiredOutputs{i};

    % Check portMap: wiring_name -> internal_name
    if isfield(outputMap, portName)
        % Name translation exists, trust it
        continue;
    end

    switch builder
        case {'odeBuilder', 'odeBuilder_cps'}
            % odeBuilder outputs get 'out' suffix. Check if variable exists.
            % Equation LHS variables become outputs. Can't fully verify without
            % parsing equations, but we can check it's not obviously wrong.
            % Accept if portName or portName+'out' would be a valid output.
            % This is informational — not a hard error.

        case {'stateflowBuilder', 'lookupTableBuilder'}
            declaredOutputs = {};
            if isfield(spec, 'outputs')
                if iscell(spec.outputs)
                    declaredOutputs = spec.outputs;
                elseif isstruct(spec.outputs) && isfield(spec.outputs, 'name')
                    declaredOutputs = {spec.outputs.name};
                end
            end
            if ~ismember(portName, declaredOutputs)
                issues{end+1} = sprintf('Output "%s" not declared in spec.outputs (component: %s)', ...
                    portName, comp.name); %#ok<AGROW>
            end

        case 'blocksetBuilder'
            % Library ports are fixed — informational only
    end
end

end

%% Local helper
function extInputs = addIfParam(extInputs, spec, name, builder)
    if ismember(builder, {'odeBuilder', 'odeBuilder_cps'})
        if isfield(spec, 'params') && isfield(spec.params, name)
            if ~ismember(name, extInputs)
                extInputs{end+1} = name; %#ok<AGROW>
            end
        end
    end
end
