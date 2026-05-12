function generateReport(outputDir, rpt)
%GENERATEREPORT Generate HTML and LaTeX validation reports from structured data.
%   generateReport(outputDir, rpt)
%
%   outputDir — directory to write report.html and report.tex
%   rpt — struct with fields:
%     .title          — report title (e.g., 'Induction Motor d-q Model')
%     .source         — source citation or 'Derived from first principles'
%     .author         — author name (default: 'xToSim (Fu Zhang, MathWorks, Claude Code)')
%     .date           — date string (default: today)
%     .duration       — pipeline duration string (e.g., '< 2 min', '5m 32s')
%     .abstract       — 3-5 sentence abstract string
%     .model_structure — struct array: .name, .domain, .equations, .source
%                        (aliases: .structure; field aliases: .subsystem->.name,
%                         .function_desc->.domain)
%     .model_name    — Simulink model name (used to auto-capture screenshot
%                       if .model_figure is missing or file doesn't exist)
%     .model_figure   — path to top-level model screenshot PNG (auto-filled
%                       from .model_name if not provided)
%     .equations_html — cell array of HTML equation strings (one per subsystem)
%     .equations_latex — cell array of LaTeX equation strings (raw LaTeX;
%                        literal '\n' auto-converted to newlines)
%     .parameters     — struct array: .name, .symbol, .value, .unit, .source
%                        (.unit auto-formatted for LaTeX: * -> cdot, ^n -> superscript)
%     .interconnections — struct array: .source, .signal, .destination, .notes
%                        (optional — signal routing table between subsystems)
%     .tests          — struct array: .name, .expected, .simulated, .unit,
%                        .error_pct, .status, .notes (all optional except .name/.status)
%     .figures        — struct array: .path (PNG), .caption, .label
%     .overall        — struct array: .component, .status, .rationale
%     .overall_summary — one-line overall summary string
%     .files          — cell array of strings; each entry split on ' -- ' or
%                        ' — ' into filename + description columns
%
%   Generates:
%     outputDir/report.html — self-contained HTML with base64 images
%     outputDir/report.tex  — LaTeX source (references figures/ PNGs)

if ~isfield(rpt, 'author'), rpt.author = 'xToSimV2 Pipeline (Fu Zhang, MathWorks)'; end
if ~isfield(rpt, 'date'), rpt.date = datestr(now, 'mmmm dd, yyyy  HH:MM'); end %#ok<TNOW1,DATST>
if ~isfield(rpt, 'duration'), rpt.duration = ''; end
if ~isfield(rpt, 'source'), rpt.source = 'First-principles derivation'; end

% --- Normalize field aliases ---
rpt = normalizeFields(rpt);

% --- Validate equation count consistency between table and Section 2 ---
validateEquationCounts(rpt);

% Ensure output directory exists
if ~isfolder(outputDir)
    mkdir(outputDir);
end

% --- Ensure figures/ subdir exists at report level for LaTeX \includegraphics ---
figSubDir = fullfile(outputDir, 'figures');
if ~isfolder(figSubDir), mkdir(figSubDir); end
% Copy any referenced figures into outputDir/figures/ so LaTeX can find them
if isfield(rpt, 'figures') && ~isempty(rpt.figures)
    figs = rpt.figures;
    if iscell(figs)
        figArr = [figs{:}];
    else
        figArr = figs;
    end
    for ii = 1:numel(figArr)
        if isfield(figArr(ii), 'path') && ~isempty(figArr(ii).path)
            srcPath = figArr(ii).path;
        elseif isfield(figArr(ii), 'file') && ~isempty(figArr(ii).file)
            srcPath = fullfile(outputDir, figArr(ii).file);
        else
            continue;
        end
        if isfile(srcPath)
            [~, fn, fx] = fileparts(srcPath);
            dstPath = fullfile(figSubDir, [fn fx]);
            if ~isfile(dstPath)
                copyfile(srcPath, dstPath);
            end
        end
    end
end
if isfield(rpt, 'schematic') && ~isempty(rpt.schematic) && isfile(rpt.schematic)
    [~, fn, fx] = fileparts(rpt.schematic);
    dstPath = fullfile(figSubDir, [fn fx]);
    if ~isfile(dstPath)
        copyfile(rpt.schematic, dstPath);
    end
end
if isfield(rpt, 'photo') && ~isempty(rpt.photo)
    if isstruct(rpt.photo), photoPath = rpt.photo.path; else, photoPath = rpt.photo; end
    if isfile(photoPath)
        [~, fn, fx] = fileparts(photoPath);
        dstPath = fullfile(figSubDir, [fn fx]);
        if ~isfile(dstPath), copyfile(photoPath, dstPath); end
    end
end
if isfield(rpt, 'model_figure') && ~isempty(rpt.model_figure) && isfile(rpt.model_figure)
    [~, fn, fx] = fileparts(rpt.model_figure);
    dstPath = fullfile(figSubDir, [fn fx]);
    if ~isfile(dstPath)
        copyfile(rpt.model_figure, dstPath);
    end
end

% --- Auto-capture model screenshot if model_name given but model_figure missing ---
rpt = autoCapture(outputDir, rpt);

% =========================================================================
%  HTML REPORT
% =========================================================================
html = buildHTML(rpt);
htmlFile = fullfile(outputDir, 'report.html');
fid = fopen(htmlFile, 'w', 'n', 'UTF-8');
fwrite(fid, html, 'char');
fclose(fid);
fprintf('Wrote: %s\n', htmlFile);

% =========================================================================
%  LATEX REPORT
% =========================================================================
tex = buildLaTeX(rpt);
texFile = fullfile(outputDir, 'report.tex');
fid = fopen(texFile, 'w', 'n', 'UTF-8');
fwrite(fid, tex, 'char');
fclose(fid);
fprintf('Wrote: %s\n', texFile);

end

% =========================================================================
function rpt = normalizeFields(rpt)
%NORMALIZEFIELDS Accept common field name variants and normalize them.

% model_structure aliases: .structure -> .model_structure
if ~isfield(rpt, 'model_structure') && isfield(rpt, 'structure')
    rpt.model_structure = rpt.structure;
    rpt = rmfield(rpt, 'structure');
end

% model_structure sub-field aliases — process WHOLE array, not per-element
% (setting a field on element 1 auto-adds it to all elements as empty,
%  breaking per-element isfield checks)
if isfield(rpt, 'model_structure') && ~isempty(rpt.model_structure)
    ms = rpt.model_structure;
    % .subsystem -> .name
    if isfield(ms, 'subsystem')
        for i = 1:numel(ms), ms(i).name = ms(i).subsystem; end
        ms = rmfield(ms, 'subsystem');
    end
    % .function_desc -> .domain
    if isfield(ms, 'function_desc')
        for i = 1:numel(ms), ms(i).domain = ms(i).function_desc; end
        ms = rmfield(ms, 'function_desc');
    end
    % .function -> .domain (common LLM alias)
    if isfield(ms, 'function') && ~isfield(ms, 'domain')
        for i = 1:numel(ms), ms(i).domain = ms(i).function; end
        ms = rmfield(ms, 'function');
    end
    % .report_ref -> .report_eq_ref (common LLM alias)
    if isfield(ms, 'report_ref') && ~isfield(ms, 'report_eq_ref')
        for i = 1:numel(ms), ms(i).report_eq_ref = ms(i).report_ref; end
        ms = rmfield(ms, 'report_ref');
    end
    % Ensure required fields exist
    if ~isfield(ms, 'name'),      [ms.name] = deal(''); end
    if ~isfield(ms, 'domain'),    [ms.domain] = deal(''); end
    if ~isfield(ms, 'equations'), [ms.equations] = deal(''); end
    if ~isfield(ms, 'source'),    [ms.source] = deal(''); end
    if ~isfield(ms, 'report_eq_ref'), [ms.report_eq_ref] = deal(''); end
    % Auto-compute report_eq_ref from equation counts when all are empty
    allEmpty = all(cellfun(@isempty, {ms.report_eq_ref}));
    if allEmpty && isfield(ms, 'equations')
        eqStart = 1;
        for i = 1:numel(ms)
            n = str2double(ms(i).equations);
            if ~isnan(n) && n > 0
                eqEnd = eqStart + n - 1;
                if n == 1
                    ms(i).report_eq_ref = sprintf('(%d)', eqStart);
                else
                    ms(i).report_eq_ref = sprintf('(%d)-(%d)', eqStart, eqEnd);
                end
                eqStart = eqEnd + 1;
            end
        end
    end
    rpt.model_structure = ms;
end

% parameters.symbol: un-double-escape LaTeX math symbols.
%   LLM writes '\\mu' intending \mu; sprintf un-escapes it.
if isfield(rpt, 'parameters') && ~isempty(rpt.parameters) && isfield(rpt.parameters, 'symbol')
    for i = 1:numel(rpt.parameters)
        sym = rpt.parameters(i).symbol;
        if contains(sym, '\\')
            sym = strrep(sym, '%', '%%');
            rpt.parameters(i).symbol = sprintf(sym);
        end
    end
end

% Plain-text fields: undo LLM pre-escaping of underscores/backslashes.
%   LLMs sometimes write 'car\_clutch' in MATLAB strings, pre-escaping for
%   LaTeX.  Since generateReport applies escTex() to plain-text fields,
%   pre-escaped '\_' becomes '\textbackslash{}\_' (double-escaped).
%   Fix: strip the pre-escaping so escTex produces the correct single escape.
plainTextFields = {'abstract', 'overall_summary'};
for f = plainTextFields
    if isfield(rpt, f{1}) && ischar(rpt.(f{1}))
        rpt.(f{1}) = strrep(rpt.(f{1}), '\_', '_');
    end
end
if isfield(rpt, 'files') && iscell(rpt.files)
    for i = 1:numel(rpt.files)
        rpt.files{i} = strrep(rpt.files{i}, '\_', '_');
    end
end

% equations_latex: fix common LLM string encoding issues.
%   LLMs write MATLAB single-quoted strings with C-style escaping:
%     '\\dot{\\omega}'  -- intending \dot{\omega}
%     '\\\\\\n'         -- intending \\ (linebreak) + newline
%   MATLAB single quotes don't process escapes, so the raw string has
%   doubled backslashes and literal \n instead of newlines.
%
%   Fix: use sprintf to process the escape sequences, just like MATLAB
%   would for a format string.  Protect literal % first with %%.
%   Only apply if string looks double-escaped (contains \\begin, \\dot, etc.)
if isfield(rpt, 'equations_latex') && ~isempty(rpt.equations_latex)
    for i = 1:numel(rpt.equations_latex)
        s = rpt.equations_latex{i};
        if contains(s, '\\begin') || contains(s, '\\dot') || ...
           contains(s, '\\subsection') || contains(s, '\\frac') || ...
           contains(s, '\\omega') || contains(s, '\\alpha') || ...
           contains(s, '\\to')
            % String is double-escaped.  Use sprintf to un-escape:
            %   \\      -> \     (restores LaTeX commands)
            %   \n      -> newline
            %   \\\\    -> \\    (LaTeX linebreak, via two \\->\ steps)
            %   \\\\\\n -> \\ + newline  (linebreak then newline)
            s = strrep(s, '%', '%%');  % protect % from sprintf
            s = sprintf(s);
        else
            % String is already properly escaped.  Only convert literal
            % \n to newlines (LLM may embed these in single-escaped strings).
            % Protect \nu, \newline, \noindent, \nabla, etc.
            s = regexprep(s, '\\n(?![a-z])', newline);
        end
        rpt.equations_latex{i} = s;
    end
end

% tests: ensure optional fields exist with defaults
% Only add full-format defaults if tests already have 'status' field (full format).
% Simple format uses 'result' field instead — don't clobber it with full-format defaults.
if isfield(rpt, 'tests') && ~isempty(rpt.tests)
    if isfield(rpt.tests, 'status')
        % Full format — add defaults for optional fields
        defaults = struct('notes', '', 'unit', '', 'error_pct', 0, ...
                           'expected', 0, 'simulated', 0, 'source', '');
        fnames = fieldnames(defaults);
        for i = 1:numel(fnames)
            if ~isfield(rpt.tests, fnames{i})
                [rpt.tests.(fnames{i})] = deal(defaults.(fnames{i}));
            end
        end
    else
        % Simple format — only ensure 'description' exists
        if ~isfield(rpt.tests, 'description')
            [rpt.tests.description] = deal('');
        end
    end
end

% overall: ensure optional fields
if isfield(rpt, 'overall') && isstruct(rpt.overall)
    if ~isfield(rpt.overall, 'rationale')
        [rpt.overall.rationale] = deal('');
    end
end

end

% =========================================================================
function rpt = autoCapture(outputDir, rpt)
%AUTOCAPTURE Auto-capture top-level model screenshot if model_name is given.
%   If rpt.model_name is set (Simulink model name) but rpt.model_figure is
%   missing or the file doesn't exist, capture a screenshot automatically.

if ~isfield(rpt, 'model_name') || isempty(rpt.model_name)
    return;
end
if isfield(rpt, 'model_figure') && ~isempty(rpt.model_figure) && isfile(rpt.model_figure)
    return;  % already provided and exists
end

mdl = rpt.model_name;
figDir = fullfile(outputDir, 'figures');
if ~isfolder(figDir), mkdir(figDir); end
figPath = fullfile(figDir, 'model_toplevel.png');

try
    % Ensure model is loaded
    if ~bdIsLoaded(mdl), load_system(mdl); end
    % Capture screenshot
    print(['-s' mdl], '-dpng', '-r150', figPath);
    rpt.model_figure = figPath;
    fprintf('Auto-captured model screenshot: %s\n', figPath);
catch ME
    builderConfig('warn', sprintf('Could not auto-capture model screenshot: %s', ME.message));
end

end

% =========================================================================
function b64 = encodeImage(imgPath)
%ENCODEIMAGE Read image file and return base64 string using Java encoder.
    % encoder = java.util.Base64.getEncoder(); % patched for no-JVM
    fid = fopen(imgPath, 'rb');
    if fid == -1
        b64 = '';
        return;
    end
    raw = fread(fid, inf, '*uint8');
    fclose(fid);
    b64 = matlab.net.base64encode(raw);
end

% =========================================================================
function statusStyle = getStatusStyle(status)
    switch upper(status)
        case 'PASS',  statusStyle = 'color:#228B22; font-weight:bold;';
        case 'CLOSE', statusStyle = 'color:#DAA520; font-weight:bold;';
        case 'FAIL',  statusStyle = 'color:#DC143C; font-weight:bold;';
        otherwise,     statusStyle = '';
    end
end

% =========================================================================
function html = buildHTML(rpt)

css = [ ...
    'body{font-family:"Segoe UI",Helvetica,Arial,sans-serif;max-width:900px;margin:0 auto;padding:20px;line-height:1.6;color:#333;}' ...
    'h1{color:#1a1a2e;border-bottom:2px solid #16213e;padding-bottom:10px;}' ...
    'h2{color:#16213e;margin-top:30px;}' ...
    'h3{color:#0f3460;}' ...
    'table{border-collapse:collapse;width:100%;margin:15px 0;}' ...
    'th,td{border:1px solid #ddd;padding:8px 12px;text-align:left;}' ...
    'th{background-color:#16213e;color:white;}' ...
    'tr:nth-child(even){background-color:#f8f9fa;}' ...
    'img{max-width:100%;height:auto;border:1px solid #ddd;margin:10px 0;}' ...
    '.pass{color:#228B22;font-weight:bold;}' ...
    '.close{color:#DAA520;font-weight:bold;}' ...
    '.fail{color:#DC143C;font-weight:bold;}' ...
    '.abstract{background:#f0f4f8;padding:15px;border-left:4px solid #16213e;margin:15px 0;}' ...
    '.eq-box{background:#fafafa;padding:10px 15px;border:1px solid #eee;margin:10px 0;font-size:11pt;}' ...
    '.eq-numbered{display:flex;align-items:center;background:#fafafa;padding:8px 15px;border:1px solid #eee;margin:6px 0;font-size:11pt;}' ...
    '.eq-numbered .eq-body{flex:1;}' ...
    '.eq-numbered .eq-num{color:#666;font-size:0.9em;margin-left:15px;white-space:nowrap;}' ...
    '.meta{color:#666;font-size:0.9em;}' ...
    ];

h = {};
h{end+1} = '<!DOCTYPE html><html><head><meta charset="UTF-8">';
h{end+1} = sprintf('<title>%s</title>', rpt.title);
h{end+1} = sprintf('<style>%s</style>', css);
h{end+1} = '</head><body>';

% Title + metadata
h{end+1} = sprintf('<h1>Validation Report: %s</h1>', rpt.title);
metaLine = sprintf('<b>Source:</b> %s<br><b>Generated by:</b> %s<br><b>Date:</b> %s', ...
    rpt.source, rpt.author, rpt.date);
if ~isempty(rpt.duration)
    metaLine = [metaLine sprintf('<br><b>Pipeline duration:</b> %s', rpt.duration)];
end
h{end+1} = sprintf('<p class="meta">%s</p>', metaLine);

% 0. Source Citation (MANDATORY for document-mode builds)
if isfield(rpt, 'paper_title') && ~isempty(rpt.paper_title)
    h{end+1} = '<h2>Source Document</h2>';
    h{end+1} = '<div class="abstract">';
    h{end+1} = sprintf('<b>%s</b>', rpt.paper_title);
    if isfield(rpt, 'paper_authors') && ~isempty(rpt.paper_authors)
        h{end+1} = sprintf('<br>%s', rpt.paper_authors);
    end
    if isfield(rpt, 'paper_journal') && ~isempty(rpt.paper_journal)
        h{end+1} = sprintf('<br><em>%s</em>', rpt.paper_journal);
    end
    h{end+1} = '</div>';
end

% 1. Abstract
h{end+1} = '<h2>Abstract</h2>';
if isfield(rpt, 'abstract') && ~isempty(rpt.abstract)
    h{end+1} = sprintf('<div class="abstract">%s</div>', rpt.abstract);
end

% 1b. Photo (contextual image of the real system)
if isfield(rpt, 'photo') && ~isempty(rpt.photo)
    if isstruct(rpt.photo)
        photoPath = rpt.photo.path;
        photoCaption = rpt.photo.caption;
    else
        photoPath = rpt.photo;
        photoCaption = 'System photograph';
    end
    if isfile(photoPath)
        b64 = encodeImage(photoPath);
        h{end+1} = sprintf('<p style="text-align:center;"><img src="data:image/png;base64,%s" style="max-width:60%%;border-radius:6px;box-shadow:0 2px 8px rgba(0,0,0,0.15);"></p>', b64);
        h{end+1} = sprintf('<p style="text-align:center;color:#666;font-size:0.9em;"><b>Figure:</b> %s</p>', photoCaption);
    end
end

% 2. Model Structure
h{end+1} = '<h2>1. Model Structure</h2>';
if isfield(rpt, 'model_structure') && ~isempty(rpt.model_structure)
    h{end+1} = '<table><tr><th>Subsystem</th><th>Physical Function</th><th>Equations</th><th>Source</th><th>Report</th></tr>';
    for i = 1:numel(rpt.model_structure)
        ms = rpt.model_structure(i);
        % Show only LHS variable names (matching LaTeX table)
        if isfield(ms, 'equations_tex') && ~isempty(ms.equations_tex)
            eqCol = extractLhsForHtml(ms.equations_tex);
        elseif isfield(ms, 'equations') && ~isempty(ms.equations) && ischar(ms.equations)
            eqCol = extractLhsForHtml(ms.equations);
        elseif isfield(ms, 'equations') && ~isempty(ms.equations) && isnumeric(ms.equations)
            eqCol = sprintf('%d', ms.equations);
        else
            eqCol = '';
        end
        h{end+1} = sprintf('<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>', ...
            safeField(ms, 'name'), safeField(ms, 'domain'), ...
            eqCol, safeField(ms, 'source'), safeField(ms, 'report_eq_ref'));
    end
    h{end+1} = '</table>';
end
if isfield(rpt, 'model_figure') && ~isempty(rpt.model_figure) && isfile(rpt.model_figure)
    b64 = encodeImage(rpt.model_figure);
    h{end+1} = sprintf('<p><b>Figure 1:</b> Top-level model</p><img src="data:image/png;base64,%s">', b64);
end

% 1b. Interconnections (optional — rendered when rpt.interconnections exists)
if isfield(rpt, 'interconnections') && ~isempty(rpt.interconnections)
    h{end+1} = '<h3>Signal Flow</h3>';
    h{end+1} = '<table><tr><th>Source</th><th>Signal</th><th>Destination</th><th>Notes</th></tr>';
    for i = 1:numel(rpt.interconnections)
        ic = rpt.interconnections(i);
        h{end+1} = sprintf('<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>', ...
            safeField(ic, 'source'), safeField(ic, 'signal'), ...
            safeField(ic, 'destination'), safeField(ic, 'notes')); %#ok<AGROW>
    end
    h{end+1} = '</table>';
end

% 3. Governing Equations
h{end+1} = '<h2>2. Governing Equations</h2>';
if isfield(rpt, 'schematic') && ~isempty(rpt.schematic) && isfile(rpt.schematic)
    b64 = encodeImage(rpt.schematic);
    h{end+1} = sprintf('<p><img src="data:image/png;base64,%s" style="max-width:90%%;margin:10px auto;display:block;"></p>', b64);
    h{end+1} = '<p style="text-align:center;color:#666;font-size:0.9em;"><b>Figure:</b> System schematic</p>';
end
if isfield(rpt, 'equations_html') && ~isempty(rpt.equations_html)
    eqNum = 0;
    for i = 1:numel(rpt.equations_html)
        block = rpt.equations_html{i};
        % Number individual equations (<p>...</p>) within each block
        % but pass through headings (<h3>) and other tags unchanged
        parts = strsplit(block, '<p>');
        numbered = parts{1};  % leading text (e.g. <h3>...</h3>)
        for j = 2:numel(parts)
            % Each part starts after a <p> tag
            closingIdx = strfind(parts{j}, '</p>');
            if ~isempty(closingIdx)
                eqNum = eqNum + 1;
                eqContent = parts{j}(1:closingIdx(1)-1);
                remainder = parts{j}(closingIdx(1)+4:end);
                numbered = [numbered ...
                    sprintf('<div class="eq-numbered"><span class="eq-body">%s</span><span class="eq-num">(%d)</span></div>', ...
                    eqContent, eqNum) remainder]; %#ok<AGROW>
            else
                % No closing </p> — pass through as-is
                numbered = [numbered '<p>' parts{j}]; %#ok<AGROW>
            end
        end
        h{end+1} = numbered; %#ok<AGROW>
    end
end

% 4. Parameters
h{end+1} = '<h2>3. Parameters</h2>';
if isfield(rpt, 'parameters') && ~isempty(rpt.parameters)
    h{end+1} = '<table><tr><th>Parameter</th><th>Symbol</th><th>Value</th><th>Unit</th><th>Description</th></tr>';
    for i = 1:numel(rpt.parameters)
        p = rpt.parameters(i);
        valStr = formatValue(p.value);
        h{end+1} = sprintf('<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>', ...
            safeField(p, 'name'), safeField(p, 'symbol'), valStr, ...
            unitLatexToHtml(safeField(p, 'unit')), safeField(p, 'source'));
    end
    h{end+1} = '</table>';
end

% 4b. Comparison with Source (document-mode builds)
if isfield(rpt, 'comparison') && ~isempty(rpt.comparison) && isstruct(rpt.comparison)
    h{end+1} = '<h2>4. Comparison with Source</h2>';
    if isfield(rpt.comparison, 'components') && ~isempty(rpt.comparison.components)
        h{end+1} = '<table><tr><th>Paper Component</th><th>Model Block</th></tr>';
        for i = 1:numel(rpt.comparison.components)
            cc = rpt.comparison.components(i);
            h{end+1} = sprintf('<tr><td>%s</td><td>%s</td></tr>', ...
                safeField(cc, 'paper'), safeField(cc, 'model'));
        end
        h{end+1} = '</table>';
    end
    if isfield(rpt.comparison, 'deviations') && ~isempty(rpt.comparison.deviations)
        h{end+1} = '<p><b>Deviations from source:</b></p><ul>';
        devs = rpt.comparison.deviations;
        if ischar(devs), devs = {devs}; end
        for i = 1:numel(devs)
            h{end+1} = sprintf('<li>%s</li>', devs{i});
        end
        h{end+1} = '</ul>';
    end
end

% 5. Validation Results
h{end+1} = '<h2>5. Validation Results</h2>';

% 5a. Subsystem validation (Phase 7b results — if available)
if isfield(rpt, 'subsystem_validation') && ~isempty(rpt.subsystem_validation)
    h{end+1} = '<h3>5.1 Per-Subsystem Validation (Open-Loop)</h3>';
    h{end+1} = '<table><tr><th>Subsystem</th><th>Test</th><th>Signal</th><th>Expected</th><th>Actual</th><th>Status</th></tr>';
    sv = rpt.subsystem_validation;
    for i = 1:numel(sv)
        statusClass = lower(sv(i).status);
        h{end+1} = sprintf('<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td class="%s">%s</td></tr>', ...
            safeField(sv(i), 'subsystem'), safeField(sv(i), 'test'), ...
            safeField(sv(i), 'signal'), safeField(sv(i), 'expected'), ...
            safeField(sv(i), 'actual'), statusClass, upper(sv(i).status)); %#ok<AGROW>
    end
    h{end+1} = '</table>';
    h{end+1} = '<h3>5.2 System Validation (Closed-Loop)</h3>';
end

if isfield(rpt, 'tests') && ~isempty(rpt.tests)
    if isfield(rpt.tests, 'error_pct')
        % Full format
        h{end+1} = '<table><tr><th>Check</th><th>Expected</th><th>Simulated</th><th>Unit</th><th>Error</th><th>Status</th><th>Notes</th></tr>';
        for i = 1:numel(rpt.tests)
            tt = rpt.tests(i);
            errStr = formatErrorPct(tt.error_pct);
            statusClass = lower(tt.status);
            notes = safeField(tt, 'notes');
            unitStr = unitLatexToHtml(safeField(tt, 'unit'));
            h{end+1} = sprintf('<tr><td>%s</td><td>%.4g</td><td>%.4g</td><td>%s</td><td>%s</td><td class="%s">%s</td><td>%s</td></tr>', ...
                tt.name, tt.expected, tt.simulated, unitStr, errStr, statusClass, tt.status, notes);
        end
        h{end+1} = '</table>';
    else
        % Simple format (name, expected, simulated, description, result)
        h{end+1} = '<table><tr><th>Test</th><th>Expected</th><th>Simulated</th><th>Description</th><th>Result</th></tr>';
        for i = 1:numel(rpt.tests)
            tt = rpt.tests(i);
            resStr = safeField(tt, 'result');
            statusClass = lower(resStr);
            expStr = formatValue(safeField(tt, 'expected'));
            simStr = formatValue(safeField(tt, 'simulated'));
            descStr = safeField(tt, 'description');
            h{end+1} = sprintf('<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td class="%s"><b>%s</b></td></tr>', ...
                tt.name, expStr, simStr, descStr, statusClass, resStr);
        end
        h{end+1} = '</table>';
    end
end

% 6. Simulation Results (figures)
h{end+1} = '<h2>6. Simulation Results</h2>';
if isfield(rpt, 'figures') && ~isempty(rpt.figures)
    figs = rpt.figures;
    if iscell(figs), figs = [figs{:}]; end
    for i = 1:numel(figs)
        fig = figs(i);
        if isfield(fig, 'path') && ~isempty(fig.path)
            figPath = fig.path;
        elseif isfield(fig, 'file') && ~isempty(fig.file)
            figPath = fig.file;
        else
            continue;
        end
        if isfile(figPath)
            b64 = encodeImage(figPath);
            cap = '';
            if isfield(fig, 'caption'), cap = fig.caption; end
            h{end+1} = sprintf('<p><b>Figure %d:</b> %s</p>', i+1, cap);
            h{end+1} = sprintf('<img src="data:image/png;base64,%s">', b64);
        end
    end
end

% 7. Overall Result
hasOverall = (isfield(rpt, 'overall') && ~isempty(rpt.overall) && isstruct(rpt.overall)) ...
           || isfield(rpt, 'overall_summary');
if hasOverall
    h{end+1} = '<h2>7. Overall Result</h2>';
    if isfield(rpt, 'overall') && ~isempty(rpt.overall) && isstruct(rpt.overall)
        h{end+1} = '<table><tr><th>Component</th><th>Status</th><th>Rationale</th></tr>';
        for i = 1:numel(rpt.overall)
            o = rpt.overall(i);
            sty = getStatusStyle(o.status);
            h{end+1} = sprintf('<tr><td>%s</td><td style="%s">%s</td><td>%s</td></tr>', ...
                o.component, sty, o.status, safeField(o, 'rationale'));
        end
        h{end+1} = '</table>';
    end
    if isfield(rpt, 'overall_summary')
        h{end+1} = sprintf('<p><b>%s</b></p>', rpt.overall_summary);
    end
end

% 8. Ambiguities and Decisions (optional — renders when rpt.ambiguities exists)
if isfield(rpt, 'ambiguities') && ~isempty(rpt.ambiguities)
    h{end+1} = '<h2>8. Ambiguities and Decisions</h2>';
    h{end+1} = '<ol>';
    ambs = rpt.ambiguities;
    if ischar(ambs), ambs = {ambs}; end
    if iscell(ambs)
        for i = 1:numel(ambs)
            h{end+1} = sprintf('<li>%s</li>', ambs{i}); %#ok<AGROW>
        end
    elseif isstruct(ambs)
        for i = 1:numel(ambs)
            h{end+1} = sprintf('<li><b>%s:</b> %s</li>', ...
                safeField(ambs(i), 'phase'), safeField(ambs(i), 'decision')); %#ok<AGROW>
        end
    end
    h{end+1} = '</ol>';
end

% 9. Files
if isfield(rpt, 'files') && ~isempty(rpt.files)
    h{end+1} = '<h2>9. Files</h2>';
    h{end+1} = '<table><tr><th>File</th><th>Description</th></tr>';
    for i = 1:numel(rpt.files)
        [fname, fdesc] = splitFileEntry(rpt.files{i});
        h{end+1} = sprintf('<tr><td><code>%s</code></td><td>%s</td></tr>', fname, fdesc);
    end
    h{end+1} = '</table>';
end

h{end+1} = '</body></html>';
html = strjoin(h, newline);
end

% =========================================================================
function tex = buildLaTeX(rpt)

t = {};
t{end+1} = '\documentclass[11pt]{article}';
t{end+1} = '\usepackage{graphicx, booktabs, hyperref, amsmath, geometry, xcolor, longtable, tabularx, array}';
t{end+1} = '\geometry{margin=1in}';
t{end+1} = sprintf('\\title{Validation Report: %s}', escTex(rpt.title));
t{end+1} = sprintf('\\author{%s}', escTex(rpt.author));
dateStr = rpt.date;
if ~isempty(rpt.duration)
    dateStr = [dateStr ' \quad Pipeline duration: ' escTex(rpt.duration)];
end
t{end+1} = sprintf('\\date{%s}', dateStr);
t{end+1} = '\begin{document}';
t{end+1} = '\maketitle';

% Source Citation (MANDATORY for document-mode builds)
if isfield(rpt, 'paper_title') && ~isempty(rpt.paper_title)
    t{end+1} = '\vspace{-1em}';
    t{end+1} = '\begin{quote}';
    t{end+1} = sprintf('\\textbf{Source:} %s', escTex(rpt.paper_title));
    if isfield(rpt, 'paper_authors') && ~isempty(rpt.paper_authors)
        t{end+1} = sprintf('\\\\ %s', escTex(rpt.paper_authors));
    end
    if isfield(rpt, 'paper_journal') && ~isempty(rpt.paper_journal)
        t{end+1} = sprintf('\\\\ \\emph{%s}', escTex(rpt.paper_journal));
    end
    t{end+1} = '\end{quote}';
end

% Abstract
t{end+1} = '\begin{abstract}';
if isfield(rpt, 'abstract') && ~isempty(rpt.abstract)
    absText = rpt.abstract;
    if contains(absText, '&#') || contains(absText, '<sub>') || contains(absText, '<sup>')
        % HTML content — convert to LaTeX
        t{end+1} = htmlToLatex(absText);
    elseif contains(absText, '\') && (contains(absText, '\lambda') || contains(absText, '\omega') || ...
            contains(absText, '\dot') || contains(absText, '\theta') || contains(absText, '\sigma'))
        % Contains raw LaTeX commands — wrap math sequences in $...$
        % Match: \cmd followed by optional {braced} and/or _subscript/^superscript
        absTeX = regexprep(absText, ...
            '(\\[a-zA-Z]+(?:\{[^}]*\})?(?:[_^](?:\{[^}]*\}|[a-zA-Z0-9]))*)', ...
            [char(0) '$1' char(0)]);  % use NUL as $ placeholder to avoid MATLAB regex issues
        absTeX = strrep(absTeX, char(0), '$');
        t{end+1} = absTeX;
    else
        t{end+1} = escTex(absText);
    end
end
t{end+1} = '\end{abstract}';

% Photo (contextual image of the real system)
if isfield(rpt, 'photo') && ~isempty(rpt.photo)
    if isstruct(rpt.photo)
        photoPath = rpt.photo.path;
        photoCaption = rpt.photo.caption;
    else
        photoPath = rpt.photo;
        photoCaption = 'System photograph';
    end
    if isfile(photoPath)
        [~, pfn, pfx] = fileparts(photoPath);
        t{end+1} = '\begin{figure}[h]\centering';
        t{end+1} = sprintf('\\includegraphics[width=0.5\\textwidth]{figures/%s}', [pfn pfx]);
        t{end+1} = sprintf('\\caption{%s}\\end{figure}', escTex(photoCaption));
    end
end

% 1. Model Structure
t{end+1} = '\section{Model Structure}';
if isfield(rpt, 'model_structure') && ~isempty(rpt.model_structure)
    t{end+1} = '\begin{table}[h]\centering\caption{Subsystem Decomposition}';
    t{end+1} = '\begin{tabularx}{\textwidth}{l l l X r}\toprule';
    t{end+1} = 'Subsystem & Domain & Equations & Source & Report \\\midrule';
    for i = 1:numel(rpt.model_structure)
        ms = rpt.model_structure(i);
        % Show only LHS variable names in table (full equations are in Section 2)
        if isfield(ms, 'equations_tex') && ~isempty(ms.equations_tex)
            eqCol = extractLhsFromTex(ms.equations_tex);
        elseif isfield(ms, 'equations') && ~isempty(ms.equations) && ischar(ms.equations)
            eqCol = extractLhsFromRaw(ms.equations);
        elseif isfield(ms, 'equations') && ~isempty(ms.equations) && isnumeric(ms.equations)
            eqCol = sprintf('%d', ms.equations);
        else
            eqCol = '';
        end
        t{end+1} = sprintf('%s & %s & %s & %s & %s \\\\', ...
            escTex(safeField(ms, 'name')), escTex(safeField(ms, 'domain')), ...
            eqCol, escTex(safeField(ms, 'source')), escTex(safeField(ms, 'report_eq_ref')));
    end
    t{end+1} = '\bottomrule\end{tabularx}\end{table}';
end
if isfield(rpt, 'model_figure') && ~isempty(rpt.model_figure) && isfile(rpt.model_figure)
    [~, fname, fext] = fileparts(rpt.model_figure);
    t{end+1} = '\begin{figure}[h]\centering';
    t{end+1} = sprintf('\\includegraphics[width=\\textwidth]{figures/%s%s}', fname, fext);
    t{end+1} = '\caption{Top-level model}\end{figure}';
end

% 2. Governing Equations
t{end+1} = '\section{Governing Equations}';
if isfield(rpt, 'schematic') && ~isempty(rpt.schematic) && isfile(rpt.schematic)
    [~, sfn, sfx] = fileparts(rpt.schematic);
    t{end+1} = '\begin{figure}[h]\centering';
    t{end+1} = sprintf('\\includegraphics[width=0.85\\textwidth]{figures/%s}', [sfn sfx]);
    t{end+1} = '\caption{System schematic}\end{figure}';
end
if isfield(rpt, 'equations_latex') && ~isempty(rpt.equations_latex)
    for i = 1:numel(rpt.equations_latex)
        eq = rpt.equations_latex{i};
        % If the string already contains a math environment, emit as-is.
        % Otherwise wrap in \begin{equation}...\end{equation}.
        if contains(eq, '\begin{')
            t{end+1} = eq;
        else
            t{end+1} = ['\begin{equation}' newline eq newline '\end{equation}'];
        end
    end
elseif isfield(rpt, 'equations') && ~isempty(rpt.equations)
    % Fallback: rpt.equations is a cell array of LaTeX math strings (possibly
    % wrapped in $...$). Render each as a numbered equation.
    t{end+1} = '\begin{align}';
    eqs = rpt.equations;
    if ischar(eqs), eqs = {eqs}; end
    for i = 1:numel(eqs)
        eq = eqs{i};
        % Strip surrounding $...$ if present
        if startsWith(eq, '$') && endsWith(eq, '$')
            eq = eq(2:end-1);
        end
        if i < numel(eqs)
            t{end+1} = [eq ' \\'];
        else
            t{end+1} = eq;
        end
    end
    t{end+1} = '\end{align}';
end

% 3. Parameters
t{end+1} = '\section{Parameters}';
if isfield(rpt, 'parameters') && ~isempty(rpt.parameters)
    t{end+1} = '\begin{table}[h]\centering\caption{Model Parameters}';
    t{end+1} = '\begin{tabular}{l c r l l}\toprule';
    t{end+1} = 'Parameter & Symbol & Value & Unit & Description \\\midrule';
    for i = 1:numel(rpt.parameters)
        p = rpt.parameters(i);
        t{end+1} = sprintf('%s & $%s$ & %s & %s & %s \\\\', ...
            escTex(safeField(p, 'name')), safeField(p, 'symbol'), ...
            formatValue(p.value), unitToTex(safeField(p, 'unit')), ...
            escTex(safeField(p, 'source')));
    end
    t{end+1} = '\bottomrule\end{tabular}\end{table}';
end

% 3b. Interconnections (signal routing table)
if isfield(rpt, 'interconnections') && ~isempty(rpt.interconnections)
    t{end+1} = '\section{Interconnections}';
    t{end+1} = '\begin{table}[h]\centering\caption{Signal Routing}';
    t{end+1} = '\begin{tabularx}{\textwidth}{l l l X}\toprule';
    t{end+1} = 'Source & Signal & Destination & Notes \\\midrule';
    for i = 1:numel(rpt.interconnections)
        ic = rpt.interconnections(i);
        t{end+1} = sprintf('%s & %s & %s & %s \\\\', ...
            escTex(safeField(ic, 'source')), escTex(safeField(ic, 'signal')), ...
            escTex(safeField(ic, 'destination')), escTex(safeField(ic, 'notes')));
    end
    t{end+1} = '\bottomrule\end{tabularx}\end{table}';
end

% 4b. Comparison with Source (document-mode builds)
if isfield(rpt, 'comparison') && ~isempty(rpt.comparison) && isstruct(rpt.comparison)
    t{end+1} = '\section{Comparison with Source}';
    if isfield(rpt.comparison, 'components') && ~isempty(rpt.comparison.components)
        t{end+1} = '\begin{table}[h]\centering\caption{Component Mapping}';
        t{end+1} = '\begin{tabularx}{\textwidth}{X X}\toprule';
        t{end+1} = 'Paper Component & Model Block \\\midrule';
        for i = 1:numel(rpt.comparison.components)
            cc = rpt.comparison.components(i);
            t{end+1} = sprintf('%s & %s \\\\', ...
                escTex(safeField(cc, 'paper')), escTex(safeField(cc, 'model')));
        end
        t{end+1} = '\bottomrule\end{tabularx}\end{table}';
    end
    if isfield(rpt.comparison, 'deviations') && ~isempty(rpt.comparison.deviations)
        t{end+1} = '\paragraph{Deviations from source:}';
        t{end+1} = '\begin{itemize}';
        devs = rpt.comparison.deviations;
        if ischar(devs), devs = {devs}; end
        for i = 1:numel(devs)
            t{end+1} = sprintf('\\item %s', escTex(devs{i}));
        end
        t{end+1} = '\end{itemize}';
    end
end

% 4. Validation Results
t{end+1} = '\section{Validation Results}';
if isfield(rpt, 'tests') && ~isempty(rpt.tests)
    % Detect format: full (has .error_pct) vs simple (has .result)
    if isfield(rpt.tests, 'error_pct')
        % Full format: 7-column table
        t{end+1} = '\begin{table}[h]\centering\caption{Test Results}\small';
        t{end+1} = '\begin{tabularx}{\textwidth}{l X X l r c X}\toprule';
        t{end+1} = 'Check & Expected & Simulated & Unit & Error & Status & Notes \\\midrule';
        for i = 1:numel(rpt.tests)
            tt = rpt.tests(i);
            errStr = formatErrorPctTex(tt.error_pct);
            statusStr = formatStatusTex(tt.status);
            notes = escTex(safeField(tt, 'notes'));
            unitTex = unitToTex(safeField(tt, 'unit'));
            expStr = escTex(formatValue(tt.expected));
            simStr = escTex(formatValue(tt.simulated));
            t{end+1} = sprintf('%s & %s & %s & %s & %s & %s & %s \\\\', ...
                escTex(tt.name), expStr, simStr, unitTex, ...
                errStr, statusStr, notes);
        end
        t{end+1} = '\bottomrule\end{tabularx}\end{table}';
    else
        % Simple format: 5-column table (name, description/expected, simulated, result)
        t{end+1} = '\begin{table}[h]\centering\caption{Test Results}\small';
        t{end+1} = '\begin{tabularx}{\textwidth}{l X X X c}\toprule';
        t{end+1} = 'Test & Expected & Simulated & Description & Result \\\midrule';
        for i = 1:numel(rpt.tests)
            tt = rpt.tests(i);
            expStr = escTex(formatValue(safeField(tt, 'expected')));
            simStr = escTex(formatValue(safeField(tt, 'simulated')));
            descStr = escTex(safeField(tt, 'description'));
            resStr = safeField(tt, 'result');
            if strcmpi(resStr, 'PASS')
                resStr = '\textbf{PASS}';
            elseif strcmpi(resStr, 'FAIL')
                resStr = '\textcolor{red}{\textbf{FAIL}}';
            else
                resStr = escTex(resStr);
            end
            t{end+1} = sprintf('%s & %s & %s & %s & %s \\\\', ...
                escTex(tt.name), expStr, simStr, descStr, resStr);
        end
        t{end+1} = '\bottomrule\end{tabularx}\end{table}';
    end
end

% 5. Simulation Results (figures)
t{end+1} = '\section{Simulation Results}';
if isfield(rpt, 'figures') && ~isempty(rpt.figures)
    figs = rpt.figures;
    % Handle cell array of structs
    if iscell(figs)
        figArr = [figs{:}];
    else
        figArr = figs;
    end
    for i = 1:numel(figArr)
        fig = figArr(i);
        % Support both .path (absolute) and .file (relative to outputDir)
        if isfield(fig, 'path') && ~isempty(fig.path)
            figPath = fig.path;
        elseif isfield(fig, 'file') && ~isempty(fig.file)
            figPath = fig.file;  % relative path like 'figures/foo.png'
        else
            continue;
        end
        % Determine the filename for \includegraphics
        [~, fname, fext] = fileparts(figPath);
        % If figPath contains 'figures/' prefix, use as-is; otherwise add it
        if startsWith(figPath, 'figures/') || startsWith(figPath, 'figures\')
            texPath = strrep(figPath, '\', '/');
        else
            texPath = ['figures/' fname fext];
        end
        % Check if file exists (try absolute, then relative)
        fileExists = isfile(figPath);
        if ~fileExists && isfield(rpt, 'outputDir')
            fileExists = isfile(fullfile(rpt.outputDir, figPath));
        end
        % Always emit the figure (pdflatex will error if missing, but that's
        % better than silently dropping figures from the report)
        t{end+1} = '\begin{figure}[h]\centering';
        t{end+1} = sprintf('\\includegraphics[width=0.9\\textwidth]{%s}', texPath);
        capText = safeField(fig, 'caption');
        if contains(capText, '&#') || contains(capText, '<sub>') || contains(capText, '<sup>')
            t{end+1} = sprintf('\\caption{%s}', htmlToLatex(capText));
        else
            t{end+1} = sprintf('\\caption{%s}', escTex(capText));
        end
        t{end+1} = '\end{figure}';
    end
end

% 6. Overall Result
hasOverallTex = (isfield(rpt, 'overall') && ~isempty(rpt.overall) && isstruct(rpt.overall)) ...
              || isfield(rpt, 'overall_summary');
if hasOverallTex
    t{end+1} = '\clearpage';  % flush pending floats so final sections appear
    t{end+1} = '\section{Overall Result}';
    if isfield(rpt, 'overall') && ~isempty(rpt.overall) && isstruct(rpt.overall)
        t{end+1} = '\begin{table}[h]\centering';
        t{end+1} = '\begin{tabularx}{\textwidth}{l c X}\toprule';
        t{end+1} = 'Component & Status & Rationale \\\midrule';
        for i = 1:numel(rpt.overall)
            o = rpt.overall(i);
            t{end+1} = sprintf('%s & %s & %s \\\\', ...
                escTex(o.component), formatStatusTex(o.status), ...
                escTex(safeField(o, 'rationale')));
        end
        t{end+1} = '\bottomrule\end{tabularx}\end{table}';
    end
    if isfield(rpt, 'overall_summary')
        t{end+1} = sprintf('\\textbf{%s}', escTex(rpt.overall_summary));
    end
end

% 7. Files
if isfield(rpt, 'files') && ~isempty(rpt.files)
    t{end+1} = '\section{Files}';
    t{end+1} = '\begin{table}[h]\centering';
    t{end+1} = '\begin{tabularx}{\textwidth}{l X}\toprule';
    t{end+1} = 'File & Description \\\midrule';
    for i = 1:numel(rpt.files)
        [fname, fdesc] = splitFileEntry(rpt.files{i});
        t{end+1} = sprintf('\\texttt{%s} & %s \\\\', escTex(fname), escTex(fdesc));
    end
    t{end+1} = '\bottomrule\end{tabularx}\end{table}';
end

t{end+1} = '\end{document}';
tex = strjoin(t, newline);
end

% =========================================================================
function s = escTex(s)
%ESCTEX Escape special LaTeX characters in plain-text strings.
    if isempty(s), return; end
    s = strrep(s, '\', char(0));
    s = strrep(s, '&', '\&');
    s = strrep(s, '%', '\%');
    s = strrep(s, '$', '\$');
    s = strrep(s, '#', '\#');
    s = strrep(s, '_', '\_');
    s = strrep(s, '{', '\{');
    s = strrep(s, '}', '\}');
    s = strrep(s, '~', '\textasciitilde{}');
    s = strrep(s, '^', '\textasciicircum{}');
    s = strrep(s, char(0), '\textbackslash{}');
end

% =========================================================================
function s = htmlToLatex(s)
%HTMLTOLATEX Convert HTML math content (entities, sub/sup tags) to LaTeX.
%   Returns LaTeX with math portions wrapped in $...$. Used for fields that
%   contain HTML formatting (model_structure.equations, figure captions).
    if isempty(s), return; end
    % Split into math tokens and text tokens, then reassemble with $...$
    % Strategy: convert HTML->LaTeX commands first, then find+wrap math spans

    % FIRST: Handle combining dot (&#775;) AFTER Greek letters as \dot{Greek}
    s = strrep(s, '&#955;&#775;', char(1));  % placeholder for \dot{\lambda}
    s = strrep(s, '&#969;&#775;', char(2));  % placeholder for \dot{\omega}
    s = strrep(s, '&#952;&#775;', char(3));  % placeholder for \dot{\theta}
    s = strrep(s, '&#963;&#775;', char(4));  % placeholder for \dot{\sigma}
    s = strrep(s, '&#945;&#775;', char(5));  % placeholder for \dot{\alpha}
    s = strrep(s, '&#966;&#775;', char(6));  % placeholder for \dot{\phi}
    s = strrep(s, '&#968;&#775;', char(7));  % placeholder for \dot{\psi}
    s = strrep(s, '&#775;', char(8));        % standalone dot

    % Greek letters (standalone)
    s = strrep(s, '&#955;', char(11));  % lambda
    s = strrep(s, '&#969;', char(12));  % omega
    s = strrep(s, '&#952;', char(13));  % theta
    s = strrep(s, '&#963;', char(14));  % sigma
    s = strrep(s, '&#945;', char(15));  % alpha
    s = strrep(s, '&#946;', char(16));  % beta
    s = strrep(s, '&#947;', char(17));  % gamma
    s = strrep(s, '&#948;', char(18));  % delta
    s = strrep(s, '&#966;', char(19));  % phi
    s = strrep(s, '&#968;', char(20));  % psi
    s = strrep(s, '&#964;', char(21));  % tau
    s = strrep(s, '&#960;', char(22));  % pi

    % Named entities
    s = strrep(s, '&minus;', '-');
    s = strrep(s, '&times;', char(23));  % \times
    s = strrep(s, '&plusmn;', char(24)); % \pm
    s = strrep(s, '&le;', char(25));     % \le
    s = strrep(s, '&ge;', char(26));     % \ge

    % Sub/superscript tags -> markers
    s = regexprep(s, '<sub>([^<]*)</sub>', [char(30) '$1' char(31)]);  % _{...}
    s = regexprep(s, '<sup>([^<]*)</sup>', [char(28) '$1' char(29)]);  % ^{...}

    % Strip remaining HTML tags
    s = regexprep(s, '<br\s*/?>', ' ');
    s = regexprep(s, '<[^>]+>', '');

    % Remaining & that aren't HTML entities
    s = strrep(s, '&amp;', '\&');
    s = regexprep(s, '&(?!#)', '\&');

    % Now rebuild: scan through and wrap math tokens in $...$
    out = '';
    i = 1;
    n = length(s);
    while i <= n
        ch = s(i);
        if ch <= char(31) || (i < n && (s(i+1) == char(30) || s(i+1) == char(28)))
            % Start of math token — collect until we hit normal text
            mathStr = '';
            while i <= n && (s(i) <= char(31) || s(i) == '_' || s(i) == '^' || ...
                    (isstrprop(s(i), 'alpha') && i < n && (s(i+1) == char(30) || s(i+1) == char(28))))
                ch = s(i);
                if ch <= char(31)
                    mathStr = [mathStr, expandMathChar(ch)]; %#ok<AGROW>
                    i = i + 1;
                elseif isstrprop(ch, 'alpha') && i < n && (s(i+1) == char(30) || s(i+1) == char(28))
                    % Letter followed by subscript/superscript marker
                    mathStr = [mathStr, ch]; %#ok<AGROW>
                    i = i + 1;
                else
                    break;
                end
                % Consume any immediately following sub/superscript
                while i <= n && (s(i) == char(30) || s(i) == char(28))
                    if s(i) == char(30)
                        % subscript: char(30)...char(31)
                        i = i + 1;
                        subStr = '';
                        while i <= n && s(i) ~= char(31)
                            if s(i) <= char(31)
                                subStr = [subStr, expandMathChar(s(i))]; %#ok<AGROW>
                            else
                                subStr = [subStr, s(i)]; %#ok<AGROW>
                            end
                            i = i + 1;
                        end
                        if i <= n, i = i + 1; end  % skip char(31)
                        mathStr = [mathStr, '_{', subStr, '}']; %#ok<AGROW>
                    elseif s(i) == char(28)
                        % superscript: char(28)...char(29)
                        i = i + 1;
                        supStr = '';
                        while i <= n && s(i) ~= char(29)
                            if s(i) <= char(31)
                                supStr = [supStr, expandMathChar(s(i))]; %#ok<AGROW>
                            else
                                supStr = [supStr, s(i)]; %#ok<AGROW>
                            end
                            i = i + 1;
                        end
                        if i <= n, i = i + 1; end  % skip char(29)
                        mathStr = [mathStr, '^{', supStr, '}']; %#ok<AGROW>
                    end
                end
            end
            if ~isempty(mathStr)
                out = [out, '$', mathStr, '$']; %#ok<AGROW>
            end
        else
            % Normal text character
            out = [out, ch]; %#ok<AGROW>
            i = i + 1;
        end
    end
    s = out;
    % Collapse adjacent math modes: $...$$ ...$ -> $... ...$
    s = strrep(s, '$$', '');
    % Clean up whitespace
    s = regexprep(s, '\s+', ' ');
    s = strtrim(s);
end

% =========================================================================
function tex = expandMathChar(ch)
%EXPANDMATHCHAR Convert placeholder char to LaTeX command string.
    switch ch
        case char(1),  tex = '\dot{\lambda}';
        case char(2),  tex = '\dot{\omega}';
        case char(3),  tex = '\dot{\theta}';
        case char(4),  tex = '\dot{\sigma}';
        case char(5),  tex = '\dot{\alpha}';
        case char(6),  tex = '\dot{\phi}';
        case char(7),  tex = '\dot{\psi}';
        case char(8),  tex = '\dot{}';
        case char(11), tex = '\lambda';
        case char(12), tex = '\omega';
        case char(13), tex = '\theta';
        case char(14), tex = '\sigma';
        case char(15), tex = '\alpha';
        case char(16), tex = '\beta';
        case char(17), tex = '\gamma';
        case char(18), tex = '\delta';
        case char(19), tex = '\phi';
        case char(20), tex = '\psi';
        case char(21), tex = '\tau';
        case char(22), tex = '\pi';
        case char(23), tex = '\times ';
        case char(24), tex = '\pm ';
        case char(25), tex = '\le ';
        case char(26), tex = '\ge ';
        otherwise,     tex = '';
    end
end

% =========================================================================
function s = formatStatusTex(status)
    switch upper(status)
        case 'PASS',  s = '\textcolor{green!60!black}{PASS}';
        case 'CLOSE', s = '\textcolor{orange}{CLOSE}';
        case 'FAIL',  s = '\textcolor{red}{FAIL}';
        otherwise,     s = escTex(status);
    end
end

% =========================================================================
function s = unitToTex(unit)
%UNITTOTEX Convert plain-text unit strings to LaTeX-safe format.
%   'kg*m^2'   -> 'kg$\cdot$m$^{2}$'
%   'N*m'      -> 'N$\cdot$m'
%   'rad/s^2'  -> 'rad/s$^{2}$'
%   'N*m/rad'  -> 'N$\cdot$m/rad'
%   '--'       -> '--'
%   ''         -> ''
%   '\Omega'   -> '$\Omega$' (already LaTeX, wrap in math mode)
%   '\text{mH}' -> '\text{mH}' (pass-through)
    if isempty(unit), s = ''; return; end
    s = unit;
    % Un-double backslashes from buildRptStruct (MATLAB string '\\Omega'
    % is the char sequence \ \ O m e g a; we need single \ for LaTeX output)
    s = regexprep(s, '\\\\([a-zA-Z])', '\\$1');
    % If the unit already contains LaTeX commands (backslash + letter),
    % sanitize exponents inside \text{} blocks, then pass through.
    if ~isempty(regexp(s, '\\[a-zA-Z]', 'once'))
        s = sanitizeUnitLatex(s);
        return;
    end
    % Replace * with centered dot
    s = strrep(s, '*', '$\cdot$');
    % Replace ^{N} (braces already present) with math superscript
    s = regexprep(s, '\^\{(\d+)\}', '$^{$1}$');
    % Replace ^N (bare) with math superscript
    s = regexprep(s, '\^(\d+)', '$^{$1}$');
    % Escape underscores that aren't inside $ delimiters
    s = strrep(s, '_', '\_');
end

% =========================================================================
function s = sanitizeUnitLatex(s)
%SANITIZEUNITLATEX Fix exponent patterns inside \text{} that break pdflatex.
%   \text{H^{2}}     -> \text{H}$^{2}$
%   \text{kg-m^{2}}  -> \text{kg-m}$^{2}$
%   \text{N-m/A^{2}} -> \text{N-m/A}$^{2}$
%   \text{mH}        -> \text{mH}  (no exponent, unchanged)
%   \Omega            -> $\Omega$   (wrap Greek in math mode for tabular)
%   \text{kg}\cdot\text{m}^{2} -> \text{kg}$\cdot$\text{m}$^{2}$
%
%   Strategy: fix exponents, wrap Greek symbols in math mode, fix \cdot.

    % Wrap standalone Greek/symbol commands in math mode (needed in tabular)
    % Match \Omega, \omega, \mu, \sigma, \alpha, etc. NOT inside $ or \text{}
    greekCmds = {'Omega','omega','mu','sigma','alpha','beta','gamma','delta', ...
        'epsilon','theta','lambda','pi','rho','tau','phi','psi','circ','infty'};
    for k = 1:numel(greekCmds)
        cmd = greekCmds{k};
        % Replace standalone \Cmd (not already in $...$) with $\Cmd$
        pat = ['(?<!\$)\\' cmd '(?!\w)'];
        rep = ['$\\' cmd '$'];
        s = regexprep(s, pat, rep);
    end

    % Replace \cdot{} or \cdot (outside math) with $\cdot$
    s = strrep(s, '\cdot{}', '$\cdot$');
    s = regexprep(s, '\\cdot(?!\$)', '$\\cdot$');

    % Pattern: \text{ <content_before_caret> ^ {digits} <content_after> }
    % Replace with: \text{<before>}$^{digits}$<after>  (drop empty \text{})
    s = regexprep(s, '\\text\{([^}]*?)\^(\{\d+\})([^}]*)\}', '\\text{$1}$^$2$$3');
    % Handle bare exponents: \text{...^N...}
    s = regexprep(s, '\\text\{([^}]*?)\^(\d+)([^}]*)\}', '\\text{$1}$^{$2}$$3');
    % Handle bare ^{N} outside \text
    s = regexprep(s, '(?<![\$}])(\^)\{(\d+)\}', '$^{$2}$');
    % Clean up empty \text{} artifacts
    s = strrep(s, '\text{}', '');
end

% =========================================================================
function s = unitLatexToHtml(unit)
%UNITLATEXTOHTML Convert LaTeX-formatted unit string to HTML for display.
%   '\\Omega'         -> '&#937;'
%   '\\text{H}'       -> 'H'
%   '\\text{kg}\\cdot{}\\text{m}^{2}' -> 'kg&middot;m&sup2;'
%   '\\text{rad/s}'   -> 'rad/s'
%   '\Omega'          -> '&#937;'  (single-backslash variant)
    if isempty(unit), s = ''; return; end
    s = char(unit);

    % Normalize double backslash to single for consistent processing
    s = strrep(s, '\\', '\');

    % Degree symbol: ^\circ -> ° (must come before generic ^ handling)
    s = strrep(s, '^\circ', '&#176;');

    % Greek/special symbols
    s = strrep(s, '\Omega', '&#937;');
    s = strrep(s, '\omega', '&#969;');
    s = strrep(s, '\mu', '&#956;');
    s = strrep(s, '\sigma', '&#963;');
    s = strrep(s, '\circ', '&#176;');

    % Superscripts/subscripts BEFORE \text strip (inner braces confuse [^}]*)
    s = regexprep(s, '\^\{(\d+)\}', '<sup>$1</sup>');
    s = regexprep(s, '\^(\d)', '<sup>$1</sup>');
    s = regexprep(s, '_\{([^}]*)\}', '<sub>$1</sub>');

    % Remove \text{...} wrappers, keep contents (no inner braces left)
    s = regexprep(s, '\\text\{([^}]*)\}', '$1');

    % \cdot{} or \cdot -> middot
    s = strrep(s, '\cdot{}', '&middot;');
    s = strrep(s, '\cdot', '&middot;');

    % Clean up any remaining backslashes
    s = regexprep(s, '\\[a-zA-Z]+', '');
    s = strrep(s, '\', '');

    % Trim whitespace
    s = strtrim(s);
end

% =========================================================================
function s = formatValue(v)
    if ischar(v) || isstring(v)
        s = char(v);
    elseif isnumeric(v)
        if abs(v) >= 1e4 || (abs(v) < 1e-2 && v ~= 0)
            s = sprintf('%.4e', v);
        else
            s = sprintf('%.4g', v);
        end
    else
        s = '?';
    end
end

% =========================================================================
function s = formatErrorPct(err)
%FORMATERRORPCT Format error percentage for HTML.
    if isnan(err) || isinf(err)
        s = 'N/A';
    else
        s = sprintf('%.1f%%', err);
    end
end

% =========================================================================
function s = formatErrorPctTex(err)
%FORMATERRORPCTTEX Format error percentage for LaTeX.
    if isnan(err) || isinf(err)
        s = 'N/A';
    else
        s = sprintf('%.1f\\%%', err);
    end
end

% =========================================================================
function val = safeField(s, field)
%SAFEFIELD Get struct field value, returning '' if missing.
    if isfield(s, field)
        val = s.(field);
        if isnumeric(val), val = num2str(val); end
    else
        val = '';
    end
end

% =========================================================================
function lhs = extractLhsFromTex(eqTex)
%EXTRACTLHSFROMTEX Extract LHS variable names from equations_tex for table display.
%   Turns full equations into a compact "$\dot{\lambda}_{ds}, \dot{\lambda}_{qs}, ...$" string.
%   Splits on ' \\ ' (LaTeX line break) using regexp to avoid strsplit escape issues.
    parts = regexp(eqTex, ' \\\\ ', 'split');
    vars = {};
    for k = 1:numel(parts)
        p = strtrim(parts{k});
        if isempty(p), continue; end
        eqPos = strfind(p, '=');
        if ~isempty(eqPos)
            vars{end+1} = strtrim(p(1:eqPos(1)-1)); %#ok<AGROW>
        end
    end
    if isempty(vars)
        lhs = ['$' eqTex '$'];
    else
        % Build joined string manually to avoid strjoin strescape on '\,'
        joined = vars{1};
        for k = 2:numel(vars)
            joined = [joined ',\, ' vars{k}]; %#ok<AGROW>
        end
        lhs = ['$' joined '$'];
    end
end

function lhs = extractLhsFromRaw(eqRaw)
%EXTRACTLHSFROMRAW Extract LHS variable names from raw equation string.
%   Handles both plain text ("x_dot = ...") and HTML-formatted strings
%   ("&#955;&#775;<sub>ds</sub>, ...") that lack '=' signs.
    parts = strsplit(eqRaw, ';');
    vars = {};
    for k = 1:numel(parts)
        p = strtrim(parts{k});
        if isempty(p), continue; end
        eqPos = strfind(p, '=');
        if ~isempty(eqPos)
            vars{end+1} = strtrim(p(1:eqPos(1)-1)); %#ok<AGROW>
        end
    end
    if isempty(vars)
        % If the string contains HTML entities/tags, convert to LaTeX
        if contains(eqRaw, '&#') || contains(eqRaw, '<sub>') || contains(eqRaw, '<sup>')
            lhs = htmlToLatex(eqRaw);
        else
            lhs = escTex(eqRaw);
        end
    else
        joined = strjoin(vars, ', ');
        if contains(joined, '&#') || contains(joined, '<sub>') || contains(joined, '<sup>')
            lhs = htmlToLatex(joined);
        else
            lhs = escTex(joined);
        end
    end
end

function lhs = extractLhsForHtml(eqStr)
%EXTRACTLHSFORHTML Extract LHS variable names for HTML table display.
%   Handles both LaTeX-formatted equations_tex (split on ' \\ ') and
%   raw equation strings (split on ';'). Returns HTML-safe comma-separated LHS.
    % Try LaTeX line-break split first
    parts = regexp(eqStr, ' \\\\ ', 'split');
    if numel(parts) <= 1
        % Fall back to semicolon split (raw format)
        parts = strsplit(eqStr, ';');
    end
    vars = {};
    for k = 1:numel(parts)
        p = strtrim(parts{k});
        if isempty(p), continue; end
        eqPos = strfind(p, '=');
        if ~isempty(eqPos)
            v = strtrim(p(1:eqPos(1)-1));
            % Strip LaTeX formatting for HTML display
            v = regexprep(v, '\$', '');  % remove dollar signs
            v = regexprep(v, '&(?!#)', '');   % remove LaTeX align & but preserve HTML entities (&#xxx;)
            % Derivative notations -> overdot (handle nested braces)
            v = convertFracDerivative(v);
            v = expandLatexCmd(v, '\dot', '&#775;');  % dot accent (appends after content)
            % Greek letters
            v = regexprep(v, '\\lambda', '&#955;');
            v = regexprep(v, '\\omega', '&#969;');
            v = regexprep(v, '\\sigma', '&#963;');
            v = regexprep(v, '\\alpha', '&#945;');
            v = regexprep(v, '\\beta', '&#946;');
            v = regexprep(v, '\\gamma', '&#947;');
            v = regexprep(v, '\\delta', '&#948;');
            v = regexprep(v, '\\theta', '&#952;');
            v = regexprep(v, '\\phi', '&#966;');
            v = regexprep(v, '\\psi', '&#968;');
            v = regexprep(v, '\\tau', '&#964;');
            % Remaining \frac -> (a/b)
            v = regexprep(v, '\\frac\{([^}]*)\}\{([^}]*)\}', '($1/$2)');
            % Subscripts/superscripts
            v = regexprep(v, '_\{([^}]+)\}', '<sub>$1</sub>');
            v = regexprep(v, '_([a-zA-Z0-9])', '<sub>$1</sub>');
            % Clean any remaining braces
            v = regexprep(v, '[{}]', '');
            vars{end+1} = v; %#ok<AGROW>
        end
    end
    if isempty(vars)
        lhs = eqStr;
    else
        lhs = strjoin(vars, ', ');
    end
end

function v = expandLatexCmd(v, cmd, suffix)
%EXPANDLATEXCMD Replace \cmd{content} with content+suffix, handling nested braces.
%   e.g., expandLatexCmd(v, '\dot', '&#775;') turns \dot{\lambda_{ds}} into \lambda_{ds}&#775;
    pat = [cmd '{'];
    idx = strfind(v, pat);
    while ~isempty(idx)
        startPos = idx(1);
        braceStart = startPos + length(pat);  % first char after the {
        depth = 1;
        pos = braceStart;
        while pos <= length(v) && depth > 0
            if v(pos) == '{', depth = depth + 1;
            elseif v(pos) == '}', depth = depth - 1;
            end
            pos = pos + 1;
        end
        content = v(braceStart:pos-2);  % between { and }
        v = [v(1:startPos-1) content suffix v(pos:end)];
        idx = strfind(v, pat);
    end
end

% =========================================================================
function v = convertFracDerivative(v)
%CONVERTFRACDERIVATIVE Convert \frac{d...}{dt} to \dot{...} handling nested braces.
%   Walks the string to find \frac{ and extracts the balanced first argument.
    pat = '\frac{d';
    idx = strfind(v, pat);
    while ~isempty(idx)
        startPos = idx(1);
        % Position after '\frac{d' — content starts here
        contentStart = startPos + length(pat);
        % Find matching closing brace for the first arg (already inside the open brace)
        depth = 1;
        pos = contentStart;
        while pos <= length(v) && depth > 0
            if v(pos) == '{', depth = depth + 1;
            elseif v(pos) == '}', depth = depth - 1;
            end
            pos = pos + 1;
        end
        % pos is now one past the closing } of first arg
        firstArgEnd = pos - 2;  % last char of content (before })
        innerContent = v(contentStart:firstArgEnd);
        % Check that second arg is {dt}
        remainder = v(pos:end);
        if startsWith(remainder, '{dt}')
            % Replace \frac{d<inner>}{dt} with \dot{<inner>}
            replacement = ['\dot{' innerContent '}'];
            v = [v(1:startPos-1) replacement v(pos+4:end)];
        else
            break;  % not a time derivative, stop
        end
        idx = strfind(v, pat);  % search again (positions shifted)
    end
end

% =========================================================================
function src = cleanSourceRef(raw)
%CLEANSOURCEREF Strip parenthetical block-path details from source references.
%   "Fig 6 (lamdaDS/QS/DR/QR blocks)" -> "Fig 6"
%   "Table 2 (row 3)" -> "Table 2"
%   But preserves equation number parentheses: "Eq (1)-(4)" stays as-is.
    src = strtrim(raw);
    % Only strip a trailing parenthetical that starts with a letter (descriptive text)
    % e.g., "(lamdaDS/QS blocks)" or "(row 3)" but NOT "(1)-(4)"
    src = regexprep(src, '\s*\([A-Za-z].*\)\s*$', '');
    if isempty(src)
        src = raw;
    end
end

function [fname, fdesc] = splitFileEntry(fstr)
%SPLITFILEENTRY Split 'filename -- description' or 'filename — description'.
%   Accepts: ' -- ', ' — ' (em-dash), or first ' - ' as delimiter.
    fname = fstr;
    fdesc = '';
    % Try em-dash first
    pos = strfind(fstr, [' ' char(8212) ' ']);  % ' — '
    if ~isempty(pos)
        fname = strtrim(fstr(1:pos(1)-1));
        fdesc = strtrim(fstr(pos(1)+3:end));
        return;
    end
    % Try double-hyphen ' -- '
    pos = strfind(fstr, ' -- ');
    if ~isempty(pos)
        fname = strtrim(fstr(1:pos(1)-1));
        fdesc = strtrim(fstr(pos(1)+4:end));
        return;
    end
    % Try single ' - ' (only first occurrence)
    pos = strfind(fstr, ' - ');
    if ~isempty(pos)
        fname = strtrim(fstr(1:pos(1)-1));
        fdesc = strtrim(fstr(pos(1)+3:end));
    end
end

% =========================================================================
function validateEquationCounts(rpt)
%VALIDATEEQUATIONCOUNTS Warn if Section 2 equation counts don't match table.
%   Compares the number of equations in each equations_latex subsection
%   against report_eq_ref in model_structure. Mismatches indicate the LLM
%   overrode equations in wrong order or count.
    if ~isfield(rpt, 'model_structure') || isempty(rpt.model_structure)
        return;
    end
    if ~isfield(rpt, 'equations_latex') || isempty(rpt.equations_latex)
        return;
    end
    if ~isfield(rpt.model_structure, 'report_eq_ref')
        return;
    end

    nSections = numel(rpt.equations_latex);
    nStructs = numel(rpt.model_structure);

    % Count equations per latex section (number of \\ plus 1 inside align)
    for i = 1:min(nSections, nStructs)
        sec = rpt.equations_latex{i};
        % Count lines between \begin{align} and \end{align}
        alignMatch = regexp(sec, '\\begin\{align\}(.*?)\\end\{align\}', 'tokens', 'once');
        if isempty(alignMatch), continue; end
        alignBody = alignMatch{1};
        nEqs = numel(regexp(alignBody, '\\\\')) + 1;

        % Parse expected count from report_eq_ref like "(1)-(3)" or "(4)"
        ref = rpt.model_structure(i).report_eq_ref;
        nums = regexp(ref, '\((\d+)\)', 'tokens');
        if numel(nums) == 2
            expectedN = str2double(nums{2}{1}) - str2double(nums{1}{1}) + 1;
        elseif numel(nums) == 1
            expectedN = 1;
        else
            continue;
        end

        if nEqs ~= expectedN
            warning('generateReport:eqCountMismatch', ...
                'Section 2.%d (%s): %d equations in LaTeX, but table says %s (%d expected). Numbering will be inconsistent.', ...
                i, rpt.model_structure(i).name, nEqs, ref, expectedN);
        end
    end

    if nSections ~= nStructs
        warning('generateReport:eqSectionMismatch', ...
            'equations_latex has %d sections but model_structure has %d subsystems.', ...
            nSections, nStructs);
    end
end
