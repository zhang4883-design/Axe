function rpt = buildRptStruct(mdl, spec, tests, figDir, varargin)
%BUILDRPTSTRUCT Build the rpt struct for generateReport from spec and test results.
%   rpt = buildRptStruct(mdl, spec, tests, figDir)
%   rpt = buildRptStruct(mdl, spec, tests, figDir, 'abstract', abstractStr, ...)
%
%   mdl       — Simulink model name (e.g., 'im_dq')
%   spec      — spec struct (from jsondecode of spec JSON)
%   tests     — struct array from evaluateTests (with .name, .expected, .simulated, .status, etc.)
%   figDir    — directory containing figure PNGs (from autoPlotValidation and saveModelScreenshots)
%
%   Optional name-value pairs:
%     'abstract'   — custom abstract string (default: auto-generated from spec)
%     'duration'   — pipeline duration string (default: '')
%     'comparison' — struct with .components (cell) and .deviations (cell)
%     'figures'    — explicit cell array of figure file paths (default: auto-glob fig_*.png)
%                    When provided, ONLY these figures are included in the report.
%                    This prevents stale files from previous runs from leaking in.
%
%   Returns rpt struct ready for generateReport(outputDir, rpt).
%
%   Example:
%     spec = jsondecode(fileread('section_01_spec.json'));
%     tests = evaluateTests(testCases);
%     rpt = buildRptStruct(mdl, spec, tests, './output/figures');
%     generateReport('./output', rpt);

% --- Parse optional arguments ---
p = inputParser;
p.addParameter('abstract', '', @ischar);
p.addParameter('duration', '', @ischar);
p.addParameter('comparison', struct(), @isstruct);
p.addParameter('figures', {}, @iscell);
p.parse(varargin{:});
opts = p.Results;

% =========================================================================
%  1. Basic metadata
% =========================================================================
rpt.title      = safeSpecField(spec, 'title', mdl);
rpt.model_name = mdl;
rpt.model_id   = safeSpecField(spec, 'model_id', mdl);
rpt.source     = safeSpecField(spec, 'source', 'Research paper');
rpt.date       = datestr(now, 'yyyy-mm-dd HH:MM:SS'); %#ok<TNOW1,DATST>
% Duration: auto-compute from spec.pipeline_start_time if no manual override
if ~isempty(opts.duration)
    rpt.duration = opts.duration;
elseif isfield(spec, 'pipeline_start_time') && ~isempty(spec.pipeline_start_time)
    try
        t0 = datenum(spec.pipeline_start_time); %#ok<DATNM>
        elapsed_sec = (now - t0) * 86400; %#ok<TNOW1>
        if elapsed_sec < 120
            rpt.duration = sprintf('%.0f seconds', elapsed_sec);
        else
            rpt.duration = sprintf('%.1f minutes', elapsed_sec / 60);
        end
    catch
        rpt.duration = '';
    end
else
    rpt.duration = '';
end
rpt.pipeline   = safeSpecField(spec, 'pipeline', '');

% Paper citation (for Source Document section) — populated from spec
rpt.paper_title   = safeSpecField(spec, 'paper_title', '');
rpt.paper_authors = safeSpecField(spec, 'paper_authors', '');
rpt.paper_journal = safeSpecField(spec, 'paper_journal', '');

% =========================================================================
%  2. Abstract
% =========================================================================
if ~isempty(opts.abstract)
    rpt.abstract = opts.abstract;
else
    rpt.abstract = buildAbstract(spec, tests);
end

% =========================================================================
%  3. Model structure (subsystems)
% =========================================================================
rpt.model_structure = buildModelStructure(spec);

% =========================================================================
%  4. Equations (LaTeX and HTML)
% =========================================================================
[rpt.equations_latex, rpt.equations_html] = buildEquations(spec);
if isempty(rpt.equations_latex)
    warning('buildRptStruct:noEquations', ...
        'No equations found in spec. Set spec.equations_builder or spec.equations_raw_latex.');
end

% =========================================================================
%  5. Parameters
% =========================================================================
rpt.parameters = buildParameters(spec);

% =========================================================================
%  6. Figures (from figDir, excluding model/subsystem screenshots)
% =========================================================================
if ~isempty(opts.figures)
    rpt.figures = buildFiguresFromList(opts.figures, spec);
else
    rpt.figures = buildFigures(figDir, spec);
end

% =========================================================================
%  7. Tests (process first, then use processed result for summary)
% =========================================================================
rpt.tests = ensureTestStructArray(tests);

% =========================================================================
%  8. Comparison
% =========================================================================
rpt.comparison = opts.comparison;

% =========================================================================
%  9. Overall summary (uses processed tests with status filled in)
% =========================================================================
rpt.overall_summary = buildOverallSummary(rpt.tests);

% =========================================================================
% 10. Model figure
% =========================================================================
modelFigPath = fullfile(figDir, 'model_toplevel.png');
if isfile(modelFigPath)
    rpt.model_figure = modelFigPath;
else
    rpt.model_figure = '';
end

% =========================================================================
% 10b. Schematic (from spec.schematic or auto-detect in figDir)
% =========================================================================
if isfield(spec, 'schematic') && ~isempty(spec.schematic)
    schPath = char(spec.schematic);
    if isfile(schPath)
        rpt.schematic = schPath;
    else
        rpt.schematic = '';
    end
else
    % Auto-detect: look for schematic_*.png in figDir
    schFiles = dir(fullfile(figDir, 'schematic_*.png'));
    if ~isempty(schFiles)
        rpt.schematic = fullfile(figDir, schFiles(1).name);
    else
        rpt.schematic = '';
    end
end

% =========================================================================
% 10c. Photo (contextual image from spec.photo or auto-detect photo_*.png/jpg)
% =========================================================================
if isfield(spec, 'photo') && ~isempty(spec.photo)
    if isstruct(spec.photo)
        pPath = char(spec.photo.path);
        pCaption = char(spec.photo.caption);
    else
        pPath = char(spec.photo);
        pCaption = 'System photograph';
    end
    if isfile(pPath)
        rpt.photo = struct('path', pPath, 'caption', pCaption);
    end
else
    % Auto-detect: look for photo_*.png or photo_*.jpg in figDir
    photoFiles = [dir(fullfile(figDir, 'photo_*.png')); dir(fullfile(figDir, 'photo_*.jpg'))];
    if ~isempty(photoFiles)
        rpt.photo = struct('path', fullfile(figDir, photoFiles(1).name), ...
                           'caption', 'System photograph');
    end
end

% =========================================================================
% 10d. Validate photo != schematic (common LLM mistake)
% =========================================================================
if isfield(rpt, 'photo') && isstruct(rpt.photo) && isfield(rpt.photo, 'path') ...
        && ischar(rpt.schematic) && ~isempty(rpt.schematic)
    if strcmp(rpt.photo.path, rpt.schematic)
        warning('buildRptStruct:photoEqualsSchematic', ...
            ['rpt.photo and rpt.schematic point to the same file:\n  %s\n' ...
             'photo = contextual cartoon/photo; schematic = technical FBD.\n' ...
             'These must be two different images.'], rpt.photo.path);
    end
end

% =========================================================================
% 11. Interconnections (auto-populated from model if loaded)
% =========================================================================
rpt.interconnections = buildInterconnections(mdl, spec);

% =========================================================================
% 12. Ambiguities and Decisions (from spec.ambiguities)
% =========================================================================
if isfield(spec, 'ambiguities') && ~isempty(spec.ambiguities)
    rpt.ambiguities = spec.ambiguities;
else
    rpt.ambiguities = {};
end

% =========================================================================
% 13. Subsystem validation results (from spec.subsystem_validation_results)
% =========================================================================
if isfield(spec, 'subsystem_validation_results') && ~isempty(spec.subsystem_validation_results)
    rpt.subsystem_validation = spec.subsystem_validation_results;
end

% =========================================================================
% 14. Files (auto-populated from figDir parent = outputDir)
% =========================================================================
rpt.files = buildFilesList(mdl, figDir, spec);

end

% =========================================================================
%  HELPER FUNCTIONS
% =========================================================================

function val = safeSpecField(spec, field, default)
%SAFESPECFIELD Get a field from spec, returning default if missing or empty.
    if isfield(spec, field) && ~isempty(spec.(field))
        val = spec.(field);
        if ~ischar(val) && ~isstring(val)
            val = default;
        else
            val = char(val);
        end
    else
        val = default;
    end
end

% =========================================================================
function abstract = buildAbstract(spec, tests)
%BUILDABSTRACT Auto-generate abstract from spec content and test results.
    title = safeSpecField(spec, 'title', 'the system');

    % Count states — check multiple spec formats
    nStates = 0;
    stateList = '';
    if isfield(spec, 'states')
        states = spec.states;
        if isstruct(states) && isfield(states, 'name')
            nStates = numel(states);
            % Use description if available (more readable), else format names
            if isfield(states, 'description') && ~isempty(states(1).description)
                stateList = strjoin({states.description}, ', ');
            else
                % Format variable names: add Greek prefix rendering + subscripts
                formatted = cell(1, nStates);
                for si = 1:nStates
                    formatted{si} = formatVarName(states(si).name);
                end
                stateList = strjoin(formatted, ', ');
            end
        elseif isstruct(states) && isfield(states, 'names')
            names = states.names;
            if iscell(names)
                nStates = numel(names);
                stateList = strjoin(names, ', ');
            end
        end
    end
    % Fallback: use initial_conditions keys as state names (dict-style spec)
    if nStates == 0 && isfield(spec, 'initial_conditions') && isstruct(spec.initial_conditions)
        icNames = fieldnames(spec.initial_conditions);
        nStates = numel(icNames);
        stateList = strjoin(icNames(:)', ', ');
    end

    % Count algebraic outputs
    nAlgebraic = 0;
    if isfield(spec, 'normalized_equations')
        eqs = spec.normalized_equations;
        if iscell(eqs)
            for i = 1:numel(eqs)
                eq = eqs{i};
                if ischar(eq) && ~startsWith(eq, 'dot_')
                    nAlgebraic = nAlgebraic + 1;
                end
            end
        end
    end

    % Count subsystems
    nSubs = 0;
    subNames = {};
    if isfield(spec, 'physical_subsystems') && ~isempty(spec.physical_subsystems)
        subs = ensureStructArray(spec.physical_subsystems);
        nSubs = numel(subs);
        if isfield(subs, 'name')
            % Add spaces to PascalCase for readability
            subNames = cell(1, nSubs);
            for si = 1:nSubs
                subNames{si} = regexprep(subs(si).name, '([a-z])([A-Z])', '$1 $2');
            end
        end
    end

    % Test summary
    testSummary = '';
    if ~isempty(tests) && isstruct(tests) && isfield(tests, 'status')
        nPass  = sum(strcmp({tests.status}, 'PASS'));
        nClose = sum(strcmp({tests.status}, 'CLOSE'));
        nFail  = sum(strcmp({tests.status}, 'FAIL'));
        nTotal = numel(tests);
        if nFail == 0 && nClose == 0
            testSummary = sprintf('All %d tests pass.', nTotal);
        else
            testSummary = sprintf('%d/%d pass, %d close, %d fail.', nPass, nTotal, nClose, nFail);
        end
    end

    % Assemble
    parts = {};
    parts{end+1} = sprintf('Dynamic model of %s.', title);
    if nStates > 0
        parts{end+1} = sprintf('%d state variables (%s)', nStates, stateList);
        if nAlgebraic > 0
            parts{end} = [parts{end} sprintf(', %d algebraic outputs.', nAlgebraic)];
        else
            parts{end} = [parts{end} '.'];
        end
    end
    if nSubs > 0
        parts{end+1} = sprintf('%d physical subsystems (%s).', nSubs, strjoin(subNames, ', '));
    end
    if ~isempty(testSummary)
        parts{end+1} = sprintf('Validation: %s', testSummary);
    end

    abstract = strjoin(parts, ' ');
end

% =========================================================================
function ms = buildModelStructure(spec)
%BUILDMODELSTRUCTURE Build model_structure struct array from spec.physical_subsystems.
    ms = struct('name', {}, 'domain', {}, 'equations', {}, 'equations_tex', {}, 'source', {});

    if ~isfield(spec, 'physical_subsystems') || isempty(spec.physical_subsystems)
        return;
    end

    subs = ensureStructArray(spec.physical_subsystems);

    % Get raw equations for display, and simplified form for fallback matching.
    % rawDisplayEqs: original LaTeX (or builder shorthand form) — used for display.
    % allEqs: simplified form — only used for fallback outport matching.
    rawDisplayEqs = getRawEquations(spec);
    allEqs = parseBuilderEquations(spec);
    eqCounter = 0;  % running counter for report Section 2 numbering

    for i = 1:numel(subs)
        ms(i).name = safeStructField(subs(i), 'name', '');

        % Domain: infer from name or outports
        outports = {};
        if isfield(subs(i), 'outports')
            outports = subs(i).outports;
            if ischar(outports), outports = {outports}; end
        end
        ms(i).domain = inferDomain(ms(i).name, outports);

        % Equations: use spec indices directly (robust to naming conventions)
        eqIdx = [];
        if isfield(subs(i), 'equations')
            eqIdx = subs(i).equations;
            if iscell(eqIdx), eqIdx = [eqIdx{:}]; end
        end
        if ~isempty(eqIdx) && ~isempty(rawDisplayEqs) && max(eqIdx) <= numel(rawDisplayEqs)
            % Use raw source directly for display (preserves LaTeX)
            displayEqs = rawDisplayEqs(eqIdx);
        elseif ~isempty(allEqs) && ~isempty(eqIdx) && max(eqIdx) <= numel(allEqs)
            displayEqs = allEqs(eqIdx);
        else
            displayEqs = matchEquationsToOutports(allEqs, outports);  % fallback
        end
        if ~isempty(displayEqs)
            ms(i).equations = strjoin(displayEqs, '; ');
            % Also store LaTeX-formatted version for table rendering
            texEqs = cell(1, numel(displayEqs));
            for j = 1:numel(displayEqs)
                texEqs{j} = eqToInlineTex(displayEqs{j});
            end
            ms(i).equations_tex = strjoin(texEqs, ' \\\\ ');
            % Report equation range (sequential numbering in report Section 2)
            eqFirst = eqCounter + 1;
            eqCounter = eqCounter + numel(displayEqs);
            eqLast = eqCounter;
            if eqFirst == eqLast
                ms(i).report_eq_ref = sprintf('(%d)', eqFirst);
            else
                ms(i).report_eq_ref = sprintf('(%d)-(%d)', eqFirst, eqLast);
            end
        else
            ms(i).equations = '';
            ms(i).equations_tex = '';
            ms(i).report_eq_ref = '';
        end

        % Source: paper's own equation numbers (set by LLM in Phase 4)
        ms(i).source = safeStructField(subs(i), 'equation_ref', '');
    end
end

% =========================================================================
function rawEqs = getRawEquations(spec)
%GETRAWEQUATIONS Return equations from spec as-is, without transformation.
%   Used for display. Returns cell array of original equation strings.
    rawEqs = {};
    eqStr = '';
    if isfield(spec, 'equations_builder') && ~isempty(spec.equations_builder)
        eqStr = spec.equations_builder;
    end
    if ~isempty(eqStr)
        if iscell(eqStr) && numel(eqStr) == 1
            eqStr = eqStr{1};
        end
        if ischar(eqStr)
            tokens = regexp(eqStr, '"([^"]*)"', 'tokens');
            for k = 1:numel(tokens)
                rawEqs{end+1} = tokens{k}{1}; %#ok<AGROW>
            end
        end
    elseif isfield(spec, 'equations_raw_latex') && ~isempty(spec.equations_raw_latex)
        srcEqs = spec.equations_raw_latex;
        if iscell(srcEqs)
            rawEqs = cellfun(@strtrim, srcEqs, 'UniformOutput', false);
            % Normalize Leibniz notation to Newton: \frac{d...}{dt} -> \dot{...}
            for k = 1:numel(rawEqs)
                rawEqs{k} = convertFracDt(rawEqs{k});
            end
        end
    end
end

% =========================================================================
function v = convertFracDt(v)
%CONVERTFRACDT Convert \frac{d...}{dt} to \dot{...} handling nested braces.
    pat = '\frac{d';
    idx = strfind(v, pat);
    while ~isempty(idx)
        startPos = idx(1);
        contentStart = startPos + length(pat);
        depth = 1; pos = contentStart;
        while pos <= length(v) && depth > 0
            if v(pos) == '{', depth = depth + 1;
            elseif v(pos) == '}', depth = depth - 1;
            end
            pos = pos + 1;
        end
        innerContent = v(contentStart:pos-2);
        remainder = v(pos:end);
        if startsWith(remainder, '{dt}')
            v = [v(1:startPos-1) '\dot{' innerContent '}' v(pos+4:end)];
        else
            break;
        end
        idx = strfind(v, pat);
    end
end

% =========================================================================
function allEqs = parseBuilderEquations(spec)
%PARSEBUILDEREQUATIONS Parse equations from spec into cell array of equation strings.
%   Checks equations_builder first, then falls back to equations_raw_latex.
    allEqs = {};

    eqStr = '';
    if isfield(spec, 'equations_builder') && ~isempty(spec.equations_builder)
        eqStr = spec.equations_builder;
    end
    if ~isempty(eqStr)
        if iscell(eqStr) && numel(eqStr) == 1
            eqStr = eqStr{1};
        end
        if ischar(eqStr)
            tokens = regexp(eqStr, '"([^"]*)"', 'tokens');
            for k = 1:numel(tokens)
                allEqs{end+1} = tokens{k}{1}; %#ok<AGROW>
            end
        end
    end

    % Fallback: equations_raw_latex (cell array of LaTeX equation strings)
    if isempty(allEqs) && isfield(spec, 'equations_raw_latex') && ~isempty(spec.equations_raw_latex)
        rawEqs = spec.equations_raw_latex;
        if iscell(rawEqs)
            for k = 1:numel(rawEqs)
                % Convert LaTeX to plain builder shorthand form for LHS matching.
                % Goal: make LHS variable names match outport names in spec.
                % e.g., 'i_{ds} = b1 \cdot ...' -> 'ids = b1*...'
                %        '\dot{\lambda}_{ds} = ...' -> '\dot{lds} = ...'
                eq = rawEqs{k};
                eq = regexprep(eq, '\\cdot\s*', '*');  % \cdot -> *

                % Step 1: Handle \dot{GREEK}_{sub} patterns FIRST (before
                % removing braces), converting to \dot{varname} form.
                % \dot{\lambda}_{ds} -> \dot{lds}
                % \dot{\omega}_{r}   -> \dot{wr}
                % \dot{\theta}_{e}   -> \dot{thetae}
                eq = regexprep(eq, '\\dot\{\\lambda\}_\{(\w+)\}', '\\dot{l$1}');
                eq = regexprep(eq, '\\dot\{\\omega\}_\{(\w+)\}', '\\dot{w$1}');
                eq = regexprep(eq, '\\dot\{\\theta\}_\{(\w+)\}', '\\dot{theta$1}');
                % Handle \dot{\omega}_r (no braces on subscript)
                eq = regexprep(eq, '\\dot\{\\omega\}_(\w+)', '\\dot{w$1}');
                eq = regexprep(eq, '\\dot\{\\theta\}_(\w+)', '\\dot{theta$1}');

                % Step 2: Handle non-dot Greek with subscripts
                % \lambda_{ds} -> lds, \omega_{e} -> we, etc.
                eq = regexprep(eq, '\\lambda_\{(\w+)\}', 'l$1');
                eq = regexprep(eq, '\\lambda_(\w+)', 'l$1');
                eq = regexprep(eq, '\\omega_\{(\w+)\}', 'w$1');
                eq = regexprep(eq, '\\omega_(\w+)', 'w$1');
                eq = regexprep(eq, '\\theta_\{(\w+)\}', 'theta$1');
                eq = regexprep(eq, '\\theta_(\w+)', 'theta$1');

                % Step 3: Handle plain variable subscripts (i_{ds} -> ids)
                eq = regexprep(eq, '(\w)_\{(\w+)\}', '$1$2');
                eq = regexprep(eq, '(\w)_(\w+)', '$1$2');

                % Step 3b: Convert \frac{d<var>}{dt} to \dot{<var>}.
                % Must run AFTER Steps 1-3 strip subscript braces, so the
                % frac content has no nested braces (e.g., \frac{dlds}{dt}).
                eq = regexprep(eq, '\\frac\{d\s*([^}]+)\}\{dt\}', '\\dot{$1}');

                % Step 4: Remove remaining LaTeX artifacts, but preserve
                % Step 4: Strip bare Greek commands (without subscripts —
                % those were handled in Steps 1-2).
                eq = strrep(eq, '\\lambda', 'lambda');
                eq = strrep(eq, '\\omega', 'omega');
                eq = strrep(eq, '\\theta', 'theta');
                eq = strrep(eq, '\\sigma', 'sigma');
                % No brace stripping — after Steps 1-3b, remaining braces
                % belong to LaTeX commands (\dot{}, \frac{}{}) and must stay.

                allEqs{end+1} = strtrim(eq); %#ok<AGROW>
            end
        end
    end
end

% =========================================================================
function matchedEqs = matchEquationsToOutports(allEqs, outports)
%MATCHEQUATIONSTOOUTPORTS Find equations whose LHS matches subsystem outports.
%   For ODEs: \dot{x} = ... matches outport 'x'
%   For algebraic: y = ... matches outport 'y'
%   Also handles spec outport names that use full Greek (lambda_ds) by
%   normalizing them to the same abbreviated form (lds) used in equations.
    matchedEqs = {};
    if isempty(allEqs) || isempty(outports)
        return;
    end
    if ischar(outports), outports = {outports}; end

    % Normalize outport names: lambda_ds -> lds, omega_r -> wr, theta_e -> thetae
    normOutports = cell(size(outports));
    for j = 1:numel(outports)
        op = outports{j};
        op = regexprep(op, '^lambda_?', 'l');
        op = regexprep(op, '^omega_?', 'w');
        op = regexprep(op, '^theta_?', 'theta');
        op = strrep(op, '_', '');
        normOutports{j} = op;
    end

    for k = 1:numel(allEqs)
        eq = allEqs{k};
        % Extract LHS variable name
        lhs = extractLHS(eq);
        if isempty(lhs), continue; end

        % Check if LHS matches any outport (try both original and normalized)
        for j = 1:numel(outports)
            if strcmpi(lhs, outports{j}) || strcmpi(lhs, normOutports{j})
                matchedEqs{end+1} = eq; %#ok<AGROW>
                break;
            end
        end
    end
end

% =========================================================================
function lhs = extractLHS(eq)
%EXTRACTLHS Extract the LHS variable name from an equation string.
%   '\dot{lamdr} = ...' -> 'lamdr'
%   'ids = ...' -> 'ids'
%   'Te = ...' -> 'Te'
    lhs = '';
    % Try ODE form: \dot{varname} = ...
    tok = regexp(eq, '^\s*\\dot\{(\w+)\}\s*=', 'tokens', 'once');
    if ~isempty(tok)
        lhs = tok{1};
        return;
    end
    % Try algebraic form: varname = ...
    tok = regexp(eq, '^\s*(\w+)\s*=', 'tokens', 'once');
    if ~isempty(tok)
        lhs = tok{1};
    end
end

% =========================================================================
function tex = eqToInlineTex(eq)
%EQTOINLINETEX Convert equation string to inline LaTeX (no alignment markers).
%   If the equation contains full LaTeX commands (Greek letters, \frac, etc.),
%   it's already valid LaTeX — pass through to avoid double-processing.
%   Note: \dot{} alone is NOT sufficient to flag as "already LaTeX" because
%   Builder equations use \dot{varname} with plain variable names.
    fullLatexPattern = '\\(omega|lambda|theta|alpha|beta|gamma|delta|sigma|rho|tau|frac|pi|psi|phi|epsilon|mu|nu|xi|eta|zeta|chi)';
    if ~isempty(regexp(eq, fullLatexPattern, 'once'))
        % Already LaTeX — pass through unchanged. The downstream
        % extractLhsFromTex will extract the LHS for table display.
        tex = eq;
    else
        tex = genericEqToLatex(eq, false);
    end
end

% =========================================================================
function domain = inferDomain(name, ~)
%INFERDOMAIN Infer physical domain from subsystem name using generic keywords.
    domain = '';
    nameLower = lower(name);

    % Keyword -> domain mapping (first match wins)
    keywords = { ...
        'electrical|electromagnetic|flux|inductance|capacitance|linkage', 'Electromagnetic'; ...
        'mechanical|inertia|torque|force|mass|dynamics|rotational', 'Mechanical'; ...
        'thermal|heat|temperature|conduction', 'Thermal'; ...
        'hydraulic|fluid|pressure|flow|pipe', 'Hydraulic'; ...
        'kinematic|position|velocity|attitude|orientation', 'Kinematic'; ...
        'coupling|interaction|interface', 'Coupling'; ...
        'current|voltage|circuit|impedance|resistance', 'Electrical'; ...
        'aerodynamic|drag|lift|thrust|propulsion', 'Aerodynamic'; ...
        'algebraic|output|constitutive', 'Algebraic'};

    for k = 1:size(keywords, 1)
        if ~isempty(regexp(nameLower, keywords{k, 1}, 'once'))
            domain = keywords{k, 2};
            return;
        end
    end
end

% =========================================================================
function [latexCells, htmlCells] = buildEquations(spec)
%BUILDEQUATIONS Build equations_latex and equations_html cell arrays.
%   Groups equations by physical subsystem using spec.physical_subsystems(i).equations
%   indices (same source as table numbering in buildModelStructure). Falls back to
%   outport matching only when indices are absent.
%   Each group gets a numbered subsection heading (2.1, 2.2, ...).
    latexCells = {};
    htmlCells = {};

    % Get raw equations for display (preserves LaTeX if available)
    rawEqs = getRawEquations(spec);
    % Also get builder shorthand equations for fallback
    allEqs = parseBuilderEquations(spec);
    if isempty(allEqs) && isfield(spec, 'normalized_equations') && iscell(spec.normalized_equations)
        allEqs = spec.normalized_equations;
    end

    if isempty(rawEqs) && isempty(allEqs)
        return;
    end

    % Prefer rawEqs for display; use allEqs as fallback for outport matching
    displayEqs = rawEqs;
    if isempty(displayEqs)
        displayEqs = allEqs;
    end

    % If we have physical_subsystems, group by spec indices (consistent with table)
    if isfield(spec, 'physical_subsystems') && ~isempty(spec.physical_subsystems)
        subs = ensureStructArray(spec.physical_subsystems);
        subSecIdx = 0;

        for i = 1:numel(subs)
            subName = safeStructField(subs(i), 'name', sprintf('Subsystem %d', i));

            % Primary: use spec.physical_subsystems(i).equations indices
            subEqs = {};
            if isfield(subs(i), 'equations') && ~isempty(subs(i).equations)
                eqIdx = subs(i).equations;
                if iscell(eqIdx), eqIdx = [eqIdx{:}]; end
                if ~isempty(displayEqs) && max(eqIdx) <= numel(displayEqs)
                    subEqs = displayEqs(eqIdx);
                elseif ~isempty(allEqs) && max(eqIdx) <= numel(allEqs)
                    subEqs = allEqs(eqIdx);
                end
            end

            % Fallback: outport matching (only if indices failed)
            if isempty(subEqs) && ~isempty(allEqs)
                outports = {};
                if isfield(subs(i), 'outports')
                    outports = subs(i).outports;
                    if ischar(outports), outports = {outports}; end
                end
                subEqs = matchEquationsToOutports(allEqs, outports);
            end

            if ~isempty(subEqs)
                subSecIdx = subSecIdx + 1;
                latexCells{end+1} = formatEquationsAsLatex(subName, subEqs); %#ok<AGROW>
                htmlCells{end+1}  = formatEquationsAsHtml(subName, subEqs, subSecIdx); %#ok<AGROW>
            end
        end
    else
        % Single block with all equations
        latexCells{1} = formatEquationsAsLatex('Model Equations', displayEqs);
        htmlCells{1}  = formatEquationsAsHtml('Model Equations', displayEqs, 1);
    end
end

% =========================================================================
function latex = formatEquationsAsLatex(subName, eqs)
%FORMATEQUATIONSASLATEX Format a set of equations as LaTeX.
%   Detects if equations are already valid LaTeX (contain \omega, \frac, etc.)
%   and passes them through with alignment markers. Otherwise converts from
%   builder shorthand via genericEqToLatex.
    lines = {};
    readable = regexprep(subName, '([a-z])([A-Z])', '$1 $2');
    lines{end+1} = sprintf('\\subsection{%s}', readable);
    lines{end+1} = '\begin{align}';
    for i = 1:numel(eqs)
        eq = strtrim(eqs{i});
        if isAlreadyLatex(eq)
            % Already LaTeX — just add alignment marker at '='
            texEq = regexprep(eq, '\s*=\s*', ' &= ', 'once');
            texEq = ['  ' texEq];
        else
            texEq = normalizedEqToLatex(eq);
        end
        if i < numel(eqs)
            lines{end+1} = [texEq ' \\']; %#ok<AGROW>
        else
            lines{end+1} = texEq; %#ok<AGROW>
        end
    end
    lines{end+1} = '\end{align}';
    latex = strjoin(lines, newline);
end

% =========================================================================
function html = formatEquationsAsHtml(subName, eqs, subSecIdx)
%FORMATEQUATIONSASHTML Format a set of equations as HTML.
%   Detects if equations are already valid LaTeX and converts Greek/dot to
%   HTML entities. Otherwise converts from builder shorthand via normalizedEqToHtml.
    lines = {};
    readable = regexprep(subName, '([a-z])([A-Z])', '$1 $2');
    if nargin >= 3 && ~isempty(subSecIdx)
        lines{end+1} = sprintf('<h3>2.%d %s</h3>', subSecIdx, readable);
    else
        lines{end+1} = sprintf('<h3>%s</h3>', readable);
    end
    for i = 1:numel(eqs)
        eq = strtrim(eqs{i});
        if isAlreadyLatex(eq)
            htmlEq = latexEqToHtml(eq);
        else
            htmlEq = normalizedEqToHtml(eq);
        end
        lines{end+1} = sprintf('<p>%s</p>', htmlEq); %#ok<AGROW>
    end
    html = strjoin(lines, newline);
end

% =========================================================================
function tf = isAlreadyLatex(eq)
%ISALREADYLATEX Detect if equation string contains full LaTeX commands.
%   Returns true if it has Greek letters (\omega, \lambda, etc.) or \frac.
%   Note: \dot{} alone is NOT sufficient (odeBuilder uses it too).
    fullLatexPattern = '\\(omega|lambda|theta|alpha|beta|gamma|delta|sigma|rho|tau|frac|pi|psi|phi|epsilon|mu|nu|xi|eta|zeta|chi)';
    tf = ~isempty(regexp(eq, fullLatexPattern, 'once'));
end

% =========================================================================
function html = latexEqToHtml(eq)
%LATEXEQTOHTML Convert a LaTeX equation to HTML with entities.
%   Handles common LaTeX math commands -> HTML entities/tags.
    html = eq;
    % \dot{X} -> X&#775; (combining dot above)
    html = regexprep(html, '\\dot\{([^}]+)\}', '$1&#775;');
    % \frac{A}{B} -> (A)/(B)
    html = regexprep(html, '\\frac\{([^}]+)\}\{([^}]+)\}', '($1)/($2)');
    % Greek letters
    greekHtml = { ...
        '\omega', '&omega;'; '\Omega', '&Omega;'; ...
        '\lambda', '&lambda;'; '\theta', '&theta;'; ...
        '\alpha', '&alpha;'; '\beta', '&beta;'; ...
        '\gamma', '&gamma;'; '\delta', '&delta;'; ...
        '\sigma', '&sigma;'; '\rho', '&rho;'; ...
        '\tau', '&tau;'; '\pi', '&pi;'; ...
        '\psi', '&psi;'; '\phi', '&phi;'; ...
        '\epsilon', '&epsilon;'; '\mu', '&mu;'; ...
        '\nu', '&nu;'; '\xi', '&xi;'; ...
        '\eta', '&eta;'; '\zeta', '&zeta;'; ...
        '\chi', '&chi;'; '\exp', 'exp'; ...
        '\sin', 'sin'; '\cos', 'cos'; '\tan', 'tan'; ...
        '\cdot', '&middot;'};
    for k = 1:size(greekHtml, 1)
        html = strrep(html, greekHtml{k, 1}, greekHtml{k, 2});
    end
    % Subscripts: _{text} -> <sub>text</sub>
    html = regexprep(html, '_\{([^}]+)\}', '<sub>$1</sub>');
    html = regexprep(html, '_([a-zA-Z0-9])', '<sub>$1</sub>');
    % Superscripts: ^{text} -> <sup>text</sup>
    html = regexprep(html, '\^\{([^}]+)\}', '<sup>$1</sup>');
    html = regexprep(html, '\^([0-9])', '<sup>$1</sup>');
    % Clean up remaining backslashes from unrecognized commands
    html = regexprep(html, '\\([a-zA-Z]+)', '$1');
end

% =========================================================================
function tex = normalizedEqToLatex(eq)
%NORMALIZEDEQTOLATEX Convert a normalized equation string to LaTeX math.
%   Domain-agnostic: uses generic Greek prefix detection, subscript patterns,
%   and fraction formatting. Works for any physical domain.
    tex = genericEqToLatex(eq, true);
end

% =========================================================================
function html = normalizedEqToHtml(eq)
%NORMALIZEDEQTOHTML Convert a normalized equation string to HTML with entities.
%   Domain-agnostic: uses generic Greek detection and subscript patterns.
    html = eq;
    WB = '(?<!\w)'; WE = '(?!\w)';

    % --- Step 1: Extract \dot{} into indexed placeholders ---
    dotInners = {};
    while true
        tok = regexp(html, '\\dot\{([^}]+)\}', 'tokens', 'once');
        if isempty(tok), break; end
        dotInners{end+1} = tok{1}; %#ok<AGROW>
        html = regexprep(html, '\\dot\{[^}]+\}', ...
            sprintf('XHDOTX%dXHDOTX', numel(dotInners)), 'once');
    end

    % --- Step 2: Greek prefix detection (longest first) ---
    greekHtml = getGreekMap();
    for g = 1:size(greekHtml, 1)
        gp = greekHtml{g, 1};
        entity = greekHtml{g, 3};
        % Prefix + suffix: lamds -> &#955;<sub>ds</sub>
        pat = [WB gp '([A-Za-z0-9]+)' WE];
        matches = regexp(html, pat, 'match');
        for mi = 1:numel(matches)
            m = matches{mi};
            suffix = m(length(gp)+1:end);
            if length(suffix) >= 4 && all(isletter(suffix)) && all(suffix == lower(suffix))
                continue;
            end
            html = strrep(html, m, [entity '<sub>' suffix '</sub>']);
        end
        % Standalone
        html = regexprep(html, [WB gp WE], entity);
    end

    % --- Step 3: Subscript patterns (skip inside HTML tags) ---
    % CamelCase: Rs -> R<sub>s</sub>, Lm -> L<sub>m</sub>
    % Use (?<!</?|&) to avoid matching inside HTML entities/tags
    html = regexprep(html, ['(?<!<)(?<![a-z])' WB '([A-Z])([a-z]+)' WE '(?!>)'], '$1<sub>$2</sub>');
    % Trailing digits: c1 -> c<sub>1</sub>, x2 -> x<sub>2</sub>
    html = regexprep(html, [WB '([a-zA-Z])(\d+)' WE], '$1<sub>$2</sub>');

    % --- Step 4: Superscripts ---
    html = regexprep(html, '\^(\d+)', '<sup>$1</sup>');
    html = regexprep(html, '\^\(([^)]+)\)', '<sup>$1</sup>');

    % --- Step 5: Multiplication ---
    html = strrep(html, '*', '&#183;');

    % --- Step 6: Restore dot placeholders with overdot ---
    for k = 1:numel(dotInners)
        inner = dotInners{k};
        formatted = inner;
        for g = 1:size(greekHtml, 1)
            gp = greekHtml{g, 1};
            entity = greekHtml{g, 3};
            if startsWith(formatted, gp) && length(formatted) > length(gp)
                suffix = formatted(length(gp)+1:end);
                if length(suffix) < 4 || ~all(suffix == lower(suffix))
                    formatted = [entity '<sub>' suffix '</sub>'];
                    break;
                end
            elseif strcmp(formatted, gp)
                formatted = entity;
                break;
            end
        end
        html = strrep(html, sprintf('XHDOTX%dXHDOTX', k), [formatted '&#775;']);
    end
end

% =========================================================================
function tex = genericEqToLatex(eq, addAlignment)
%GENERICEQTOLATEX Domain-agnostic equation string to LaTeX conversion.
%   Handles: \dot{}, Greek prefixes, subscripts, fractions, superscripts,
%   math functions. Works for any physical domain.

    tex = eq;
    WB = '(?<!\w)'; WE = '(?!\w)';

    % --- Step 0: Replace * with LaTeX multiplication dot ---
    tex = strrep(tex, '*', ' \cdot ');

    % --- Step 1: Protect \dot{varname} with indexed placeholders ---
    % Use XDOTX<n>XDOTX format: all-uppercase + digit surrounded by uppercase
    % ensures no Greek/subscript pattern can fire inside the placeholder.
    dotInners = {};
    while true
        tok = regexp(tex, '\\dot\{([^}]+)\}', 'tokens', 'once');
        if isempty(tok), break; end
        dotInners{end+1} = tok{1}; %#ok<AGROW>
        tex = regexprep(tex, '\\dot\{[^}]+\}', ...
            sprintf('XDOTX%dXDOTX', numel(dotInners)), 'once');
    end

    % --- Step 2: Math function names -> LaTeX commands ---
    % Only add backslash if not already preceded by one (avoid \\sin from \sin)
    mathFuncs = {'sin','cos','tan','asin','acos','atan','atan2', ...
                 'exp','log','ln','sqrt','abs','sign','max','min','tanh','sinh','cosh'};
    for k = 1:numel(mathFuncs)
        fn = mathFuncs{k};
        if strcmp(fn, 'sqrt')
            % sqrt(X) -> \sqrt{X} (only if not already \sqrt)
            tex = regexprep(tex, ['(?<!\\)' WB 'sqrt\(([^)]+)\)'], '\\sqrt{$1}');
        else
            % sin -> \sin (only if not already \sin)
            tex = regexprep(tex, ['(?<!\\)' WB fn WE], ['\\' fn]);
        end
    end

    % --- Step 3: Greek prefix detection (longest first) ---
    greekMap = getGreekMap();
    for g = 1:size(greekMap, 1)
        gp = greekMap{g, 1};
        latexCmd = greekMap{g, 2};
        % Prefix + suffix: lamds -> \lambda_{ds}, omegaR -> \omega_{R}
        pat = [WB gp '([A-Za-z0-9]+)' WE];
        matches = regexp(tex, pat, 'match');
        for mi = 1:numel(matches)
            m = matches{mi};
            suffix = m(length(gp)+1:end);
            % Skip if suffix looks like a full word (4+ lowercase chars)
            if length(suffix) >= 4 && all(isletter(suffix)) && all(suffix == lower(suffix))
                continue;
            end
            tex = strrep(tex, m, sprintf('%s_{%s}', latexCmd, suffix));
        end
        % Standalone: omega -> \omega
        % Use regexprep with doubled backslash (regexprep treats \ as escape in replacement)
        tex = regexprep(tex, [WB gp WE], strrep(latexCmd, '\', '\\'));
    end

    % --- Step 4: Subscript patterns for remaining identifiers ---
    % IMPORTANT: (?<!\\) prevents matching inside LaTeX commands from Step 3
    % (e.g., \Sigma should not become \S_{igma})
    % CamelCase: Rs -> R_s, Lm -> L_m, Llr -> L_{lr}
    tex = regexprep(tex, ['(?<!\\)' WB '([A-Z])([a-z]+)' WE], '$1_{$2}');
    % Single lowercase + uppercase: kT -> k_T
    tex = regexprep(tex, ['(?<!\\)' WB '([a-z])([A-Z][a-z]*)' WE], '$1_{$2}');
    % Single lowercase letter + 2-3 lowercase subscript: iqs -> i_{qs}, vds -> v_{ds}
    tex = regexprep(tex, ['(?<!\\)(?<!\{)' WB '([ivw])([a-z]{2,3})' WE], '$1_{$2}');
    % Trailing digits: c1 -> c_1, x2 -> x_2 (not inside braces or after \)
    tex = regexprep(tex, ['(?<!\\)(?<!\{)' WB '([a-zA-Z]+)(\d+)' WE], '$1_{$2}');

    % --- Step 5: Fractions ---
    tex = regexprep(tex, '(\w+)/\(([^)]+)\)', '\\frac{$1}{$2}');
    tex = regexprep(tex, '(?<!\w)(\d+) (\w+)/(\d+)', '\\frac{$1$2}{$3}');
    tex = regexprep(tex, '(?<!\w)(\d+)/(\d+)(?!\w)', '\\frac{$1}{$2}');

    % --- Step 6: Superscripts ---
    tex = regexprep(tex, '\^(\d+)', '^{$1}');
    tex = regexprep(tex, '\^\(([^)]+)\)', '^{$1}');

    % --- Step 7: Restore \dot{} placeholders ---
    for k = 1:numel(dotInners)
        formattedInner = formatDotInner(dotInners{k}, greekMap);
        tex = strrep(tex, sprintf('XDOTX%dXDOTX', k), ['\dot{' formattedInner '}']);
    end

    % --- Step 8: Alignment ---
    if addAlignment
        tex = strrep(tex, ' = ', ' &= ');
        tex = regexprep(tex, '&= (.*) &= ', '&= $1 = ');
        tex = ['  ' tex];
    end
end

% =========================================================================
function formatted = formatDotInner(inner, greekMap)
%FORMATDOTINNER Format the variable name inside \dot{} for LaTeX.
%   The caller wraps the result as \dot{FORMATTED}, so when we need a
%   subscript after the dot, we close the brace and add _{sub}:
%   e.g., inner='lamds' -> '\lambda}_{ds' -> caller produces '\dot{\lambda}_{ds}'
    formatted = inner;
    % Try Greek prefix first
    for g = 1:size(greekMap, 1)
        gp = greekMap{g, 1};
        latexCmd = greekMap{g, 2};
        if startsWith(inner, gp) && length(inner) > length(gp)
            suffix = inner(length(gp)+1:end);
            if length(suffix) < 4 || ~all(suffix == lower(suffix))
                formatted = [latexCmd '}_{' suffix];
                return;
            end
        elseif strcmp(inner, gp)
            formatted = latexCmd;
            return;
        end
    end
    % CamelCase: Xs -> X}_{s
    tok = regexp(inner, '^([A-Z])([a-z]+)$', 'tokens', 'once');
    if ~isempty(tok)
        formatted = [tok{1} '}_{' tok{2}];
        return;
    end
    % Trailing digits: x1 -> x}_{1
    tok = regexp(inner, '^([a-zA-Z]+)(\d+)$', 'tokens', 'once');
    if ~isempty(tok)
        formatted = [tok{1} '}_{' tok{2}];
        return;
    end
end

% =========================================================================
function gmap = getGreekMap()
%GETGREEKMAP Return Greek name -> LaTeX command -> HTML entity mapping.
%   Sorted longest-first to prevent partial matches (lambda before lam).
    gmap = { ...
        'lambda',  '\lambda',  '&#955;'; ...
        'epsilon', '\epsilon', '&#949;'; ...
        'omega',   '\omega',   '&#969;'; ...
        'Omega',   '\Omega',   '&#937;'; ...
        'theta',   '\theta',   '&#952;'; ...
        'Theta',   '\Theta',   '&#920;'; ...
        'sigma',   '\sigma',   '&#963;'; ...
        'Sigma',   '\Sigma',   '&#931;'; ...
        'alpha',   '\alpha',   '&#945;'; ...
        'gamma',   '\gamma',   '&#947;'; ...
        'Gamma',   '\Gamma',   '&#915;'; ...
        'delta',   '\delta',   '&#948;'; ...
        'Delta',   '\Delta',   '&#916;'; ...
        'phi',     '\phi',     '&#966;'; ...
        'Phi',     '\Phi',     '&#934;'; ...
        'psi',     '\psi',     '&#968;'; ...
        'Psi',     '\Psi',     '&#936;'; ...
        'beta',    '\beta',    '&#946;'; ...
        'zeta',    '\zeta',    '&#950;'; ...
        'eta',     '\eta',     '&#951;'; ...
        'tau',     '\tau',     '&#964;'; ...
        'rho',     '\rho',     '&#961;'; ...
        'chi',     '\chi',     '&#967;'; ...
        'xi',      '\xi',      '&#958;'; ...
        'lam',     '\lambda',  '&#955;'; ...
        'mu',      '\mu',      '&#956;'; ...
        'nu',      '\nu',      '&#957;'; ...
        'pi',      '\pi',      '&#960;'};
end

% =========================================================================
function params = buildParameters(spec)
%BUILDPARAMETERS Build parameters struct array from spec.parameters.
%   Handles both formats:
%   (a) struct array with .name/.value/.unit fields (from programmatic spec)
%   (b) dict-style struct with fieldnames as param names (from jsondecode)
    params = struct('name', {}, 'symbol', {}, 'value', {}, 'unit', {}, 'source', {});

    if ~isfield(spec, 'parameters') || isempty(spec.parameters)
        return;
    end

    specParams = spec.parameters;

    % Detect format: if it has fieldnames that are parameter names (Rs, Rr, etc.)
    % and each field is a struct with .value/.unit, it's dict-style.
    % Dict-style requires scalar struct (one struct with many fields, not struct array).
    fnames = fieldnames(specParams);
    if isscalar(specParams) && numel(fnames) > 0 && ~any(strcmp(fnames, 'name')) && isstruct(specParams.(fnames{1})) && isfield(specParams.(fnames{1}), 'value')
        % Dict-style: spec.parameters.Rs = struct('value',0.087,'unit','Ohm',...)
        idx = 0;
        for i = 1:numel(fnames)
            pName = fnames{i};
            pData = specParams.(pName);
            % Skip derived params with string expressions as values
            if isfield(pData, 'value') && (ischar(pData.value) || isstring(pData.value))
                continue;
            end
            idx = idx + 1;
            params(idx).name   = pName;
            params(idx).symbol = buildSymbolLatex(pName);
            params(idx).source = safeStructField(pData, 'description', '');
            if isfield(pData, 'value') && ~isempty(pData.value)
                params(idx).value = formatEngValue(pData.value, safeStructField(pData, 'unit', ''));
            else
                params(idx).value = '';
            end
            if isfield(pData, 'unit') && ~isempty(pData.unit)
                params(idx).unit = formatUnitLatex(char(pData.unit));
            else
                params(idx).unit = '';
            end
        end
    else
        % Struct array style
        specParams = ensureStructArray(specParams);
        for i = 1:numel(specParams)
            p = specParams(i);
            params(i).name   = safeStructField(p, 'name', '');
            params(i).symbol = buildSymbolLatex(safeStructField(p, 'name', ''));
            % Description: try 'description' first, then 'source'
            params(i).source = safeStructField(p, 'description', safeStructField(p, 'source', ''));
            % Unit: try 'units' (plural, from spec) then 'unit' (singular)
            unitStr = safeStructField(p, 'units', safeStructField(p, 'unit', ''));
            if isfield(p, 'value') && ~isempty(p.value)
                params(i).value = formatEngValue(p.value, unitStr);
            else
                params(i).value = '';
            end
            if ~isempty(unitStr)
                params(i).unit = formatUnitLatex(char(unitStr));
            else
                params(i).unit = '';
            end
        end
    end
end

% =========================================================================
function sym = buildSymbolLatex(name)
%BUILDSYMBOLLATEX Convert parameter name to LaTeX symbol notation.
%   'Rs' -> 'R_s', 'Lm' -> 'L_m', 'Sigma' -> '\sigma', 'J' -> 'J'
    sym = name;
    if isempty(name), return; end

    % Greek letter names (full word)
    greekMap = {'Sigma', '\sigma'; 'sigma', '\sigma'; ...
                'Omega', '\Omega'; 'omega', '\omega'; ...
                'theta', '\theta'; 'Theta', '\Theta'; ...
                'alpha', '\alpha'; 'beta', '\beta'; ...
                'gamma', '\gamma'; 'delta', '\delta'; ...
                'mu', '\mu'; 'rho', '\rho'; 'tau', '\tau'};
    for k = 1:size(greekMap, 1)
        if strcmpi(name, greekMap{k, 1})
            sym = greekMap{k, 2};
            return;
        end
    end

    % Pattern: uppercase letter followed by lowercase letters -> subscript
    % e.g., 'Rs' -> 'R_s', 'Lm' -> 'L_m', 'Lls' -> 'L_{ls}', 'Llr' -> 'L_{lr}'
    tokens = regexp(name, '^([A-Z])([a-z]+)$', 'tokens', 'once');
    if ~isempty(tokens)
        if isscalar(tokens{2})
            sym = sprintf('%s_%s', tokens{1}, tokens{2});
        else
            sym = sprintf('%s_{%s}', tokens{1}, tokens{2});
        end
        return;
    end

    % Pattern: letters followed by digits -> subscript digits
    % e.g., 'c1' -> 'c_1', 'kT' -> 'k_T'
    tokens = regexp(name, '^([a-zA-Z]+)(\d+)$', 'tokens', 'once');
    if ~isempty(tokens)
        sym = sprintf('%s_%s', tokens{1}, tokens{2});
        return;
    end

    % Pattern: single lowercase followed by uppercase -> subscript
    % e.g., 'kT' -> 'k_T', 'kM' -> 'k_M'
    tokens = regexp(name, '^([a-z])([A-Z][a-z]*)$', 'tokens', 'once');
    if ~isempty(tokens)
        sym = sprintf('%s_%s', tokens{1}, tokens{2});
        return;
    end
end

% =========================================================================
function valStr = formatEngValue(value, unit)
%FORMATENGVALUE Format numeric value using engineering notation where appropriate.
%   Small values get prefix notation: 0.0347 H -> '34.7 mH' style display
%   but we return just the numeric string; unit conversion is separate.
    if ischar(value) || isstring(value)
        valStr = char(value);
        return;
    end
    if ~isnumeric(value)
        valStr = '?';
        return;
    end

    absVal = abs(value);

    % Use engineering prefixes for electrical/mechanical units
    if absVal == 0
        valStr = '0';
    elseif absVal < 1e-9 && absVal > 0
        valStr = sprintf('%.4g n', value * 1e9);
    elseif absVal < 1e-6 && absVal >= 1e-9
        valStr = sprintf('%.4g \\mu', value * 1e6);
    elseif absVal < 1e-3 && absVal >= 1e-6
        valStr = sprintf('%.4g m', value * 1e3);
    elseif absVal >= 1e3 && absVal < 1e6
        valStr = sprintf('%.4g k', value / 1e3);
    elseif absVal >= 1e6
        valStr = sprintf('%.4g M', value / 1e6);
    else
        % Normal range: use %.4g
        valStr = sprintf('%.4g', value);
    end

    % If we used a prefix, append the base unit
    if contains(valStr, {' n', ' \mu', ' m', ' k', ' M'}) && ~isempty(unit)
        % Strip trailing space from number, append prefix+unit
        % Actually: keep as numeric string with prefix; unit field handles the rest
        % Just return the scaled number (the unit field carries the base unit)
        % Rethink: return "34.7" with unit becoming "mH" — but unit is separate field.
        % Better approach: return raw value formatted, let unit stand alone.
        % Revert to simple formatting to avoid confusion:
        valStr = sprintf('%.4g', value);
    end
end

% =========================================================================
function unitTex = formatUnitLatex(unit)
%FORMATUNITLATEX Convert unit string to LaTeX format.
%   'ohm' -> '\\Omega'
%   'H' -> '\\text{H}'
%   'kg*m^2' -> '\\text{kg}\\cdot\\text{m}^2'
%   'rad/s' -> '\\text{rad/s}'
%   'N*m' -> '\\text{N}\\cdot\\text{m}'
    if isempty(unit)
        unitTex = '';
        return;
    end

    unit = char(unit);

    % Special full-word replacements
    switch lower(unit)
        case 'ohm'
            unitTex = '\\Omega';
            return;
        case 'ohms'
            unitTex = '\\Omega';
            return;
        case 'degrees'
            unitTex = '^\\circ';
            return;
        case 'deg'
            unitTex = '^\\circ';
            return;
    end

    % General formatting
    unitTex = unit;

    % Replace unicode middot with *
    unitTex = strrep(unitTex, char(183), '*');   % ·
    unitTex = strrep(unitTex, char(8901), '*');  % ⋅

    % Handle ^N patterns before wrapping in \text
    unitTex = regexprep(unitTex, '\^(\d+)', '^{$1}');

    % Replace * with \cdot
    unitTex = strrep(unitTex, '*', '\\cdot{}');

    % Wrap remaining text segments in \text{}
    % Split by special LaTeX tokens and wrap plain parts
    % Simple approach: if no LaTeX commands yet, wrap the whole thing
    if ~contains(unitTex, '\')
        unitTex = sprintf('\\text{%s}', unitTex);
    end
end

% =========================================================================
function figs = buildFigures(figDir, spec)
%BUILDFIGURES Build figures struct array from PNG files in figDir.
%   Domain-agnostic: includes all fig_*.png EXCEPT known model/block screenshots.
%   Matches figure filenames to spec.physical_subsystems for paper_figure refs.
    figs = struct('path', {}, 'caption', {}, 'label', {});

    if ~isfolder(figDir)
        return;
    end

    % Find all fig_*.png files
    pngFiles = dir(fullfile(figDir, 'fig_*.png'));

    % Build exclusion list: model screenshot + subsystem/component screenshots
    % saveModelScreenshots uses exact subsystem block names (mixed case, spaces)
    excludePatterns = {'model_toplevel.png', 'fig_model.png'};
    if isfield(spec, 'physical_subsystems') && ~isempty(spec.physical_subsystems)
        subs = ensureStructArray(spec.physical_subsystems);
        if isfield(subs, 'name')
            for i = 1:numel(subs)
                % Exact match for saveModelScreenshots naming (model_ prefix)
                excludePatterns{end+1} = sprintf('model_%s.png', subs(i).name); %#ok<AGROW>
            end
        end
    end
    if isfield(spec, 'components') && ~isempty(spec.components)
        comps = ensureStructArray(spec.components);
        if isfield(comps, 'name')
            for i = 1:numel(comps)
                excludePatterns{end+1} = sprintf('model_%s.png', comps(i).name); %#ok<AGROW>
            end
        end
    end

    idx = 0;
    for i = 1:numel(pngFiles)
        fname = pngFiles(i).name;

        % Skip excluded patterns (model/subsystem/component screenshots)
        skip = false;
        if startsWith(fname, 'fig_model', 'IgnoreCase', true)
            skip = true;  % any fig_model*.png is a model screenshot, not simulation
        end
        if ~skip
            for k = 1:numel(excludePatterns)
                if strcmpi(fname, excludePatterns{k})
                    skip = true;
                    break;
                end
            end
        end
        if skip, continue; end

        idx = idx + 1;
        figs(idx).path    = fullfile(figDir, fname);
        figs(idx).caption = filenameToCaption(fname, spec);
        figs(idx).label   = regexprep(fname, '\.png$', '', 'ignorecase');
    end
end

% =========================================================================
function figs = buildFiguresFromList(figPaths, spec)
%BUILDFIGURESFROMLIST Build figures struct array from an explicit list of paths.
%   Unlike buildFigures which globs figDir, this uses only the paths provided.
%   This prevents stale files from previous runs from leaking into the report.
%   Excludes model screenshots (model_*.png) — those are shown separately.
    figs = struct('path', {}, 'caption', {}, 'label', {});

    idx = 0;
    for i = 1:numel(figPaths)
        fpath = figPaths{i};
        if ~isfile(fpath)
            warning('buildRptStruct:missingFigure', ...
                'Figure not found, skipping: %s', fpath);
            continue;
        end
        [~, fname, ext] = fileparts(fpath);
        % Skip model screenshots (shown in Section 1 via rpt.model_figure
        % and rpt.subsystem_figures)
        if startsWith(fname, 'model_', 'IgnoreCase', true)
            continue;
        end
        % Skip photo/schematic (shown in Abstract/Equations via rpt.photo
        % and rpt.schematic)
        if startsWith(fname, 'photo_', 'IgnoreCase', true) || ...
                startsWith(fname, 'schematic_', 'IgnoreCase', true)
            continue;
        end
        idx = idx + 1;
        figs(idx).path    = fpath;
        figs(idx).caption = filenameToCaption([fname ext], spec);
        figs(idx).label   = fname;
    end
end

% =========================================================================
function caption = filenameToCaption(fname, spec)
%FILENAMETOCAPTION Convert figure filename to human-readable caption.
%   Domain-agnostic: derives caption from filename, adds paper_figure ref
%   by matching against spec.physical_subsystems names.
    % Remove extension and prefix
    name = regexprep(fname, '\.png$', '', 'ignorecase');
    isModel = startsWith(name, 'model_');
    name = regexprep(name, '^fig_', '');
    name = regexprep(name, '^model_', '');

    % Try to match against spec.physical_subsystems for proper casing
    matchedName = '';
    if nargin >= 2 && ~isempty(spec) && isfield(spec, 'physical_subsystems')
        subs = spec.physical_subsystems;
        for k = 1:numel(subs)
            if strcmpi(name, subs(k).name)
                matchedName = subs(k).name;
                break;
            end
        end
    end

    if ~isempty(matchedName)
        % Use proper PascalCase name from spec
        if isModel
            caption = [matchedName ' subsystem'];
        else
            % Add spaces before capitals for readability
            readable = regexprep(matchedName, '([a-z])([A-Z])', '$1 $2');
            caption = readable;
        end
    else
        % Fallback: convert underscores/dashes to spaces, capitalize
        caption = strrep(name, '_', ' ');
        caption = strrep(caption, '-', ' ');
        if ~isempty(caption)
            caption(1) = upper(caption(1));
        end
        if isModel
            caption = [caption ' subsystem'];
        end
    end

    % Append " response" only for non-model sim figures without a descriptor
    if ~isModel
        descriptors = {'response','comparison','error','trajectory','transient','signal','input','subsystem'};
        hasDescriptor = false;
        for k = 1:numel(descriptors)
            if contains(lower(caption), descriptors{k})
                hasDescriptor = true;
                break;
            end
        end
        if ~hasDescriptor
            caption = [caption ' response'];
        end
    end

    % Try to find paper figure reference from spec
    if nargin >= 2 && ~isempty(spec)
        paperRef = findPaperFigRef(name, spec);
        if ~isempty(paperRef)
            caption = sprintf('%s (cf. %s)', caption, paperRef);
        end
    end
end

% =========================================================================
function ref = findPaperFigRef(figName, spec)
%FINDPAPERFIGREF Find paper figure reference by matching filename to subsystem names.
%   Domain-agnostic: matches the sanitized figure name against lowercased
%   subsystem names from spec.physical_subsystems. If a subsystem has a
%   paper_figure field, returns it.
    ref = '';
    figLower = lower(figName);

    % Match against physical_subsystems names
    if isfield(spec, 'physical_subsystems') && ~isempty(spec.physical_subsystems)
        subs = ensureStructArray(spec.physical_subsystems);
        for k = 1:numel(subs)
            if ~isfield(subs(k), 'paper_figure'), continue; end
            pf = safeStructField(subs(k), 'paper_figure', '');
            if isempty(pf), continue; end

            subName = safeStructField(subs(k), 'name', '');
            if isempty(subName), continue; end

            % Sanitize subsystem name the same way autoPlotValidation does
            sanitized = lower(subName);
            sanitized = regexprep(sanitized, '[^a-z0-9]', '_');
            sanitized = regexprep(sanitized, '_+', '_');
            sanitized = regexprep(sanitized, '^_|_$', '');

            % Check if figure name matches or contains the sanitized subsystem name
            if strcmp(figLower, sanitized) || contains(figLower, sanitized)
                ref = pf;
                return;
            end
        end
    end

    % Also check spec.validation for figure references (generic keyword match)
    if isfield(spec, 'validation') && isstruct(spec.validation)
        fnames = fieldnames(spec.validation);
        for k = 1:numel(fnames)
            v = spec.validation.(fnames{k});
            if isstruct(v) && isfield(v, 'source')
                % v may be a struct array (e.g., targets(1..N)); iterate elements
                for vi = 1:numel(v)
                    srcVal = v(vi).source;
                    if ischar(srcVal) || isstring(srcVal)
                        src = char(srcVal);
                    else
                        continue;  % skip non-char source fields
                    end
                    tok = regexp(src, '(Fig\.?\s*\d+[a-z]?)', 'tokens', 'once');
                    if ~isempty(tok)
                        % Check if validation topic name overlaps with figure name
                        topicLower = lower(fnames{k});
                        if contains(figLower, topicLower) || contains(topicLower, figLower)
                            ref = tok{1};
                            return;
                        end
                    end
                end
            end
        end
    end
end

% =========================================================================
function summary = buildOverallSummary(tests)
%BUILDOVERALLSUMMARY Generate overall summary string from test results.
    if isempty(tests) || ~isstruct(tests) || ~isfield(tests, 'status')
        summary = 'No tests evaluated.';
        return;
    end

    nTotal = numel(tests);
    nPass  = sum(strcmp({tests.status}, 'PASS'));
    nClose = sum(strcmp({tests.status}, 'CLOSE'));
    nFail  = sum(strcmp({tests.status}, 'FAIL'));

    if nPass == nTotal
        summary = sprintf('ALL %d TESTS PASS', nTotal);
    else
        parts = {};
        parts{end+1} = sprintf('%d/%d PASS', nPass, nTotal);
        if nClose > 0
            parts{end+1} = sprintf('%d CLOSE', nClose);
        end
        if nFail > 0
            parts{end+1} = sprintf('%d FAIL', nFail);
        end
        summary = strjoin(parts, ', ');
    end
end

% =========================================================================
function tests = ensureTestStructArray(tests)
%ENSURETESTSTRUCTARRAY Ensure tests is a proper struct array (not cell array).
    if isempty(tests)
        tests = struct('name', {}, 'expected', {}, 'simulated', {}, ...
                       'unit', {}, 'error_pct', {}, 'status', {}, 'notes', {});
        return;
    end

    if iscell(tests)
        % Convert cell array of structs to struct array
        tests = [tests{:}];
    end

    if ~isstruct(tests)
        tests = struct('name', {}, 'expected', {}, 'simulated', {}, ...
                       'unit', {}, 'error_pct', {}, 'status', {}, 'notes', {});
        return;
    end

    % Ensure required fields exist
    if ~isfield(tests, 'name'),      [tests.name] = deal(''); end
    if ~isfield(tests, 'expected'),  [tests.expected] = deal(0); end
    if ~isfield(tests, 'simulated'), [tests.simulated] = deal(0); end
    if ~isfield(tests, 'unit'),      [tests.unit] = deal(''); end
    if ~isfield(tests, 'error_pct'), [tests.error_pct] = deal(0); end
    if ~isfield(tests, 'status'),    [tests.status] = deal(''); end
    if ~isfield(tests, 'notes'),     [tests.notes] = deal(''); end
    if ~isfield(tests, 'source'),    [tests.source] = deal(''); end

    % Sanitize unit strings: strip parenthetical qualifiers like "(mechanical)"
    % Units should be pure units (rad/s, N-m, V); qualifiers belong in the name.
    for k = 1:numel(tests)
        u = tests(k).unit;
        if ischar(u) || isstring(u)
            u = char(u);
            % Move parenthetical qualifier to notes if notes is empty
            paren = regexp(u, '\s*\(([^)]+)\)', 'tokens', 'once');
            if ~isempty(paren)
                u = regexprep(u, '\s*\([^)]+\)', '');
                u = strtrim(u);
                if isempty(tests(k).notes) || strlength(string(tests(k).notes)) == 0
                    tests(k).notes = paren{1};
                end
            end
            tests(k).unit = u;
        end
    end

    % Compute error_pct and status if not already populated
    for k = 1:numel(tests)
        if isempty(tests(k).status) || (tests(k).error_pct == 0 && tests(k).expected ~= tests(k).simulated)
            exp = tests(k).expected;
            sim = tests(k).simulated;
            if exp ~= 0
                errPct = abs(sim - exp) / abs(exp) * 100;
            else
                errPct = abs(sim) * 100;
            end
            tests(k).error_pct = errPct;
            if errPct <= 5
                tests(k).status = 'PASS';
            elseif errPct <= 25
                tests(k).status = 'CLOSE';
            else
                tests(k).status = 'FAIL';
            end
        end
    end
end

% =========================================================================
function arr = ensureStructArray(input)
%ENSURESTRUCTARRAY Handle jsondecode quirks: convert cell array to struct array.
%   jsondecode returns cell arrays for heterogeneous JSON objects.
    if isstruct(input)
        arr = input;
    elseif iscell(input)
        % Cell array of structs -> struct array
        % First, collect all field names across all elements
        allFields = {};
        for i = 1:numel(input)
            if isstruct(input{i})
                allFields = union(allFields, fieldnames(input{i}));
            end
        end
        % Build struct array with all fields
        if isempty(allFields)
            arr = struct();
            return;
        end
        % Initialize with empty values
        initArgs = cell(1, 2*numel(allFields));
        for i = 1:numel(allFields)
            initArgs{2*i-1} = allFields{i};
            initArgs{2*i}   = {};
        end
        arr = struct(initArgs{:});
        arr(numel(input)).dummy = []; % pre-allocate
        if isfield(arr, 'dummy'), arr = rmfield(arr, 'dummy'); end

        for i = 1:numel(input)
            if isstruct(input{i})
                fnames = fieldnames(input{i});
                for j = 1:numel(fnames)
                    arr(i).(fnames{j}) = input{i}.(fnames{j});
                end
            end
            % Fill missing fields with ''
            for j = 1:numel(allFields)
                if ~isfield(input{i}, allFields{j}) || isempty(arr(i).(allFields{j}))
                    arr(i).(allFields{j}) = '';
                end
            end
        end
    else
        arr = struct();
    end
end

% =========================================================================
function formatted = formatVarName(name)
%FORMATVARNAME Format a variable name for display in plain text.
%   'lamdr' -> 'lambda_dr', 'wr' -> 'omega_r', 'Te' -> 'T_e'
%   Uses Greek prefix expansion and subscript insertion.
    formatted = name;
    % Greek prefix expansion (longest first)
    prefixes = {'lambda', 'lam'; 'omega', 'w'; 'theta', 'theta'; ...
                'sigma', 'sigma'; 'alpha', 'alpha'; 'phi', 'phi'; ...
                'psi', 'psi'; 'delta', 'delta'};
    for k = 1:size(prefixes, 1)
        fullName = prefixes{k, 1};
        shortName = prefixes{k, 2};
        if startsWith(name, shortName) && length(name) > length(shortName)
            suffix = name(length(shortName)+1:end);
            % Only treat as prefix if suffix is short (subscript-like)
            if length(suffix) <= 3
                formatted = [fullName '_' suffix];
                return;
            end
        end
    end
    % CamelCase: Te -> T_e, Rs -> R_s
    tok = regexp(name, '^([A-Z])([a-z]+)$', 'tokens', 'once');
    if ~isempty(tok)
        formatted = [tok{1} '_' tok{2}];
        return;
    end
    % Trailing digits: x1 -> x_1
    tok = regexp(name, '^([a-zA-Z]+)(\d+)$', 'tokens', 'once');
    if ~isempty(tok)
        formatted = [tok{1} '_' tok{2}];
    end
end

% =========================================================================
function val = safeStructField(s, field, default)
%SAFESTRUCTFIELD Get struct field, returning default if missing or empty.
    if isfield(s, field) && ~isempty(s.(field))
        val = s.(field);
        if isnumeric(val)
            val = num2str(val);
        elseif iscell(val)
            val = strjoin(cellfun(@char, val, 'UniformOutput', false), ', ');
        else
            val = char(val);
        end
    else
        val = default;
    end
end

% =========================================================================
function ic = buildInterconnections(mdl, spec)
%BUILDINTERCONNECTIONS Build signal flow table from spec.physical_subsystems.
%   Derives interconnections from outport/inport name matching across subsystems.
    ic = struct('source', {}, 'signal', {}, 'destination', {}, 'notes', {});
    if ~isfield(spec, 'physical_subsystems') || isempty(spec.physical_subsystems)
        return;
    end
    subs = spec.physical_subsystems;
    if iscell(subs), subs = [subs{:}]; end
    % Build a map of signal -> producing subsystem
    producers = containers.Map();
    for i = 1:numel(subs)
        outs = subs(i).outports;
        if iscell(outs)
            for j = 1:numel(outs)
                producers(char(outs{j})) = char(subs(i).name);
            end
        end
    end
    % For each subsystem's inports, find the producer
    for i = 1:numel(subs)
        ins = subs(i).inports;
        if iscell(ins)
            for j = 1:numel(ins)
                sig = char(ins{j});
                if producers.isKey(sig)
                    k = numel(ic) + 1;
                    ic(k).source = producers(sig);
                    ic(k).signal = sig;
                    ic(k).destination = char(subs(i).name);
                    ic(k).notes = '';
                else
                    % External input (from controller or source block)
                    k = numel(ic) + 1;
                    ic(k).source = ['[input] ' sig];
                    ic(k).signal = sig;
                    ic(k).destination = char(subs(i).name);
                    ic(k).notes = 'External';
                end
            end
        end
    end
end

function files = buildFilesList(mdl, figDir, spec)
%BUILDFILESLIST Auto-populate the files list from the output directory.
%   Scans for model .slx files, spec JSON, and report files.
%   figDir is assumed to be outputDir/figures (one level below outputDir).
%   Only lists files within the immediate outputDir — never recurses into
%   sibling directories that may contain unrelated projects.

    files = {};

    % Derive outputDir: figDir should be outputDir/figures
    outputDir = fileparts(figDir);
    % Verify: outputDir should contain the model .slx or spec JSON directly
    % If not, check if figDir itself is the outputDir (flat layout)
    if ~isfile(fullfile(outputDir, [mdl '.slx'])) && ...
       isempty(dir(fullfile(outputDir, '*_spec.json')))
        % Try one more level up (outputDir/chapter_XX/figures layout)
        candidate = fileparts(outputDir);
        if isfile(fullfile(candidate, [mdl '.slx'])) || ...
           ~isempty(dir(fullfile(candidate, '*_spec.json')))
            outputDir = candidate;
        end
    end

    % Model files (check both outputDir root and models/ subdir)
    modelLocations = {
        fullfile(outputDir, [mdl '.slx'])
        fullfile(outputDir, 'models', [mdl '.slx'])
    };
    for loc = modelLocations'
        if isfile(loc{1})
            files{end+1} = [mdl '.slx -- Hierarchical Simulink model']; %#ok<AGROW>
            break;
        end
    end
    flatLocations = {
        fullfile(outputDir, [mdl '_flat.slx'])
        fullfile(outputDir, 'models', [mdl '_flat.slx'])
    };
    for loc = flatLocations'
        if isfile(loc{1})
            files{end+1} = [mdl '_flat.slx -- Flat model (pre-hierarchy)']; %#ok<AGROW>
            break;
        end
    end

    % Spec JSON — only direct children of outputDir (no recursive descent
    % into sibling project directories)
    specFiles = dir(fullfile(outputDir, '*_spec.json'));
    for k = 1:numel(specFiles)
        files{end+1} = [specFiles(k).name ' -- Model specification']; %#ok<AGROW>
    end
    % Also check one level of chapter subdirs (outputDir/chapter_XX/)
    chapterDirs = dir(fullfile(outputDir, 'chapter_*'));
    for d = 1:numel(chapterDirs)
        if ~chapterDirs(d).isdir, continue; end
        subSpecs = dir(fullfile(outputDir, chapterDirs(d).name, '*_spec.json'));
        for k = 1:numel(subSpecs)
            relPath = fullfile(chapterDirs(d).name, subSpecs(k).name);
            files{end+1} = [relPath ' -- Model specification']; %#ok<AGROW>
        end
    end

    % Report files — always include (generateReport runs after buildRptStruct)
    files{end+1} = 'report.html -- Validation report (HTML)';
    files{end+1} = 'report.tex -- Validation report (LaTeX source)';
    files{end+1} = 'report.pdf -- Validation report (PDF)';
    files{end+1} = 'figures/ -- Model screenshots and simulation plots';
end
