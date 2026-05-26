function htmlFile = fillReport(outputDir, rpt)
%FILLREPORT Generate a narrative-quality HTML report from structured data.
%   htmlFile = fillReport(outputDir, rpt)
%
%   Unlike generateReport (generic template), fillReport produces a report
%   structured like a professional engineering document with:
%   - Narrative flow (Introduction, System Overview, Subsystems, Validation)
%   - Paper figure comparisons with tables
%   - Equations shown with parameters and sources
%   - PASS/CLOSE/FAIL scoring
%
%   rpt struct fields:
%     .title          — report title (e.g., '3-DOF Ship Maneuvering Model')
%     .author         — author line (default: 'xToSimV2 Pipeline')
%     .source         — source citation (author, year, title, institution)
%     .date           — date string (default: now)
%     .start_time     — (optional) skill session start (e.g., '2026-05-25 14:28:03')
%     .end_time       — (optional) auto-filled if missing (report generation time)
%     .duration       — (optional) total skill session time (e.g., '8m 12s')
%     .build_time     — (optional) executePlan build time (e.g., '3m 47s')
%     .solver         — solver name (e.g., 'ode15s')
%
%     .introduction   — 1-3 sentence intro paragraph (char)
%
%     .subsystems     — struct array, each with:
%         .name       — subsystem name (e.g., 'Propulsion Dynamics')
%         .eq_ref     — equation reference (e.g., 'Eq 10a-b')
%         .equations  — cell array of equation HTML strings (using <div class="eq">)
%         .parameters — struct array: .name, .value, .source
%         .notes      — optional char (e.g., eigenvalues, sign conventions)
%
%     .signal_flow    — char describing signal flow (rendered as <p>)
%
%     .interconnections — struct array: .source, .signal, .destination, .notes
%
%     .sim_setup      — struct: .solver, .duration, .initial_conditions (cell), .notes
%
%     .tests          — struct array, each with:
%         .name       — test name (e.g., 'Straight-Line Test')
%         .description — 1-sentence description
%         .results    — cell array of result bullet strings (HTML allowed)
%         .figure     — filename in figures/ dir (e.g., 'straight_line.png')
%         .caption    — figure caption
%         .comparison — (optional) struct array: .metric, .paper, .simulated, .match
%
%     .ambiguities    — cell array of strings (rendered as <ol>)
%
%     .model_figure   — filename of top-level model screenshot (in figures/)
%
%     .files          — cell array of file descriptions (e.g., 'model.slx -- main model')
%
%   Optional advanced sections (opt-in — section appears only if field exists):
%
%     .parameter_provenance — struct array, each with:
%         .name       — parameter name (e.g., 'T1')
%         .value      — value string (e.g., '107.3')
%         .unit       — unit string (e.g., 's')
%         .formula    — how value was derived (e.g., 'T1_prime * L/U0')
%         .source_line — exact source reference (e.g., 'HYDROGEN.M line 42')
%
%     .subsystem_validation — struct array (Phase 7b open-loop results), each with:
%         .subsystem  — subsystem name
%         .test       — test description
%         .expected   — expected value/behavior
%         .result     — actual value/behavior
%         .status     — 'PASS', 'CLOSE', or 'FAIL'
%         .figure     — (optional) filename in figures/
%
%     .sensitivity    — struct array (from sensitivityAnalysis), each with:
%         .param      — parameter name
%         .baseline   — baseline metric value
%         .plus       — metric with +delta
%         .minus      — metric with -delta
%         .sensitivity — normalized sensitivity
%         .sensitive  — true/false flag
%
%     .sensitivity_meta — struct (metadata for sensitivity section):
%         .metric_name — what was measured (e.g., 'Settling time')
%         .delta       — perturbation fraction (e.g., 0.10)
%         .figure      — (optional) tornado chart filename
%
%     .overview_image  — (optional) struct with:
%         .file       — filename in figures/ (e.g., 'cartoon_system.png')
%         .caption    — caption text (e.g., 'Variable-speed wind turbine')
%
%     .schematic      — (optional) struct with:
%         .file       — filename in figures/ (e.g., 'schematic_system.png')
%         .caption    — caption text (e.g., 'Free body diagram / signal flow')
%
%   Outputs:
%     htmlFile — path to written report.html

if nargin < 2, error('fillReport requires outputDir and rpt struct'); end
if ~isfolder(outputDir), mkdir(outputDir); end
if ~isfield(rpt, 'date'), rpt.date = datestr(now, 'yyyy-mm-dd HH:MM'); end %#ok<TNOW1,DATST>
if ~isfield(rpt, 'author'), rpt.author = 'xToSimV2 Pipeline'; end
% Auto-fill end_time if not provided (captures report generation timestamp)
if ~isfield(rpt, 'end_time') || isempty(rpt.end_time)
    rpt.end_time = datestr(now, 'yyyy-mm-dd HH:MM:SS'); %#ok<TNOW1,DATST>
end

figDir = fullfile(outputDir, 'figures');

% Normalize image paths — strip leading 'figures/' if caller already included it.
% fillReport always prepends 'figures/' in <img src>, so double-prefix is a common bug.
rpt = normalizeFigurePaths(rpt);

% Build HTML
html = {};
html{end+1} = '<!DOCTYPE html>';
html{end+1} = '<html><head>';
html{end+1} = '<meta charset="utf-8">';
html{end+1} = sprintf('<title>%s</title>', esc(rpt.title));
html{end+1} = '<style>';
html{end+1} = cssBlock();
html{end+1} = '</style></head><body>';
html{end+1} = '';

% Title and metadata
html{end+1} = sprintf('<h1>%s</h1>', esc(rpt.title));
html{end+1} = sprintf('<p><em>Built from: %s</em></p>', esc(rpt.source));
html{end+1} = sprintf('<p><em>Author: %s</em></p>', esc(rpt.author));

% Timing metadata line: "Generated: <date> | Session: <duration> | Build: <build_time>"
timeParts = {sprintf('Generated: %s', esc(rpt.date))};
if isfield(rpt, 'start_time') && ~isempty(rpt.start_time)
    timeParts{end+1} = sprintf('Started: %s', esc(rpt.start_time));
end
if isfield(rpt, 'duration') && ~isempty(rpt.duration)
    timeParts{end+1} = sprintf('Session: %s', esc(rpt.duration));
end
if isfield(rpt, 'build_time') && ~isempty(rpt.build_time)
    timeParts{end+1} = sprintf('Build: %s', esc(rpt.build_time));
end
html{end+1} = sprintf('<p><em>%s</em></p>', strjoin(timeParts, ' &nbsp;|&nbsp; '));
html{end+1} = '';

% Overview image (cartoon/illustration) — before section numbering starts
if isfield(rpt, 'overview_image') && ~isempty(rpt.overview_image)
    html{end+1} = '<div style="text-align:center; margin: 20px 0;">';
    html{end+1} = sprintf('<img src="figures/%s" alt="System Overview" style="max-width:70%%;">', esc(rpt.overview_image.file));
    if isfield(rpt.overview_image, 'caption') && ~isempty(rpt.overview_image.caption)
        html{end+1} = sprintf('<p><em>%s</em></p>', rpt.overview_image.caption);
    end
    html{end+1} = '</div>';
    html{end+1} = '';
end

% Dynamic section counter (sections are numbered sequentially)
secNum = 0;

% Section: Introduction
secNum = secNum + 1;
html{end+1} = sprintf('<h2>%d. Introduction</h2>', secNum);
html{end+1} = sprintf('<p>%s</p>', rpt.introduction);
html{end+1} = '';

% Schematic / FBD (after introduction, before System Overview)
if isfield(rpt, 'schematic') && ~isempty(rpt.schematic)
    html{end+1} = '<h3>System Schematic</h3>';
    html{end+1} = sprintf('<img src="figures/%s" alt="System Schematic">', esc(rpt.schematic.file));
    if isfield(rpt.schematic, 'caption') && ~isempty(rpt.schematic.caption)
        html{end+1} = sprintf('<p><em>%s</em></p>', rpt.schematic.caption);
    end
    html{end+1} = '';
end

% Section: System Overview
secNum = secNum + 1;
html{end+1} = sprintf('<h2>%d. System Overview</h2>', secNum);
if isfield(rpt, 'model_structure') && ~isempty(rpt.model_structure)
    ms = rpt.model_structure;
    html{end+1} = sprintf('<p>The hierarchical model contains %d subsystems:</p>', numel(ms));
    html{end+1} = '<table>';
    html{end+1} = '<tr><th>Subsystem</th><th>Physical Domain</th><th>Paper Eq.</th><th>Report Eq.</th></tr>';
    for i = 1:numel(ms)
        paperRef = '';
        if isfield(ms, 'source') && ~isempty(ms(i).source)
            paperRef = ms(i).source;
        end
        reportRef = '';
        if isfield(ms, 'report_eq_ref') && ~isempty(ms(i).report_eq_ref)
            reportRef = ms(i).report_eq_ref;
        end
        domain = '';
        if isfield(ms, 'domain') && ~isempty(ms(i).domain)
            domain = ms(i).domain;
        end
        html{end+1} = sprintf('<tr><td><b>%s</b></td><td>%s</td><td>%s</td><td>%s</td></tr>', ...
            esc(ms(i).name), esc(domain), esc(paperRef), esc(reportRef));
    end
    html{end+1} = '</table>';
elseif isfield(rpt, 'subsystems') && ~isempty(rpt.subsystems)
    % Fallback: use subsystems if model_structure not available
    % Auto-detect available columns from struct fields
    subs = rpt.subsystems;
    hasBuilder = isfield(subs, 'builder') && any(~cellfun(@isempty, {subs.builder}));
    hasDescription = isfield(subs, 'description') && any(~cellfun(@isempty, {subs.description}));
    html{end+1} = sprintf('<p>The hierarchical model contains %d subsystems:</p>', numel(subs));
    html{end+1} = '<table>';
    hdr = '<tr><th>Subsystem</th>';
    if hasDescription, hdr = [hdr '<th>Description</th>']; end
    if hasBuilder, hdr = [hdr '<th>Builder</th>']; end
    hdr = [hdr '<th>Paper Eq.</th></tr>'];
    html{end+1} = hdr;
    for i = 1:numel(subs)
        ss = subs(i);
        row = sprintf('<tr><td><b>%s</b></td>', esc(ss.name));
        if hasDescription
            desc = '';
            if isfield(ss,'description') && ~isempty(ss.description), desc = ss.description; end
            row = [row sprintf('<td>%s</td>', esc(desc))];
        end
        if hasBuilder
            bld = '';
            if isfield(ss,'builder') && ~isempty(ss.builder), bld = ss.builder; end
            row = [row sprintf('<td>%s</td>', esc(bld))];
        end
        row = [row sprintf('<td>%s</td></tr>', esc(ss.eq_ref))];
        html{end+1} = row;
    end
    html{end+1} = '</table>';
end
if isfield(rpt, 'signal_flow') && ~isempty(rpt.signal_flow)
    html{end+1} = sprintf('<p><b>Signal flow:</b> %s</p>', rpt.signal_flow);
end
html{end+1} = '';

% Section: Subsystem Descriptions
secNum = secNum + 1;
secNumSubsystems = secNum;
html{end+1} = sprintf('<h2>%d. Subsystem Descriptions</h2>', secNum);
eqCounter = 0; % Running equation number across all subsystems
if isfield(rpt, 'subsystems')
    for i = 1:numel(rpt.subsystems)
        ss = rpt.subsystems(i);
        html{end+1} = sprintf('<h3>%d.%d %s (%s)</h3>', secNumSubsystems, i, esc(ss.name), esc(ss.eq_ref));

        % Equations (auto-convert LaTeX to HTML, numbered sequentially)
        if isfield(ss, 'equations') && ~isempty(ss.equations)
            eqs = ss.equations;
            if ischar(eqs), eqs = {eqs}; end
            for j = 1:numel(eqs)
                eqCounter = eqCounter + 1;
                eq = eqs{j};
                % If equation contains LaTeX commands, convert to HTML
                if contains(eq, '\')
                    eq = latexToHtml(eq);
                end
                html{end+1} = sprintf('<div class="eq-numbered"><span class="eq-body">%s</span><span class="eq-num">(%d)</span></div>', eq, eqCounter);
            end
        end

        % Parameters table (auto-detect columns: unit, formula, source)
        if isfield(ss, 'parameters') && ~isempty(ss.parameters)
            params = ss.parameters;
            hasFormula = isfield(params, 'formula') && any(~cellfun(@isempty, {params.formula}));
            hasUnit = isfield(params, 'unit') && any(~cellfun(@isempty, {params.unit}));
            hasSource = isfield(params, 'source');

            % Build header
            hdr = '<tr><th>Parameter</th>';
            if hasFormula, hdr = [hdr '<th>Formula</th>']; end
            hdr = [hdr '<th>Value</th>'];
            if hasUnit, hdr = [hdr '<th>Unit</th>']; end
            if hasSource, hdr = [hdr '<th>Source</th>']; end
            hdr = [hdr '</tr>'];
            html{end+1} = ['<table>' hdr];

            for j = 1:numel(params)
                row = sprintf('<tr><td>%s</td>', esc(params(j).name));
                if hasFormula
                    formula = '';
                    if isfield(params(j), 'formula') && ~isempty(params(j).formula)
                        formula = params(j).formula;
                    end
                    row = [row sprintf('<td>%s</td>', formula)];
                end
                row = [row sprintf('<td>%s</td>', esc(params(j).value))];
                if hasUnit
                    unit = '';
                    if isfield(params(j), 'unit') && ~isempty(params(j).unit)
                        unit = params(j).unit;
                    end
                    row = [row sprintf('<td>%s</td>', esc(unit))];
                end
                if hasSource
                    row = [row sprintf('<td>%s</td>', esc(params(j).source))];
                end
                row = [row '</tr>'];
                html{end+1} = row;
            end
            html{end+1} = '</table>';
        end

        % Notes
        if isfield(ss, 'notes') && ~isempty(ss.notes)
            html{end+1} = sprintf('<p>%s</p>', ss.notes);
        end
        html{end+1} = '';
    end
end

% Section: Interconnections
secNum = secNum + 1;
html{end+1} = sprintf('<h2>%d. Interconnections</h2>', secNum);
if isfield(rpt, 'interconnections') && ~isempty(rpt.interconnections)
    html{end+1} = '<table><tr><th>Source</th><th>Signal</th><th>Destination</th><th>Notes</th></tr>';
    for i = 1:numel(rpt.interconnections)
        ic = rpt.interconnections(i);
        html{end+1} = sprintf('<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>', ...
            esc(ic.source), esc(ic.signal), esc(ic.destination), esc(ic.notes));
    end
    html{end+1} = '</table>';
end
html{end+1} = '';

% Section: Simulation Setup
secNum = secNum + 1;
html{end+1} = sprintf('<h2>%d. Simulation Setup</h2>', secNum);
if isfield(rpt, 'sim_setup')
    ss = rpt.sim_setup;
    html{end+1} = '<ul>';
    if isfield(ss, 'solver'), html{end+1} = sprintf('<li>Solver: %s</li>', esc(ss.solver)); end
    if isfield(ss, 'duration'), html{end+1} = sprintf('<li>Duration: %s</li>', esc(ss.duration)); end
    if isfield(ss, 'initial_conditions')
        ics = ss.initial_conditions;
        if ischar(ics), ics = {ics}; end
        html{end+1} = sprintf('<li>Initial conditions: %s</li>', strjoin(ics, ', '));
    end
    if isfield(ss, 'notes'), html{end+1} = sprintf('<li>%s</li>', esc(ss.notes)); end
    html{end+1} = '</ul>';
end
html{end+1} = '';

% === OPTIONAL SECTION: Parameter Provenance ===
if isfield(rpt, 'parameter_provenance') && ~isempty(rpt.parameter_provenance)
    secNum = secNum + 1;
    html{end+1} = sprintf('<h2>%d. Parameter Provenance</h2>', secNum);
    html{end+1} = '<p>Traceability of all model parameters to their source.</p>';
    html{end+1} = '<table>';
    html{end+1} = '<tr><th>Parameter</th><th>Value</th><th>Unit</th><th>Formula</th><th>Source</th></tr>';
    prov = rpt.parameter_provenance;
    for i = 1:numel(prov)
        formula = '';
        if isfield(prov(i), 'formula') && ~isempty(prov(i).formula)
            formula = prov(i).formula;
        end
        unit = '';
        if isfield(prov(i), 'unit') && ~isempty(prov(i).unit)
            unit = prov(i).unit;
        end
        html{end+1} = sprintf('<tr><td><code>%s</code></td><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>', ...
            esc(prov(i).name), esc(prov(i).value), esc(unit), esc(formula), esc(prov(i).source_line));
    end
    html{end+1} = '</table>';
    html{end+1} = '';
end

% === OPTIONAL SECTION: Subsystem Validation (Phase 7b) ===
if isfield(rpt, 'subsystem_validation') && ~isempty(rpt.subsystem_validation)
    secNum = secNum + 1;
    html{end+1} = sprintf('<h2>%d. Subsystem Validation (Open-Loop)</h2>', secNum);
    html{end+1} = '<p>Per-subsystem physics verification before control loop closure.</p>';
    html{end+1} = '<table>';
    html{end+1} = '<tr><th>Subsystem</th><th>Test</th><th>Expected</th><th>Result</th><th>Status</th></tr>';
    sv = rpt.subsystem_validation;
    for i = 1:numel(sv)
        statusClass = lower(sv(i).status);
        html{end+1} = sprintf('<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td><span class="%s">%s</span></td></tr>', ...
            esc(sv(i).subsystem), esc(sv(i).test), esc(sv(i).expected), ...
            esc(sv(i).result), statusClass, esc(sv(i).status));
    end
    html{end+1} = '</table>';
    % Optional subsystem validation figures
    for i = 1:numel(sv)
        if isfield(sv(i), 'figure') && ~isempty(sv(i).figure)
            html{end+1} = sprintf('<img src="figures/%s" alt="%s validation">', ...
                esc(sv(i).figure), esc(sv(i).subsystem));
        end
    end
    html{end+1} = '';
end

% === OPTIONAL SECTION: Sensitivity Analysis ===
if isfield(rpt, 'sensitivity') && ~isempty(rpt.sensitivity)
    secNum = secNum + 1;
    html{end+1} = sprintf('<h2>%d. Sensitivity Analysis</h2>', secNum);
    % Metadata
    if isfield(rpt, 'sensitivity_meta') && ~isempty(rpt.sensitivity_meta)
        sm = rpt.sensitivity_meta;
        metricName = 'metric';
        if isfield(sm, 'metric_name'), metricName = sm.metric_name; end
        delta = 10;
        if isfield(sm, 'delta'), delta = sm.delta * 100; end
        html{end+1} = sprintf('<p>Each parameter perturbed &plusmn;%.0f%%. Metric: <b>%s</b>.</p>', delta, esc(metricName));
    else
        html{end+1} = '<p>Parameter sensitivity to key metric.</p>';
    end
    html{end+1} = '<table>';
    html{end+1} = '<tr><th>Parameter</th><th>Baseline</th><th>+&Delta;</th><th>&minus;&Delta;</th><th>Sensitivity</th><th>Flag</th></tr>';
    sens = rpt.sensitivity;
    for i = 1:numel(sens)
        flag = '';
        if isfield(sens(i), 'sensitive') && sens(i).sensitive
            flag = '<span class="fail">HIGH</span>';
        end
        html{end+1} = sprintf('<tr><td><code>%s</code></td><td>%.4g</td><td>%.4g</td><td>%.4g</td><td>%.3f</td><td>%s</td></tr>', ...
            esc(sens(i).param), sens(i).baseline, sens(i).plus, sens(i).minus, sens(i).sensitivity, flag);
    end
    html{end+1} = '</table>';
    % Optional tornado figure
    if isfield(rpt, 'sensitivity_meta') && isfield(rpt.sensitivity_meta, 'figure') && ~isempty(rpt.sensitivity_meta.figure)
        html{end+1} = sprintf('<img src="figures/%s" alt="Sensitivity tornado chart">', esc(rpt.sensitivity_meta.figure));
        html{end+1} = '<p><em>Tornado chart: parameter influence on metric.</em></p>';
    end
    html{end+1} = '';
end

% Section: Validation Results
secNum = secNum + 1;
secNumValidation = secNum;
html{end+1} = sprintf('<h2>%d. Validation Results</h2>', secNum);
if isfield(rpt, 'tests') && ~isempty(rpt.tests)
    for i = 1:numel(rpt.tests)
        t = rpt.tests(i);
        html{end+1} = sprintf('<h3>%d.%d %s</h3>', secNumValidation, i, esc(t.name));

        % Description
        if isfield(t, 'description') && ~isempty(t.description)
            html{end+1} = sprintf('<p>%s</p>', t.description);
        end

        % Results bullets
        if isfield(t, 'results') && ~isempty(t.results)
            results = t.results;
            if ischar(results), results = {results}; end
            html{end+1} = '<ul>';
            for j = 1:numel(results)
                html{end+1} = sprintf('<li>%s</li>', results{j});
            end
            html{end+1} = '</ul>';
        end

        % Comparison table (paper vs simulation)
        if isfield(t, 'comparison') && ~isempty(t.comparison)
            html{end+1} = '<table>';
            html{end+1} = '<tr><th>Metric</th><th>Paper</th><th>Simulation</th><th>Match</th></tr>';
            comp = t.comparison;
            for j = 1:numel(comp)
                % Color-code match field
                matchStr = esc(comp(j).match);
                if contains(lower(comp(j).match), 'yes') || contains(lower(comp(j).match), 'pass') || contains(lower(comp(j).match), 'exact')
                    matchStr = sprintf('<span class="pass">%s</span>', matchStr);
                elseif contains(lower(comp(j).match), 'close') || contains(lower(comp(j).match), 'slow')
                    matchStr = sprintf('<span class="close">%s</span>', matchStr);
                elseif contains(lower(comp(j).match), 'fail') || contains(lower(comp(j).match), 'no')
                    matchStr = sprintf('<span class="fail">%s</span>', matchStr);
                end
                html{end+1} = sprintf('<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>', ...
                    esc(comp(j).metric), esc(comp(j).paper), esc(comp(j).simulated), matchStr);
            end
            html{end+1} = '</table>';
        end

        % Qualitative assessment
        if isfield(t, 'qualitative') && ~isempty(t.qualitative)
            qual = t.qualitative;
            if ischar(qual), qual = {qual}; end
            html{end+1} = '<p><b>Qualitative behavior:</b></p>';
            html{end+1} = '<ul>';
            for j = 1:numel(qual)
                html{end+1} = sprintf('<li>%s</li>', qual{j});
            end
            html{end+1} = '</ul>';
        end

        % Discrepancy explanation
        if isfield(t, 'discrepancy') && ~isempty(t.discrepancy)
            html{end+1} = sprintf('<p><b>Discrepancies:</b> %s</p>', t.discrepancy);
        end

        % Figures (supports single .figure string OR .figures cell array)
        if isfield(t, 'figures') && ~isempty(t.figures)
            % Multiple figures per test
            figs = t.figures;
            if ischar(figs), figs = {figs}; end
            captions = {};
            if isfield(t, 'captions') && ~isempty(t.captions)
                captions = t.captions;
                if ischar(captions), captions = {captions}; end
            end
            for fi = 1:numel(figs)
                html{end+1} = sprintf('<img src="figures/%s" alt="%s">', esc(figs{fi}), esc(t.name));
                if fi <= numel(captions)
                    html{end+1} = sprintf('<p><em>%s</em></p>', captions{fi});
                end
            end
        elseif isfield(t, 'figure') && ~isempty(t.figure)
            figPath = t.figure;
            html{end+1} = sprintf('<img src="figures/%s" alt="%s">', esc(figPath), esc(t.name));
            if isfield(t, 'caption') && ~isempty(t.caption)
                html{end+1} = sprintf('<p><em>%s</em></p>', t.caption);
            end
        end
        html{end+1} = '';
    end
end

% Section: Ambiguities and Decisions
secNum = secNum + 1;
html{end+1} = sprintf('<h2>%d. Ambiguities and Decisions</h2>', secNum);
if isfield(rpt, 'ambiguities') && ~isempty(rpt.ambiguities)
    amb = rpt.ambiguities;
    if ischar(amb), amb = {amb}; end
    html{end+1} = '<ol>';
    for i = 1:numel(amb)
        html{end+1} = sprintf('<li>%s</li>', amb{i});
    end
    html{end+1} = '</ol>';
end
html{end+1} = '';

% Section: Model Architecture
secNum = secNum + 1;
html{end+1} = sprintf('<h2>%d. Model Architecture</h2>', secNum);
if isfield(rpt, 'model_figure') && ~isempty(rpt.model_figure)
    html{end+1} = sprintf('<img src="figures/%s" alt="Top-level model">', esc(rpt.model_figure));
    html{end+1} = '<p><em>Top-level Simulink model.</em></p>';
end
html{end+1} = '';

% Section: Model Files
secNum = secNum + 1;
html{end+1} = sprintf('<h2>%d. Model Files</h2>', secNum);
if isfield(rpt, 'files') && ~isempty(rpt.files)
    files = rpt.files;
    if ischar(files), files = {files}; end
    html{end+1} = '<ul>';
    for i = 1:numel(files)
        parts = strsplit(files{i}, ' -- ');
        if numel(parts) >= 2
            html{end+1} = sprintf('<li><code>%s</code> &mdash; %s</li>', esc(parts{1}), esc(strjoin(parts(2:end), ' -- ')));
        else
            html{end+1} = sprintf('<li><code>%s</code></li>', esc(files{i}));
        end
    end
    html{end+1} = '</ul>';
end
html{end+1} = '';

% Close
html{end+1} = '</body></html>';

% Write file
htmlStr = strjoin(html, newline);
htmlFile = fullfile(outputDir, 'report.html');
fid = fopen(htmlFile, 'w', 'n', 'UTF-8');
fwrite(fid, htmlStr, 'char');
fclose(fid);
fprintf('fillReport: wrote %s (%d chars)\n', htmlFile, numel(htmlStr));

end

% =========================================================================
function s = esc(str)
%ESC HTML-escape a string (minimal: &, <, >)
if ~ischar(str) && ~isstring(str)
    s = num2str(str);
    return;
end
s = char(str);
s = strrep(s, '&', '&amp;');
s = strrep(s, '<', '&lt;');
s = strrep(s, '>', '&gt;');
end

% =========================================================================
function html = latexToHtml(tex)
%LATEXTOHTML Convert LaTeX math string to readable HTML using entities.
%   Handles Greek letters, dots, subscripts, superscripts, and common math.

html = tex;

% \dot{x} -> x&#775; (combining dot above, placed after the content)
html = regexprep(html, '\\dot\{([^}]+)\}', '$1&#775;');

% \ddot{x} -> x&#776; (combining diaeresis = double dot)
html = regexprep(html, '\\ddot\{([^}]+)\}', '$1&#776;');

% \hat{x} -> x&#770;
html = regexprep(html, '\\hat\{([^}]+)\}', '$1&#770;');

% \bar{x} -> x&#772;
html = regexprep(html, '\\bar\{([^}]+)\}', '$1&#772;');

% \frac{a}{b} -> (a)/(b)
html = regexprep(html, '\\frac\{([^}]+)\}\{([^}]+)\}', '($1)/($2)');

% \sqrt{x} -> &radic;(x)
html = regexprep(html, '\\sqrt\{([^}]+)\}', '&radic;($1)');

% Greek letters (common ones)
greeks = {'alpha','beta','gamma','delta','epsilon','zeta','eta','theta',...
           'iota','kappa','lambda','mu','nu','xi','pi','rho','sigma',...
           'tau','upsilon','phi','chi','psi','omega',...
           'Alpha','Beta','Gamma','Delta','Epsilon','Zeta','Eta','Theta',...
           'Iota','Kappa','Lambda','Mu','Nu','Xi','Pi','Rho','Sigma',...
           'Tau','Upsilon','Phi','Chi','Psi','Omega'};
for i = 1:numel(greeks)
    g = greeks{i};
    html = strrep(html, ['\' g], ['&' g ';']);
end

% Subscripts: _{...} -> <sub>...</sub>
html = regexprep(html, '_\{([^}]+)\}', '<sub>$1</sub>');
% Single-char subscript: _x -> <sub>x</sub> (only if not already handled)
html = regexprep(html, '_([a-zA-Z0-9])', '<sub>$1</sub>');

% Superscripts: ^{...} -> <sup>...</sup>
html = regexprep(html, '\^\{([^}]+)\}', '<sup>$1</sup>');
% Single-char superscript: ^x -> <sup>x</sup>
html = regexprep(html, '\^([a-zA-Z0-9])', '<sup>$1</sup>');

% \cdot -> &middot;
html = strrep(html, '\cdot', '&middot;');

% \times -> &times;
html = strrep(html, '\times', '&times;');

% \pm -> &plusmn;
html = strrep(html, '\pm', '&plusmn;');

% \leq, \geq, \neq
html = strrep(html, '\leq', '&le;');
html = strrep(html, '\geq', '&ge;');
html = strrep(html, '\neq', '&ne;');

% \infty -> &infin;
html = strrep(html, '\infty', '&infin;');

% \partial -> &part;
html = strrep(html, '\partial', '&part;');

% Remaining backslash commands that weren't caught — strip the backslash
html = regexprep(html, '\\([a-zA-Z]+)', '$1');

end

% =========================================================================
function css = cssBlock()
%CSSBLOCK Return the CSS for the report
css = [...
    'body { font-family: Georgia, serif; max-width: 900px; margin: 40px auto; padding: 20px; line-height: 1.6; }' newline ...
    'h1 { border-bottom: 2px solid #333; padding-bottom: 10px; }' newline ...
    'h2 { color: #2c3e50; margin-top: 30px; }' newline ...
    'h3 { color: #34495e; }' newline ...
    'table { border-collapse: collapse; margin: 15px 0; }' newline ...
    'th, td { border: 1px solid #ddd; padding: 8px 12px; text-align: left; }' newline ...
    'th { background: #f5f5f5; }' newline ...
    'img { max-width: 100%; border: 1px solid #ddd; margin: 10px 0; }' newline ...
    '.eq { font-family: "Cambria Math", serif; font-size: 1.1em; margin: 10px 20px; }' newline ...
    '.eq-numbered { display: flex; align-items: center; background: #fafafa; padding: 8px 15px; border: 1px solid #eee; margin: 6px 0; font-family: "Cambria Math", serif; font-size: 1.1em; }' newline ...
    '.eq-numbered .eq-body { flex: 1; }' newline ...
    '.eq-numbered .eq-num { color: #666; font-size: 0.9em; margin-left: 15px; white-space: nowrap; }' newline ...
    'code { background: #f0f0f0; padding: 2px 6px; }' newline ...
    '.note { background: #fff3cd; border-left: 4px solid #ffc107; padding: 10px 15px; margin: 10px 0; }' newline ...
    '.pass { color: #28a745; font-weight: bold; }' newline ...
    '.close { color: #ffc107; font-weight: bold; }' newline ...
    '.fail { color: #dc3545; font-weight: bold; }' newline];
end

% =========================================================================
function rpt = normalizeFigurePaths(rpt)
%NORMALIZEFIGUREPATHS Strip leading 'figures/' from image paths in rpt struct.
%   fillReport always prepends 'figures/' when writing <img src>, so if the
%   caller already included 'figures/' in the filename, the result would be
%   'figures/figures/file.png'. This strips the prefix from all known fields.

    rpt = stripField(rpt, 'model_figure');
    if isfield(rpt, 'overview_image') && isstruct(rpt.overview_image)
        rpt.overview_image = stripField(rpt.overview_image, 'file');
    end
    if isfield(rpt, 'schematic') && isstruct(rpt.schematic)
        rpt.schematic = stripField(rpt.schematic, 'file');
    end
    if isfield(rpt, 'tests')
        for i = 1:numel(rpt.tests)
            rpt.tests(i) = stripField(rpt.tests(i), 'figure');
            if isfield(rpt.tests(i), 'figures') && ~isempty(rpt.tests(i).figures)
                figs = rpt.tests(i).figures;
                if ischar(figs), figs = {figs}; end
                for fi = 1:numel(figs)
                    figs{fi} = stripFigPrefix(figs{fi});
                end
                rpt.tests(i).figures = figs;
            end
        end
    end
    if isfield(rpt, 'subsystem_validation')
        for i = 1:numel(rpt.subsystem_validation)
            rpt.subsystem_validation(i) = stripField(rpt.subsystem_validation(i), 'figure');
        end
    end
    if isfield(rpt, 'sensitivity_meta') && isstruct(rpt.sensitivity_meta)
        rpt.sensitivity_meta = stripField(rpt.sensitivity_meta, 'figure');
    end
end

function s = stripField(s, fieldName)
    if isfield(s, fieldName) && ~isempty(s.(fieldName)) && ischar(s.(fieldName))
        s.(fieldName) = stripFigPrefix(s.(fieldName));
    end
end

function f = stripFigPrefix(f)
    if startsWith(f, 'figures/') || startsWith(f, 'figures\')
        f = f(9:end);
    end
end
