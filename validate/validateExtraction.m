function [isClean, flags] = validateExtraction(spec)
%VALIDATEEXTRACTION Check extracted equations for hallucination patterns.
%   [isClean, flags] = validateExtraction(spec)
%
%   Detects the most common extraction hallucination: an ODE's RHS contains
%   a variable that is also the LHS of an algebraic equation, AND that
%   algebraic equation's RHS references the ODE's own state variable.
%   This circular dependency indicates the LLM likely wrote the
%   un-substituted textbook form instead of reading the paper's actual
%   (substituted) equation.
%
%   The check is domain-agnostic: it works by comparing literal LaTeX
%   fragments from the same extraction pass. No hardcoded variable patterns.
%
%   Inputs:
%     spec — struct with fields:
%            .algebraic             — struct array with .name (LHS vars)
%            .equations_raw_latex   — cell array of LaTeX strings
%
%   Outputs:
%     isClean — true if no hallucination pattern detected
%     flags   — struct array with fields:
%               .ode_index   — index in equations_raw_latex
%               .ode_latex   — the ODE string
%               .found_vars  — cell array of algebraic vars found in RHS
%               .message     — human-readable warning
%
%   Usage (mandatory after spec creation in Phase 3):
%     [isClean, flags] = validateExtraction(spec);
%     if ~isClean
%         for i = 1:numel(flags)
%             fprintf('WARNING: %s\n', flags(i).message);
%         end
%         % Must re-read equation page and verify before proceeding
%     end

flags = struct('ode_index', {}, 'ode_latex', {}, 'found_vars', {}, 'message', {});

% Get equations
if ~isfield(spec, 'equations_raw_latex') || isempty(spec.equations_raw_latex)
    isClean = true;
    return;
end
equations = spec.equations_raw_latex;
if ~iscell(equations)
    equations = cellstr(equations);
end

% === Step 1: Identify ODEs and algebraic equations from the raw LaTeX ===
% ODEs: contain \dot on the LHS
% Algebraic: everything else that has an '=' sign

odeIndices = [];
odeStateLHS = {};   % The LHS state fragment (e.g., '\lambda_{ds}')
odeRHS = {};        % The RHS string

algIndices = [];
algLHS = {};        % The full LHS string (e.g., 'i_{ds}')
algRHS = {};        % The RHS string

for i = 1:numel(equations)
    eq = strtrim(equations{i});

    % Strip leading equation labels like "Eq28:" or "(28)"
    eq = regexprep(eq, '^\(?Eq\.?\s*\d+\)?:?\s*', '', 'ignorecase');
    eq = regexprep(eq, '^\(\d+\)\s*', '');

    % Split at first '='
    eqIdx = strfind(eq, '=');
    if isempty(eqIdx), continue; end
    lhs = strtrim(eq(1:eqIdx(1)-1));
    rhs = strtrim(eq(eqIdx(1)+1:end));

    if contains(lhs, '\dot')
        % This is an ODE. Extract the state variable from inside \dot{...}
        % Pattern: \dot{\lambda}_{ds}, \dot{x}_1, \dot{\omega}_r, etc.
        % Strip \dot{ } wrapper to get the state fragment
        stateFrag = extractStateFromDot(lhs);
        odeIndices(end+1) = i; %#ok<AGROW>
        odeStateLHS{end+1} = stateFrag; %#ok<AGROW>
        odeRHS{end+1} = rhs; %#ok<AGROW>
    else
        % Algebraic equation
        algIndices(end+1) = i; %#ok<AGROW>
        algLHS{end+1} = lhs; %#ok<AGROW>
        algRHS{end+1} = rhs; %#ok<AGROW>
    end
end

if isempty(odeIndices) || isempty(algIndices)
    isClean = true;
    return;
end

% === Step 2: For each ODE, check if any algebraic LHS appears in its RHS ===
% Then verify circular dependency: does that algebraic eq's RHS contain
% this ODE's state variable?

for oi = 1:numel(odeIndices)
    thisRHS = odeRHS{oi};
    thisState = odeStateLHS{oi};
    circularVars = {};

    for ai = 1:numel(algIndices)
        algVar = algLHS{ai};

        % Check if this algebraic variable appears in the ODE's RHS
        if containsFragment(thisRHS, algVar)
            % Now check circular dependency:
            % Does the algebraic equation's RHS reference THIS ODE's state?
            if ~isempty(thisState) && containsFragment(algRHS{ai}, thisState)
                circularVars{end+1} = algVar; %#ok<AGROW>
            end
        end
    end

    if ~isempty(circularVars)
        f.ode_index = odeIndices(oi);
        f.ode_latex = equations{odeIndices(oi)};
        f.found_vars = unique(circularVars);
        f.message = sprintf(['Eq %d: ODE for state ''%s'' contains algebraic var(s) ' ...
            '{%s} whose own equations depend on the same state. ' ...
            'This circular pattern suggests the paper uses the SUBSTITUTED form. ' ...
            'Re-read the equation on the page.'], ...
            odeIndices(oi), thisState, strjoin(unique(circularVars), ', '));
        flags(end+1) = f; %#ok<AGROW>
    end
end

isClean = isempty(flags);

if ~isClean
    fprintf('\n=== EXTRACTION VALIDATION FAILED ===\n');
    fprintf('Found %d ODE(s) with circular algebraic dependencies.\n', numel(flags));
    fprintf('This is a hallucination red flag: the paper likely uses substituted\n');
    fprintf('equations where these variables were already eliminated.\n\n');
    for i = 1:numel(flags)
        fprintf('  [FLAG %d] %s\n', i, flags(i).message);
    end
    fprintf('\nACTION REQUIRED: Re-read the equation page image and extract exactly\n');
    fprintf('what is printed. Do not rely on domain knowledge.\n');
    fprintf('================================================\n\n');
end

end

% =========================================================================
function stateFrag = extractStateFromDot(lhs)
%EXTRACTSTATEFROMDOT Extract the state variable fragment from a \dot{...} LHS.
%   Examples:
%     '\dot{\lambda}_{ds}'  -> '\lambda_{ds}'
%     '\dot{x}_1'           -> 'x_1'  (or 'x_{1}')
%     '\dot{\omega}_r'      -> '\omega_r'
%     '\dot{T}'             -> 'T'
%     '\dot{\theta}_e'      -> '\theta_e'

    stateFrag = '';

    % Try to match \dot{...} and extract content
    % Pattern 1: \dot{CONTENT}SUBSCRIPT where CONTENT is like \lambda, \omega, x, T
    tokens = regexp(lhs, '\\dot\{([^}]+)\}(.*)', 'tokens', 'once');
    if ~isempty(tokens)
        inner = strtrim(tokens{1});   % e.g., '\lambda', '\omega', 'x'
        after = strtrim(tokens{2});   % e.g., '_{ds}', '_r', ''
        stateFrag = [inner after];
        return;
    end

    % Pattern 2: \dot SINGLE_CHAR (no braces, e.g., \dot x = ...)
    tokens = regexp(lhs, '\\dot\s+(\S+)', 'tokens', 'once');
    if ~isempty(tokens)
        stateFrag = strtrim(tokens{1});
        return;
    end
end

% =========================================================================
function found = containsFragment(text, fragment)
%CONTAINSFRAGMENT Check if a LaTeX fragment appears in text.
%   Handles the fact that LaTeX spacing and brace usage may vary slightly.
%   Uses literal contains() as primary check, with a normalized fallback.

    if isempty(fragment) || isempty(text)
        found = false;
        return;
    end

    % Direct check
    if contains(text, fragment)
        found = true;
        return;
    end

    % Normalized check: strip spaces and compare
    normText = regexprep(text, '\s+', '');
    normFrag = regexprep(fragment, '\s+', '');
    if contains(normText, normFrag)
        found = true;
        return;
    end

    % Try without outer braces on subscript: x_{ds} vs x_ds
    % Remove braces from subscript in fragment and check again
    altFrag = regexprep(normFrag, '_\{([^}]+)\}', '_$1');
    if ~strcmp(altFrag, normFrag) && contains(normText, altFrag)
        found = true;
        return;
    end

    % Also try the reverse: add braces
    altFrag2 = regexprep(normFrag, '_([^{]\w*)', '_{$1}');
    if ~strcmp(altFrag2, normFrag) && contains(normText, altFrag2)
        found = true;
        return;
    end

    % Stripped comparison: remove all LaTeX formatting (\ _ { } spaces)
    % This catches cases like "ids" matching "i_{ds}" in LaTeX
    strippedText = regexprep(text, '[_{}\\s]', '');
    strippedText = strrep(strippedText, ' ', '');
    strippedFrag = regexprep(fragment, '[_{}\\s]', '');
    strippedFrag = strrep(strippedFrag, ' ', '');
    if numel(strippedFrag) >= 2 && contains(strippedText, strippedFrag)
        found = true;
        return;
    end

    found = false;
end
