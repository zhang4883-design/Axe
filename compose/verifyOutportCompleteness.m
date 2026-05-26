function [pass, missing] = verifyOutportCompleteness(mdl, spec)
%VERIFYOUTPORTCOMPLETENESS Check that all states and scenario signals are accessible.
%   [pass, missing] = verifyOutportCompleteness(mdl, spec)
%
%   After hierarchy creation, every integrator state and every signal in
%   spec.scenario_signals must be accessible — either via a subsystem
%   outport (for cross-subsystem feedback) or signal logging (for data
%   capture). Top-level Outport blocks are NOT required; signal logging
%   replaces them.
%
%   Inputs:
%     mdl  — loaded Simulink model name
%     spec — spec struct (needs .physical_subsystems and optionally .scenario_signals)
%
%   Returns:
%     pass    — logical, true if all signals accessible
%     missing — struct array: .subsystem, .signal, .reason
%
%   Example:
%     [pass, missing] = verifyOutportCompleteness('mymodel', spec);
%     if ~pass
%         for i = 1:numel(missing)
%             fprintf('  MISSING: %s/%s (%s)\n', missing(i).subsystem, missing(i).signal, missing(i).reason);
%         end
%     end

missing = struct('subsystem', {}, 'signal', {}, 'reason', {});

% --- Check 1: All integrator states have downstream connections ---
% Find all integrators in the model
integrators = find_system(mdl, 'BlockType', 'Integrator');
for i = 1:numel(integrators)
    blkPath = integrators{i};
    blkName = get_param(blkPath, 'Name');
    parent = get_param(blkPath, 'Parent');

    % Get the integrator's output port handle
    ph = get_param(blkPath, 'PortHandles');
    if isempty(ph.Outport)
        continue;
    end

    % Check if the output connects to anything
    line = get_param(ph.Outport(1), 'Line');
    if line == -1
        % No connection at all — dead state
        missing(end+1).subsystem = strrep(parent, [mdl '/'], ''); %#ok<AGROW>
        missing(end).signal = blkName;
        missing(end).reason = 'integrator output not connected to anything';
        continue;
    end

    % Check if there's an Outport block downstream (within 2 hops)
    dstBlocks = get_param(line, 'DstBlockHandle');
    hasOutport = false;
    for j = 1:numel(dstBlocks)
        if dstBlocks(j) > 0
            dstType = get_param(dstBlocks(j), 'BlockType');
            if strcmp(dstType, 'Outport')
                hasOutport = true;
                break;
            end
        end
    end

    % Not having an outport is OK if the signal is used internally.
    % The real check is: is this state accessible from the top level?
    % For states inside subsystems, check if the parent subsystem has
    % an outport that carries this signal.
    if strcmp(parent, mdl)
        % Top-level integrator — not inside a subsystem, always accessible
        continue;
    end

    % Inside a subsystem — check if subsystem exposes this state
    subsysPath = parent;
    subsys_ph = get_param(subsysPath, 'PortHandles');
    if isempty(subsys_ph.Outport)
        missing(end+1).subsystem = strrep(parent, [mdl '/'], ''); %#ok<AGROW>
        missing(end).signal = blkName;
        missing(end).reason = 'subsystem has no outports (state trapped inside)';
    end
end

% --- Check 2: scenario_signals accessible ---
if isfield(spec, 'scenario_signals') && ~isempty(spec.scenario_signals)
    scenarioSigs = spec.scenario_signals;
    if ischar(scenarioSigs), scenarioSigs = {scenarioSigs}; end

    for i = 1:numel(scenarioSigs)
        sigName = scenarioSigs{i};

        % Check if signal is accessible: either a top-level block output
        % or a subsystem outport
        found = false;

        % Search for blocks with this name
        blks = find_system(mdl, 'Name', sigName);
        for j = 1:numel(blks)
            blkParent = get_param(blks{j}, 'Parent');
            if strcmp(blkParent, mdl)
                found = true;  % top-level block
                break;
            end
        end

        if ~found
            % Search for outport blocks with this name inside subsystems
            outports = find_system(mdl, 'BlockType', 'Outport', 'Name', sigName);
            if ~isempty(outports)
                found = true;
            end
        end

        if ~found
            % Search for integrators with matching name (strip trailing '1')
            intName = [sigName '1'];
            ints = find_system(mdl, 'BlockType', 'Integrator', 'Name', intName);
            if ~isempty(ints)
                % Integrator exists but signal not at outport
                intParent = get_param(ints{1}, 'Parent');
                missing(end+1).subsystem = strrep(intParent, [mdl '/'], ''); %#ok<AGROW>
                missing(end).signal = sigName;
                missing(end).reason = 'integrator exists but no outport exposes it';
            else
                missing(end+1).subsystem = '(unknown)'; %#ok<AGROW>
                missing(end).signal = sigName;
                missing(end).reason = 'scenario_signal not found anywhere in model';
            end
        end
    end
end

% --- Summary ---
pass = isempty(missing);
if pass
    fprintf('verifyOutportCompleteness: PASS — all states and scenario signals accessible\n');
else
    fprintf('verifyOutportCompleteness: FAIL — %d missing outports\n', numel(missing));
    for i = 1:numel(missing)
        fprintf('  [%d] %s/%s: %s\n', i, missing(i).subsystem, missing(i).signal, missing(i).reason);
    end
end

end
