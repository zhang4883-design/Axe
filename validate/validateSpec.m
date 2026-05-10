function [isValid, issues] = validateSpec(spec)
%VALIDATESPEC Check spec JSON struct for naming conventions, completeness, and ordering.
%   [isValid, issues] = validateSpec(spec) validates the spec struct against
%   the xToSim deterministic output rules and returns a list of issues.
%
%   Returns:
%     isValid - true if no errors (warnings are OK)
%     issues  - cell array of strings, each prefixed with [ERROR] or [WARN]

issues = {};

% --- Required fields ---
requiredFields = {'paper_id','chapter_id','section_id','model_name','model_type',...
    'states','parameters','equations_raw_latex','status'};
for i = 1:numel(requiredFields)
    if ~isfield(spec, requiredFields{i})
        issues{end+1} = sprintf('[ERROR] Missing required field: %s', requiredFields{i}); %#ok<AGROW>
    end
end

% --- State naming: must be lowercase, no underscores except standard patterns ---
if isfield(spec, 'states') && ~isempty(spec.states)
    for i = 1:numel(spec.states)
        name = spec.states(i).name;
        if ~isempty(regexp(name, '[A-Z]', 'once'))
            issues{end+1} = sprintf('[WARN] State "%s" contains uppercase — convention is all lowercase (e.g., lamds not lamDS)', name); %#ok<AGROW>
        end
        if contains(name, ' ')
            issues{end+1} = sprintf('[ERROR] State "%s" contains spaces', name); %#ok<AGROW>
        end
    end

    % Check alphabetical ordering
    stateNames = {spec.states.name};
    sortedNames = sort(stateNames);
    if ~isequal(stateNames, sortedNames)
        issues{end+1} = sprintf('[WARN] States not in alphabetical order. Current: {%s}. Expected: {%s}', ...
            strjoin(stateNames,', '), strjoin(sortedNames,', ')); %#ok<AGROW>
    end
end

% --- Parameter naming: no spaces, no creative long names ---
if isfield(spec, 'parameters') && ~isempty(spec.parameters)
    for i = 1:numel(spec.parameters)
        name = spec.parameters(i).name;
        if contains(name, ' ')
            issues{end+1} = sprintf('[ERROR] Parameter "%s" contains spaces', name); %#ok<AGROW>
        end
        if length(name) > 15
            issues{end+1} = sprintf('[WARN] Parameter "%s" is unusually long (%d chars) — prefer source notation', name, length(name)); %#ok<AGROW>
        end
        % Check value is not empty
        if isfield(spec.parameters(i), 'value') && isempty(spec.parameters(i).value)
            issues{end+1} = sprintf('[WARN] Parameter "%s" has no value', name); %#ok<AGROW>
        end
    end
end

% --- Equations: must have at least one ODE or algebraic ---
if isfield(spec, 'equations_raw_latex')
    if isempty(spec.equations_raw_latex)
        issues{end+1} = '[ERROR] No equations in equations_raw_latex'; %#ok<AGROW>
    end
end

% --- Physical subsystems: must exist and have equation indices ---
if ~isfield(spec, 'physical_subsystems') || isempty(spec.physical_subsystems)
    issues{end+1} = '[WARN] No physical_subsystems defined — hierarchy will be ad-hoc'; %#ok<AGROW>
else
    for i = 1:numel(spec.physical_subsystems)
        sub = spec.physical_subsystems(i);
        if ~isfield(sub, 'equations') || isempty(sub.equations)
            issues{end+1} = sprintf('[ERROR] physical_subsystems(%d) "%s" missing .equations index field — report Table 1 will be blank', i, sub.name); %#ok<AGROW>
        end
        if ~isfield(sub, 'equation_ref') || isempty(sub.equation_ref)
            issues{end+1} = sprintf('[WARN] physical_subsystems(%d) "%s" missing .equation_ref display string', i, sub.name); %#ok<AGROW>
        end
    end
end

% --- equations_builder type check ---
eqField = '';
if isfield(spec, 'equations_builder') && ~isempty(spec.equations_builder)
    eqField = 'equations_builder';
end
if ~isempty(eqField)
    if ~ischar(spec.(eqField))
        issues{end+1} = sprintf('[ERROR] spec.%s must be a char vector, not a cell or string array', eqField); %#ok<AGROW>
    end
end

% --- Components: must exist ---
if isfield(spec, 'components') && ~isempty(spec.components)
    for i = 1:numel(spec.components)
        if ~isfield(spec.components(i), 'status') || isempty(spec.components(i).status)
            issues{end+1} = sprintf('[WARN] Component "%s" has no status', spec.components(i).name); %#ok<AGROW>
        end
    end
else
    issues{end+1} = '[WARN] No components defined — may miss programmatic blocks'; %#ok<AGROW>
end

% --- Input source audit: every input must be external boundary OR have a component ---
if isfield(spec, 'inputs') && ~isempty(spec.inputs)
    % Build list of component-generated signals
    componentOutputs = {};
    if isfield(spec, 'components') && ~isempty(spec.components)
        for i = 1:numel(spec.components)
            if isfield(spec.components(i), 'outputs')
                outs = spec.components(i).outputs;
                if ischar(outs), outs = {outs}; end
                if iscell(outs), componentOutputs = [componentOutputs, outs(:)']; end %#ok<AGROW>
            end
        end
    end
    for i = 1:numel(spec.inputs)
        inp = spec.inputs(i);
        inpName = inp.name;
        % Skip if explicitly marked as external boundary
        if isfield(inp, 'source') && strcmpi(inp.source, 'external')
            continue;
        end
        % Check if a component generates this input
        if ~ismember(inpName, componentOutputs)
            % Heuristic: flag inputs that are typically generated by hardware
            % (voltages for motors, forces from actuators, etc.)
            desc = '';
            if isfield(inp, 'description'), desc = lower(inp.description); end
            needsSource = contains(desc, {'inverter','transform','converter','actuator',...
                'controller','driver','pwm','source','generator'}) || ...
                contains(inpName, {'vd','vq','va','vb','vc','ia','ib','ic'});
            if needsSource
                issues{end+1} = sprintf('[ERROR] Input "%s" (%s) needs a source component but none is registered in spec.components. Add a component entry or mark input with source:"external".', ...
                    inpName, desc); %#ok<AGROW>
            else
                issues{end+1} = sprintf('[WARN] Input "%s" has no source component and no source:"external" marker — verify it is a true boundary condition.', ...
                    inpName); %#ok<AGROW>
            end
        end
    end
end

% --- Validation targets ---
if ~isfield(spec, 'validation_targets') || isempty(spec.validation_targets)
    issues{end+1} = '[WARN] No validation targets — Phase 10 will lack quantitative checks'; %#ok<AGROW>
end

% --- Status ---
if isfield(spec, 'status')
    validStatuses = {'not_started','extracted','normalized','translated','verified',...
        'combined','simulated','validated','build_failed','simulation_failed','needs_review'};
    if ~ismember(spec.status, validStatuses)
        issues{end+1} = sprintf('[ERROR] Invalid status: "%s"', spec.status); %#ok<AGROW>
    end
end

% --- Report ---
hasErrors = any(startsWith(issues, '[ERROR]'));
isValid = ~hasErrors;

fprintf('Spec validation: %d issues (%d errors, %d warnings)\n', ...
    numel(issues), sum(startsWith(issues, '[ERROR]')), sum(startsWith(issues, '[WARN]')));
for i = 1:numel(issues)
    fprintf('  %s\n', issues{i});
end

end
