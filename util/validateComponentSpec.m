function issues = validateComponentSpec(comp)
%VALIDATECOMPONENTSPEC Check a component's spec against its builder's requirements.
%   issues = validateComponentSpec(comp)
%
%   Validates that a component struct has the correct spec format for its
%   assigned builder BEFORE attempting to build. Catches common format errors
%   (e.g., equations as wrong type, missing required fields) that would
%   otherwise produce cryptic errors deep inside builders.
%
%   Input:
%     comp - struct with .name, .builder, .spec (from plan.components(i))
%
%   Output:
%     issues - cell array of strings describing format problems (empty = valid)
%
%   Example:
%     issues = validateComponentSpec(plan.components(1));
%     if ~isempty(issues)
%         fprintf('Fix spec for %s:\n', plan.components(1).name);
%         cellfun(@(s) fprintf('  %s\n', s), issues);
%     end
%
%   See also: executePlan, validatePlan

    issues = {};

    if ~isfield(comp, 'spec') || isempty(comp.spec)
        issues{end+1} = 'No spec struct defined';
        return;
    end
    spec = comp.spec;

    switch comp.builder
        case 'odeBuilder'
            % Must have equations
            if ~isfield(spec, 'equations') && ~isfield(spec, 'eqStr')
                issues{end+1} = 'odeBuilder requires spec.equations or spec.eqStr';
                return;
            end
            eq = [];
            if isfield(spec, 'equations'), eq = spec.equations; end
            if isempty(eq) && isfield(spec, 'eqStr'), eq = spec.eqStr; end

            % Check format: must be cell array, string array, or properly formatted char
            if ischar(eq)
                hasQuotes = contains(eq, '"');
                hasNewlines = contains(eq, newline);
                hasSemicolons = contains(eq, ';') && contains(eq, '=');
                if ~hasQuotes && ~hasNewlines && ~hasSemicolons
                    % Single equation — OK if it has one '='
                    if ~contains(eq, '=')
                        issues{end+1} = 'Equation string has no "=" sign — not a valid equation';
                    end
                end
                % Detect multi-equation-as-single-string without separators
                if ~hasQuotes && ~hasNewlines && ~hasSemicolons && ...
                        numel(strfind(eq, '=')) > 1
                    issues{end+1} = sprintf(['Equations appear to be a char with %d "=" signs but no ' ...
                        'separators (quotes/newlines/semicolons). Use a cell array: ' ...
                        '{''eq1'', ''eq2''} or separate with newlines.'], numel(strfind(eq, '=')));
                end
            elseif iscell(eq)
                % Cell array — verify each element is a char/string with "="
                for ei = 1:numel(eq)
                    if ~ischar(eq{ei}) && ~isstring(eq{ei})
                        issues{end+1} = sprintf('spec.equations{%d} is not a string', ei); %#ok<AGROW>
                    elseif ~contains(eq{ei}, '=')
                        issues{end+1} = sprintf('spec.equations{%d} has no "=" sign: "%s"', ei, eq{ei}); %#ok<AGROW>
                    end
                end
            elseif ~isstring(eq)
                issues{end+1} = sprintf('spec.equations must be char, cell array, or string array — got %s', class(eq));
            end

            % Check params is a scalar struct
            if isfield(spec, 'params') && ~isempty(spec.params)
                if ~isstruct(spec.params)
                    issues{end+1} = sprintf('spec.params must be a struct — got %s', class(spec.params));
                elseif numel(spec.params) > 1
                    issues{end+1} = 'spec.params must be scalar struct (name-value pairs), not struct array';
                end
            end

            % Check IC is a struct
            if isfield(spec, 'ic') && ~isempty(spec.ic)
                if ~isstruct(spec.ic)
                    issues{end+1} = sprintf('spec.ic must be a struct — got %s', class(spec.ic));
                end
            end

        case 'odeBuilder_cps'
            if ~isfield(spec, 'modes') || isempty(spec.modes)
                issues{end+1} = 'odeBuilder_cps requires spec.modes';
            end
            if ~isfield(spec, 'transitions') || isempty(spec.transitions)
                issues{end+1} = 'odeBuilder_cps requires spec.transitions';
            end

        case 'blocksetBuilder'
            if ~isfield(spec, 'library') && ~isfield(spec, 'description')
                issues{end+1} = 'blocksetBuilder requires spec.library (path) or spec.description';
            end
            if isfield(spec, 'library') && ischar(spec.library)
                if ~contains(spec.library, '/')
                    issues{end+1} = sprintf('spec.library "%s" does not look like a Simulink library path (missing "/")', spec.library);
                end
            end

        case 'stateflowBuilder'
            % Must have states
            if ~isfield(spec, 'states') || isempty(spec.states)
                issues{end+1} = 'stateflowBuilder requires spec.states';
                return;
            end
            if ~isstruct(spec.states)
                issues{end+1} = sprintf('spec.states must be struct array — got %s', class(spec.states));
            elseif ~isfield(spec.states, 'name')
                issues{end+1} = 'spec.states must have .name field';
            end

            % Transitions must be struct array with .from, .to
            if ~isfield(spec, 'transitions') || isempty(spec.transitions)
                issues{end+1} = 'stateflowBuilder requires spec.transitions (struct array with .from, .to, .guard)';
            elseif isstruct(spec.transitions)
                if ~isfield(spec.transitions, 'from') || ~isfield(spec.transitions, 'to')
                    issues{end+1} = 'spec.transitions must have .from and .to fields';
                end
            elseif iscell(spec.transitions)
                issues{end+1} = ['spec.transitions is a cell array — stateflowBuilder requires struct array ' ...
                    'with fields: .from, .to, .guard, .action, .event, .order'];
            else
                issues{end+1} = sprintf('spec.transitions must be struct array — got %s', class(spec.transitions));
            end

            % Must have initial state
            if ~isfield(spec, 'initial') || isempty(spec.initial)
                issues{end+1} = 'stateflowBuilder requires spec.initial (name of default state)';
            end

            % Inputs/outputs
            if ~isfield(spec, 'inputs') || isempty(spec.inputs)
                issues{end+1} = 'stateflowBuilder requires spec.inputs (cell array or struct array)';
            end
            if ~isfield(spec, 'outputs') || isempty(spec.outputs)
                issues{end+1} = 'stateflowBuilder requires spec.outputs (cell array or struct array with .name, .type, .initial)';
            elseif isstruct(spec.outputs) && isfield(spec.outputs, 'initial')
                % InitialValue must be char/string, not numeric
                for oi = 1:numel(spec.outputs)
                    if isnumeric(spec.outputs(oi).initial)
                        issues{end+1} = sprintf('spec.outputs(%d).initial must be char/string (e.g., ''0''), not numeric — Stateflow requires string InitialValue', oi); %#ok<AGROW>
                    end
                end
            end

        case 'lookupTableBuilder'
            if ~isfield(spec, 'breakpoints') && ~isfield(spec, 'description') && ~isfield(spec, 'data')
                issues{end+1} = 'lookupTableBuilder requires spec.breakpoints, spec.data, or spec.description';
            end

        case 'simscapeBuilder'
            if ~isfield(spec, 'components') && ~isfield(spec, 'domain')
                issues{end+1} = 'simscapeBuilder requires spec.components or spec.domain';
            end

        case 'simeventsBuilder'
            if ~isfield(spec, 'entities') && ~isfield(spec, 'description')
                issues{end+1} = 'simeventsBuilder requires spec.entities or spec.description';
            end
    end
end
