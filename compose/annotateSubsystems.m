function nAnnotated = annotateSubsystems(mdl, spec)
%ANNOTATESUBSYSTEMS Add equation annotations to subsystem blocks.
%   nAnnotated = annotateSubsystems(mdl, spec)
%
%   Adds two forms of equation annotation to each subsystem:
%     1. Simulink.Annotation (rich HTML) — visible on the canvas below the block
%     2. Description property (plain text) — visible on hover / in Properties
%
%   Idempotent: if annotations already exist (detected by name pattern), skips.
%
%   Inputs:
%     mdl  — name of the open Simulink model
%     spec — struct with field 'physical_subsystems', each element having:
%       .name          — subsystem name (e.g., 'PropulsionDynamics')
%       .equation_ref  — paper reference (e.g., 'Eq 10a-b (Propulsion)')
%       .equations_text — cell array of equation strings in readable form:
%                         {'Vdot = K1*N^2 - K2*V^2 + Xdist',
%                          'Ndot = K5*Qt - K3*N - K4*N^2'}
%
%   If spec is unavailable or lacks equations_text, falls back to the
%   subsystem's existing Description field (if already set by LLM).
%
%   Usage:
%     annotateSubsystems(mdl, spec);        % from spec
%     saveModelScreenshots(mdl, figDir, spec);  % auto-calls this
%
%   Pipeline: Called automatically by saveModelScreenshots when spec is provided.
%   Can also be called standalone in Phase 12a.

nAnnotated = 0;

% Validate model
try
    get_param(mdl, 'Handle');
catch
    builderConfig('warn', sprintf('Model %s is not loaded', mdl));
    return;
end

allSubs = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');
if isempty(allSubs)
    return;
end

% Check if annotations already exist (idempotent)
% Detection: look for the hidden marker 'xToSimEq' in annotation text
existingAnns = find_system(mdl, 'FindAll', 'on', 'Type', 'annotation');
for i = 1:numel(existingAnns)
    try
        txt = get_param(existingAnns(i), 'Name');  % 'Name' = Text for annotations
        if contains(txt, 'xToSimEq')
            fprintf('annotateSubsystems: annotations already exist, skipping.\n');
            return;
        end
    catch
    end
end

% Compute consistent annotation baseline (below lowest block)
maxBottom = 0;
allTopBlocks = find_system(mdl, 'SearchDepth', 1, 'Type', 'Block');
for i = 1:numel(allTopBlocks)
    pos = get_param(allTopBlocks{i}, 'Position');
    maxBottom = max(maxBottom, pos(4));
end

% Sort subsystems left-to-right for staggered row assignment
subXpos = zeros(1, numel(allSubs));
for si = 1:numel(allSubs)
    pos = get_param(allSubs{si}, 'Position');
    subXpos(si) = pos(1);
end
[~, sortOrder] = sort(subXpos);
% Build rank map: subsystem path -> left-to-right index (1-based)
subRank = containers.Map('KeyType', 'char', 'ValueType', 'double');
for ri = 1:numel(sortOrder)
    subRank(allSubs{sortOrder(ri)}) = ri;
end

rowHeight = 55;  % vertical space between staggered rows
baseY = maxBottom + 30;

% Build lookup from spec
specMap = containers.Map('KeyType', 'char', 'ValueType', 'any');
if isstruct(spec) && isfield(spec, 'physical_subsystems')
    ps = spec.physical_subsystems;
    if iscell(ps), ps = [ps{:}]; end
    for i = 1:numel(ps)
        specMap(ps(i).name) = ps(i);
    end
end

for si = 1:numel(allSubs)
    subPath = allSubs{si};
    subName = get_param(subPath, 'Name');

    % Get equation info from spec or Description
    eqRef = '';
    eqLines = {};

    % Try exact match first, then strip equation_ref suffix "(XX)" for lookup
    lookupName = subName;
    if ~specMap.isKey(lookupName)
        % Strip trailing " (equation_ref)" added by applyEquationRefs
        stripped = regexprep(subName, '\s*\([^)]+\)$', '');
        if specMap.isKey(stripped)
            lookupName = stripped;
        end
    end

    if specMap.isKey(lookupName)
        s = specMap(lookupName);
        if isfield(s, 'equation_ref') && ~isempty(s.equation_ref)
            eqRef = s.equation_ref;
        end
        if isfield(s, 'equations_text') && ~isempty(s.equations_text)
            eqLines = s.equations_text;
            if ischar(eqLines), eqLines = {eqLines}; end
            if isstring(eqLines), eqLines = cellstr(eqLines); end
        end
    end

    % Fallback: use existing Description field
    if isempty(eqLines)
        desc = get_param(subPath, 'Description');
        if ~isempty(desc)
            lines = strsplit(desc, newline);
            if numel(lines) >= 2
                eqRef = lines{1};
                eqLines = lines(2:end);
                % Remove empty trailing lines
                eqLines = eqLines(~cellfun(@isempty, eqLines));
            end
        end
    end

    if isempty(eqLines)
        continue;  % No equation info available
    end

    % --- 1. Set Description (plain text) ---
    plainText = eqRef;
    if ~isempty(plainText), plainText = [plainText newline]; end
    for ei = 1:numel(eqLines)
        plainText = [plainText eqLines{ei} newline]; %#ok<AGROW>
    end
    set_param(subPath, 'Description', strtrim(plainText));

    % --- 2. Create rich HTML annotation below the block ---
    subPos = get_param(subPath, 'Position');  % [left top right bottom]
    annX = subPos(1);
    % Stagger vertically: odd-ranked blocks (1,3,5) on row 0, even (2,4,6) on row 1
    rank = subRank(subPath);
    row = mod(rank - 1, 2);  % 0 for odd, 1 for even
    annY = baseY + row * rowHeight;

    % Build HTML (hidden marker for idempotency detection)
    html = '<!-- xToSimEq --><span style="font-size:9pt;">';
    if ~isempty(eqRef)
        html = [html '<b>' escHtml(eqRef) '</b><br/>'];
    end
    for ei = 1:numel(eqLines)
        html = [html eqToHtml(eqLines{ei})]; %#ok<AGROW>
        if ei < numel(eqLines)
            html = [html '<br/>'];
        end
    end
    html = [html '</span>'];

    % Create annotation with a trackable name
    annName = [mdl '/' subName '_eq_ann'];
    ann = Simulink.Annotation(annName);
    ann.Position = [annX, annY];
    ann.Interpreter = 'rich';
    ann.Text = html;

    nAnnotated = nAnnotated + 1;
    fprintf('  annotated: %s\n', subName);
end

fprintf('annotateSubsystems: %d subsystem(s) annotated.\n', nAnnotated);
end

% =========================================================================
function html = eqToHtml(eqStr)
%EQTOHTML Convert a readable equation string to HTML with sub/superscripts.
%   Input:  'Vdot = K1*N^2 - K2*V^2 + Xdist'
%   Output: 'V&#775; = K<sub>1</sub>N<sup>2</sup> ...'

html = escHtml(eqStr);

% Replace 'dot' suffix with combining dot above: &#775;
% Patterns: Vdot, Ndot, psi_dot, r'dot, vpridot
html = regexprep(html, '(\w)dot\b', '$1&#775;');
html = regexprep(html, '(\w)_dot\b', '$1&#775;');

% Replace ^N (superscripts): N^2 -> N<sup>2</sup>, V^{12} -> V<sup>12</sup>
html = regexprep(html, '\^{([^}]+)}', '<sup>$1</sup>');
html = regexprep(html, '\^(\w)', '<sup>$1</sup>');

% Replace _N (subscripts): K_1 -> K<sub>1</sub>, X_{dist} -> X<sub>dist</sub>
html = regexprep(html, '_{([^}]+)}', '<sub>$1</sub>');
html = regexprep(html, '_(\w+)', '<sub>$1</sub>');

% Replace * with centered dot (multiplication)
html = strrep(html, '*', '&middot;');

% Greek letters (common ones)
greekMap = {'alpha','&alpha;'; 'beta','&beta;'; 'gamma','&gamma;';
    'delta','&delta;'; 'Delta','&Delta;'; 'omega','&omega;';
    'Omega','&Omega;'; 'psi','&psi;'; 'Psi','&Psi;';
    'theta','&theta;'; 'phi','&phi;'; 'lambda','&lambda;';
    'sigma','&sigma;'; 'tau','&tau;'; 'pi','&pi;'};
for gi = 1:size(greekMap, 1)
    % Only replace standalone words (not parts of variable names)
    html = regexprep(html, ['\b' greekMap{gi,1} '\b'], greekMap{gi,2});
end

end

% =========================================================================
function s = escHtml(s)
%ESCHTML Escape HTML special characters (minimal — only < > &).
s = strrep(s, '&', '&amp;');
s = strrep(s, '<', '&lt;');
s = strrep(s, '>', '&gt;');
end
