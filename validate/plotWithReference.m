function figFile = plotWithReference(simData, refData, opts)
%PLOTWITHREFERENCE Plot simulation data overlaid with reference data from paper.
%   figFile = plotWithReference(simData, refData, opts)
%
%   Creates a figure showing simulation results alongside approximate
%   reference data digitized from the paper's figure. This provides
%   immediate visual validation — the reader sees agreement at a glance.
%
%   Inputs:
%     simData — struct with:
%       .time     — time vector (Nx1)
%       .signals  — cell array of signal structs, each with:
%           .name   — signal name (e.g., 'Yo')
%           .data   — data vector (Nx1)
%           .unit   — unit string (e.g., 'ft')
%
%     refData — struct with:
%       .time     — reference time points (Mx1, approximate)
%       .signals  — cell array of signal structs (matching simData order), each with:
%           .name   — signal name
%           .data   — reference data vector (Mx1)
%       If refData is empty or [], only simulation data is plotted.
%
%     opts — struct with:
%       .title      — figure title (e.g., 'Lateral Separation (cf. Paper Fig 16)')
%       .paper_fig  — paper figure reference (e.g., 'Fig 16')
%       .layout     — 'stacked' (subplots), 'overlay' (same axes), 'xy' (XY plot)
%       .figDir     — directory to save PNG
%       .filename   — output filename (e.g., 'fig_paper_fig16.png')
%       .t_range    — [t_start t_end] for x-axis limits (optional)
%       .y_ranges   — cell array of [y_min y_max] per signal (optional)
%       .targets    — struct array with .value and .label for horizontal reference lines (optional)
%       .xy_axes    — [x_signal_idx, y_signal_idx] for 'xy' layout (optional, default [1,2])
%
%   Output:
%     figFile — full path to saved PNG file
%
%   Example:
%     simData.time = t;
%     simData.signals{1} = struct('name','Yo','data',Yo,'unit','ft');
%     refData.time = [0 100 200 300 400 500 600];
%     refData.signals{1} = struct('name','Yo','data',[0 50 100 125 130 130 130]);
%     opts.title = 'Lateral Separation (cf. Paper Fig 16)';
%     opts.paper_fig = 'Fig 16';
%     opts.layout = 'single';
%     opts.figDir = './figures';
%     opts.filename = 'fig_paper_fig16.png';
%     figFile = plotWithReference(simData, refData, opts);

% Defaults
if ~isfield(opts, 'layout'), opts.layout = 'stacked'; end
if ~isfield(opts, 't_range'), opts.t_range = []; end
if ~isfield(opts, 'y_ranges'), opts.y_ranges = {}; end
if ~isfield(opts, 'targets'), opts.targets = []; end
if ~isfield(opts, 'xy_axes'), opts.xy_axes = [1 2]; end

hasRef = ~isempty(refData) && isfield(refData, 'signals') && ~isempty(refData.signals);
nSigs = numel(simData.signals);

% Create figure
fig = figure('Position', [100 100 750 min(250*nSigs, 800)], 'Visible', 'on');

if strcmp(opts.layout, 'xy')
    % XY plot (trajectory)
    xIdx = opts.xy_axes(1);
    yIdx = opts.xy_axes(2);
    plot(simData.signals{xIdx}.data, simData.signals{yIdx}.data, 'b-', 'LineWidth', 1.5);
    hold on;
    if hasRef && numel(refData.signals) >= max(xIdx, yIdx)
        plot(refData.signals{xIdx}.data, refData.signals{yIdx}.data, ...
            'r--o', 'LineWidth', 1.2, 'MarkerSize', 5);
        legend('Simulation', ['Paper ' opts.paper_fig ' (approx)'], 'Location', 'best');
    end
    xlabel(sprintf('%s (%s)', simData.signals{xIdx}.name, simData.signals{xIdx}.unit));
    ylabel(sprintf('%s (%s)', simData.signals{yIdx}.name, simData.signals{yIdx}.unit));
    title(opts.title);
    grid on;

elseif strcmp(opts.layout, 'overlay')
    % All signals on same axes
    colors = lines(nSigs);
    hold on;
    legendEntries = {};
    for i = 1:nSigs
        plot(simData.time, simData.signals{i}.data, '-', 'Color', colors(i,:), 'LineWidth', 1.5);
        legendEntries{end+1} = sprintf('%s (sim)', simData.signals{i}.name); %#ok<AGROW>
        if hasRef && numel(refData.signals) >= i && ~isempty(refData.signals{i})
            plot(refData.time, refData.signals{i}.data, '--o', 'Color', colors(i,:), ...
                'LineWidth', 1.2, 'MarkerSize', 4);
            legendEntries{end+1} = sprintf('%s (paper)', refData.signals{i}.name); %#ok<AGROW>
        end
    end
    legend(legendEntries, 'Location', 'best');
    xlabel('Time (s)');
    if nSigs == 1
        ylabel(sprintf('%s (%s)', simData.signals{1}.name, simData.signals{1}.unit));
    end
    title(opts.title);
    grid on;
    if ~isempty(opts.t_range), xlim(opts.t_range); end

else
    % Stacked subplots (default)
    for i = 1:nSigs
        subplot(nSigs, 1, i);
        plot(simData.time, simData.signals{i}.data, 'b-', 'LineWidth', 1.5);
        hold on;
        if hasRef && numel(refData.signals) >= i && ~isempty(refData.signals{i})
            plot(refData.time, refData.signals{i}.data, 'r--o', 'LineWidth', 1.2, 'MarkerSize', 4);
            legend('Simulation', ['Paper ' opts.paper_fig], 'Location', 'best');
        end
        % Target lines
        if ~isempty(opts.targets) && numel(opts.targets) >= i && isfield(opts.targets(i), 'value')
            if ~isempty(opts.targets(i).value)
                yline(opts.targets(i).value, 'k--', opts.targets(i).label, 'LineWidth', 0.8);
            end
        end
        ylabel(sprintf('%s (%s)', simData.signals{i}.name, simData.signals{i}.unit));
        grid on;
        if ~isempty(opts.t_range), xlim(opts.t_range); end
        if ~isempty(opts.y_ranges) && numel(opts.y_ranges) >= i && ~isempty(opts.y_ranges{i})
            ylim(opts.y_ranges{i});
        end
        if i == 1, title(opts.title); end
        if i == nSigs, xlabel('Time (s)'); end
    end
end

% Save
if ~isfolder(opts.figDir), mkdir(opts.figDir); end
figFile = fullfile(opts.figDir, opts.filename);
saveas(fig, figFile);
close(fig);
fprintf('plotWithReference: saved %s\n', figFile);

end
