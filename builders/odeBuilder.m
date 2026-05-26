function [c, m, cellEq, info] = odeBuilder(varargin)
%ODEBUILDER Build Simulink model from LaTeX ODE/algebraic equations.
%
%   [c, m, cellEq, info] = odeBuilder(eqStr, mdl)
%   [c, m, cellEq, info] = odeBuilder(eqStr, mdl, Name, Value, ...)
%   info = odeBuilder('info')
%
%   ODEBUILDER is the primary builder plugin for xToSimV2. It parses LaTeX
%   equation strings, constructs a computational graph, and generates a
%   Simulink model with correctly wired blocks.
%
%   Unlike legacy builders, odeBuilder:
%     - Sorts algebraic equations before ODEs automatically
%     - Sets Constant block values to parameter variable names (no post-fix)
%     - Wires algebraic outputs to ODE consumers automatically
%     - Sets integrator ICs from parameters
%     - Accepts both char and string array input
%     - Supports full LaTeX: \frac{}{}, \dot{}, \sin, \cos, \tan, \exp, \log, ^
%
%   Mode 1: Info query
%     info = odeBuilder('info')
%     Returns struct with .name, .description, .capabilities, .accepts
%
%   Mode 2: Build
%     [c, m, cellEq, info] = odeBuilder(eqStr, mdl, ...)
%
%   Inputs:
%     eqStr  — Equation string. Either:
%              - char vector: '"eq1" "eq2" "eq3"' (space-separated, double-quoted)
%              - string array: ["eq1", "eq2", "eq3"]
%              - cell array: {'eq1', 'eq2', 'eq3'}
%     mdl    — Name for the Simulink model to create
%
%   Name-Value pairs:
%     'Params'  — struct of parameter name-value pairs (set in InitFcn)
%     'IC'      — struct of initial conditions (state_name -> value)
%     'Logging' — logical, enable signal logging (default: true)
%     'Arrange' — logical, auto-arrange blocks (default: true)
%
%   Outputs:
%     c       — Computational graph (compGraph-compatible struct)
%     m       — Model mapping (modelBuilder-compatible struct)
%     cellEq  — Cell array of individual equation strings
%     info    — Build info struct (timing, block count, warnings)
%
%   The c and m outputs are compatible with createHierarchy — they provide
%   the same nodeListOfEq/nodeToBlock mapping that createHierarchy reads.
%
%   Example:
%     eqStr = '"\dot{x} = v" "\dot{v} = (-k*x - b*v + F)/m"';
%     [c, m, cellEq] = odeBuilder(eqStr, 'spring_damper', ...
%         'Params', struct('k',100,'b',10,'m',1,'F',0), ...
%         'IC', struct('x',0,'v',0));
%
%   See also: createHierarchy

%% Mode 1: Info query
if nargin == 1 && ischar(varargin{1}) && strcmp(varargin{1}, 'info')
    c = struct();
    c.name = 'odeBuilder';
    c.description = 'Builds Simulink models from LaTeX ODE and algebraic equations';
    c.capabilities = {'ode', 'algebraic', 'nonlinear', 'trigonometric', 'polynomial', 'cross-product'};
    c.accepts = {'latex_equations', 'char_vector', 'string_array', 'cell_array'};
    m = []; cellEq = []; info = [];
    return;
end

%% Mode 2: Build
tStart = tic;
warnings = {};

% Parse inputs
p = inputParser;
p.addRequired('eqStr');
p.addRequired('mdl', @ischar);
p.addParameter('Params', struct(), @isstruct);
p.addParameter('IC', struct(), @isstruct);
p.addParameter('Logging', true, @islogical);
p.addParameter('Arrange', true, @islogical);
p.addParameter('UseFcn', 'auto', @(x) islogical(x) || ischar(x));
p.parse(varargin{:});

eqStr = p.Results.eqStr;
mdl = p.Results.mdl;
params = p.Results.Params;
ics = p.Results.IC;
doLogging = p.Results.Logging;
doArrange = p.Results.Arrange;
useFcnOpt = p.Results.UseFcn;

%% Step 1: Normalize input to cell array of equation strings
cellEq = normalizeInput(eqStr);
fprintf('odeBuilder: %d equations\n', numel(cellEq));

%% Step 2: Classify and sort equations (algebraics first, then ODEs)
%  Also extract event/reset equations — they don't go through the graph builder.
[cellEq, eqTypes, eventEqs, resetEqs] = classifyAndSort(cellEq);
nAlg = sum(strcmp(eqTypes, 'algebraic'));
nODE = sum(strcmp(eqTypes, 'ode'));
nEvent = numel(eventEqs);
nReset = numel(resetEqs);
fprintf('  %d algebraic, %d ODE', nAlg, nODE);
if nEvent > 0 || nReset > 0
    fprintf(', %d event, %d reset', nEvent, nReset);
end
fprintf('\n');

%% Step 2b: Fcn block fast path (for algebraic-only systems)
% Decide whether to use Fcn blocks: 'auto' uses them when all-algebraic and no events
if ischar(useFcnOpt) && strcmp(useFcnOpt, 'auto')
    useFcn = (nODE == 0) && (nEvent == 0) && (nReset == 0) && (nAlg >= 2);
else
    useFcn = logical(useFcnOpt) && (nODE == 0) && (nEvent == 0);
end

if useFcn
    [c, m, info] = buildFcnModel(mdl, cellEq, params, ics, doLogging, doArrange);
    info.buildTime = toc(tStart);
    fprintf('odeBuilder [Fcn mode]: done in %.2fs (%d blocks)\n', info.buildTime, info.nBlocks);
    return;
end

%% Step 3: Parse each equation into AST
asts = cell(1, numel(cellEq));
for i = 1:numel(cellEq)
    asts{i} = parseLatex(cellEq{i});
end

%% Step 4: Build computational graph
c = buildCompGraph(asts, cellEq);

%% Step 5: Create Simulink model and map graph to blocks
% Pre-assign parameters to base workspace so Constant blocks validate during build
paramFields = fieldnames(params);
for pi = 1:numel(paramFields)
    assignin('base', paramFields{pi}, params.(paramFields{pi}));
end

try
    bdclose(mdl);
catch
end
new_system(mdl);
open_system(mdl);
[m, warnings] = buildSimulinkModel(mdl, c, asts, cellEq, eqTypes, params, warnings);

%% Step 6: Write InitFcn callback (model is self-contained — runs from Play button)
writeInitFcnCallback(mdl, params, ics);

%% Step 7: Count algebraic-to-ODE connections (actual wiring done in buildSimulinkModel pass 2)
nWired = countAlgebraicConsumers(cellEq, eqTypes);

%% Step 7b: Wire event/reset logic (zero-crossing + integrator reset)
if nEvent > 0
    wireEvents(mdl, m, eventEqs, resetEqs, params);
    fprintf('  Wired %d event(s) with %d reset action(s)\n', nEvent, nReset);
end

%% Step 8: Set integrator ICs (after wireEvents so external IC mode is known)
if ~isempty(fieldnames(ics))
    setICs(mdl, m, ics);
end

%% Step 9: Signal logging
if doLogging
    addLogging(mdl, m, eqTypes, cellEq);
end

%% Step 10: Auto-arrange (beautifyFlat for clean signal-flow layout)
if doArrange
    try
        beautifyFlat(mdl, 'Recurse', false, 'Verbose', false);
    catch
        % Fallback to basic arrangeSystem if beautifyFlat fails
        try
            Simulink.BlockDiagram.arrangeSystem(mdl);
        catch
        end
    end
end

%% Step 11: Save
save_system(mdl);

%% Build info
info.buildTime = toc(tStart);
info.nBlocks = numel(find_system(mdl, 'SearchDepth', 1, 'Type', 'Block'));
info.nEquations = numel(cellEq);
info.nODE = nODE;
info.nAlgebraic = nAlg;
info.nEvent = nEvent;
info.nReset = nReset;
info.nWired = nWired;
info.warnings = warnings;
fprintf('odeBuilder: done in %.2fs (%d blocks)\n', info.buildTime, info.nBlocks);

end

%% ========================================================================
%  FCN BLOCK FAST PATH — builds algebraic systems using Fcn blocks
%  ========================================================================
function [c, m, info] = buildFcnModel(mdl, cellEq, params, ics, doLogging, doArrange)
%BUILDFCNMODEL Build an all-algebraic model using Fcn blocks (one per equation).
%   Produces: Constant (params in InitFcn) → Fcn blocks → Outports
%   Each equation becomes ONE Fcn block. Intermediate results chain via internal signals.

    INPUT_PREFIX = 'u_';  % Must match top-level constant
    paramNames = fieldnames(params);

    % Parse each equation into LHS = RHS
    nEq = numel(cellEq);
    lhsNames = cell(1, nEq);
    rhsExprs = cell(1, nEq);
    for i = 1:nEq
        eqParts = strsplit(cellEq{i}, '=');
        lhsNames{i} = strtrim(eqParts{1});
        rhsExprs{i} = strtrim(strjoin(eqParts(2:end), '='));  % handle >= in expr
    end

    % Determine dependency order: which LHS names appear in later RHS
    % Build adjacency: eq j depends on eq i if lhsNames{i} appears in rhsExprs{j}
    depMatrix = false(nEq, nEq);
    for j = 1:nEq
        for i = 1:nEq
            if i ~= j && ~isempty(regexp(rhsExprs{j}, ['(?<![a-zA-Z_])' lhsNames{i} '(?![a-zA-Z_0-9])'], 'once'))
                depMatrix(j, i) = true;
            end
        end
    end
    % Topological sort
    order = topoSort(depMatrix);

    % Identify external inputs: variables in RHS that are NOT params and NOT LHS of any eq
    allRhsVars = {};
    builtins = {'max','min','abs','sign','tanh','sin','cos','tan','exp','log','sqrt','atan2','asin','acos','pi','mod','rem','floor','ceil','round'};
    for i = 1:nEq
        expr = rhsExprs{i};
        [starts, ends] = regexp(expr, '[a-zA-Z_][a-zA-Z_0-9]*');
        for k = 1:numel(starts)
            name = expr(starts(k):ends(k));
            % Skip if followed by '(' — it's a function call, not a variable
            if ends(k) < numel(expr)
                rest = strtrim(expr(ends(k)+1:end));
                if ~isempty(rest) && rest(1) == '('
                    continue;
                end
            end
            allRhsVars{end+1} = name; %#ok<AGROW>
        end
    end
    allRhsVars = unique(allRhsVars);
    % Remove params, LHS names, and built-in functions/constants
    externalInputs = setdiff(allRhsVars, [paramNames', lhsNames, builtins]);
    externalInputs = sort(externalInputs);
    nInputs = numel(externalInputs);

    % Identify outputs: LHS names that are NOT used by any other RHS (final outputs)
    % Actually: ALL LHS are outputs (user picks which to expose via interface)
    % For Fcn mode: mark the last equations in topo order as outputs
    outputNames = lhsNames;

    %% Create model
    try, bdclose(mdl); catch, end
    new_system(mdl);
    open_system(mdl);

    % Write InitFcn with params
    writeInitFcnCallback(mdl, params, ics);

    % Assign params to workspace for sim
    for pi = 1:numel(paramNames)
        assignin('base', paramNames{pi}, params.(paramNames{pi}));
    end

    % Assign external inputs to base workspace with zero defaults
    % (allows standalone verification sim; replaced during composition)
    for ei = 1:numel(externalInputs)
        assignin('base', externalInputs{ei}, 0);
    end

    %% Create Constant blocks for each external input (prefixed for auto-discovery during composition)
    xOffset = 50;
    yOffset = 50;
    ySpacing = 60;

    inputHandles = containers.Map();
    inputBlkNames = containers.Map();  % maps variable name → prefixed block name
    for i = 1:nInputs
        varName = externalInputs{i};
        blkName = [INPUT_PREFIX varName];  % e.g., 'u_Ft', 'u_Vi'
        blkPath = [mdl '/' blkName];
        add_block('simulink/Sources/Constant', blkPath, ...
            'Value', varName, ...
            'Position', [xOffset, yOffset + (i-1)*ySpacing, xOffset+80, yOffset + (i-1)*ySpacing + 30]);
        inputHandles(varName) = get_param(blkPath, 'Handle');
        inputBlkNames(varName) = blkName;
    end

    %% Create Fcn blocks in topological order
    fcnX = xOffset + 250;
    fcnWidth = 200;
    fcnHandles = containers.Map();

    for idx = 1:nEq
        i = order(idx);
        lhs = lhsNames{i};
        rhs = rhsExprs{i};

        % Replace parameter names with their values (inline)
        expr = rhs;
        for pi = 1:numel(paramNames)
            pName = paramNames{pi};
            pVal = params.(pName);
            % Replace whole-word occurrences
            expr = regexprep(expr, ['(?<![a-zA-Z_])' pName '(?![a-zA-Z_0-9])'], num2str(pVal, '%.10g'));
        end

        % Collect signal inputs for this equation (external inputs + upstream LHS)
        eqInputs = {};
        % Check which external inputs are used
        for ei = 1:nInputs
            if ~isempty(regexp(expr, ['(?<![a-zA-Z_])' externalInputs{ei} '(?![a-zA-Z_0-9])'], 'once'))
                eqInputs{end+1} = externalInputs{ei}; %#ok<AGROW>
            end
        end
        % Check which upstream LHS vars are used
        for j = 1:nEq
            if depMatrix(i, j)
                eqInputs{end+1} = lhsNames{j}; %#ok<AGROW>
            end
        end

        % Replace signal names with u(1), u(2), ...
        fcnExpr = expr;
        for ui = 1:numel(eqInputs)
            fcnExpr = regexprep(fcnExpr, ['(?<![a-zA-Z_])' eqInputs{ui} '(?![a-zA-Z_0-9])'], sprintf('u(%d)', ui));
        end

        % Handle edge case: no inputs → constant expression
        if isempty(eqInputs)
            fcnExpr = expr;  % pure numeric after param inlining
        end

        % Expand max/min calls to avoid Fcn block u(i)-inside-function bug
        % Simulink Fcn blocks can't parse u(i) nested in function arguments
        fcnExpr = expandMaxMin(fcnExpr);

        % Create Fcn block
        blkPath = [mdl '/' lhs];
        yPos = yOffset + (idx-1)*ySpacing;
        add_block('simulink/User-Defined Functions/Fcn', blkPath, ...
            'Expr', fcnExpr, ...
            'Position', [fcnX, yPos, fcnX+fcnWidth, yPos+30]);
        fcnHandles(lhs) = get_param(blkPath, 'Handle');

        % Wire inputs via Mux if >1, or directly if 1
        if numel(eqInputs) > 1
            muxPath = [mdl '/Mux_' lhs];
            muxX = fcnX - 80;
            add_block('simulink/Signal Routing/Mux', muxPath, ...
                'Inputs', num2str(numel(eqInputs)), ...
                'Position', [muxX, yPos-10, muxX+10, yPos+numel(eqInputs)*20+10]);
            % Wire mux output to Fcn input
            add_line(mdl, ['Mux_' lhs '/1'], [lhs '/1'], 'autorouting', 'smart');
            % Wire each input to mux
            for ui = 1:numel(eqInputs)
                srcName = eqInputs{ui};
                % External inputs have prefixed block names
                if inputBlkNames.isKey(srcName)
                    srcBlk = inputBlkNames(srcName);
                else
                    srcBlk = srcName;  % upstream LHS — block name = variable name
                end
                add_line(mdl, [srcBlk '/1'], ['Mux_' lhs '/' num2str(ui)], 'autorouting', 'smart');
            end
        elseif numel(eqInputs) == 1
            srcName = eqInputs{1};
            if inputBlkNames.isKey(srcName)
                srcBlk = inputBlkNames(srcName);
            else
                srcBlk = srcName;
            end
            add_line(mdl, [srcBlk '/1'], [lhs '/1'], 'autorouting', 'smart');
        end
        % If no inputs, Fcn evaluates a constant expression — no wiring needed
    end

    %% Add Outport blocks for final outputs (not consumed by another equation)
    finalOutputs = {};
    for i = 1:nEq
        isConsumed = any(depMatrix(:, i));
        if ~isConsumed
            finalOutputs{end+1} = lhsNames{i}; %#ok<AGROW>
        end
    end

    outX = fcnX + fcnWidth + 100;
    for i = 1:numel(finalOutputs)
        outName = finalOutputs{i};
        % Outport gets the clean signal name. Rename conflicting Fcn block.
        outPortName = outName;
        conflictPath = [mdl '/' outName];
        try
            get_param(conflictPath, 'Handle');
            set_param(conflictPath, 'Name', [outName '_fcn']);
        catch
        end
        outPath = [mdl '/' outPortName];
        yPos = yOffset + (i-1)*ySpacing;
        add_block('simulink/Commonly Used Blocks/Out1', outPath, ...
            'Position', [outX, yPos, outX+30, yPos+14]);
        % Wire from Fcn block (renamed to _fcn) to Outport
        add_line(mdl, [outName '_fcn/1'], [outPortName '/1'], 'autorouting', 'smart');
    end

    %% Signal logging on Fcn block outputs
    if doLogging
        for i = 1:numel(finalOutputs)
            outName = finalOutputs{i};
            ph = get_param([mdl '/' outName '_fcn'], 'PortHandles');
            if ~isempty(ph.Outport)
                set_param(ph.Outport(1), 'DataLogging', 'on', 'DataLoggingName', outName);
            end
        end
    end

    %% Layout
    if doArrange
        Simulink.BlockDiagram.arrangeSystem(mdl);
    end

    %% Save
    save_system(mdl);

    %% Return info (compatible with odeBuilder output format)
    c = struct();
    c.name = mdl;
    m = struct();
    m.name = mdl;
    info = struct();
    info.nBlocks = numel(find_system(mdl, 'SearchDepth', 1, 'Type', 'Block'));
    info.nEquations = nEq;
    info.nODE = 0;
    info.nAlgebraic = nEq;
    info.nEvent = 0;
    info.nReset = 0;
    info.nWired = 0;
    info.warnings = {};
    info.fcnMode = true;
    info.externalInputs = externalInputs;
    info.finalOutputs = finalOutputs;
end

function order = topoSort(depMatrix)
%TOPOSORT Topological sort of equations given dependency matrix.
    n = size(depMatrix, 1);
    inDegree = sum(depMatrix, 2);
    order = zeros(1, n);
    queue = find(inDegree == 0)';
    idx = 0;
    while ~isempty(queue)
        node = queue(1);
        queue(1) = [];
        idx = idx + 1;
        order(idx) = node;
        % Remove edges from this node
        dependents = find(depMatrix(:, node));
        for d = dependents'
            inDegree(d) = inDegree(d) - 1;
            if inDegree(d) == 0
                queue(end+1) = d; %#ok<AGROW>
            end
        end
    end
    % If cycle detected, append remaining in original order
    if idx < n
        remaining = setdiff(1:n, order(1:idx));
        order(idx+1:n) = remaining;
    end
end

function expr = expandMaxMin(expr)
%EXPANDMAXMIN Replace max(a,b)/min(a,b) with abs-based equivalents.
%   Simulink Fcn blocks cannot parse u(i) nested inside max/min/sign arguments.
%   max(a,b) → ((a)+(b)+abs((a)-(b)))/2
%   min(a,b) → ((a)+(b)-abs((a)-(b)))/2
%   sign(x) → sgn(x)  (Fcn block uses C-style 'sgn', not MATLAB 'sign')
    expr = regexprep(expr, '(?<![a-zA-Z_])sign(?=\()', 'sgn');
    maxIter = 20;  % prevent infinite loops
    for iter = 1:maxIter
        % Find innermost max( or min( — one that has no nested max/min inside
        [startIdx, tokIdx] = regexp(expr, '(max|min)\(', 'start', 'tokenExtents');
        if isempty(startIdx), break; end
        % Process the FIRST occurrence
        funcStart = startIdx(1);
        funcName = expr(tokIdx{1}(1):tokIdx{1}(2));
        % Find the matching closing paren and comma separator
        parenStart = funcStart + length(funcName);  % position of '('
        depth = 1;
        commaPos = 0;
        pos = parenStart + 1;
        while pos <= length(expr) && depth > 0
            ch = expr(pos);
            if ch == '(', depth = depth + 1;
            elseif ch == ')', depth = depth - 1;
            elseif ch == ',' && depth == 1, commaPos = pos;
            end
            pos = pos + 1;
        end
        if commaPos == 0 || depth ~= 0, break; end  % malformed, skip
        parenEnd = pos - 1;
        argA = strtrim(expr(parenStart+1:commaPos-1));
        argB = strtrim(expr(commaPos+1:parenEnd-1));
        if strcmp(funcName, 'max')
            replacement = sprintf('(((%s)+(%s)+abs((%s)-(%s)))/2)', argA, argB, argA, argB);
        else
            replacement = sprintf('(((%s)+(%s)-abs((%s)-(%s)))/2)', argA, argB, argA, argB);
        end
        expr = [expr(1:funcStart-1) replacement expr(parenEnd+1:end)];
    end
end

%% ========================================================================
%  HELPER FUNCTIONS
%  ========================================================================

function cellEq = normalizeInput(eqStr)
%NORMALIZEINPUT Convert any input format to cell array of equation strings.
    if iscell(eqStr)
        cellEq = eqStr(:)';
    elseif isstring(eqStr)
        cellEq = cellstr(eqStr(:)');
    elseif ischar(eqStr)
        % Format: '"eq1" "eq2" "eq3"' — extract quoted segments
        tokens = regexp(eqStr, '"([^"]+)"', 'tokens');
        if ~isempty(tokens)
            cellEq = cellfun(@(t) t{1}, tokens, 'UniformOutput', false);
        elseif contains(eqStr, newline)
            % Newline-separated equations (e.g., from strjoin({...}, '\n'))
            cellEq = strsplit(eqStr, newline);
            cellEq = cellEq(~cellfun(@isempty, strtrim(cellEq)));
        elseif contains(eqStr, ';')
            % Semicolon-separated equations
            cellEq = strsplit(eqStr, ';');
            cellEq = cellEq(~cellfun(@isempty, strtrim(cellEq)));
        else
            % Single equation without quotes
            cellEq = {strtrim(eqStr)};
        end
    else
        error('odeBuilder:badInput', 'eqStr must be char, string, or cell array');
    end
    % Trim whitespace
    cellEq = cellfun(@strtrim, cellEq, 'UniformOutput', false);
end

function [cellEq, eqTypes, eventEqs, resetEqs] = classifyAndSort(cellEq)
%CLASSIFYANDSORT Classify equations as ODE, algebraic, event, or reset.
%   Event equations: contain >= or <= (zero-crossing conditions)
%   Reset equations: contain comma-separated assignments like "v = -0.8*v, h = 0"
%   These are extracted from cellEq (not passed to the graph builder).
    n = numel(cellEq);
    types = cell(1, n);

    for i = 1:n
        eq = cellEq{i};
        if contains(eq, '>=') || contains(eq, '<=')
            types{i} = 'event';
        elseif ~contains(eq, '\dot{') && hasTopLevelComma(eq)
            % Comma-separated resets: "v = -0.8*v, h = 0"
            types{i} = 'reset';
        elseif contains(eq, '\dot{')
            types{i} = 'ode';
        else
            types{i} = 'algebraic';
        end
    end

    % Extract event and reset equations
    isEvent = strcmp(types, 'event');
    isReset = strcmp(types, 'reset');
    eventEqs = cellEq(isEvent);
    resetEqs = cellEq(isReset);

    % Keep only ODE and algebraic for the graph builder
    keepMask = ~isEvent & ~isReset;
    cellEq = cellEq(keepMask);
    types = types(keepMask);

    % Sort: algebraics first, then ODEs (preserving relative order within each)
    isAlg = strcmp(types, 'algebraic');
    algIdx = find(isAlg);
    odeIdx = find(~isAlg);
    newOrder = [algIdx, odeIdx];
    cellEq = cellEq(newOrder);
    eqTypes = types(newOrder);
end

function yes = hasTopLevelComma(eq)
%HASTOPLEVELCOMMA Check if equation has a comma NOT inside parentheses.
%   "v = -0.8*v, h = 0" → true (reset equation)
%   "y = max(x, threshold)" → false (comma is inside function args)
    yes = false;
    depth = 0;
    for k = 1:length(eq)
        ch = eq(k);
        if ch == '(' || ch == '{', depth = depth + 1;
        elseif ch == ')' || ch == '}', depth = depth - 1;
        elseif ch == ',' && depth == 0
            yes = true;
            return;
        end
    end
end

%% ========================================================================
%  LATEX PARSER
%  ========================================================================

function ast = parseLatex(eqStr)
%PARSELATEX Parse a single LaTeX equation into an AST.
%   Returns a struct with:
%     .lhs — AST node for left-hand side
%     .rhs — AST node for right-hand side
%     .raw — original string

    % Split on '='
    eqParts = splitEquation(eqStr);
    ast.raw = eqStr;
    ast.lhsStr = eqParts{1};
    ast.rhsStr = eqParts{2};

    % Tokenize and parse each side
    ast.lhs = parseExpr(tokenize(eqParts{1}));
    ast.rhs = parseExpr(tokenize(eqParts{2}));
end

function parts = splitEquation(eqStr)
%SPLITEQUATION Split equation on the '=' sign (not inside braces).
    depth = 0;
    eqPos = [];
    for i = 1:length(eqStr)
        ch = eqStr(i);
        if ch == '{', depth = depth + 1;
        elseif ch == '}', depth = depth - 1;
        elseif ch == '=' && depth == 0
            eqPos(end+1) = i; %#ok<AGROW>
        end
    end
    if isempty(eqPos)
        error('odeBuilder:noEquals', 'No = sign found in: %s', eqStr);
    end
    % Use last = at depth 0 (handles cases like "\dot{x} = ...")
    pos = eqPos(end);
    parts = {strtrim(eqStr(1:pos-1)), strtrim(eqStr(pos+1:end))};
end

function tokens = tokenize(str)
%TOKENIZE Convert LaTeX expression string into token array.
%   Token types: 'num', 'var', 'op', 'func', 'lparen', 'rparen', 'lbrace', 'rbrace', 'comma'
    tokens = struct('type', {}, 'value', {});
    i = 1;
    str = strtrim(str);
    n = length(str);

    while i <= n
        ch = str(i);

        % Skip whitespace
        if ch == ' ' || ch == 9
            i = i + 1;
            continue;
        end

        % Backslash commands
        if ch == '\'
            [tok, i] = parseBackslash(str, i);
            tokens(end+1) = tok; %#ok<AGROW>
            continue;
        end

        % Numbers (including decimals)
        if (ch >= '0' && ch <= '9') || (ch == '.' && i < n && str(i+1) >= '0' && str(i+1) <= '9')
            [tok, i] = parseNumber(str, i);
            tokens(end+1) = tok; %#ok<AGROW>
            continue;
        end

        % Operators
        if any(ch == '+-*/^')
            tokens(end+1) = struct('type', 'op', 'value', ch); %#ok<AGROW>
            i = i + 1;
            continue;
        end

        % Parentheses
        if ch == '('
            tokens(end+1) = struct('type', 'lparen', 'value', '('); %#ok<AGROW>
            i = i + 1; continue;
        end
        if ch == ')'
            tokens(end+1) = struct('type', 'rparen', 'value', ')'); %#ok<AGROW>
            i = i + 1; continue;
        end

        % Braces
        if ch == '{'
            tokens(end+1) = struct('type', 'lbrace', 'value', '{'); %#ok<AGROW>
            i = i + 1; continue;
        end
        if ch == '}'
            tokens(end+1) = struct('type', 'rbrace', 'value', '}'); %#ok<AGROW>
            i = i + 1; continue;
        end

        % Comma
        if ch == ','
            tokens(end+1) = struct('type', 'comma', 'value', ','); %#ok<AGROW>
            i = i + 1; continue;
        end

        % Variable names (letters, digits, underscores — greedy)
        if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '_'
            [tok, i] = parseVariable(str, i);
            tokens(end+1) = tok; %#ok<AGROW>
            continue;
        end

        % Unknown character — skip
        i = i + 1;
    end
end

function [tok, i] = parseBackslash(str, i)
%PARSEBACKSLASH Parse \command sequences.
    n = length(str);
    i = i + 1;  % skip '\'

    % Read command name
    cmdStart = i;
    while i <= n && ((str(i) >= 'a' && str(i) <= 'z') || (str(i) >= 'A' && str(i) <= 'Z'))
        i = i + 1;
    end
    cmd = str(cmdStart:i-1);

    % Classify
    switch cmd
        case 'dot'
            % \dot{x} — derivative. Extract variable from braces.
            if i <= n && str(i) == '{'
                [content, i] = extractBraceContent(str, i);
                tok = struct('type', 'var', 'value', ['\dot{' content '}']);
            else
                tok = struct('type', 'var', 'value', '\dot');
            end

        case 'frac'
            % \frac{num}{den} — treat as a function with 2 args
            tok = struct('type', 'func', 'value', 'frac');

        case {'sin', 'cos', 'tan', 'exp', 'log', 'abs', 'sqrt'}
            tok = struct('type', 'func', 'value', cmd);

        case {'sigma', 'rho', 'beta', 'alpha', 'gamma', 'delta', 'epsilon', ...
              'omega', 'theta', 'phi', 'psi', 'lambda', 'mu', 'nu', 'tau', ...
              'eta', 'zeta', 'kappa', 'xi', 'pi', 'Omega', 'Theta', 'Phi', ...
              'Psi', 'Lambda', 'Delta', 'Gamma'}
            % Greek letter — variable
            tok = struct('type', 'var', 'value', ['\' cmd]);

        case 'cdot'
            % Multiplication dot
            tok = struct('type', 'op', 'value', '*');

        case 'left'
            tok = struct('type', 'lparen', 'value', '(');
            % Skip the actual delimiter character
            if i <= n && any(str(i) == '(.[{')
                i = i + 1;
            end

        case 'right'
            tok = struct('type', 'rparen', 'value', ')');
            if i <= n && any(str(i) == '.)]}'  )
                i = i + 1;
            end

        case 'pm'
            tok = struct('type', 'op', 'value', '+');  % treat as + for now

        otherwise
            % Unknown command — treat as variable
            tok = struct('type', 'var', 'value', ['\' cmd]);
    end
end

function [content, i] = extractBraceContent(str, i)
%EXTRACTBRACECONTENT Extract content between matching braces.
    assert(str(i) == '{', 'Expected { at position %d', i);
    i = i + 1;  % skip {
    depth = 1;
    start = i;
    while i <= length(str) && depth > 0
        if str(i) == '{', depth = depth + 1;
        elseif str(i) == '}', depth = depth - 1;
        end
        if depth > 0, i = i + 1; end
    end
    content = str(start:i-1);
    i = i + 1;  % skip closing }
end

function [tok, i] = parseNumber(str, i)
%PARSENUMBER Parse a numeric literal.
    n = length(str);
    start = i;
    hasDot = false;
    while i <= n
        ch = str(i);
        if ch >= '0' && ch <= '9'
            i = i + 1;
        elseif ch == '.' && ~hasDot
            hasDot = true;
            i = i + 1;
        else
            break;
        end
    end
    tok = struct('type', 'num', 'value', str(start:i-1));
end

function [tok, i] = parseVariable(str, i)
%PARSEVARIABLE Parse a variable name (letters, digits, underscores).
%   If the name is a known math function followed by '(', emit 'func' token.
    n = length(str);
    start = i;
    while i <= n
        ch = str(i);
        if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ...
           (ch >= '0' && ch <= '9') || ch == '_'
            i = i + 1;
        else
            break;
        end
    end
    name = str(start:i-1);

    % Check if this is a function call: known name followed by '('
    knownFuncs = {'exp','log','sqrt','abs','sin','cos','tan','asin','acos','atan','atan2',...
                  'sinh','cosh','tanh','sign','floor','ceil','round','mod','rem',...
                  'max','min','pow','log10','log2'};
    if any(strcmp(name, knownFuncs)) && i <= n && str(i) == '('
        tok = struct('type', 'func', 'value', name);
    else
        tok = struct('type', 'var', 'value', name);
    end
end

%% ========================================================================
%  EXPRESSION PARSER (Pratt parser / precedence climbing)
%  ========================================================================

function node = parseExpr(tokens)
%PARSEEXPR Parse token array into expression tree using precedence climbing.
    [node, ~] = parseAddSub(tokens, 1);
end

function [node, pos] = parseAddSub(tokens, pos)
%PARSEADDSUB Parse addition and subtraction (lowest precedence).
    [node, pos] = parseMulDiv(tokens, pos);

    while pos <= numel(tokens) && strcmp(tokens(pos).type, 'op') && ...
          any(tokens(pos).value(1) == '+-')
        op = tokens(pos).value;
        pos = pos + 1;
        [right, pos] = parseMulDiv(tokens, pos);
        node = struct('type', 'binop', 'op', op, 'left', node, 'right', right);
    end
end

function [node, pos] = parseMulDiv(tokens, pos)
%PARSEMULDIV Parse multiplication and division.
    [node, pos] = parsePower(tokens, pos);

    while pos <= numel(tokens)
        % Explicit * or /
        if strcmp(tokens(pos).type, 'op') && any(tokens(pos).value(1) == '*/')
            op = tokens(pos).value;
            pos = pos + 1;
            [right, pos] = parsePower(tokens, pos);
            node = struct('type', 'binop', 'op', op, 'left', node, 'right', right);
        % Implicit multiplication: number followed by var, or var followed by (
        elseif isImplicitMul(tokens, pos, node)
            [right, pos] = parsePower(tokens, pos);
            node = struct('type', 'binop', 'op', '*', 'left', node, 'right', right);
        else
            break;
        end
    end
end

function yes = isImplicitMul(tokens, pos, leftNode)
%ISIMPLICITMUL Detect implicit multiplication (e.g., "2x", "x(", ")(").
    yes = false;
    if pos > numel(tokens), return; end

    tok = tokens(pos);
    % Cases: (num|var) followed by (var|func|lparen)
    if isValueNode(leftNode)
        if strcmp(tok.type, 'var') || strcmp(tok.type, 'func') || strcmp(tok.type, 'lparen')
            yes = true;
        end
    end
end

function yes = isValueNode(node)
%ISVALUENODE Check if AST node produces a value (for implicit multiplication).
    yes = false;
    if ~isstruct(node), return; end
    if isfield(node, 'type')
        yes = any(strcmp(node.type, {'num', 'var', 'binop', 'unary', 'func', 'func2', 'frac'}));
    end
end

function [node, pos] = parsePower(tokens, pos)
%PARSEPOWER Parse power/exponent (right-associative).
    [node, pos] = parseUnary(tokens, pos);

    if pos <= numel(tokens) && strcmp(tokens(pos).type, 'op') && tokens(pos).value(1) == '^'
        pos = pos + 1;
        % Handle {exponent} braces
        if pos <= numel(tokens) && strcmp(tokens(pos).type, 'lbrace')
            [right, pos] = parseBraceGroup(tokens, pos);
        else
            [right, pos] = parseUnary(tokens, pos);
        end
        node = struct('type', 'binop', 'op', '^', 'left', node, 'right', right);
    end
end

function [node, pos] = parseUnary(tokens, pos)
%PARSEUNARY Parse unary minus/plus.
    if pos <= numel(tokens) && strcmp(tokens(pos).type, 'op')
        if tokens(pos).value(1) == '-'
            pos = pos + 1;
            [operand, pos] = parseAtom(tokens, pos);
            node = struct('type', 'unary', 'op', '-', 'operand', operand);
            return;
        elseif tokens(pos).value(1) == '+'
            pos = pos + 1;
        end
    end
    [node, pos] = parseAtom(tokens, pos);
end

function [node, pos] = parseAtom(tokens, pos)
%PARSEATOM Parse atomic expressions: numbers, variables, functions, parenthesized exprs.
    if pos > numel(tokens)
        node = struct('type', 'num', 'value', '0');
        return;
    end

    tok = tokens(pos);

    switch tok.type
        case 'num'
            node = struct('type', 'num', 'value', tok.value);
            pos = pos + 1;

        case 'var'
            node = struct('type', 'var', 'value', tok.value);
            pos = pos + 1;

        case 'func'
            if strcmp(tok.value, 'frac')
                % \frac{num}{den}
                pos = pos + 1;
                [num_node, pos] = parseBraceGroup(tokens, pos);
                [den_node, pos] = parseBraceGroup(tokens, pos);
                node = struct('type', 'frac', 'num', num_node, 'den', den_node);
            else
                % \sin, \cos, etc. — argument in () or {}
                funcName = tok.value;
                pos = pos + 1;
                multiInputFuncs = {'atan2','mod','rem','max','min','pow'};
                if pos <= numel(tokens) && strcmp(tokens(pos).type, 'lparen')
                    pos = pos + 1;  % skip (
                    [arg, pos] = parseAddSub(tokens, pos);
                    % Check for comma-separated second argument (multi-input functions)
                    if pos <= numel(tokens) && strcmp(tokens(pos).type, 'comma') && any(strcmp(funcName, multiInputFuncs))
                        pos = pos + 1;  % skip comma
                        [arg2, pos] = parseAddSub(tokens, pos);
                        if pos <= numel(tokens) && strcmp(tokens(pos).type, 'rparen')
                            pos = pos + 1;  % skip )
                        end
                        node = struct('type', 'func2', 'name', funcName, 'arg1', arg, 'arg2', arg2);
                    else
                        if pos <= numel(tokens) && strcmp(tokens(pos).type, 'rparen')
                            pos = pos + 1;  % skip )
                        end
                        node = struct('type', 'func', 'name', funcName, 'arg', arg);
                    end
                elseif pos <= numel(tokens) && strcmp(tokens(pos).type, 'lbrace')
                    [arg, pos] = parseBraceGroup(tokens, pos);
                    node = struct('type', 'func', 'name', funcName, 'arg', arg);
                else
                    % No parens — take the next atom
                    [arg, pos] = parseAtom(tokens, pos);
                    node = struct('type', 'func', 'name', funcName, 'arg', arg);
                end
            end

        case 'lparen'
            pos = pos + 1;  % skip (
            [node, pos] = parseAddSub(tokens, pos);
            if pos <= numel(tokens) && strcmp(tokens(pos).type, 'rparen')
                pos = pos + 1;  % skip )
            end

        case 'lbrace'
            [node, pos] = parseBraceGroup(tokens, pos);

        otherwise
            % Unexpected token — treat as zero
            node = struct('type', 'num', 'value', '0');
            pos = pos + 1;
    end
end

function [node, pos] = parseBraceGroup(tokens, pos)
%PARSEBRACEDGROUP Parse content inside { }.
    if pos <= numel(tokens) && strcmp(tokens(pos).type, 'lbrace')
        pos = pos + 1;  % skip {
        [node, pos] = parseAddSub(tokens, pos);
        if pos <= numel(tokens) && strcmp(tokens(pos).type, 'rbrace')
            pos = pos + 1;  % skip }
        end
    else
        [node, pos] = parseAtom(tokens, pos);
    end
end

%% ========================================================================
%  COMPUTATIONAL GRAPH BUILDER
%  ========================================================================

function c = buildCompGraph(asts, cellEq)
%BUILDCOMPGRAPH Build a computational graph from parsed ASTs.
%   Produces a struct compatible with the computational graph format.

    c = struct();
    c.strIn = cellEq;

    nodeOps = {};  % cell array of operation strings
    edgeSrc = [];
    edgeDst = [];
    edgePri = [];
    nodeCount = 0;

    c.varMap = containers.Map('KeyType', 'char', 'ValueType', 'double');
    c.nodeListOfEq = cell(1, numel(asts));
    c.nodesEqual = zeros(numel(asts), 1);

    for eq = 1:numel(asts)
        eqNodes = [];

        % LHS node
        [lhsIdx, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, c.varMap] = ...
            buildEqGraph_lhs(asts{eq}.lhs, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, c.varMap);

        % = node
        nodeCount = nodeCount + 1;
        eqIdx = nodeCount;
        nodeOps{eqIdx} = '=';
        eqNodes(end+1) = eqIdx;
        c.nodesEqual(eq) = eqIdx;

        % Connect LHS to =
        edgeSrc(end+1) = lhsIdx;
        edgeDst(end+1) = eqIdx;
        edgePri(end+1) = 1;

        % RHS subtree
        [rhsIdx, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, c.varMap] = ...
            buildEqGraph_rhs(asts{eq}.rhs, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, c.varMap);

        % Connect RHS to =
        edgeSrc(end+1) = rhsIdx;
        edgeDst(end+1) = eqIdx;
        edgePri(end+1) = 2;

        c.nodeListOfEq{eq} = eqNodes;
    end

    % Build digraph
    c.nodeNum = nodeCount;
    c.eqNum = numel(asts);

    nodeTable = table(nodeOps(:), 'VariableNames', {'Operation'});
    edgeTable = table([edgeSrc(:), edgeDst(:)], edgePri(:), ...
        'VariableNames', {'EndNodes', 'Priority'});
    c.G = digraph(edgeTable, nodeTable);

    % Other fields for compatibility
    c.ops = {'+', '-', '*', '/', '\frac', '\cos', '\sin', '\tan', '\exp', '\log', '\abs', '^'};
    c.opsMap = containers.Map(c.ops, 1:numel(c.ops));
    c.pairingMap = containers.Map({40, 91, 123}, {')', ']', '}'});
    c.eventFunc = {};
    c.inequalityOps = {'>', '<'};
    c.nodesEventEqual = zeros(0,1);
    c.nodeListOfEvent = {};
    c.eventEqNum = 0;
    c.resetFunc = {};
    c.resetEqNum = 0;
    c.nodesResetEqual = zeros(0,1);
    c.nodeListOfReset = {};
end

function [nodeIdx, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap] = ...
    buildEqGraph_lhs(node, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap)
%BUILDEQGRAPH_LHS Build graph for LHS (just a variable node).
    varName = node.value;
    if varMap.isKey(varName)
        nodeIdx = varMap(varName);
        eqNodes(end+1) = nodeIdx;
    else
        nodeCount = nodeCount + 1;
        nodeIdx = nodeCount;
        nodeOps{nodeIdx} = varName;
        varMap(varName) = nodeIdx;
        eqNodes(end+1) = nodeIdx;
    end
end

function [nodeIdx, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap] = ...
    buildEqGraph_rhs(node, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap)
%BUILDEQGRAPH_RHS Recursively build graph nodes for RHS expression.

    switch node.type
        case 'num'
            nodeCount = nodeCount + 1;
            nodeIdx = nodeCount;
            nodeOps{nodeIdx} = node.value;
            eqNodes(end+1) = nodeIdx;

        case 'var'
            varName = node.value;
            if varMap.isKey(varName)
                nodeIdx = varMap(varName);
            else
                nodeCount = nodeCount + 1;
                nodeIdx = nodeCount;
                nodeOps{nodeIdx} = varName;
                varMap(varName) = nodeIdx;
            end
            eqNodes(end+1) = nodeIdx;

        case 'unary'
            % Unary minus: 0 - x
            nodeCount = nodeCount + 1;
            zeroIdx = nodeCount;
            nodeOps{zeroIdx} = '0';
            eqNodes(end+1) = zeroIdx;

            [operandIdx, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap] = ...
                buildEqGraph_rhs(node.operand, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap);

            nodeCount = nodeCount + 1;
            nodeIdx = nodeCount;
            nodeOps{nodeIdx} = '-';
            eqNodes(end+1) = nodeIdx;

            edgeSrc(end+1) = zeroIdx; edgeDst(end+1) = nodeIdx; edgePri(end+1) = 1;
            edgeSrc(end+1) = operandIdx; edgeDst(end+1) = nodeIdx; edgePri(end+1) = 2;

        case 'binop'
            [leftIdx, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap] = ...
                buildEqGraph_rhs(node.left, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap);
            [rightIdx, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap] = ...
                buildEqGraph_rhs(node.right, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap);

            % Map '/' to 'frac' for consistency with compGraph format
            op = node.op;
            if strcmp(op, '/'), op = 'frac'; end

            nodeCount = nodeCount + 1;
            nodeIdx = nodeCount;
            nodeOps{nodeIdx} = op;
            eqNodes(end+1) = nodeIdx;

            edgeSrc(end+1) = leftIdx; edgeDst(end+1) = nodeIdx; edgePri(end+1) = 1;
            edgeSrc(end+1) = rightIdx; edgeDst(end+1) = nodeIdx; edgePri(end+1) = 2;

        case 'frac'
            [numIdx, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap] = ...
                buildEqGraph_rhs(node.num, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap);
            [denIdx, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap] = ...
                buildEqGraph_rhs(node.den, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap);

            nodeCount = nodeCount + 1;
            nodeIdx = nodeCount;
            nodeOps{nodeIdx} = 'frac';
            eqNodes(end+1) = nodeIdx;

            edgeSrc(end+1) = numIdx; edgeDst(end+1) = nodeIdx; edgePri(end+1) = 1;
            edgeSrc(end+1) = denIdx; edgeDst(end+1) = nodeIdx; edgePri(end+1) = 2;

        case 'func'
            [argIdx, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap] = ...
                buildEqGraph_rhs(node.arg, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap);

            nodeCount = nodeCount + 1;
            nodeIdx = nodeCount;
            nodeOps{nodeIdx} = node.name;
            eqNodes(end+1) = nodeIdx;

            edgeSrc(end+1) = argIdx; edgeDst(end+1) = nodeIdx; edgePri(end+1) = 1;

        case 'func2'
            % Two-argument function: atan2(a, b), max(a, b), etc.
            [arg1Idx, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap] = ...
                buildEqGraph_rhs(node.arg1, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap);
            [arg2Idx, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap] = ...
                buildEqGraph_rhs(node.arg2, nodeOps, nodeCount, eqNodes, edgeSrc, edgeDst, edgePri, varMap);

            nodeCount = nodeCount + 1;
            nodeIdx = nodeCount;
            nodeOps{nodeIdx} = node.name;
            eqNodes(end+1) = nodeIdx;

            edgeSrc(end+1) = arg1Idx; edgeDst(end+1) = nodeIdx; edgePri(end+1) = 1;
            edgeSrc(end+1) = arg2Idx; edgeDst(end+1) = nodeIdx; edgePri(end+1) = 2;

        otherwise
            error('odeBuilder:unknownNode', 'Unknown AST node type: %s', node.type);
    end
end

%% ========================================================================
%  SIMULINK MODEL BUILDER
%  ========================================================================

function [m, warnings] = buildSimulinkModel(mdl, c, asts, cellEq, eqTypes, params, warnings)
%BUILDSIMULINKMODEL Map computational graph nodes to Simulink blocks.

    m = struct();
    m.graph = c.G;
    m.nodesEqual = c.nodesEqual;
    m.name = mdl;
    m.nodeToBlock = containers.Map('KeyType', 'double', 'ValueType', 'double');
    m.varNode = containers.Map('KeyType', 'char', 'ValueType', 'double');
    m.varMap = c.varMap;
    m.nodeListOfEq = c.nodeListOfEq;
    m.equalToNum = containers.Map('KeyType', 'double', 'ValueType', 'double');
    m.nonAlgVar = {};
    m.outputVar = {};
    m.oldVarToNew = containers.Map('KeyType', 'char', 'ValueType', 'char');
    m.constrVar = {};
    m.constrEqualToNum = containers.Map('KeyType', 'double', 'ValueType', 'double');
    m.outputEqualToNum = containers.Map('KeyType', 'double', 'ValueType', 'double');
    m.nodesEventEqual = zeros(0,1);
    m.nodeListOfEvent = {};
    m.eventEqualToNum = containers.Map('KeyType', 'double', 'ValueType', 'double');
    m.eventEqVar = {};
    m.nodesResetEqual = zeros(0,1);
    m.nodeListOfReset = {};
    m.resetEqualToNum = containers.Map('KeyType', 'double', 'ValueType', 'double');
    m.resetEqVar = {};

    % Library paths for operators
    m.functionMap = containers.Map({...
        '+', '-', '*', 'frac', '\dot', '^', 'sin', 'cos', 'tan', 'exp', 'log', 'abs', 'sqrt'}, {...
        'simulink/Math Operations/Add', ...
        'simulink/Math Operations/Subtract', ...
        'simulink/Math Operations/Product', ...
        'simulink/Math Operations/Divide', ...
        'simulink/Continuous/Integrator', ...
        'simulink/Math Operations/Math Function', ...
        'simulink/Math Operations/Trigonometric Function', ...
        'simulink/Math Operations/Trigonometric Function', ...
        'simulink/Math Operations/Trigonometric Function', ...
        'simulink/Math Operations/Math Function', ...
        'simulink/Math Operations/Math Function', ...
        'simulink/Math Operations/Abs', ...
        'simulink/Math Operations/Sqrt'});

    % Collect all variables and classify
    paramNames = fieldnames(params);
    ops = c.G.Nodes.Operation;

    % Identify state variables (those with \dot{})
    stateVars = {};
    dotVars = {};
    for i = 1:numel(ops)
        varName = ops{i};
        if startsWith(varName, '\dot{')
            dotVars{end+1} = varName; %#ok<AGROW>
            stateName = regexp(varName, '\\dot\{(.+)\}', 'tokens', 'once');
            if ~isempty(stateName)
                stateVars{end+1} = stateName{1}; %#ok<AGROW>
            end
        end
    end

    % Build nonAlgVar (state vars + their derivatives)
    for i = 1:numel(stateVars)
        m.nonAlgVar{end+1} = stateVars{i};
        m.nonAlgVar{end+1} = ['\dot{' stateVars{i} '}'];
    end

    % Identify algebraic output variables
    for eq = 1:numel(asts)
        if strcmp(eqTypes{eq}, 'algebraic')
            lhsVar = asts{eq}.lhs.value;
            m.outputVar{end+1} = lhsVar;
            m.outputEqualToNum(c.nodesEqual(eq)) = eq;
        else
            m.equalToNum(c.nodesEqual(eq)) = eq;
        end
    end

    % --- Block creation (TWO-PASS) ---
    % Pass 1: Create ALL integrators (scans all equations for \dot{} nodes)
    % Pass 2: Create remaining blocks (state vars -> integrator, algebraic outputs excluded)
    %
    % This ensures state variables resolve to integrator outputs even when
    % algebraic equations (processed first) reference them before their ODE.

    blockHandles = containers.Map('KeyType', 'double', 'ValueType', 'double');  % nodeIdx -> handle
    blockCount = struct();
    blockCount.integrator = 0;
    blockCount.sum = 0;
    blockCount.product = 0;
    blockCount.frac = 0;
    blockCount.trig = 0;
    blockCount.power = 0;
    blockCount.constant = 0;

    % Variables that should NOT get Constant blocks
    excludeFromConst = [stateVars, m.outputVar];

    % Position tracking
    xPos = 100;
    yPos = 50;

    % --- PASS 1: Create all integrators ---
    allNodes = 1:c.nodeNum;
    for nodeIdx = allNodes
        op = ops{nodeIdx};
        if ~startsWith(op, '\dot{'), continue; end

        stateName = regexp(op, '\\dot\{(.+)\}', 'tokens', 'once');
        stateName = stateName{1};
        blockCount.integrator = blockCount.integrator + 1;
        blkName = sprintf('%s1', stateName);
        while ~isempty(find_system(mdl, 'SearchDepth', 1, 'Name', blkName))
            blockCount.integrator = blockCount.integrator + 1;
            blkName = sprintf('%s%d', stateName, blockCount.integrator);
        end
        h = add_block('simulink/Continuous/Integrator', [mdl '/' blkName], ...
            'Position', [xPos, yPos, xPos+40, yPos+30]);
        blockHandles(nodeIdx) = h;
        m.nodeToBlock(nodeIdx) = h;
        m.varNode(op) = h;

        % Map state variable node to same integrator handle (output = state)
        if c.varMap.isKey(stateName)
            stateNodeIdx = c.varMap(stateName);
            blockHandles(stateNodeIdx) = h;
            m.nodeToBlock(stateNodeIdx) = h;
            m.varNode(stateName) = h;
        end
        yPos = yPos + 60;
    end

    % --- PASS 2: Create all other blocks ---
    for eq = 1:numel(cellEq)
        nodes = c.nodeListOfEq{eq};
        for ni = 1:numel(nodes)
            nodeIdx = nodes(ni);
            if blockHandles.isKey(nodeIdx)
                continue;  % already created (integrator or shared variable)
            end

            op = ops{nodeIdx};

            % Skip '=' nodes and \dot{} nodes (handled in pass 1)
            if strcmp(op, '=') || startsWith(op, '\dot{')
                continue;
            end

            % State variables — already mapped to integrators in pass 1
            if any(strcmp(op, stateVars))
                continue;  % blockHandles already set
            end

            % Algebraic output variables — will get Outport, not Constant
            if any(strcmp(op, m.outputVar))
                continue;
            end

            % Named variable → Constant block (parameters keep name, inputs get prefix)
            if c.varMap.isKey(op) && ~any(strcmp(op, excludeFromConst))
                INPUT_PREFIX = 'u_';
                cleanName = regexprep(op, '\\', '');
                isParam = any(strcmp(cleanName, paramNames));
                if ~isParam
                    blkLabel = [INPUT_PREFIX cleanName];  % external input: prefixed
                else
                    blkLabel = cleanName;  % parameter: keep original name
                end
                if isempty(find_system(mdl, 'SearchDepth', 1, 'Name', blkLabel))
                    h = add_block('simulink/Sources/Constant', [mdl '/' blkLabel], ...
                        'Value', cleanName, ...
                        'Position', [xPos, yPos, xPos+60, yPos+25]);
                    blockHandles(nodeIdx) = h;
                    m.nodeToBlock(nodeIdx) = h;
                    m.varNode(op) = h;
                    yPos = yPos + 50;
                else
                    existH = get_param([mdl '/' blkLabel], 'Handle');
                    blockHandles(nodeIdx) = existH;
                    m.nodeToBlock(nodeIdx) = existH;
                    m.varNode(op) = existH;
                end

            elseif strcmp(op, '+') || strcmp(op, '-')
                % Sum block — determine sign pattern from graph
                nInputs = numel(predecessors(c.G, nodeIdx));
                if strcmp(op, '-')
                    signs = '+-';
                else
                    signs = repmat('+', 1, max(2, nInputs));
                end
                blockCount.sum = blockCount.sum + 1;
                blkName = sprintf('%s%d', op, blockCount.sum);
                h = add_block('simulink/Math Operations/Sum', [mdl '/' blkName], ...
                    'Inputs', signs, ...
                    'Position', [xPos+200, yPos, xPos+230, yPos+30]);
                blockHandles(nodeIdx) = h;
                m.nodeToBlock(nodeIdx) = h;
                yPos = yPos + 50;

            elseif strcmp(op, '*')
                blockCount.product = blockCount.product + 1;
                blkName = sprintf('*%d', blockCount.product);
                h = add_block('simulink/Math Operations/Product', [mdl '/' blkName], ...
                    'Inputs', '**', ...
                    'Position', [xPos+200, yPos, xPos+230, yPos+30]);
                blockHandles(nodeIdx) = h;
                m.nodeToBlock(nodeIdx) = h;
                yPos = yPos + 50;

            elseif strcmp(op, 'frac')
                blockCount.frac = blockCount.frac + 1;
                blkName = sprintf('frac%d', blockCount.frac);
                h = add_block('simulink/Math Operations/Divide', [mdl '/' blkName], ...
                    'Inputs', '*/', ...
                    'Position', [xPos+200, yPos, xPos+230, yPos+30]);
                blockHandles(nodeIdx) = h;
                m.nodeToBlock(nodeIdx) = h;
                yPos = yPos + 50;

            elseif any(strcmp(op, {'sin', 'cos', 'tan'}))
                blockCount.trig = blockCount.trig + 1;
                blkName = sprintf('%s%d', op, blockCount.trig);
                h = add_block('simulink/Math Operations/Trigonometric Function', [mdl '/' blkName], ...
                    'Operator', op, ...
                    'Position', [xPos+150, yPos, xPos+190, yPos+30]);
                blockHandles(nodeIdx) = h;
                m.nodeToBlock(nodeIdx) = h;
                yPos = yPos + 50;

            elseif any(strcmp(op, {'exp', 'log', 'log10', 'log2', 'sqrt'}))
                blockCount.power = blockCount.power + 1;
                blkName = sprintf('%s%d', op, blockCount.power);
                h = add_block('simulink/Math Operations/Math Function', [mdl '/' blkName], ...
                    'Operator', op, ...
                    'Position', [xPos+150, yPos, xPos+190, yPos+30]);
                blockHandles(nodeIdx) = h;
                m.nodeToBlock(nodeIdx) = h;
                yPos = yPos + 50;

            elseif any(strcmp(op, {'asin', 'acos', 'atan'}))
                blockCount.trig = blockCount.trig + 1;
                blkName = sprintf('%s%d', op, blockCount.trig);
                h = add_block('simulink/Math Operations/Trigonometric Function', [mdl '/' blkName], ...
                    'Operator', op, ...
                    'Position', [xPos+150, yPos, xPos+190, yPos+30]);
                blockHandles(nodeIdx) = h;
                m.nodeToBlock(nodeIdx) = h;
                yPos = yPos + 50;

            elseif any(strcmp(op, {'abs'}))
                blockCount.power = blockCount.power + 1;
                blkName = sprintf('abs%d', blockCount.power);
                h = add_block('simulink/Math Operations/Abs', [mdl '/' blkName], ...
                    'Position', [xPos+150, yPos, xPos+190, yPos+30]);
                blockHandles(nodeIdx) = h;
                m.nodeToBlock(nodeIdx) = h;
                yPos = yPos + 50;

            elseif any(strcmp(op, {'sinh', 'cosh', 'tanh', 'sign', ...
                    'floor', 'ceil', 'round'}))
                % Single-input functions — use Fcn block
                blockCount.power = blockCount.power + 1;
                blkName = sprintf('%s%d', op, blockCount.power);
                h = add_block('simulink/User-Defined Functions/Fcn', [mdl '/' blkName], ...
                    'Expr', [op '(u)'], ...
                    'Position', [xPos+150, yPos, xPos+220, yPos+30]);
                blockHandles(nodeIdx) = h;
                m.nodeToBlock(nodeIdx) = h;
                yPos = yPos + 50;

            elseif any(strcmp(op, {'atan2', 'mod', 'rem', 'max', 'min', 'pow'}))
                % Multi-input functions — use MATLAB Function block
                blockCount.power = blockCount.power + 1;
                blkName = sprintf('%s%d', op, blockCount.power);
                h = add_block('simulink/User-Defined Functions/MATLAB Function', [mdl '/' blkName], ...
                    'Position', [xPos+150, yPos, xPos+230, yPos+40]);
                % Set the function code
                rt = sfroot;
                chart = rt.find('-isa', 'Stateflow.EMChart', 'Path', [mdl '/' blkName]);
                chart.Script = sprintf(['function y = %s_fcn(u1, u2)\n' ...
                    '%%#codegen\n' ...
                    'y = %s(u1, u2);\n' ...
                    'end\n'], op, op);
                blockHandles(nodeIdx) = h;
                m.nodeToBlock(nodeIdx) = h;
                yPos = yPos + 60;
                warnings{end+1} = sprintf('Used MATLAB Function block for %s() (multi-input)', op);

            elseif strcmp(op, '^')
                blockCount.power = blockCount.power + 1;
                blkName = sprintf('pow%d', blockCount.power);
                h = add_block('simulink/Math Operations/Math Function', [mdl '/' blkName], ...
                    'Operator', 'pow', ...
                    'Position', [xPos+150, yPos, xPos+190, yPos+30]);
                blockHandles(nodeIdx) = h;
                m.nodeToBlock(nodeIdx) = h;
                yPos = yPos + 50;

            elseif ~isnan(str2double(op))
                % Numeric literal → Constant block with literal value
                blockCount.constant = blockCount.constant + 1;
                blkName = sprintf('const%d', blockCount.constant);
                h = add_block('simulink/Sources/Constant', [mdl '/' blkName], ...
                    'Value', op, ...
                    'Position', [xPos, yPos, xPos+50, yPos+25]);
                blockHandles(nodeIdx) = h;
                m.nodeToBlock(nodeIdx) = h;
                yPos = yPos + 50;

            elseif ~strcmp(op, '=')
                % Unknown — treat as parameter constant
                cleanName = regexprep(op, '\\', '');
                if isempty(find_system(mdl, 'SearchDepth', 1, 'Name', cleanName))
                    h = add_block('simulink/Sources/Constant', [mdl '/' cleanName], ...
                        'Value', cleanName, ...
                        'Position', [xPos, yPos, xPos+60, yPos+25]);
                    blockHandles(nodeIdx) = h;
                    m.nodeToBlock(nodeIdx) = h;
                    yPos = yPos + 50;
                end
            end
        end
    end

    % --- Wiring: connect blocks based on graph edges ---
    edges = c.G.Edges;
    for i = 1:size(edges, 1)
        srcNode = edges.EndNodes(i, 1);
        dstNode = edges.EndNodes(i, 2);
        pri = edges.Priority(i);

        srcOp = ops{srcNode};
        dstOp = ops{dstNode};

        % Skip edges involving '=' nodes — handle separately
        if strcmp(srcOp, '=') || strcmp(dstOp, '=')
            continue;
        end

        if ~blockHandles.isKey(srcNode) || ~blockHandles.isKey(dstNode)
            continue;
        end

        srcH = blockHandles(srcNode);
        dstH = blockHandles(dstNode);

        if srcH == dstH
            continue;  % same block (e.g., integrator node for both state and dot)
        end

        % Get source port (output port 1 for most blocks)
        srcPH = get_param(srcH, 'PortHandles');
        if isempty(srcPH.Outport)
            continue;
        end
        srcPort = srcPH.Outport(1);

        % Get destination port
        dstPH = get_param(dstH, 'PortHandles');
        if pri > numel(dstPH.Inport)
            continue;  % port doesn't exist
        end
        dstPort = dstPH.Inport(pri);

        % Check if destination port already connected
        existLine = get_param(dstPort, 'Line');
        if existLine ~= -1
            continue;  % already wired
        end

        try
            add_line(mdl, srcPort, dstPort, 'autorouting', 'smart');
        catch
            % Connection failed — log warning
            warnings{end+1} = sprintf('Failed to connect node %d->%d', srcNode, dstNode); %#ok<AGROW>
        end
    end

    % --- Handle '=' nodes: wire RHS result to integrator input (ODE) or Outport (algebraic) ---
    for eq = 1:numel(cellEq)
        eqNode = c.nodesEqual(eq);

        % Find edges: something -> eqNode (these are LHS and RHS)
        predNodes = predecessors(c.G, eqNode);
        % Edge with priority 2 is RHS result
        rhsNode = [];
        for pn = 1:numel(predNodes)
            pIdx = predNodes(pn);
            % Find edge from pIdx to eqNode
            eIdx = findedge(c.G, pIdx, eqNode);
            if eIdx > 0 && c.G.Edges.Priority(eIdx) == 2
                rhsNode = pIdx;
                break;
            end
        end

        if isempty(rhsNode) || ~blockHandles.isKey(rhsNode)
            continue;
        end

        rhsH = blockHandles(rhsNode);
        rhsPH = get_param(rhsH, 'PortHandles');
        if isempty(rhsPH.Outport), continue; end
        rhsPort = rhsPH.Outport(1);

        if strcmp(eqTypes{eq}, 'ode')
            % Connect RHS to integrator input
            lhsVar = asts{eq}.lhs.value;  % \dot{x}
            if blockHandles.isKey(c.varMap(lhsVar))
                intH = blockHandles(c.varMap(lhsVar));
                intPH = get_param(intH, 'PortHandles');
                if ~isempty(intPH.Inport)
                    existLine = get_param(intPH.Inport(1), 'Line');
                    if existLine == -1
                        try
                            add_line(mdl, rhsPort, intPH.Inport(1), 'autorouting', 'smart');
                        catch
                        end
                    end
                end
            end
        else
            % Algebraic: create Outport block (clean name, no suffix)
            lhsVar = asts{eq}.lhs.value;
            cleanName = regexprep(lhsVar, '\\', '');
            outName = cleanName;
            outPath = [mdl '/' outName];
            % If name collides with an internal block, rename that block
            try
                get_param(outPath, 'Handle');
                set_param(outPath, 'Name', [outName '_alg']);
            catch
            end
            h_out = add_block('simulink/Sinks/Out1', [mdl '/' outName], ...
                'Position', [xPos+400, yPos, xPos+430, yPos+20]);
            yPos = yPos + 40;
            outPH = get_param(h_out, 'PortHandles');
            try
                add_line(mdl, rhsPort, outPH.Inport(1), 'autorouting', 'smart');
            catch
            end
            % Map algebraic variable node to the RHS computation block (not
            % Outport) so downstream consumers can wire FROM it. Outports
            % have no output port, so edges sourced from algebraic vars were
            % previously silently skipped.
            varNodeIdx = c.varMap(lhsVar);
            blockHandles(varNodeIdx) = rhsH;
            m.nodeToBlock(varNodeIdx) = rhsH;
            m.varNode(lhsVar) = rhsH;
            % Keep Outport mapping separately for createHierarchy
            m.varNode(['/' outName]) = h_out;
        end
    end

    % --- Second wiring pass: connect algebraic outputs to downstream consumers ---
    % The first edge-wiring pass skipped edges sourced from algebraic
    % variables because those nodes had no blockHandles entry yet (they
    % were excluded from Constant creation and Outport was created after).
    % Now that algebraic vars map to their RHS blocks, re-wire pending edges.
    edges = c.G.Edges;
    nAlgWired = 0;
    for i = 1:size(edges, 1)
        srcNode = edges.EndNodes(i, 1);
        dstNode = edges.EndNodes(i, 2);
        pri = edges.Priority(i);

        srcOp = ops{srcNode};
        dstOp = ops{dstNode};

        % Only process edges FROM algebraic output variables
        if ~any(strcmp(srcOp, m.outputVar)), continue; end
        if strcmp(dstOp, '='), continue; end

        if ~blockHandles.isKey(srcNode) || ~blockHandles.isKey(dstNode)
            continue;
        end

        srcH = blockHandles(srcNode);
        dstH = blockHandles(dstNode);
        if srcH == dstH, continue; end

        srcPH = get_param(srcH, 'PortHandles');
        if isempty(srcPH.Outport), continue; end
        srcPort = srcPH.Outport(1);

        dstPH = get_param(dstH, 'PortHandles');
        if pri > numel(dstPH.Inport), continue; end
        dstPort = dstPH.Inport(pri);

        % Check if already connected
        existLine = get_param(dstPort, 'Line');
        if existLine ~= -1, continue; end

        try
            add_line(mdl, srcPort, dstPort, 'autorouting', 'smart');
            nAlgWired = nAlgWired + 1;
        catch
        end
    end
    if nAlgWired > 0
        fprintf('  Wired %d algebraic chain connection(s)\n', nAlgWired);
    end
end

function writeInitFcnCallback(mdl, params, ics)
%WRITEINITFNCALLBACK Write InitFcn callback so model runs standalone from Play button.
%   Sets all parameters and ICs in the base workspace at simulation start.
    lines = {};
    lines{end+1} = '%% InitFcn — auto-generated by odeBuilder';
    lines{end+1} = '% Parameters';

    paramFields = fieldnames(params);
    for i = 1:numel(paramFields)
        val = params.(paramFields{i});
        if isnumeric(val)
            lines{end+1} = sprintf('%s = %s;', paramFields{i}, num2str(val, '%.15g'));
        elseif ischar(val)
            lines{end+1} = sprintf('%s = ''%s'';', paramFields{i}, val);
        end
    end

    if ~isempty(fieldnames(ics))
        lines{end+1} = '';
        lines{end+1} = '% Initial conditions';
        icFields = fieldnames(ics);
        for i = 1:numel(icFields)
            val = ics.(icFields{i});
            if isnumeric(val)
                lines{end+1} = sprintf('%s_0 = %s;', icFields{i}, num2str(val, '%.15g'));
            end
        end
    end

    initFcn = strjoin(lines, newline);
    set_param(mdl, 'InitFcn', initFcn);
end


%% ========================================================================
%  POST-BUILD HELPERS
%  ========================================================================

function setICs(mdl, m, ics)
%SETICS Set integrator initial conditions from IC struct.
%   Handles IC field names with or without backslash prefix.
%   E.g., IC.theta matches \theta, IC.x matches x.
    fields = fieldnames(ics);
    for i = 1:numel(fields)
        stateName = fields{i};
        icVal = ics.(stateName);

        % Try multiple key variants: raw name, \name (Greek), \dot{name}
        candidates = {stateName, ['\' stateName], ['\dot{' stateName '}']};
        h = [];
        for ci = 1:numel(candidates)
            if m.varNode.isKey(candidates{ci})
                h = m.varNode(candidates{ci});
                break;
            end
        end
        if isempty(h)
            % Fallback: search for block named <stateName>1 directly
            blkName = [stateName '1'];
            found = find_system(mdl, 'SearchDepth', 1, 'Name', blkName);
            if ~isempty(found)
                h = get_param(found{1}, 'Handle');
            else
                continue;
            end
        end

        try
            if strcmp(get_param(h, 'BlockType'), 'Integrator')
                icSrc = get_param(h, 'InitialConditionSource');
                if strcmp(icSrc, 'internal')
                    % Normal case: set internal IC directly
                    if isnumeric(icVal)
                        set_param(h, 'InitialCondition', num2str(icVal));
                    else
                        set_param(h, 'InitialCondition', icVal);
                    end
                    fprintf('  IC: %s = %s\n', stateName, num2str(icVal));
                else
                    % External IC: set the IC block's Value parameter
                    % The IC block is named <stateName>_IC
                    icBlkName = [stateName '_IC'];
                    icBlks = find_system(mdl, 'SearchDepth', 1, 'Name', icBlkName);
                    if ~isempty(icBlks)
                        set_param(icBlks{1}, 'Value', num2str(icVal));
                        fprintf('  IC: %s = %s (via IC block)\n', stateName, num2str(icVal));
                    end
                end
            end
        catch
        end
    end
end

function nConsumers = countAlgebraicConsumers(cellEq, eqTypes)
%COUNTALGEBRAICCONSUMERS Count how many ODE equations reference algebraic outputs.
%   This is informational only — actual wiring is done by the second pass in
%   buildSimulinkModel (L1706-1752) which re-wires edges from algebraic vars.
    nConsumers = 0;

    for eq = 1:numel(cellEq)
        if ~strcmp(eqTypes{eq}, 'algebraic'), continue; end

        lhsVar = extractLhsVar(cellEq{eq});
        if isempty(lhsVar), continue; end

        % Check if this algebraic variable appears in any ODE's RHS (word-boundary match)
        for odeEq = 1:numel(cellEq)
            if ~strcmp(eqTypes{odeEq}, 'ode'), continue; end
            if ~isempty(regexp(cellEq{odeEq}, ['(?<![a-zA-Z_])' lhsVar '(?![a-zA-Z_0-9])'], 'once'))
                nConsumers = nConsumers + 1;
            end
        end
    end
end

function varName = extractLhsVar(eqStr)
%EXTRACTLHSVAR Extract LHS variable name from equation string.
    parts = splitEquation(eqStr);
    varName = strtrim(parts{1});
end

function addLogging(mdl, ~, ~, ~)
%ADDLOGGING Enable signal logging on integrator outputs and algebraic outputs.
    % Log all integrator outputs (state variables)
    intBlocks = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Integrator');
    for i = 1:numel(intBlocks)
        ph = get_param(intBlocks{i}, 'PortHandles');
        if ~isempty(ph.Outport)
            set_param(ph.Outport(1), 'DataLogging', 'on');
            set_param(ph.Outport(1), 'DataLoggingName', get_param(intBlocks{i}, 'Name'));
            set_param(ph.Outport(1), 'DataLoggingNameMode', 'Custom');
        end
    end

    % Log algebraic outputs (Outport blocks)
    outBlocks = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'Outport');
    for i = 1:numel(outBlocks)
        ph = get_param(outBlocks{i}, 'PortHandles');
        if ~isempty(ph.Inport)
            lineH = get_param(ph.Inport(1), 'Line');
            if lineH ~= -1
                srcPort = get_param(lineH, 'SrcPortHandle');
                if srcPort ~= -1
                    set_param(srcPort, 'DataLogging', 'on');
                    set_param(srcPort, 'DataLoggingName', get_param(outBlocks{i}, 'Name'));
                    set_param(srcPort, 'DataLoggingNameMode', 'Custom');
                end
            end
        end
    end
end

function wireEvents(mdl, ~, eventEqs, resetEqs, params)
%WIREEVENTS Wire event/reset logic (zero-crossing + integrator reset).
%   Implements the event handling pattern:
%     1. Event equation "h >= 0" -> Compare To Zero block (monitors h)
%     2. Reset equation "v = -0.8*v, h = 0" -> configure v's integrator with
%        ExternalReset='rising', InitialConditionSource='external',
%        wire reset trigger and IC value.
%
%   Reset equation format: "<target> = <expr>, <condition_var> = <threshold>"
%     - target: state variable to reset (its integrator gets reconfigured)
%     - expr: new value expression evaluated at reset time
%     - condition_var = threshold: the zero-crossing condition
%
%   The event equation provides direction info (>= means falling crossing).

    % --- Parse event equations ---
    % Format: "h >= 0" or "h <= 0"
    events = struct('var', {}, 'relop', {}, 'threshold', {});
    for i = 1:numel(eventEqs)
        eq = eventEqs{i};
        if contains(eq, '>=')
            parts = strsplit(eq, '>=');
            events(i).var = strtrim(parts{1});
            events(i).relop = '<=';  % Inverted for Compare To Zero trigger
            events(i).threshold = str2double(strtrim(parts{2}));
        elseif contains(eq, '<=')
            parts = strsplit(eq, '<=');
            events(i).var = strtrim(parts{1});
            events(i).relop = '>=';
            events(i).threshold = str2double(strtrim(parts{2}));
        end
    end

    % --- Parse reset equations ---
    % Format: "v = -0.8*v, h = 0"
    %   Means: reset v to (-0.8*v) when h = 0 (h is the event variable)
    resets = struct('target', {}, 'expr', {}, 'condVar', {}, 'condVal', {});
    for i = 1:numel(resetEqs)
        eq = resetEqs{i};
        commaParts = strsplit(eq, ',');
        if numel(commaParts) < 2
            fprintf('  wireEvents: skipping malformed reset: %s\n', eq);
            continue;
        end

        % First part: target = expr
        assignPart = strtrim(commaParts{1});
        eqPos = find(assignPart == '=', 1, 'first');
        resets(i).target = strtrim(assignPart(1:eqPos-1));
        resets(i).expr = strtrim(assignPart(eqPos+1:end));

        % Second part: condVar = condVal
        condPart = strtrim(commaParts{2});
        eqPos2 = find(condPart == '=', 1, 'first');
        resets(i).condVar = strtrim(condPart(1:eqPos2-1));
        resets(i).condVal = str2double(strtrim(condPart(eqPos2+1:end)));
    end

    % --- Wire each reset ---
    for i = 1:numel(resets)
        rst = resets(i);
        if isempty(rst.target), continue; end

        % Find the target integrator (named <target>1 by odeBuilder convention)
        intBlkName = [rst.target '1'];
        intBlkPath = [mdl '/' intBlkName];
        if isempty(find_system(mdl, 'SearchDepth', 1, 'Name', intBlkName))
            fprintf('  wireEvents: integrator %s not found, skipping\n', intBlkName);
            continue;
        end

        % Find matching event for this reset's condition variable
        matchedEvent = [];
        for ei = 1:numel(events)
            if strcmp(events(ei).var, rst.condVar)
                matchedEvent = events(ei);
                break;
            end
        end
        if isempty(matchedEvent)
            matchedEvent.var = rst.condVar;
            matchedEvent.relop = '<=';
            matchedEvent.threshold = rst.condVal;
        end

        % --- Step 1: Reconfigure integrator for external reset + external IC ---
        ph_int = get_param(intBlkPath, 'PortHandles');
        derivLine = get_param(ph_int.Inport(1), 'Line');
        derivSrcPort = -1;
        if derivLine ~= -1
            derivSrcPort = get_param(derivLine, 'SrcPortHandle');
            delete_line(derivLine);
        end

        % Reconfigure integrator
        set_param(intBlkPath, 'ExternalReset', 'rising');
        set_param(intBlkPath, 'InitialConditionSource', 'external');

        % After reconfiguration, ports change:
        %   Inport(1): derivative
        %   Inport(2): reset trigger
        %   Inport(3): external IC value
        ph_int = get_param(intBlkPath, 'PortHandles');

        % Reconnect derivative input
        if derivSrcPort ~= -1
            add_line(mdl, derivSrcPort, ph_int.Inport(1), 'autorouting', 'smart');
        end

        % --- Step 2: Create Compare To Zero block for event detection ---
        eventBlkName = [rst.condVar 'event'];
        eventBlkPath = [mdl '/' eventBlkName];
        if ~isempty(find_system(mdl, 'SearchDepth', 1, 'Name', eventBlkName))
            delete_block(eventBlkPath);
        end
        add_block('simulink/Logic and Bit Operations/Compare To Zero', eventBlkPath, ...
            'relop', matchedEvent.relop, ...
            'ZeroCross', 'on');

        % Wire: condVar's integrator output -> Compare To Zero input
        condIntBlkName = [rst.condVar '1'];
        condIntBlkPath = [mdl '/' condIntBlkName];
        if ~isempty(find_system(mdl, 'SearchDepth', 1, 'Name', condIntBlkName))
            ph_cond = get_param(condIntBlkPath, 'PortHandles');
            ph_event = get_param(eventBlkPath, 'PortHandles');
            add_line(mdl, ph_cond.Outport(1), ph_event.Inport(1), 'autorouting', 'smart');
        end

        % Wire: Compare To Zero output -> integrator reset port (Inport 2)
        ph_event = get_param(eventBlkPath, 'PortHandles');
        add_line(mdl, ph_event.Outport(1), ph_int.Inport(2), 'autorouting', 'smart');

        % --- Step 3: Build reset value and wire to IC port (Inport 3) ---
        buildResetExpr(mdl, rst, ph_int.Inport(3), params);

        fprintf('  wireEvents: %s resets to [%s] on %s crossing zero\n', ...
            rst.target, rst.expr, rst.condVar);
    end
end

function buildResetExpr(mdl, rst, icPort, ~)
%BUILDRESETEXPR Build blocks to compute the reset IC value and wire to icPort.
%   Handles:
%     "-0.8*v"  -> Gain block with -0.8, input from v's integrator output
%     "0"       -> Constant block with value 0
%     "-e*v"    -> Gain block with -e (param), input from v's integrator output

    expr = rst.expr;
    target = rst.target;

    % Case 1: Pure numeric constant (e.g., "0", "1.5", "-3")
    numVal = str2double(expr);
    if ~isnan(numVal)
        constName = sprintf('%s_resetIC', target);
        constPath = [mdl '/' constName];
        add_block('simulink/Sources/Constant', constPath, ...
            'Value', num2str(numVal));
        ph_const = get_param(constPath, 'PortHandles');
        add_line(mdl, ph_const.Outport(1), icPort, 'autorouting', 'smart');
        return;
    end

    % Case 2: Pattern "-0.8*v" or "coeff*var" (gain times state variable)
    % Match: optional sign, optional number or param name, *, variable name
    tokens = regexp(expr, '^([+-]?[\d.]*\*?[\w]*)\*(\w+)$', 'tokens', 'once');
    if ~isempty(tokens)
        gainStr = tokens{1};
        varName = tokens{2};

        % Clean up gain string
        gainStr = regexprep(gainStr, '\*$', '');
        if isempty(gainStr) || strcmp(gainStr, '+')
            gainStr = '1';
        elseif strcmp(gainStr, '-')
            gainStr = '-1';
        end

        % Create Gain block
        gainBlkName = sprintf('%s_resetGain', target);
        gainBlkPath = [mdl '/' gainBlkName];
        if ~isempty(find_system(mdl, 'SearchDepth', 1, 'Name', gainBlkName))
            delete_block(gainBlkPath);
        end
        add_block('simulink/Math Operations/Gain', gainBlkPath, ...
            'Gain', gainStr);

        % Wire: variable's integrator STATE PORT -> Gain input
        % Using the state port (not output port) avoids algebraic loop
        varIntBlkName = [varName '1'];
        varIntBlkPath = [mdl '/' varIntBlkName];
        ph_gain = get_param(gainBlkPath, 'PortHandles');
        if ~isempty(find_system(mdl, 'SearchDepth', 1, 'Name', varIntBlkName))
            % Enable state port on the integrator
            set_param(varIntBlkPath, 'ShowStatePort', 'on');
            ph_var = get_param(varIntBlkPath, 'PortHandles');
            add_line(mdl, ph_var.State(1), ph_gain.Inport(1), 'autorouting', 'smart');
        end

        % Insert IC (InitialCondition) block between Gain and IC port
        % This provides initial value at t=0 before state is available
        icBlkName = sprintf('%s_IC', target);
        icBlkPath = [mdl '/' icBlkName];
        if ~isempty(find_system(mdl, 'SearchDepth', 1, 'Name', icBlkName))
            delete_block(icBlkPath);
        end
        add_block('simulink/Signal Attributes/IC', icBlkPath, ...
            'Value', '0');
        ph_ic = get_param(icBlkPath, 'PortHandles');

        % Wire: Gain output -> IC block -> IC port
        add_line(mdl, ph_gain.Outport(1), ph_ic.Inport(1), 'autorouting', 'smart');
        add_line(mdl, ph_ic.Outport(1), icPort, 'autorouting', 'smart');
        return;
    end

    % Case 3: Fallback — expression as Constant block value (workspace eval)
    constName = sprintf('%s_resetIC', target);
    constPath = [mdl '/' constName];
    add_block('simulink/Sources/Constant', constPath, ...
        'Value', expr);
    ph_const = get_param(constPath, 'PortHandles');
    add_line(mdl, ph_const.Outport(1), icPort, 'autorouting', 'smart');
end
