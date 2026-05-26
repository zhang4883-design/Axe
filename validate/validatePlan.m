function [ok, issues] = validatePlan(plan)
%VALIDATEPLAN Pre-build gate — validates plan before Stage C execution.
%
%   [ok, issues] = validatePlan(plan)
%
%   This is a MANDATORY checkpoint before calling executePlan or any manual
%   build. It validates that:
%     1. Every component has a valid builder assignment
%     2. No component uses 'manual' or 'programmatic' as builder
%     3. Builder assignments follow the decision tree logic
%     4. Interface ports are signal-only (no parameters masquerading as ports)
%     5. Wiring references valid component/port names
%     6. No component spec is empty or missing required fields
%
%   If validatePlan returns ok==false, Stage C MUST NOT proceed.
%   Fix the plan first, then re-validate.
%
%   Input:
%     plan - struct with .name, .components, .wiring (executePlan format)
%
%   Output:
%     ok     - logical, true if plan passes all checks
%     issues - cell array of strings describing each issue found
%
%   Example:
%     [ok, issues] = validatePlan(plan);
%     if ~ok
%         fprintf('PLAN BLOCKED — fix these issues:\n');
%         cellfun(@(s) fprintf('  [FAIL] %s\n', s), issues);
%         return;  % DO NOT proceed to Stage C
%     end
%
%   See also: executePlan, generateArchitecture, auditModel

%% Initialize
issues = {};
ok = true;

VALID_BUILDERS = {'odeBuilder', 'odeBuilder_cps', 'simscapeBuilder', ...
    'blocksetBuilder', 'lookupTableBuilder', 'stateflowBuilder', ...
    'simeventsBuilder'};

BANNED_BUILDERS = {'manual', 'programmatic', 'matlabFunction', ...
    'matlab_function', 'custom', 'hand_built', ''};

fprintf('\n=== validatePlan: Checking plan "%s" ===\n', plan.name);

%% Check 1: Plan has required fields
if ~isfield(plan, 'name') || isempty(plan.name)
    issues{end+1} = 'Plan is missing .name field';
end
if ~isfield(plan, 'components') || isempty(plan.components)
    issues{end+1} = 'Plan is missing .components field';
    ok = false;
    fprintf('  [FAIL] %s\n', issues{end});
    return;  % Can't check further without components
end
if ~isfield(plan, 'wiring')
    issues{end+1} = 'Plan is missing .wiring field (can be empty for single-component)';
end

nComp = numel(plan.components);
fprintf('  Components: %d\n', nComp);

%% Check 2: Every component has a valid builder
for i = 1:nComp
    comp = plan.components(i);

    % Name check
    if ~isfield(comp, 'name') || isempty(comp.name)
        issues{end+1} = sprintf('Component %d has no name', i);
        continue;
    end

    % Builder field exists
    if ~isfield(comp, 'builder') || isempty(comp.builder)
        issues{end+1} = sprintf('[%s] No builder assigned — every component MUST have a builder', comp.name);
        continue;
    end

    % Builder is valid
    if ~ismember(comp.builder, VALID_BUILDERS)
        if ismember(lower(comp.builder), BANNED_BUILDERS)
            issues{end+1} = sprintf('[%s] BANNED builder "%s" — use a proper builder (odeBuilder, blocksetBuilder, etc.)', ...
                comp.name, comp.builder);
        else
            issues{end+1} = sprintf('[%s] Unknown builder "%s" — valid options: %s', ...
                comp.name, comp.builder, strjoin(VALID_BUILDERS, ', '));
        end
        continue;
    end

    % Spec field exists
    if ~isfield(comp, 'spec') || isempty(comp.spec)
        issues{end+1} = sprintf('[%s] No spec — builder "%s" requires a spec struct', comp.name, comp.builder);
        continue;
    end

    % Builder-specific spec validation
    switch comp.builder
        case 'odeBuilder'
            if ~isfield(comp.spec, 'equations') || isempty(comp.spec.equations)
                issues{end+1} = sprintf('[%s] odeBuilder requires spec.equations (LaTeX string)', comp.name);
            end
            if ~isfield(comp.spec, 'params') && ~isfield(comp.spec, 'ic')
                issues{end+1} = sprintf('[%s] odeBuilder: recommend spec.params and/or spec.ic', comp.name);
            end
            % HARD GATE: Every equation must have a source reference
            % (paper equation number, table number, or code line).
            % This prevents substituting textbook formulas for the paper's actual equations.
            if ~isfield(comp.spec, 'equation_refs') || isempty(comp.spec.equation_refs)
                issues{end+1} = sprintf('[%s] odeBuilder requires spec.equation_refs — cell array mapping each equation to its source (e.g., "paper eq. 7", "table 2 row 3"). You MUST transcribe from the source, not from memory.', comp.name);
            end

        case 'odeBuilder_cps'
            if ~isfield(comp.spec, 'modes') || isempty(comp.spec.modes)
                issues{end+1} = sprintf('[%s] odeBuilder_cps requires spec.modes', comp.name);
            end
            if ~isfield(comp.spec, 'transitions') || isempty(comp.spec.transitions)
                issues{end+1} = sprintf('[%s] odeBuilder_cps requires spec.transitions', comp.name);
            end

        case 'blocksetBuilder'
            if ~isfield(comp.spec, 'library') && ~isfield(comp.spec, 'description')
                issues{end+1} = sprintf('[%s] blocksetBuilder requires spec.library or spec.description', comp.name);
            end

        case 'lookupTableBuilder'
            % Lookup tables need data or at least a description of what to build
            if ~isfield(comp.spec, 'breakpoints') && ~isfield(comp.spec, 'description')
                issues{end+1} = sprintf('[%s] lookupTableBuilder requires spec.breakpoints or spec.description', comp.name);
            end

        case 'simscapeBuilder'
            if ~isfield(comp.spec, 'components') && ~isfield(comp.spec, 'domain')
                issues{end+1} = sprintf('[%s] simscapeBuilder requires spec.components or spec.domain', comp.name);
            end

        case 'stateflowBuilder'
            if ~isfield(comp.spec, 'modes') && ~isfield(comp.spec, 'states')
                issues{end+1} = sprintf('[%s] stateflowBuilder requires spec.modes or spec.states', comp.name);
            end
            if ~isfield(comp.spec, 'transitions') || isempty(comp.spec.transitions)
                issues{end+1} = sprintf('[%s] stateflowBuilder requires spec.transitions (struct array with .from, .to)', comp.name);
            end
            if ~isfield(comp.spec, 'initial') || isempty(comp.spec.initial)
                issues{end+1} = sprintf('[%s] stateflowBuilder requires spec.initial (name of default state)', comp.name);
            end
            if ~isfield(comp.spec, 'inputs') || isempty(comp.spec.inputs)
                issues{end+1} = sprintf('[%s] stateflowBuilder requires spec.inputs', comp.name);
            end
            if ~isfield(comp.spec, 'outputs') || isempty(comp.spec.outputs)
                issues{end+1} = sprintf('[%s] stateflowBuilder requires spec.outputs', comp.name);
            end

        case 'simeventsBuilder'
            if ~isfield(comp.spec, 'entities') && ~isfield(comp.spec, 'description')
                issues{end+1} = sprintf('[%s] simeventsBuilder requires spec.entities or spec.description', comp.name);
            end
    end

    fprintf('  [%d] %s → %s', i, comp.name, comp.builder);

    % Check interface ports for parameter leakage
    if isfield(comp, 'interface') && ~isempty(comp.interface)
        iface = comp.interface;
        if isfield(iface, 'inputs') && isstruct(iface.inputs)
            nPorts = numel(iface.inputs);
            if nPorts > 8
                issues{end+1} = sprintf('[%s] %d input ports — suspiciously many. Are parameters leaking into the interface?', ...
                    comp.name, nPorts);
            end
            % Check for parameter-like names (skip bus-typed ports)
            paramPatterns = {'mass', 'inertia', 'gain', 'coefficient', 'resistance', ...
                'capacitance', 'inductance', 'stiffness', 'damping', 'gravity'};
            if isfield(iface.inputs, 'name')
                for pi = 1:numel(iface.inputs)
                    % Skip ports that are typed bus connections
                    if isfield(iface.inputs, 'bus') && ~isempty(iface.inputs(pi).bus)
                        continue;
                    end
                    pname = lower(iface.inputs(pi).name);
                    for pp = 1:numel(paramPatterns)
                        if contains(pname, paramPatterns{pp})
                            issues{end+1} = sprintf('[%s] Input port "%s" looks like a parameter — parameters belong in InitFcn, not interface ports', ...
                                comp.name, iface.inputs(pi).name);
                            break;
                        end
                    end
                end
            end
            fprintf(' (%d in, ', nPorts);
        else
            fprintf(' (? in, ');
        end
        if isfield(iface, 'outputs') && isstruct(iface.outputs)
            fprintf('%d out)', numel(iface.outputs));
        else
            fprintf('? out)');
        end
    end
    fprintf('\n');
end

%% Check 3: Wiring references valid components and ports
if isfield(plan, 'wiring') && ~isempty(plan.wiring)
    compNames = {plan.components.name};
    % Also include programmatic block names as valid wiring targets
    progNames = {};
    if isfield(plan, 'programmatic') && ~isempty(plan.programmatic)
        if isstruct(plan.programmatic) && isfield(plan.programmatic, 'name')
            progNames = {plan.programmatic.name};
        elseif iscell(plan.programmatic)
            for pci = 1:numel(plan.programmatic)
                if isstruct(plan.programmatic{pci}) && isfield(plan.programmatic{pci}, 'name')
                    progNames{end+1} = plan.programmatic{pci}.name; %#ok<AGROW>
                end
            end
        end
    end
    allNames = [compNames, progNames];
    for wi = 1:numel(plan.wiring)
        w = plan.wiring(wi);
        if ~ismember(w.from_component, allNames)
            issues{end+1} = sprintf('Wire %d: from_component "%s" not found in plan.components or plan.programmatic', wi, w.from_component);
        end
        if ~ismember(w.to_component, allNames)
            issues{end+1} = sprintf('Wire %d: to_component "%s" not found in plan.components or plan.programmatic', wi, w.to_component);
        end
        if isfield(w, 'from_port') && isempty(w.from_port)
            issues{end+1} = sprintf('Wire %d: from_port is empty', wi);
        end
        if isfield(w, 'to_port') && isempty(w.to_port)
            issues{end+1} = sprintf('Wire %d: to_port is empty', wi);
        end

        % Check that from_port is declared in source component's ExternalOutputs
        if ismember(w.from_component, compNames) && ~isempty(w.from_port)
            srcIdx = find(strcmp(compNames, w.from_component), 1);
            srcComp = plan.components(srcIdx);
            if isfield(srcComp, 'interface') && isfield(srcComp.interface, 'externalOutputs') ...
                    && ~isempty(srcComp.interface.externalOutputs)
                if ~ismember(w.from_port, srcComp.interface.externalOutputs)
                    issues{end+1} = sprintf('Wire %d: from_port "%s" not declared in %s.ExternalOutputs {%s}', ...
                        wi, w.from_port, w.from_component, strjoin(srcComp.interface.externalOutputs, ', '));
                end
            end
        end

        % Check that to_port is declared in destination component's ExternalInputs
        if ismember(w.to_component, compNames) && ~isempty(w.to_port)
            dstIdx = find(strcmp(compNames, w.to_component), 1);
            dstComp = plan.components(dstIdx);
            if isfield(dstComp, 'interface') && isfield(dstComp.interface, 'externalInputs') ...
                    && ~isempty(dstComp.interface.externalInputs)
                if ~ismember(w.to_port, dstComp.interface.externalInputs)
                    issues{end+1} = sprintf('Wire %d: to_port "%s" not declared in %s.ExternalInputs {%s}. Either add it to ExternalInputs or use a substituted equation form that eliminates this dependency.', ...
                        wi, w.to_port, w.to_component, strjoin(dstComp.interface.externalInputs, ', '));
                end
            end
        end
    end
    fprintf('  Wiring: %d connections checked\n', numel(plan.wiring));
end

%% Check 4: No MATLAB Function blocks mentioned anywhere
% Scan spec descriptions for signs of manual build intent
for i = 1:nComp
    comp = plan.components(i);
    if isfield(comp.spec, 'description')
        desc = lower(comp.spec.description);
        if contains(desc, 'matlab function') || contains(desc, 'matlabfunction')
            issues{end+1} = sprintf('[%s] Description mentions "MATLAB Function" — use the assigned builder instead', comp.name);
        end
    end
end

%% Check 5: Decision path validation (tree traversal proof)
fprintf('\n  --- Decision Path Validation ---\n');
for i = 1:nComp
    comp = plan.components(i);
    if ~isfield(comp, 'name') || isempty(comp.name)
        continue;  % Already flagged in Check 2
    end

    % 5a: decision_path must exist
    if ~isfield(comp, 'decision_path') || isempty(comp.decision_path)
        issues{end+1} = sprintf('[%s] Missing decision_path — every component MUST record tree traversal (see SKILL.md B2b)', comp.name);
        fprintf('    [%s] BLOCKED: no decision_path\n', comp.name);
        continue;
    end
    dp = comp.decision_path;

    % 5b: is_combinational must NOT be in plan.components
    if isfield(dp, 'is_combinational') && dp.is_combinational
        issues{end+1} = sprintf('[%s] decision_path.is_combinational==true but component is in plan.components — move it to plan.programmatic (no builder needed for pure combinational logic)', comp.name);
        fprintf('    [%s] BLOCKED: combinational logic belongs in plan.programmatic\n', comp.name);
        continue;
    end

    % 5c: findBlock must have been called before claiming no standard block
    if isfield(dp, 'is_standard_block') && ~dp.is_standard_block
        if ~isfield(dp, 'findBlock_searched') || ~dp.findBlock_searched
            issues{end+1} = sprintf('[%s] Claims no standard block exists but findBlock_searched==false — you must actually search before ruling out library blocks', comp.name);
            fprintf('    [%s] BLOCKED: did not search for standard block\n', comp.name);
        end
    end

    % 5c: If standard block found but rejected, must give specific reason
    if isfield(dp, 'is_standard_block') && dp.is_standard_block && ...
       isfield(dp, 'use_standard_block') && ~dp.use_standard_block
        if ~isfield(dp, 'reject_standard_reason') || isempty(dp.reject_standard_reason)
            issues{end+1} = sprintf('[%s] Standard block "%s" exists but rejected without reason — reject_standard_reason must cite a specific paper requirement', ...
                comp.name, dp.standard_block_name);
            fprintf('    [%s] BLOCKED: rejected standard block without justification\n', comp.name);
        else
            fprintf('    [%s] OK: standard block rejected with reason: %s\n', comp.name, dp.reject_standard_reason);
        end
    end

    % 5d: MATLAB Function gate — only valid via specific path
    % Check if the builder produces MATLAB Function blocks
    mfBuilders = {};  % builders that might produce MF blocks
    if isfield(comp, 'builder')
        % stateflowBuilder can produce MATLAB Function blocks in some configs
        % but the main concern is direct 'matlabFunction' or manual MF use
        if isfield(dp, 'has_tightly_coupled_conditionals') && dp.has_tightly_coupled_conditionals
            % This is the ONE legitimate path to MATLAB Function
            if ~isfield(dp, 'conditional_description') || isempty(dp.conditional_description)
                issues{end+1} = sprintf('[%s] Claims tightly-coupled conditionals but conditional_description is empty — describe the specific coupled equations', comp.name);
                fprintf('    [%s] BLOCKED: no conditional description\n', comp.name);
            elseif isfield(dp, 'is_standard_block') && dp.is_standard_block
                issues{end+1} = sprintf('[%s] Claims tightly-coupled conditionals but a standard block exists ("%s") — standard blocks take priority', ...
                    comp.name, dp.standard_block_name);
                fprintf('    [%s] BLOCKED: standard block exists, conditionals do not override\n', comp.name);
            else
                fprintf('    [%s] OK: MATLAB Function justified (tightly-coupled conditionals: %s)\n', ...
                    comp.name, dp.conditional_description);
            end
        end
    end

    % 5e: tree_terminal_node must be present
    if ~isfield(dp, 'tree_terminal_node') || isempty(dp.tree_terminal_node)
        issues{end+1} = sprintf('[%s] decision_path missing tree_terminal_node — must name which branch terminated traversal', comp.name);
    else
        fprintf('    [%s] Terminal: %s → %s\n', comp.name, dp.tree_terminal_node, comp.builder);
    end
end

%% Check 6: Bus enforcement (>3 ports → must use typed bus)
fprintf('\n  --- Bus Enforcement Check ---\n');
% Skip bus enforcement when plan.busMode = 'none' (direct wiring)
if isfield(plan, 'busMode') && strcmp(plan.busMode, 'none')
    fprintf('    SKIPPED (busMode = none)\n');
else
BUS_THRESHOLD = 3;
for i = 1:nComp
    comp = plan.components(i);
    if ~isfield(comp, 'name') || isempty(comp.name)
        continue;
    end

    % Count wires INTO this component
    inCount = 0;
    outCount = 0;
    if isfield(plan, 'wiring') && ~isempty(plan.wiring)
        inCount = sum(strcmp({plan.wiring.to_component}, comp.name));
        outCount = sum(strcmp({plan.wiring.from_component}, comp.name));
    end

    if inCount > BUS_THRESHOLD || outCount > BUS_THRESHOLD
        % Check if plan.interfaces references this component
        hasBus = false;
        if isfield(plan, 'interfaces') && ~isempty(plan.interfaces)
            for bi = 1:numel(plan.interfaces)
                if isfield(plan.interfaces(bi), 'used_by') && ~isempty(plan.interfaces(bi).used_by)
                    if any(contains(plan.interfaces(bi).used_by, comp.name))
                        hasBus = true;
                        break;
                    end
                end
            end
        end

        % Also check component-level bus definitions in interface ports
        if ~hasBus && isfield(comp, 'interface') && ~isempty(comp.interface)
            iface = comp.interface;
            if isfield(iface, 'inputs') && isstruct(iface.inputs) && isfield(iface.inputs, 'bus')
                for pi = 1:numel(iface.inputs)
                    if ~isempty(iface.inputs(pi).bus)
                        hasBus = true;
                        break;
                    end
                end
            end
            if ~hasBus && isfield(iface, 'outputs') && isstruct(iface.outputs) && isfield(iface.outputs, 'bus')
                for pi = 1:numel(iface.outputs)
                    if ~isempty(iface.outputs(pi).bus)
                        hasBus = true;
                        break;
                    end
                end
            end
        end

        % Also check if wiring entries themselves have .bus field
        if ~hasBus && isfield(plan, 'wiring') && ~isempty(plan.wiring) && isfield(plan.wiring, 'bus')
            for wi = 1:numel(plan.wiring)
                if (strcmp(plan.wiring(wi).to_component, comp.name) || ...
                    strcmp(plan.wiring(wi).from_component, comp.name)) && ...
                    ~isempty(plan.wiring(wi).bus)
                    hasBus = true;
                    break;
                end
            end
        end

        if ~hasBus
            issues{end+1} = sprintf('[%s] Has %d input wires + %d output wires but no bus interface defined in plan.interfaces. Rule: >%d ports requires typed bus.', ...
                comp.name, inCount, outCount, BUS_THRESHOLD);
            fprintf('    [%s] BLOCKED: %d in + %d out, no bus\n', comp.name, inCount, outCount);
        else
            fprintf('    [%s] OK: %d in + %d out, bus defined\n', comp.name, inCount, outCount);
        end
    else
        fprintf('    [%s] OK: %d in + %d out (below threshold)\n', comp.name, inCount, outCount);
    end
end
end  % end busMode skip

%% Check 7: Validate plan.programmatic entries
if isfield(plan, 'programmatic') && ~isempty(plan.programmatic)
    fprintf('\n  --- Programmatic Blocks Validation ---\n');
    progBlocks = plan.programmatic;
    nProg = numel(progBlocks);
    for pi = 1:nProg
        if iscell(progBlocks)
            pb = progBlocks{pi};
        else
            pb = progBlocks(pi);
        end

        % Name required
        if ~isfield(pb, 'name') || isempty(pb.name)
            issues{end+1} = sprintf('plan.programmatic(%d) has no name', pi);
            continue;
        end

        % Type required
        if ~isfield(pb, 'type') || isempty(pb.type)
            issues{end+1} = sprintf('[%s] plan.programmatic entry missing .type (MATLABFunction, Subsystem, or Block)', pb.name);
        end

        % Code required for MATLABFunction type
        if isfield(pb, 'type') && strcmp(pb.type, 'MATLABFunction')
            if ~isfield(pb, 'code') || isempty(pb.code)
                issues{end+1} = sprintf('[%s] MATLABFunction programmatic block missing .code field', pb.name);
            end
        end

        % Inputs and outputs required
        if ~isfield(pb, 'inputs') || isempty(pb.inputs)
            issues{end+1} = sprintf('[%s] plan.programmatic entry missing .inputs', pb.name);
        end
        if ~isfield(pb, 'outputs') || isempty(pb.outputs)
            issues{end+1} = sprintf('[%s] plan.programmatic entry missing .outputs', pb.name);
        end

        % Wiring required (how to connect it)
        if ~isfield(pb, 'wiring') || isempty(pb.wiring)
            issues{end+1} = sprintf('[%s] plan.programmatic entry missing .wiring (must specify how inputs/outputs connect)', pb.name);
        end

        fprintf('  [prog %d] %s (%s) — %d in, %d out\n', pi, pb.name, ...
            getFieldOr(pb, 'type', '?'), ...
            numel(getFieldOr(pb, 'inputs', {})), ...
            numel(getFieldOr(pb, 'outputs', {})));
    end
end

%% Summary
ok = isempty(issues);

if ok
    fprintf('  PASS — plan is valid. Proceed to executePlan(plan).\n\n');
else
    fprintf('\n  BLOCKED — %d issue(s) found. Fix before Stage C:\n', numel(issues));
    for i = 1:numel(issues)
        fprintf('    [%d] %s\n', i, issues{i});
    end
    fprintf('\n');
end

end

%% --- Local helper ---
function val = getFieldOr(s, fieldName, default)
%GETFIELDOR Return field value or default if missing/empty.
if isfield(s, fieldName) && ~isempty(s.(fieldName))
    val = s.(fieldName);
else
    val = default;
end
end
