function nLogged = addSignalLogging(mdl, spec, stage)
%ADDSIGNALLOGGING Add invisible signal logging to model at the correct level.
%   nLogged = addSignalLogging(mdl, spec, stage)
%
%   mdl — name of the open Simulink model
%   spec      — spec struct (from jsondecode of spec JSON), must have:
%               .physical_subsystems (struct array with .name, .outports)
%               .initial_conditions (struct with state field names)
%   stage     — 'flat' (log integrator outputs) or 'hierarchical' (log subsystem outputs)
%
%   For 'flat': finds integrators named <state>1, logs their output as <state>
%   For 'hierarchical': finds subsystems from spec, logs each outport with its signal name
%
%   Returns number of signals logged.
%
%   This helper uses Simulink's built-in signal logging (DataLogging on port
%   handles) which is invisible — no ToWorkspace blocks are added to the model.
%   Logged signals appear in logsout after simulation.
%
%   Example (flat stage):
%     spec.initial_conditions.x = 0;
%     spec.initial_conditions.theta = 0;
%     nLogged = addSignalLogging('cartpole', spec, 'flat');
%     % Logs output of blocks 'x1' and 'theta1' (integrators)
%
%   Example (hierarchical stage):
%     spec.physical_subsystems(1).name = 'Cart';
%     spec.physical_subsystems(1).outports = {'x', 'x_dot'};
%     nLogged = addSignalLogging('cartpole', spec, 'hierarchical');

% Validate inputs
assert(ischar(mdl) || isstring(mdl), ...
    'addSignalLogging: mdl must be a string');
assert(isstruct(spec), 'addSignalLogging: spec must be a struct');
assert(ismember(stage, {'flat', 'hierarchical'}), ...
    'addSignalLogging: stage must be ''flat'' or ''hierarchical''');

% Enable signal logging on the model
set_param(mdl, 'SignalLogging', 'on');

nLogged = 0;

switch stage
    case 'flat'
        nLogged = logFlatIntegrators(mdl, spec);
    case 'hierarchical'
        nLogged = logHierarchicalOutputs(mdl, spec);
end

fprintf('addSignalLogging [%s]: logged %d signals in %s\n', stage, nLogged, mdl);

end

%% ---- FLAT: log integrator outputs by state name ----
function nLogged = logFlatIntegrators(mdl, spec)
    nLogged = 0;

    % Get state names from initial_conditions (or fall back to spec.states)
    if (~isfield(spec, 'initial_conditions') || isempty(spec.initial_conditions)) ...
            && isfield(spec, 'states') && ~isempty(spec.states)
        % Fallback: build initial_conditions from spec.states (.name + .ic)
        fprintf('  addSignalLogging: building initial_conditions from spec.states\n');
        states = spec.states;
        if isstruct(states) && isfield(states, 'name')
            ic_struct = struct();
            for si = 1:numel(states)
                if isfield(states, 'ic')
                    ic_struct.(states(si).name) = states(si).ic;
                elseif isfield(states, 'initial_condition')
                    ic_struct.(states(si).name) = states(si).initial_condition;
                else
                    ic_struct.(states(si).name) = 0;
                end
            end
            spec.initial_conditions = ic_struct;
        end
    end
    if ~isfield(spec, 'initial_conditions') || isempty(spec.initial_conditions)
        fprintf('  addSignalLogging: no initial_conditions or states in spec, nothing to log\n');
        return;
    end

    ic = spec.initial_conditions;
    % Accept BOTH formats:
    %   1. Simple struct: spec.initial_conditions.wr = 0 (preferred)
    %   2. Struct array:  spec.initial_conditions(1).name = 'wr' (common LLM mistake)
    if isstruct(ic) && isfield(ic, 'name') && numel(ic) > 1
        % Struct array format — extract .name fields
        fprintf('  addSignalLogging: detected struct array format for initial_conditions (converting)\n');
        stateNames = {ic.name};
    elseif isstruct(ic) && isfield(ic, 'name') && numel(ic) == 1 && ~isscalar(fieldnames(ic))
        % Single-element struct array with .name field (ambiguous) — use .name
        stateNames = {ic.name};
    else
        % Simple struct format (preferred): field names ARE the state names
        stateNames = fieldnames(ic);
    end

    for i = 1:numel(stateNames)
        stateName = stateNames{i};
        % Builder convention (odeBuilder): integrator block is named <state>1
        blkName = [stateName '1'];
        blkPath = [mdl '/' blkName];

        % Check block exists
        if ~existsBlock(blkPath)
            fprintf('  addSignalLogging: block %s not found, skipping\n', blkName);
            continue;
        end

        % Get the output port handle of the integrator
        ph = get_param(blkPath, 'PortHandles');
        if isempty(ph.Outport)
            fprintf('  addSignalLogging: %s has no output port, skipping\n', blkName);
            continue;
        end

        outPort = ph.Outport(1);

        % Enable data logging on this port (or fix name if already logged)
        if isAlreadyLogged(outPort)
            % Already logged — ensure custom name is correct
            currentName = get_param(outPort, 'DataLoggingName');
            currentMode = get_param(outPort, 'DataLoggingNameMode');
            if strcmp(currentMode, 'Custom') && strcmp(currentName, stateName)
                fprintf('  addSignalLogging: %s already logged correctly, skipping\n', stateName);
                continue;
            end
            % Fix the name (odeBuilder may have logged with block name e.g. 'V1')
            fprintf('  addSignalLogging: %s logged but name was "%s", fixing\n', stateName, currentName);
        end
        set_param(outPort, 'DataLogging', 'on');
        set_param(outPort, 'DataLoggingName', stateName);
        set_param(outPort, 'DataLoggingNameMode', 'Custom');

        nLogged = nLogged + 1;
        fprintf('  addSignalLogging: logged %s (from %s output)\n', stateName, blkName);
    end
end

%% ---- HIERARCHICAL: log subsystem outports ----
function nLogged = logHierarchicalOutputs(mdl, spec)
    nLogged = 0;

    if ~isfield(spec, 'physical_subsystems') || isempty(spec.physical_subsystems)
        fprintf('  addSignalLogging: no physical_subsystems in spec, nothing to log\n');
        return;
    end

    subsystems = spec.physical_subsystems;
    % Handle cell array from jsondecode with heterogeneous objects
    if iscell(subsystems)
        subsystems = [subsystems{:}];
    end

    for i = 1:numel(subsystems)
        ss = subsystems(i);
        ssName = ss.name;
        ssPath = [mdl '/' ssName];

        % Check subsystem exists
        if ~existsBlock(ssPath)
            fprintf('  addSignalLogging: subsystem %s not found, skipping\n', ssName);
            continue;
        end

        % Get outport names from spec
        outports = ss.outports;
        if ischar(outports) || isstring(outports)
            outports = {outports};
        elseif iscell(outports)
            % Already cell array — good
        else
            % Might be a string array from jsondecode
            outports = cellstr(outports);
        end

        % Get the subsystem output port handles
        ph = get_param(ssPath, 'PortHandles');
        numOutports = numel(ph.Outport);

        if numOutports == 0
            fprintf('  addSignalLogging: subsystem %s has no outports, skipping\n', ssName);
            continue;
        end

        % Log each outport with the corresponding signal name
        numToLog = min(numel(outports), numOutports);
        for j = 1:numToLog
            outPort = ph.Outport(j);
            sigName = outports{j};

            % Enable data logging (or fix name if already logged with wrong name)
            if isAlreadyLogged(outPort)
                currentName = get_param(outPort, 'DataLoggingName');
                currentMode = get_param(outPort, 'DataLoggingNameMode');
                if strcmp(currentMode, 'Custom') && strcmp(currentName, sigName)
                    fprintf('  addSignalLogging: %s/%s already logged correctly, skipping\n', ssName, sigName);
                    continue;
                end
                fprintf('  addSignalLogging: %s/%s logged but name was "%s", fixing\n', ssName, sigName, currentName);
            end
            set_param(outPort, 'DataLogging', 'on');
            set_param(outPort, 'DataLoggingName', sigName);
            set_param(outPort, 'DataLoggingNameMode', 'Custom');

            nLogged = nLogged + 1;
            fprintf('  addSignalLogging: logged %s/%s (port %d)\n', ssName, sigName, j);
        end

        % Warn if mismatch
        if numel(outports) > numOutports
            builderConfig('warn', sprintf('addSignalLogging: %s spec has %d outport names but block has %d ports', ...
                ssName, numel(outports), numOutports));
        end
    end
end

%% ---- Helpers ----
function tf = isAlreadyLogged(portHandle)
    try
        val = get_param(portHandle, 'DataLogging');
        tf = strcmpi(val, 'on');
    catch
        tf = false;
    end
end

function tf = existsBlock(blkPath)
    try
        get_param(blkPath, 'BlockType');
        tf = true;
    catch
        tf = false;
    end
end
