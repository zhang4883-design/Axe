function [mdl, chartObj] = odeBuilder_cps(modes, transitions, params, outputs, mdl, opts)
%ODEBUILDER_CPS  Build a CyberPhysicalSystem Simulink model from mode descriptions.
%
%   [MODEL, CHART] = ODEBUILDER_CPS(MODES, TRANSITIONS, PARAMS, OUTPUTS, MODELNAME, OPTS)
%
%   Builds a Stateflow chart with Simulink-based states (one per operating mode).
%   Each mode's continuous dynamics are built by odeBuilder, then copied into the
%   corresponding SimulinkBasedState. Transitions with guards and reset actions
%   are added between modes.
%
%   Inputs:
%     MODES       - struct array, one per operating mode:
%                     .name       - string, mode name (e.g., 'Slipping')
%                     .equations  - string, equation string for this mode
%                     .ic         - struct or 'from_transition':
%                                   struct: initial conditions keyed by state name
%                                   'from_transition': mode is ONLY entered via
%                                   transition action (error if action doesn't set
%                                   all states). Only valid for non-initial modes.
%                     .outputs    - (optional) struct mapping common-frame names to
%                                   expressions using this mode's states. Used with
%                                   opts.state_topology = 'disjoint'. Example:
%                                   struct('x_pos','(r+Pole)*cos(theta)')
%
%     TRANSITIONS - struct array, one per transition:
%                     .source      - string, source mode name ('' = default transition)
%                     .destination - string, destination mode name
%                     .guard       - string, Stateflow guard expression (without [])
%                     .action      - string, Stateflow action expression (without {})
%                     .direction   - (optional) 'rising', 'falling', or 'either'
%                                    Used for validation: warns if guard is already
%                                    true at source mode entry (immediate fire risk).
%                     .verify      - (optional) struct for transition verification:
%                                    .type: 'energy' or 'continuity'
%                                    .source_expr: expression in source mode vars
%                                    .dest_expr: expression in destination mode vars
%                                    .tolerance: relative tolerance (default 0.01)
%
%     PARAMS      - struct, parameter name-value pairs assigned to base workspace
%                   e.g., struct('g', 9.81, 'e', 0.8)
%
%     OUTPUTS     - cell array of state names to log as chart outputs
%                   e.g., {'v', 'y'}
%                   Each output gets a ToWorkspace block named 'log_<name>'
%                   with workspace variable '<name>_log' (Timeseries).
%
%     MODELNAME   - string, name for the Simulink model
%
%     OPTS        - (optional) struct with options:
%                     .solver    - string (default: 'ode45')
%                     .stopTime  - string (default: '10')
%                     .maxStep   - string (default: 'auto')
%                     .chartName - string (default: mdl)
%                     .inputs    - cell array of variable names that should
%                                  become chart Inputs (time-varying signals)
%                     .state_topology - 'shared' (default) or 'disjoint'
%                                  'disjoint': each mode has different state
%                                  vectors; enables derived_outputs processing
%                                  and mode_id output generation.
%                     .derived_outputs - (optional) struct array for disjoint-state
%                                  common-frame outputs. Each entry:
%                                    .name: output signal name (e.g., 'x_pos')
%                                    .expressions: cell array {mode1, expr1, mode2, expr2, ...}
%                                  Generates a MATLAB Function block that computes
%                                  these from per-mode states + mode_id.
%
%   Outputs:
%     MODEL       - string, model name (same as input)
%     CHART       - Stateflow.Chart object handle
%
%   Example (bouncing ball - shared state):
%     modes(1).name = 'FreeFall';
%     modes(1).equations = '"\dot{v} = -g" "\dot{y} = v"';
%     modes(1).ic = struct('v', 0, 'y', 10);
%
%     modes(2).name = 'Rest';
%     modes(2).equations = '';  % empty = no dynamics (constant outputs)
%     modes(2).ic = struct();
%
%     transitions(1) = struct('source','', 'destination','FreeFall', 'guard','', 'action','');
%     transitions(2) = struct('source','FreeFall', 'destination','FreeFall', ...
%         'guard','FreeFall.y <= 0 && abs(FreeFall.v) >= 0.5', ...
%         'action','FreeFall.v = -0.8 * FreeFall.v; FreeFall.y = abs(FreeFall.y);');
%     transitions(3) = struct('source','FreeFall', 'destination','Rest', ...
%         'guard','FreeFall.y <= 0 && abs(FreeFall.v) < 0.5', 'action','');
%
%     params = struct('g', 9.81);
%     outputs = {'v', 'y'};
%     [mdl, ch] = odeBuilder_cps(modes, transitions, params, outputs, 'bouncing_ball');
%
%   Example (pole vaulter - disjoint state):
%     opts.state_topology = 'disjoint';
%     opts.derived_outputs(1).name = 'x_pos';
%     opts.derived_outputs(1).expressions = {'Run_up','Run_up.px', ...
%         'Take_off','(Take_off.r+Pole)*cos(Take_off.theta)', 'Fly','Fly.xf'};
%     opts.derived_outputs(2).name = 'y_pos';
%     opts.derived_outputs(2).expressions = {'Run_up','Run_up.py', ...
%         'Take_off','(Take_off.r+Pole)*sin(Take_off.theta)-1', 'Fly','Fly.yf'};
%     transitions(2).direction = 'rising';  % px crosses -4 from below
%     transitions(3).direction = 'falling'; % theta crosses pi/2 from above

    %% Parse options
    if nargin < 6, opts = struct(); end
    solver   = getfield_default(opts, 'solver', 'ode45');
    stopTime = getfield_default(opts, 'stopTime', '10');
    maxStep  = getfield_default(opts, 'maxStep', 'auto');
    chartName = getfield_default(opts, 'chartName', mdl);
    inputNames = getfield_default(opts, 'inputs', {});
    stateTopology = getfield_default(opts, 'state_topology', 'shared');
    derivedOutputs = getfield_default(opts, 'derived_outputs', []);

    %% Assign parameters to base workspace
    paramNames = fieldnames(params);
    for i = 1:length(paramNames)
        assignin('base', paramNames{i}, params.(paramNames{i}));
    end

    %% Phase 0a: Validate 'from_transition' IC modes (Phase C)
    %  If a mode uses 'from_transition', verify it is NOT the initial mode
    %  and that at least one incoming transition has an action setting its states.
    initialMode = '';
    for i = 1:length(transitions)
        if isempty(transitions(i).source)
            initialMode = transitions(i).destination;
            break;
        end
    end
    if isempty(initialMode), initialMode = modes(1).name; end

    for i = 1:length(modes)
        m = modes(i);
        if ischar(m.ic) && strcmp(m.ic, 'from_transition')
            % Validate: cannot be initial mode
            if strcmp(m.name, initialMode)
                error('odeBuilder_cps:invalidIC', ...
                    'Mode "%s" uses ''from_transition'' but is the initial mode (must have explicit ICs).', m.name);
            end
            % Validate: at least one incoming transition has an action
            hasIncomingAction = false;
            for j = 1:length(transitions)
                if strcmp(transitions(j).destination, m.name) && ~isempty(transitions(j).action)
                    hasIncomingAction = true;
                    break;
                end
            end
            if ~hasIncomingAction
                warning('odeBuilder_cps:noTransitionAction', ...
                    'Mode "%s" uses ''from_transition'' but no incoming transition has an action setting its states.', m.name);
            end
            % Replace with empty struct for odeBuilder (ICs will come from transition)
            modes(i).ic = struct();
            fprintf('  Mode "%s": IC = from_transition (validated)\n', m.name);
        end
    end

    %% Phase 0b: Validate guard directions (Phase C)
    %  For transitions with a .direction field, check if the guard might fire
    %  immediately upon entering the source mode (guard true at source mode IC).
    for i = 1:length(transitions)
        tr = transitions(i);
        if isempty(tr.source), continue; end  % default transition, skip
        if ~isfield(tr, 'direction') || isempty(tr.direction), continue; end

        % Find source mode IC to evaluate guard at entry
        srcIdx = find(strcmp({modes.name}, tr.source));
        if isempty(srcIdx), continue; end
        srcIC = modes(srcIdx).ic;
        if ischar(srcIC), continue; end  % 'from_transition', can't check

        % Try to evaluate the guard with source mode ICs + params
        guardExpr = tr.guard;
        % Replace Mode.state with IC values for evaluation
        icFields = fieldnames(srcIC);
        testExpr = guardExpr;
        for k = 1:length(icFields)
            testExpr = regexprep(testExpr, ...
                [tr.source '\.' icFields{k}], num2str(srcIC.(icFields{k}), '%.10g'));
        end
        % Replace parameter names with values
        for k = 1:length(paramNames)
            testExpr = regexprep(testExpr, ['(?<!\w)' paramNames{k} '(?!\w)'], ...
                num2str(params.(paramNames{k}), '%.10g'));
        end

        try
            guardTrue = eval(testExpr);
            if guardTrue
                warning('odeBuilder_cps:guardTrueAtEntry', ...
                    ['Guard "%s" (transition %s->%s) is TRUE at source mode entry ICs.\n' ...
                     '  This means the transition will fire immediately.\n' ...
                     '  Direction specified: %s. Check guard polarity.'], ...
                    tr.guard, tr.source, tr.destination, tr.direction);
            end
        catch
            % Cannot evaluate (depends on runtime state), skip validation
        end
    end

    %% Phase 1: Build each mode's dynamics with odeBuilder (temporary models)
    fprintf('=== odeBuilder_cps: Building %s ===\n', mdl);
    tempModels = cell(length(modes), 1);
    for i = 1:length(modes)
        m = modes(i);

        if isfield(m, 'equations') && ~isempty(m.equations)
            eqStr = m.equations;
        else
            eqStr = '';
        end

        if isempty(eqStr)
            tempModels{i} = '';  % no-dynamics mode
            fprintf('  Mode "%s": no dynamics (static)\n', m.name);
            continue;
        end

        tempName = sprintf('cps_temp_%s_%d', mdl, i);
        try close_system(tempName, 0); catch; end

        % Use odeBuilder (handles constants, ICs, wiring internally)
        [~, ~, ~] = odeBuilder(eqStr, tempName, ...
            'Params', params, 'IC', m.ic, 'Logging', false, 'Arrange', false);
        tempModels{i} = tempName;

        nBlocks = length(find_system(tempName, 'SearchDepth', 1, 'Type', 'block'));
        fprintf('  Mode "%s": odeBuilder built %d blocks\n', m.name, nBlocks);
    end

    %% Phase 2: Create the CPS model with Stateflow chart
    % Clear slprj cache to prevent stale IC contamination from prior models
    slprjDir = fullfile(pwd, 'slprj');
    if isfolder(slprjDir)
        try rmdir(slprjDir, 's'); catch; end
        fprintf('  Cleared stale slprj cache\n');
    end

    try close_system(mdl, 0); catch; end
    new_system(mdl, 'Model');
    open_system(mdl);

    chartPath = [mdl '/' chartName];
    add_block('sflib/Chart', chartPath);
    rt = sfroot;
    chartObj = rt.find('-isa', 'Stateflow.Chart', '-and', 'Path', chartPath);
    chartObj.ChartUpdate = 'CONTINUOUS';
    chartObj.ActionLanguage = 'MATLAB';

    %% Phase 3: Create chart-level output data
    for i = 1:length(outputs)
        d = Stateflow.Data(chartObj);
        d.Name = [outputs{i} '_out'];
        d.Scope = 'Output';
        d.Props.Array.Size = '1';
        d.DataType = 'double';
    end

    %% Phase 3b: Declare chart-level parameters and locals for transition symbols
    %  Stateflow needs explicit data declarations for any variable used in
    %  guards or actions that isn't a state (Mode.state) or built-in.
    %  Distinguish: Parameters (known values) vs Locals (temporaries in actions).
    transitionSymbols = extract_transition_symbols(transitions, {modes.name});
    localSymbols = extract_local_symbols(transitions, {modes.name}, paramNames);
    for i = 1:length(transitionSymbols)
        sym = transitionSymbols{i};
        if ismember(sym, localSymbols)
            % Local variable (LHS assignment in action, not a known parameter)
            d = Stateflow.Data(chartObj);
            d.Name = sym;
            d.Scope = 'Local';
            d.Props.Array.Size = '1';
            d.DataType = 'double';
            fprintf('  Chart local: %s (action temporary)\n', sym);
        elseif ismember(sym, paramNames) && ~ismember(sym, inputNames)
            d = Stateflow.Data(chartObj);
            d.Name = sym;
            d.Scope = 'Parameter';
            d.Props.Array.Size = '1';
            d.DataType = 'double';
            fprintf('  Chart parameter: %s = %g\n', sym, params.(sym));
        end
    end

    %% Phase 3c: Declare chart-level input data for time-varying signals
    for i = 1:length(inputNames)
        d = Stateflow.Data(chartObj);
        d.Name = inputNames{i};
        d.Scope = 'Input';
        d.Props.Array.Size = '1';
        d.DataType = 'double';
        d.Port = i;
        fprintf('  Chart input: %s (port %d)\n', inputNames{i}, i);
    end

    %% Phase 4: Create SimulinkBasedStates and copy dynamics
    stateObjs = containers.Map();  % name -> SimulinkBasedState object
    xSpacing = 280;
    for i = 1:length(modes)
        m = modes(i);

        % Create SimulinkBasedState
        sbs = Stateflow.SimulinkBasedState(chartObj);
        sbs.Name = m.name;
        sbs.Position = [30 + (i-1)*xSpacing, 30, 230, 180];
        stateObjs(m.name) = sbs;

        statePath = [chartPath '/' m.name];

        if ~isempty(tempModels{i})
            % Copy blocks from odeBuilder temp model into SimulinkBasedState
            copy_blocks_to_state(tempModels{i}, statePath);

            % Name integrator states for remote access and set ICs
            integrators = find_system(statePath, 'SearchDepth', 1, 'BlockType', 'Integrator');
            icFields = fieldnames(m.ic);
            for j = 1:length(integrators)
                intName = get_param(integrators{j}, 'Name');
                % Strip trailing digit from odeBuilder naming: v1 -> v
                baseName = regexprep(intName, '\d+$', '');

                if ~isempty(icFields)
                    % Match integrator to IC by name
                    matchedIC = match_integrator_to_ic(intName, icFields);
                    if ~isempty(matchedIC)
                        set_param(integrators{j}, 'ContinuousStateAttributes', sprintf('''%s''', matchedIC));
                        set_param(integrators{j}, 'InitialCondition', num2str(m.ic.(matchedIC)));
                        fprintf('    State "%s.%s": IC = %g\n', m.name, matchedIC, m.ic.(matchedIC));
                    end
                else
                    % from_transition mode: no ICs, but still need CSA for remote access
                    % Use the base name (stripped of trailing digit)
                    csaName = baseName;
                    if isempty(csaName), csaName = intName; end
                    set_param(integrators{j}, 'ContinuousStateAttributes', sprintf('''%s''', csaName));
                    set_param(integrators{j}, 'InitialCondition', '0');
                    fprintf('    State "%s.%s": IC = from_transition (default 0)\n', m.name, csaName);
                end
            end

            % Replace Constant blocks for input variables with Inport blocks
            replace_constants_with_inports(statePath, inputNames);
        end

        % Wire outputs: for each chart output that matches a block in this state, add outport
        wire_state_outputs(statePath, outputs);

        % Remove outports that have no source (foreign to this mode)
        delete_unconnected_outports(statePath);

        % Set chart-level data InitialValue for CSA states (prevents stale cache override)
        if ~isempty(tempModels{i})
            icFields = fieldnames(m.ic);
            for j = 1:length(icFields)
                icName = icFields{j};
                icVal = m.ic.(icName);
                % Find chart-level data with matching name (created by CSA declaration)
                dataObj = chartObj.find('-isa', 'Stateflow.Data', 'Name', icName);
                if ~isempty(dataObj)
                    for dIdx = 1:numel(dataObj)
                        if strcmp(dataObj(dIdx).Scope, 'Local') || strcmp(dataObj(dIdx).Scope, 'Output')
                            dataObj(dIdx).Props.InitialValue = num2str(icVal, '%.10g');
                        end
                    end
                end
            end
        end

        fprintf('  State "%s" created and populated\n', m.name);
    end

    %% Phase 5: Add transitions
    %  Auto-create a default transition if the caller didn't provide one.
    %  A Stateflow chart MUST have a default transition or simulation fails.
    hasDefault = false;
    for i = 1:length(transitions)
        if isempty(transitions(i).source)
            hasDefault = true;
            break;
        end
    end
    if ~hasDefault
        t = Stateflow.Transition(chartObj);
        t.Destination = stateObjs(modes(1).name);
        t.DestinationOClock = 0;
        fprintf('  Transition: (auto-default) -> %s\n', modes(1).name);
    end

    for i = 1:length(transitions)
        tr = transitions(i);
        t = Stateflow.Transition(chartObj);

        if ~isempty(tr.source)
            t.Source = stateObjs(tr.source);
        end
        t.Destination = stateObjs(tr.destination);

        % Build label string: [guard]{action}
        label = '';
        if ~isempty(tr.guard)
            label = ['[' tr.guard ']'];
        end
        if ~isempty(tr.action)
            label = [label '{' tr.action '}'];
        end
        t.LabelString = label;

        % Position transitions to avoid overlaps
        if isempty(tr.source)
            t.DestinationOClock = 0;  % default: top
            fprintf('  Transition: (default) -> %s\n', tr.destination);
        elseif strcmp(tr.source, tr.destination)
            t.SourceOClock = 6;       % self-loop: bottom
            t.DestinationOClock = 8;
            fprintf('  Transition: %s -> %s (self)\n', tr.source, tr.destination);
        else
            % Determine clock positions based on relative positions
            srcIdx = find(strcmp({modes.name}, tr.source));
            dstIdx = find(strcmp({modes.name}, tr.destination));
            if dstIdx > srcIdx
                t.SourceOClock = 3;      % right
                t.DestinationOClock = 9; % left
            else
                t.SourceOClock = 9;
                t.DestinationOClock = 3;
            end
            fprintf('  Transition: %s -> %s\n', tr.source, tr.destination);
        end
    end

    %% Phase 5b: Add source blocks for chart inputs (feeds chart input ports)
    for i = 1:length(inputNames)
        srcBlkName = ['u_' inputNames{i}];
        add_block('simulink/Sources/Constant', [mdl '/' srcBlkName], ...
            'Value', inputNames{i});
        add_line(mdl, [srcBlkName '/1'], [chartName '/' num2str(i)], 'autorouting', 'smart');
        fprintf('  Input source: %s -> %s port %d\n', srcBlkName, chartName, i);
    end

    %% Phase 6: Add logging (ToWorkspace blocks outside chart)
    for i = 1:length(outputs)
        twsName = ['log_' outputs{i}];
        add_block('simulink/Sinks/To Workspace', [mdl '/' twsName], ...
            'VariableName', [outputs{i} '_log'], 'SaveFormat', 'Timeseries');
        add_line(mdl, [chartName '/' num2str(i)], [twsName '/1'], 'autorouting', 'smart');
    end

    %% Phase 6b: Disjoint-state topology metadata (Phase B)
    %  For disjoint-state models, store the derived_outputs spec and mode info
    %  for post-simulation stitching by the LLM or helper scripts.
    %  The mode_id cannot be reliably output from SimulinkBasedStates (they don't
    %  support entry actions), so we store it as metadata for post-processing.
    if strcmp(stateTopology, 'disjoint')
        fprintf('  Topology: disjoint-state (metadata stored for post-processing)\n');

        % Store derived output specs in base workspace for post-sim stitching
        if ~isempty(derivedOutputs)
            cps_derived = struct();
            cps_derived.outputs = derivedOutputs;
            cps_derived.modes = {modes.name};
            cps_derived.state_outputs = outputs;
            assignin('base', 'cps_derived_outputs', cps_derived);
            % Mark for InitFcn persistence (serialized in Phase 7b)
            derivedOutputsForInit = cps_derived;
            fprintf('  Derived outputs spec stored: %s\n', strjoin({derivedOutputs.name}, ', '));
            fprintf('  Use stitchCPSOutputs() after simulation to compute common-frame signals.\n');
        end
    end

    %% Phase 7: Configure solver and save
    set_param(mdl, 'StopTime', stopTime);
    set_param(mdl, 'SolverType', 'Variable-step', 'Solver', solver);
    if ~strcmp(maxStep, 'auto')
        set_param(mdl, 'MaxStep', maxStep);
    end
    % Disable ReturnWorkspaceOutputs so ToWorkspace blocks populate base workspace
    set_param(mdl, 'ReturnWorkspaceOutputs', 'off');

    %% Phase 7b: Write InitFcn so model runs standalone (Play button)
    initLines = {};
    initLines{end+1} = sprintf('%% InitFcn for %s (auto-generated by odeBuilder_cps)', mdl);
    for i = 1:length(paramNames)
        v = params.(paramNames{i});
        if isinteger(v) || (isnumeric(v) && mod(v,1) == 0 && abs(v) < 1e6)
            initLines{end+1} = sprintf('%s = %d;', paramNames{i}, v);
        else
            initLines{end+1} = sprintf('%s = %g;', paramNames{i}, v);
        end
    end
    set_param(mdl, 'InitFcn', strjoin(initLines, newline));
    fprintf('  InitFcn: %d parameters written\n', length(paramNames));

    %% Phase 7c: Store transition verification metadata (Phase C)
    %  Save verify specs for post-simulation checking by the LLM.
    %  The builder cannot run verification itself (needs simulation data),
    %  but it stores the specs so validateCPSTransitions() can check later.
    verifySpecs = struct('source',{},'destination',{},'type',{},...
        'source_expr',{},'dest_expr',{},'tolerance',{});
    for i = 1:length(transitions)
        tr = transitions(i);
        if isfield(tr, 'verify') && ~isempty(tr.verify)
            vs = tr.verify;
            k = numel(verifySpecs) + 1;
            verifySpecs(k).source = tr.source;
            verifySpecs(k).destination = tr.destination;
            verifySpecs(k).type = vs.type;
            verifySpecs(k).source_expr = vs.source_expr;
            verifySpecs(k).dest_expr = vs.dest_expr;
            if isfield(vs, 'tolerance')
                verifySpecs(k).tolerance = vs.tolerance;
            else
                verifySpecs(k).tolerance = 0.01;
            end
            fprintf('  Transition verify: %s->%s (%s check)\n', ...
                tr.source, tr.destination, vs.type);
        end
    end
    % Store verify specs in base workspace for retrieval during validation
    if ~isempty(verifySpecs)
        cps_verify_specs = struct();
        cps_verify_specs.transitions = verifySpecs;
        cps_verify_specs.modes = {modes.name};
        assignin('base', 'cps_verify_specs', cps_verify_specs);
        % Also append to InitFcn so it persists across sessions
        existingInit = get_param(mdl, 'InitFcn');
        verifyLine = sprintf('\ncps_verify_specs = struct(''transitions'',struct(''source'',{},''destination'',{},''type'',{},''source_expr'',{},''dest_expr'',{},''tolerance'',{}), ''modes'', {{%s}});', ...
            strjoin(cellfun(@(s)sprintf('''%s''',s), {modes.name}, 'Uni', false), ','));
        % Store each verify spec
        for vi = 1:numel(verifySpecs)
            vs = verifySpecs(vi);
            verifyLine = [verifyLine sprintf('\ncps_verify_specs.transitions(%d) = struct(''source'',''%s'',''destination'',''%s'',''type'',''%s'',''source_expr'',''%s'',''dest_expr'',''%s'',''tolerance'',%g);', ...
                vi, vs.source, vs.destination, vs.type, vs.source_expr, vs.dest_expr, vs.tolerance)]; %#ok<AGROW>
        end
        set_param(mdl, 'InitFcn', [existingInit verifyLine]);
    end

    %% Phase 7d: Persist cps_derived_outputs in InitFcn (Phase B fix)
    %  Without this, derived outputs are lost when model is reloaded in a
    %  fresh MATLAB session (assignin only stores to current workspace).
    if exist('derivedOutputsForInit', 'var') && ~isempty(derivedOutputsForInit)
        existingInit = get_param(mdl, 'InitFcn');
        derivedLine = sprintf('\n%% Derived outputs for stitchCPSOutputs (auto-generated)');
        derivedLine = [derivedLine sprintf('\ncps_derived_outputs = struct();')];
        % Modes
        modeStr = strjoin(cellfun(@(s)sprintf('''%s''',s), derivedOutputsForInit.modes, 'Uni', false), ',');
        derivedLine = [derivedLine sprintf('\ncps_derived_outputs.modes = {%s};', modeStr)];
        % State outputs
        stateStr = strjoin(cellfun(@(s)sprintf('''%s''',s), derivedOutputsForInit.state_outputs, 'Uni', false), ',');
        derivedLine = [derivedLine sprintf('\ncps_derived_outputs.state_outputs = {%s};', stateStr)];
        % Outputs (struct array with .name and .expressions)
        for doi = 1:numel(derivedOutputsForInit.outputs)
            dout = derivedOutputsForInit.outputs(doi);
            exprParts = cellfun(@(s)sprintf('''%s''',s), dout.expressions, 'Uni', false);
            exprStr = strjoin(exprParts, ',');
            derivedLine = [derivedLine sprintf('\ncps_derived_outputs.outputs(%d).name = ''%s'';', doi, dout.name)]; %#ok<AGROW>
            derivedLine = [derivedLine sprintf('\ncps_derived_outputs.outputs(%d).expressions = {%s};', doi, exprStr)]; %#ok<AGROW>
        end
        set_param(mdl, 'InitFcn', [existingInit derivedLine]);
        fprintf('  InitFcn: cps_derived_outputs persisted (%d derived outputs)\n', numel(derivedOutputsForInit.outputs));
    end

    Simulink.BlockDiagram.arrangeSystem(mdl);
    save_system(mdl);

    %% Cleanup temp models
    for i = 1:length(tempModels)
        if ~isempty(tempModels{i})
            close_system(tempModels{i}, 0);
        end
    end

    fprintf('=== odeBuilder_cps: %s built successfully ===\n', mdl);
end

%% ========== Helper Functions ==========

function copy_blocks_to_state(srcModel, targetPath)
%COPY_BLOCKS_TO_STATE  Copy all blocks and lines from srcModel into a SimulinkBasedState.
    % Copy blocks
    srcBlocks = find_system(srcModel, 'SearchDepth', 1, 'Type', 'block');
    for i = 1:length(srcBlocks)
        bname = get_param(srcBlocks{i}, 'Name');
        try
            add_block(srcBlocks{i}, [targetPath '/' bname]);
        catch
            % Skip if block already exists (e.g., name collision)
        end
    end

    % Copy lines
    srcLines = find_system(srcModel, 'FindAll', 'on', 'SearchDepth', 1, 'Type', 'line');
    for i = 1:length(srcLines)
        lh = srcLines(i);
        srcPort = get_param(lh, 'SrcPortHandle');
        dstPorts = get_param(lh, 'DstPortHandle');
        srcBlkName = get_param(get_param(srcPort, 'Parent'), 'Name');
        srcPortNum = get_param(srcPort, 'PortNumber');

        for j = 1:length(dstPorts)
            dstBlkName = get_param(get_param(dstPorts(j), 'Parent'), 'Name');
            dstPortNum = get_param(dstPorts(j), 'PortNumber');
            try
                add_line(targetPath, ...
                    sprintf('%s/%d', srcBlkName, srcPortNum), ...
                    sprintf('%s/%d', dstBlkName, dstPortNum), ...
                    'autorouting', 'smart');
            catch
                % Skip if line already exists
            end
        end
    end
end

function matchedIC = match_integrator_to_ic(intName, icFields)
%MATCH_INTEGRATOR_TO_IC  Match an integrator block name to an IC field.
%   odeBuilder names integrators '<state>1' (e.g., 'v1' for state 'v').
%   Try exact match first, then strip trailing digits.
    matchedIC = '';
    % Exact match
    if ismember(intName, icFields)
        matchedIC = intName;
        return;
    end
    % Strip trailing digits
    baseName = regexprep(intName, '\d+$', '');
    if ismember(baseName, icFields)
        matchedIC = baseName;
        return;
    end
    % Try lowercase
    for k = 1:length(icFields)
        if strcmpi(intName, icFields{k}) || strcmpi(baseName, icFields{k})
            matchedIC = icFields{k};
            return;
        end
    end
end

function wire_state_outputs(statePath, outputs)
%WIRE_STATE_OUTPUTS  Wire integrator outputs to chart outports inside a SimulinkBasedState.
%   For each output name, find the matching integrator and wire to the
%   corresponding outport (auto-created by SimulinkBasedState from chart data).
    existingOutports = find_system(statePath, 'SearchDepth', 1, 'BlockType', 'Outport');
    integrators = find_system(statePath, 'SearchDepth', 1, 'BlockType', 'Integrator');

    for i = 1:length(outputs)
        outName = [outputs{i} '_out'];
        % Find the outport
        outBlk = '';
        for j = 1:length(existingOutports)
            if strcmp(get_param(existingOutports{j}, 'Name'), outName)
                outBlk = existingOutports{j};
                break;
            end
        end
        if isempty(outBlk), continue; end

        % Find the matching integrator
        for j = 1:length(integrators)
            intName = get_param(integrators{j}, 'Name');
            baseName = regexprep(intName, '\d+$', '');
            if strcmp(intName, outputs{i}) || strcmp(baseName, outputs{i})
                try
                    add_line(statePath, [intName '/1'], [outName '/1'], 'autorouting', 'smart');
                catch ME
                    builderConfig('warn', sprintf('CPS output wire failed %s->%s: %s', intName, outName, ME.message));
                end
                break;
            end
        end
    end

    % For static modes (no integrators), wire Constant blocks that match output names
    if isempty(integrators)
        constants = find_system(statePath, 'SearchDepth', 1, 'BlockType', 'Constant');
        for i = 1:length(existingOutports)
            outName = get_param(existingOutports{i}, 'Name');
            % Strip '_out' suffix to get the variable name
            varName = regexprep(outName, '_out$', '');
            % Find matching Constant by name
            for j = 1:length(constants)
                cName = get_param(constants{j}, 'Name');
                if strcmp(cName, varName)
                    try
                        add_line(statePath, [cName '/1'], [outName '/1'], 'autorouting', 'smart');
                    catch ME
                        builderConfig('warn', sprintf('CPS constant wire failed %s->%s: %s', cName, outName, ME.message));
                    end
                    break;
                end
            end
        end
    end
end

function delete_unconnected_outports(statePath)
%DELETE_UNCONNECTED_OUTPORTS  Remove outport blocks with no source connection.
%   Stateflow auto-creates outports in every SimulinkBasedState for each chart
%   Output data item. Modes that don't produce a given output should have that
%   outport deleted — Stateflow will output 0 for missing outports automatically.
%   Deletes in reverse port order to avoid port renumbering issues.
    outports = find_system(statePath, 'SearchDepth', 1, 'BlockType', 'Outport');
    toDelete = {};
    for i = 1:length(outports)
        lh = get_param(outports{i}, 'LineHandles');
        if lh.Inport == -1
            toDelete{end+1} = outports{i}; %#ok<AGROW>
        end
    end
    % Delete in reverse port order to avoid renumbering cascade
    portNums = zeros(length(toDelete), 1);
    for i = 1:length(toDelete)
        portNums(i) = str2double(get_param(toDelete{i}, 'Port'));
    end
    [~, sortIdx] = sort(portNums, 'descend');
    for i = 1:length(toDelete)
        name = get_param(toDelete{sortIdx(i)}, 'Name');
        delete_block(toDelete{sortIdx(i)});
        fprintf('    Removed unused outport: %s\n', name);
    end
end

function symbols = extract_transition_symbols(transitions, modeNames)
%EXTRACT_TRANSITION_SYMBOLS  Find parameter names used in transition guards/actions.
%   Extracts all MATLAB identifiers from guard and action strings, then removes
%   known non-parameters: mode names, state accessors (Mode.state), built-in
%   functions, and numeric literals.
    allText = '';
    for i = 1:length(transitions)
        allText = [allText ' ' transitions(i).guard ' ' transitions(i).action]; %#ok<AGROW>
    end

    % Extract all identifiers
    tokens = regexp(allText, '[A-Za-z_]\w*', 'match');
    tokens = unique(tokens);

    % Remove mode names
    tokens = setdiff(tokens, modeNames);

    % Remove MATLAB built-ins and common functions used in guards
    builtins = {'abs', 'max', 'min', 'sqrt', 'sin', 'cos', 'tan', 'exp', 'log', ...
                'true', 'false', 'pi', 'inf', 'nan', 'end'};
    tokens = setdiff(tokens, builtins);

    % Remove state accessor suffixes (e.g., 'we' from 'Slipping.we' is a state, not a param)
    stateNames = {};
    for i = 1:length(transitions)
        % Find patterns like ModeName.stateName
        matches = regexp([transitions(i).guard ' ' transitions(i).action], ...
            '(\w+)\.(\w+)', 'tokens');
        for j = 1:length(matches)
            stateNames{end+1} = matches{j}{2}; %#ok<AGROW>
        end
    end
    tokens = setdiff(tokens, unique(stateNames));

    symbols = tokens(:)';
end

function locals = extract_local_symbols(transitions, modeNames, paramNames)
%EXTRACT_LOCAL_SYMBOLS  Find temporary variables in transition actions.
%   A symbol is LOCAL if it appears on the LHS of an assignment in an action
%   AND is NOT a known parameter AND is NOT a Mode.state accessor.
%   Examples: "L = r + Pole; xf = L*cos(th)" -> L is local (plain LHS),
%   but "Fly.xf = ..." is a state access (not local).
    locals = {};
    for i = 1:length(transitions)
        action = transitions(i).action;
        if isempty(action), continue; end

        % Split action into statements (semicolon-separated)
        stmts = strsplit(action, ';');
        for j = 1:length(stmts)
            stmt = strtrim(stmts{j});
            if isempty(stmt), continue; end

            % Match simple assignment: identifier = expr (NOT Mode.identifier = expr)
            match = regexp(stmt, '^([A-Za-z_]\w*)\s*=', 'tokens', 'once');
            if ~isempty(match)
                sym = match{1};
                % Check it's not a state accessor (no dot prefix before it)
                % Check it's not a known parameter
                if ~ismember(sym, paramNames) && ~ismember(sym, modeNames)
                    locals{end+1} = sym; %#ok<AGROW>
                end
            end
        end
    end
    locals = unique(locals);
end

function val = getfield_default(s, field, default)
%GETFIELD_DEFAULT  Get struct field or return default if missing.
    if isfield(s, field)
        val = s.(field);
    else
        val = default;
    end
end

function replace_constants_with_inports(statePath, inputNames)
%REPLACE_CONSTANTS_WITH_INPORTS  Swap Constant blocks for Inport blocks.
%   For each variable name in inputNames, find the matching Constant block
%   inside statePath, delete it, and add an Inport block with the correct
%   port number so it connects to the chart-level input signal.
    for k = 1:length(inputNames)
        varName = inputNames{k};
        % odeBuilder names input Constants with 'u_' prefix (e.g., 'u_F')
        constBlocks = find_system(statePath, 'SearchDepth', 1, ...
            'BlockType', 'Constant', 'Name', ['u_' varName]);
        if isempty(constBlocks)
            % Fallback: try bare name (legacy or Fcn-path models)
            constBlocks = find_system(statePath, 'SearchDepth', 1, ...
                'BlockType', 'Constant', 'Name', varName);
        end
        % Find the Inport that Stateflow auto-created for this chart Input
        existingInport = find_system(statePath, 'SearchDepth', 1, ...
            'BlockType', 'Inport', 'Name', varName);

        for c = 1:length(constBlocks)
            blk = constBlocks{c};
            blkName = get_param(blk, 'Name');
            blkPos = get_param(blk, 'Position');
            ph = get_param(blk, 'PortHandles');

            % Get the output line and its destinations
            lineH = get_param(ph.Outport(1), 'Line');
            if lineH == -1
                delete_block(blk);
                continue;
            end
            dstPorts = get_param(lineH, 'DstPortHandle');

            % Delete line from Constant
            delete_line(lineH);

            % Delete the Constant block
            delete_block(blk);

            % Wire existing Stateflow-created Inport to the original destinations
            if ~isempty(existingInport)
                inpPH = get_param(existingInport{1}, 'PortHandles');
                for j = 1:length(dstPorts)
                    add_line(statePath, inpPH.Outport(1), dstPorts(j), ...
                        'autorouting', 'smart');
                end
                fprintf('    Rewired %s -> existing Inport "%s"\n', blkName, varName);
            else
                % No Stateflow Inport exists — create one (shouldn't happen normally)
                inpBlk = [statePath '/' varName];
                add_block('built-in/Inport', inpBlk, ...
                    'Position', blkPos, 'Port', num2str(k));
                newPH = get_param(inpBlk, 'PortHandles');
                for j = 1:length(dstPorts)
                    add_line(statePath, newPH.Outport(1), dstPorts(j), ...
                        'autorouting', 'smart');
                end
                fprintf('    Created Inport "%s" (port %d)\n', varName, k);
            end
        end
    end
end

