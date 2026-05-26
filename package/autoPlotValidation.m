function figFiles = autoPlotValidation(mdl, simOut, spec, figDir)
%AUTOPLOTVALIDATION Generate validation figures from simulation output.
%   figFiles = autoPlotValidation(mdl, simOut, spec, figDir)
%
%   Domain-agnostic plotting: reads signal groupings from spec.physical_subsystems
%   and generates one figure per subsystem. Falls back to plotting all logsout
%   signals if no subsystems are defined.
%
%   mdl — name of the Simulink model
%   simOut    — Simulink.SimulationOutput from sim()
%   spec      — spec struct with fields:
%               .physical_subsystems — struct array with .name, .outports, .paper_figure
%               .inputs (optional) — struct array with .name
%               .simulation (optional) — struct with .load_step_time, .load_step_value
%   figDir    — output directory for PNG files
%
%   Generates one figure per physical subsystem (signals overlaid or subplotted),
%   plus an optional inputs figure. Returns cell array of saved file paths.

    figFiles = {};

    % Create output directory if needed
    if ~isfolder(figDir)
        mkdir(figDir);
    end

    % Extract logsout
    if isprop(simOut, 'logsout') && ~isempty(simOut.logsout)
        logsout = simOut.logsout;
    else
        builderConfig('warn', 'No logsout in simOut. Skipping all plots.');
        return;
    end

    % Build available signal name list
    availableSignals = cell(1, logsout.numElements);
    for k = 1:logsout.numElements
        availableSignals{k} = logsout.get(k).Name;
    end
    fprintf('autoPlotValidation: %d signals in logsout: %s\n', ...
        numel(availableSignals), strjoin(availableSignals, ', '));

    % Common figure size: [left bottom width height] in pixels.
    % 800x500 gives a wide landscape suitable for time-series plots.
    figPos = [100 100 800 500];

    % === Dispatch: spec-driven or fallback ===
    if isfield(spec, 'physical_subsystems') && ~isempty(spec.physical_subsystems)
        subs = ensureStructArray(spec.physical_subsystems);
        figFiles = plotFromSpec(mdl, logsout, subs, figDir, figPos);
    else
        figFiles = plotFallback(mdl, logsout, figDir, figPos);
    end

    % === Inputs figure ===
    inputFig = plotInputs(mdl, logsout, spec, figDir, figPos);
    if ~isempty(inputFig)
        figFiles{end+1} = inputFig;
    end

    % === Summary ===
    if isempty(figFiles)
        builderConfig('warn', sprintf('No signals found to plot. Available: %s', ...
            strjoin(availableSignals, ', ')));
    else
        fprintf('autoPlotValidation: generated %d figures in %s\n', ...
            numel(figFiles), figDir);
    end
end

%% ========================================================================
%  SPEC-DRIVEN PLOTTING: one figure per physical subsystem
%  ========================================================================
function figFiles = plotFromSpec(mdl, logsout, subs, figDir, figPos)
    figFiles = {};

    for si = 1:numel(subs)
        ss = subs(si);
        ssName = safeField(ss, 'name', sprintf('Subsystem_%d', si));

        % Get outport signal names
        outports = safeField(ss, 'outports', {});
        if ischar(outports) || isstring(outports)
            outports = {char(outports)};
        elseif ~iscell(outports)
            outports = cellstr(outports);
        end

        if isempty(outports)
            fprintf('  %s: no outports defined, skipping\n', ssName);
            continue;
        end

        % Discover signals in logsout
        signals = {};  % cell of timeseries
        sigNames = {}; % matched names
        for k = 1:numel(outports)
            ts = findSignal(logsout, outports{k});
            if ~isempty(ts)
                signals{end+1} = ts; %#ok<AGROW>
                sigNames{end+1} = outports{k}; %#ok<AGROW>
            else
                fprintf('  %s: signal "%s" not found in logsout\n', ssName, outports{k});
            end
        end

        if isempty(signals)
            fprintf('  %s: no signals found, skipping figure\n', ssName);
            continue;
        end

        % Decide layout
        nSig = numel(signals);
        mode = decideLayout(signals, nSig);

        % Build title
        paperRef = safeField(ss, 'paper_figure', '');
        ttl = buildTitle(mdl, ssName, paperRef);

        % Create figure
        fig = figure('Visible', 'off', 'Position', figPos);

        if strcmp(mode, 'overlay')
            % All signals on one axes with legend
            hold on;
            colors = lines(nSig);
            for k = 1:nSig
                t = signals{k}.Time;
                d = squeeze(signals{k}.Data);
                plot(t, d, 'Color', colors(k,:), 'LineWidth', 1.2, ...
                    'DisplayName', formatDisplayName(sigNames{k}));
            end
            hold off;
            grid on;
            xlabel('Time [s]');
            ylabel('Amplitude');
            title(ttl, 'Interpreter', 'none');
            legend('Location', 'best', 'Interpreter', 'tex');
        else
            % Subplots (one per signal, max 6)
            nPlot = min(nSig, 6);
            for k = 1:nPlot
                subplot(nPlot, 1, k);
                t = signals{k}.Time;
                d = squeeze(signals{k}.Data);
                plot(t, d, 'b', 'LineWidth', 1.2);
                grid on;
                ylabel(formatDisplayName(sigNames{k}), 'Interpreter', 'tex');
                if k == 1
                    title(ttl, 'Interpreter', 'none');
                end
                if k == nPlot
                    xlabel('Time [s]');
                end
            end
        end

        % Save
        fname = fullfile(figDir, sanitizeFilename(ssName));
        exportgraphics(fig, fname, 'Resolution', 150);
        close(fig);
        figFiles{end+1} = fname; %#ok<AGROW>
        fprintf('  Saved: %s (%d signals)\n', fname, nSig);
    end
end

%% ========================================================================
%  FALLBACK: no physical_subsystems — plot all signals individually
%  ========================================================================
function figFiles = plotFallback(mdl, logsout, figDir, figPos)
    figFiles = {};
    nMax = min(logsout.numElements, 8);

    for k = 1:nMax
        elem = logsout.get(k);
        sigName = elem.Name;
        if isempty(sigName), sigName = sprintf('signal_%d', k); end

        ts = elem.Values;
        if isempty(ts), continue; end

        fig = figure('Visible', 'off', 'Position', figPos);
        plot(ts.Time, squeeze(ts.Data), 'b', 'LineWidth', 1.2);
        grid on;
        xlabel('Time [s]');
        ylabel(formatDisplayName(sigName), 'Interpreter', 'tex');
        title(sprintf('%s — %s', mdl, sigName), 'Interpreter', 'none');

        fname = fullfile(figDir, sanitizeFilename(sigName));
        exportgraphics(fig, fname, 'Resolution', 150);
        close(fig);
        figFiles{end+1} = fname; %#ok<AGROW>
    end
end

%% ========================================================================
%  INPUT SIGNALS FIGURE
%  ========================================================================
function fpath = plotInputs(mdl, logsout, spec, figDir, figPos)
    fpath = '';

    % Collect input signals to plot
    inputSignals = {};  % cell of {name, timeseries}
    inputNames = {};

    % From spec.inputs
    if isfield(spec, 'inputs') && ~isempty(spec.inputs)
        inputs = spec.inputs;
        if iscell(inputs), inputs = [inputs{:}]; end
        for k = 1:numel(inputs)
            iName = inputs(k).name;
            ts = findSignal(logsout, iName);
            if ~isempty(ts)
                inputSignals{end+1} = ts; %#ok<AGROW>
                inputNames{end+1} = iName; %#ok<AGROW>
            end
        end
    end

    % From spec.simulation step data (reconstruct if no logsout signal found)
    if isfield(spec, 'simulation') && isstruct(spec.simulation)
        sim = spec.simulation;
        if isfield(sim, 'load_step_time') && isfield(sim, 'load_step_value')
            stepTimes = sim.load_step_time;
            stepVals = sim.load_step_value;
            if ~isempty(stepTimes) && ~isempty(stepVals)
                % Check if we already have this from logsout
                alreadyHave = false;
                for k = 1:numel(inputNames)
                    if strcmpi(inputNames{k}, 'TL') || contains(lower(inputNames{k}), 'load')
                        alreadyHave = true;
                        break;
                    end
                end
                if ~alreadyHave
                    % Reconstruct piecewise-constant on a time vector
                    dur = 4;
                    if isfield(sim, 'duration'), dur = sim.duration; end
                    t = linspace(0, dur, 1000)';
                    sig = zeros(size(t));
                    for k = 1:numel(stepTimes)
                        sig(t >= stepTimes(k)) = stepVals(min(k, numel(stepVals)));
                    end
                    ts = timeseries(sig, t);
                    ts.Name = 'Load Input';
                    inputSignals{end+1} = ts; %#ok<AGROW>
                    inputNames{end+1} = 'Load Input'; %#ok<AGROW>
                end
            end
        end
    end

    if isempty(inputSignals)
        return;
    end

    % Plot
    nSig = numel(inputSignals);
    fig = figure('Visible', 'off', 'Position', figPos);

    if nSig == 1
        ts = inputSignals{1};
        plot(ts.Time, squeeze(ts.Data), 'r', 'LineWidth', 1.2);
        grid on;
        xlabel('Time [s]');
        ylabel(formatDisplayName(inputNames{1}), 'Interpreter', 'tex');
        title(sprintf('%s — Input Signals', mdl), 'Interpreter', 'none');
    else
        for k = 1:min(nSig, 4)
            subplot(min(nSig, 4), 1, k);
            ts = inputSignals{k};
            plot(ts.Time, squeeze(ts.Data), 'r', 'LineWidth', 1.2);
            grid on;
            ylabel(formatDisplayName(inputNames{k}), 'Interpreter', 'tex');
            if k == 1
                title(sprintf('%s — Input Signals', mdl), 'Interpreter', 'none');
            end
            if k == min(nSig, 4)
                xlabel('Time [s]');
            end
        end
    end

    fpath = fullfile(figDir, 'fig_inputs.png');
    exportgraphics(fig, fpath, 'Resolution', 150);
    close(fig);
end

%% ========================================================================
%  SIGNAL DISCOVERY: find signal in logsout with alias expansion
%  ========================================================================
function ts = findSignal(logsout, name)
    ts = [];
    candidates = [{name}, generateAliases(name)];
    for ci = 1:numel(candidates)
        try
            elem = logsout.get(candidates{ci});
            if isempty(elem), continue; end
            % Handle Dataset with multiple matches — take last element
            if isa(elem, 'Simulink.SimulationData.Dataset')
                n = elem.numElements;
                if n == 0, continue; end
                elem = elem.get(n);
            end
            ts = elem.Values;
            return;
        catch  % signal name not found — try next alias
        end
    end
end

%% ========================================================================
%  ALIAS GENERATION: rule-based, no domain-specific hardcoding
%  ========================================================================
function aliases = generateAliases(name)
%GENERATEALIASES Produce alternative signal name spellings.
%   Rules:
%     1. Insert underscore at Greek prefix boundary: lamds -> lam_ds
%     2. Insert underscore at case boundary: iDs -> i_Ds, vQs -> v_Qs
%     3. Common prefix expansions: lam -> lambda, psi -> phi (alternate)
%     4. Remove underscores: lam_ds -> lamds

    aliases = {};

    % Greek prefixes (longest first to avoid partial matches)
    greekPrefixes = {'lambda','omega','theta','sigma','alpha','gamma','delta', ...
                     'epsilon','phi','psi','beta','tau','rho','lam','mu','nu'};

    % Rule 1: Split at known Greek prefix boundary
    for g = 1:numel(greekPrefixes)
        gp = greekPrefixes{g};
        if startsWith(name, gp) && length(name) > length(gp)
            suffix = name(length(gp)+1:end);
            % Insert underscore
            aliases{end+1} = [gp '_' suffix]; %#ok<AGROW>
            % If prefix is 'lam', also try 'lambda'
            if strcmp(gp, 'lam')
                aliases{end+1} = ['lambda_' suffix]; %#ok<AGROW>
                aliases{end+1} = ['lambda' suffix]; %#ok<AGROW>
            end
            % Also try 'psi' as alternate for 'lam' (flux linkage convention)
            if strcmp(gp, 'lam')
                aliases{end+1} = ['psi_' suffix]; %#ok<AGROW>
                aliases{end+1} = ['phi_' suffix]; %#ok<AGROW>
            end
            break;  % only apply first match
        end
    end

    % Rule 2: CamelCase boundary (lowercase-uppercase)
    camelSplit = regexp(name, '([a-z])([A-Z])', 'tokens');
    if ~isempty(camelSplit)
        % Insert underscore at each boundary
        withUnderscore = regexprep(name, '([a-z])([A-Z])', '$1_$2');
        if ~strcmp(withUnderscore, name)
            aliases{end+1} = withUnderscore;
            aliases{end+1} = lower(withUnderscore);
        end
    end

    % Rule 3: If name has underscore, try without
    if contains(name, '_')
        aliases{end+1} = strrep(name, '_', '');
    end

    % Rule 4: Try all-lowercase and all-uppercase variants
    if ~strcmp(name, lower(name))
        aliases{end+1} = lower(name);
    end
    if ~strcmp(name, upper(name)) && length(name) <= 4
        aliases{end+1} = upper(name);
    end

    % Rule 5: odeBuilder naming conventions
    %   Integrator outputs are named <state>1, algebraic outputs <name>out
    aliases{end+1} = [name '1'];
    aliases{end+1} = [name 'out'];

    aliases = unique(aliases, 'stable');
end

%% ========================================================================
%  LAYOUT DECISION: overlay vs subplots
%  ========================================================================
function mode = decideLayout(signals, nSig)
%DECIDELAYOUT Choose overlay (legend) vs subplots based on signal count and range.
    if nSig > 4
        mode = 'overlay';  % too many for subplots
        return;
    end
    if nSig == 1
        mode = 'subplot';  % single signal: one axes
        return;
    end

    % Check if signals have similar peak magnitudes (ratio < 10)
    peaks = zeros(1, nSig);
    for k = 1:nSig
        d = squeeze(signals{k}.Data);
        peaks(k) = max(abs(d(:)));
    end
    peaks(peaks == 0) = eps;  % avoid division by zero

    ratio = max(peaks) / min(peaks);
    if ratio < 10
        mode = 'overlay';
    else
        mode = 'subplot';
    end
end

%% ========================================================================
%  TITLE BUILDER
%  ========================================================================
function ttl = buildTitle(mdl, subsysName, paperRef)
    ttl = sprintf('%s — %s', mdl, subsysName);
    if ~isempty(paperRef)
        ttl = sprintf('%s (cf. %s)', ttl, paperRef);
    end
end

%% ========================================================================
%  DISPLAY NAME: make signal names readable on axes
%  ========================================================================
function dn = formatDisplayName(name)
%FORMATDISPLAYNAME Convert signal name to a readable display label.
%   Uses TeX interpreter-compatible formatting.
%   lamds -> \lambda_{ds}, wr -> \omega_r, Te -> T_e, x1 -> x_1
    dn = name;

    % Greek prefix table (longest first)
    greekMap = {'lambda','\lambda'; 'omega','\omega'; 'theta','\theta'; ...
                'sigma','\sigma'; 'alpha','\alpha'; 'gamma','\gamma'; ...
                'delta','\delta'; 'phi','\phi'; 'psi','\psi'; ...
                'beta','\beta'; 'tau','\tau'; 'rho','\rho'; ...
                'lam','\lambda'; 'mu','\mu'; 'nu','\nu'; 'eta','\eta'};

    for g = 1:size(greekMap, 1)
        gp = greekMap{g, 1};
        if startsWith(dn, gp) && length(dn) > length(gp)
            suffix = dn(length(gp)+1:end);
            % Check suffix starts with uppercase or is short (subscript-like)
            if isempty(regexp(suffix, '^[a-z]{4,}', 'once'))
                dn = sprintf('%s_{%s}', greekMap{g, 2}, suffix);
                return;
            end
        elseif strcmp(dn, gp)
            dn = greekMap{g, 2};
            return;
        end
    end

    % CamelCase subscript: single uppercase + lowercase -> X_y
    tok = regexp(dn, '^([A-Z])([a-z]+)$', 'tokens', 'once');
    if ~isempty(tok)
        dn = sprintf('%s_%s', tok{1}, tok{2});
        return;
    end

    % Single lowercase + uppercase: kT -> k_T
    tok = regexp(dn, '^([a-z])([A-Z][a-z]*)$', 'tokens', 'once');
    if ~isempty(tok)
        dn = sprintf('%s_%s', tok{1}, tok{2});
        return;
    end

    % Trailing digits: x1 -> x_1
    tok = regexp(dn, '^([a-zA-Z]+)(\d+)$', 'tokens', 'once');
    if ~isempty(tok)
        dn = sprintf('%s_%s', tok{1}, tok{2});
        return;
    end

    % Underscores become subscript formatting
    if contains(dn, '_')
        parts = strsplit(dn, '_');
        if numel(parts) == 2
            dn = sprintf('%s_{%s}', parts{1}, parts{2});
        end
    end
end

%% ========================================================================
%  FILENAME SANITIZER
%  ========================================================================
function fn = sanitizeFilename(name)
%SANITIZEFILENAME Convert subsystem name to safe figure filename.
    fn = lower(name);
    fn = regexprep(fn, '[^a-z0-9]', '_');  % replace non-alphanum with _
    fn = regexprep(fn, '_+', '_');          % collapse multiple _
    fn = regexprep(fn, '^_|_$', '');        % trim leading/trailing _
    fn = ['fig_' fn '.png'];
end

%% ========================================================================
%  UTILITY: safe field access
%  ========================================================================
function val = safeField(s, field, default)
    if isfield(s, field) && ~isempty(s.(field))
        val = s.(field);
    else
        val = default;
    end
end

%% ========================================================================
%  UTILITY: ensure struct array from cell (jsondecode quirk)
%  ========================================================================
function arr = ensureStructArray(input)
    if isstruct(input)
        arr = input;
    elseif iscell(input)
        arr = [input{:}];
    else
        arr = struct();
    end
end
