function [cleanEq, fcnBlocks] = normalizeUnsupported(eqStr)
%NORMALIZEUNSUPPORTED Detect and rewrite unsupported math functions before odeBuilder.
%   [cleanEq, fcnBlocks] = normalizeUnsupported(eqStr)
%
%   Scans the odeBuilder equation string for math functions not natively supported.
%   Category A functions (with algebraic equivalents) are rewritten in-place.
%   Category B functions (no equivalent) are extracted as named variables and
%   returned as planned Fcn block specs for Phase 8.
%
%   Inputs:
%     eqStr — char vector of odeBuilder equations ('"eq1" "eq2" ...' format)
%
%   Outputs:
%     cleanEq   — rewritten equation string with all functions resolved
%     fcnBlocks — struct array of Fcn blocks to add in Phase 8:
%                  .name    — block name (e.g., 'Fcn_theta_atan2')
%                  .type    — 'Fcn'
%                  .value   — Fcn expression (e.g., 'atan2(u(1), u(2))')
%                  .inputs  — cell array of input signal names
%                  .replaces — variable name in equations (Constant to replace)
%
%   Supported natively (no action needed):
%     \sin, \cos, \tan, \exp, \log, \abs, +, -, *, /, ^
%
%   Category A (auto-rewrite):
%     \sqrt{expr}     -> (expr)^(0.5)
%     \sinh{expr}     -> (\exp(expr) - \exp(-expr))/2
%     \cosh{expr}     -> (\exp(expr) + \exp(-expr))/2
%     \tanh{expr}     -> (\exp(expr) - \exp(-expr))/(\exp(expr) + \exp(-expr))
%
%   Category B (extract to Fcn block):
%     atan2(y, x)     -> named variable + Fcn block
%     sign(x)         -> named variable + Fcn block
%     max(x, y)       -> named variable + Fcn block
%     min(x, y)       -> named variable + Fcn block
%     mod(x, y)       -> named variable + Fcn block
%     sat(x, lo, hi)  -> named variable + Fcn block (saturation)
%
%   Example:
%     eqStr = '"\dot{x} = \sqrt{a}*x + atan2(y, z)"';
%     [cleanEq, fcnBlocks] = normalizeUnsupported(eqStr);
%     % cleanEq has \sqrt{a} -> (a)^(0.5) and atan2(y,z) -> fcn_atan2_y_z
%     % fcnBlocks has one Fcn block spec for atan2(u(1), u(2))

if iscell(eqStr) && numel(eqStr) == 1
    eqStr = eqStr{1};
end
if ~ischar(eqStr)
    error('normalizeUnsupported:badInput', 'eqStr must be a char vector');
end

fcnBlocks = struct('name', {}, 'type', {}, 'value', {}, 'inputs', {}, 'replaces', {}, 'input_sources', {});

% === Category A: In-place rewrites ===

% \sqrt{expr} -> (expr)^(0.5)
cleanEq = regexprep(eqStr, '\\sqrt\{([^}]+)\}', '($1)^(0.5)');

% \sinh{expr} -> (\exp(expr) - \exp(-expr))/2
cleanEq = regexprep(cleanEq, '\\sinh\{([^}]+)\}', '(\\exp($1) - \\exp(-($1)))/2');

% \cosh{expr} -> (\exp(expr) + \exp(-expr))/2
cleanEq = regexprep(cleanEq, '\\cosh\{([^}]+)\}', '(\\exp($1) + \\exp(-($1)))/2');

% \tanh{expr} -> (\exp(expr) - \exp(-expr))/(\exp(expr) + \exp(-expr))
cleanEq = regexprep(cleanEq, '\\tanh\{([^}]+)\}', '(\\exp($1) - \\exp(-($1)))/(\\exp($1) + \\exp(-($1)))');

% === Category B: Extract to Fcn blocks ===

% Pattern: functionName(arg1, arg2, ...) where functionName is NOT supported
% Supported LaTeX functions won't match because they start with \
% We look for bare function calls: atan2(...), sign(...), max(...), min(...), mod(...)

catB_funcs = {'atan2', 'sign', 'max', 'min', 'mod', 'sat'};

for fi = 1:numel(catB_funcs)
    funcName = catB_funcs{fi};
    % Match funcName(args) — handle nested parentheses one level deep
    pattern = [funcName '\(([^()]*(?:\([^()]*\)[^()]*)*)\)'];

    [tokens, matchStarts, matchEnds] = regexp(cleanEq, pattern, 'tokens', 'start', 'end');

    if isempty(tokens), continue; end

    % Process matches in reverse order so indices stay valid
    for mi = numel(tokens):-1:1
        argStr = tokens{mi}{1};
        fullMatch = cleanEq(matchStarts(mi):matchEnds(mi));

        % Split arguments by comma (respect one level of nesting)
        args = splitArgs(argStr);

        % Generate a variable name for this function call
        varName = genVarName(funcName, args);

        % Build Fcn expression
        fcnExpr = buildFcnExpr(funcName, numel(args));

        % Record the Fcn block spec
        blk.name = ['Fcn_' varName];
        blk.type = 'Fcn';
        blk.value = fcnExpr;
        blk.inputs = args;
        blk.replaces = varName;
        % Determine source type for each input: if the arg is a variable
        % that appears as a state or algebraic output elsewhere in the
        % equations, it will be a 'block' source. Otherwise default to
        % 'constant' (addProgrammaticBlocks will auto-create the Constant).
        % The LLM can override at Phase 8 if it knows the signal exists.
        blk.input_sources = repmat({'auto'}, 1, numel(args));
        fcnBlocks(end+1) = blk; %#ok<AGROW>

        % Replace the function call with the variable name in the equation
        cleanEq = [cleanEq(1:matchStarts(mi)-1), varName, cleanEq(matchEnds(mi)+1:end)];
    end
end

% === Report ===
nRewrites = numel(regexp(eqStr, '\\sqrt|\\sinh|\\cosh|\\tanh', 'match')) - ...
            numel(regexp(cleanEq, '\\sqrt|\\sinh|\\cosh|\\tanh', 'match'));
if nRewrites > 0 || ~isempty(fcnBlocks)
    fprintf('normalizeUnsupported: %d Category A rewrites, %d Category B extractions\n', ...
        nRewrites, numel(fcnBlocks));
    if ~isempty(fcnBlocks)
        for i = 1:numel(fcnBlocks)
            fprintf('  Fcn block: %s = %s (inputs: %s)\n', ...
                fcnBlocks(i).replaces, fcnBlocks(i).value, strjoin(fcnBlocks(i).inputs, ', '));
        end
    end
else
    fprintf('normalizeUnsupported: all functions supported, no changes needed\n');
end

end

% =========================================================================
function args = splitArgs(argStr)
%SPLITARGS Split comma-separated arguments respecting one level of parens.
args = {};
depth = 0;
current = '';
for k = 1:numel(argStr)
    ch = argStr(k);
    if ch == '(' || ch == '{'
        depth = depth + 1;
        current(end+1) = ch; %#ok<AGROW>
    elseif ch == ')' || ch == '}'
        depth = depth - 1;
        current(end+1) = ch; %#ok<AGROW>
    elseif ch == ',' && depth == 0
        args{end+1} = strtrim(current); %#ok<AGROW>
        current = '';
    else
        current(end+1) = ch; %#ok<AGROW>
    end
end
if ~isempty(strtrim(current))
    args{end+1} = strtrim(current);
end
end

% =========================================================================
function varName = genVarName(funcName, args)
%GENVARNAME Generate a clean variable name from function + args.
% e.g., atan2, {y, x} -> fcn_atan2_y_x
parts = cellfun(@(a) regexprep(a, '[^a-zA-Z0-9_]', ''), args, 'UniformOutput', false);
parts = parts(~cellfun(@isempty, parts));
if isempty(parts)
    varName = ['fcn_' funcName];
else
    varName = ['fcn_' funcName '_' strjoin(parts, '_')];
end
% Ensure valid MATLAB identifier
varName = matlab.lang.makeValidName(varName);
end

% =========================================================================
function expr = buildFcnExpr(funcName, nArgs)
%BUILDFCNEXPR Build the Fcn block expression string.
switch funcName
    case 'atan2'
        expr = 'atan2(u(1), u(2))';
    case 'sign'
        expr = 'sign(u(1))';
    case 'max'
        expr = 'max(u(1), u(2))';
    case 'min'
        expr = 'min(u(1), u(2))';
    case 'mod'
        expr = 'mod(u(1), u(2))';
    case 'sat'
        if nArgs == 3
            expr = 'min(max(u(1), u(2)), u(3))';
        else
            expr = 'max(min(u(1), 1), -1)';  % default [-1, 1]
        end
    otherwise
        % Generic fallback
        uArgs = arrayfun(@(k) sprintf('u(%d)', k), 1:nArgs, 'UniformOutput', false);
        expr = [funcName '(' strjoin(uArgs, ', ') ')'];
end
end
