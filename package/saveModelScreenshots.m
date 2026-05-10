function files = saveModelScreenshots(mdl, outputDir)
%SAVEMODELSCREENSHOTS Save top-level and subsystem screenshots as PNGs.
%   files = saveModelScreenshots(mdl, outputDir)
%
%   mdl — name of the open Simulink model
%   outputDir — directory to save PNG files (e.g., 'output/figures')
%
%   Saves:
%     outputDir/model_toplevel.png   — top-level model screenshot
%     outputDir/model_<SubName>.png — one per subsystem at depth 1
%
%   Returns a cell array of the saved file paths.
%
%   Usage:
%     files = saveModelScreenshots('motor_dq', 'output/figures');

if ~isfolder(outputDir)
    mkdir(outputDir);
end

files = {};

% Top-level screenshot
topFile = fullfile(outputDir, 'model_toplevel.png');
try
    print(['-s' mdl], topFile, '-dpng', '-r150');
    files{end+1} = topFile;
    fprintf('saveModelScreenshots: %s\n', topFile);
catch ME
    builderConfig('warn', sprintf('saveModelScreenshots: top-level failed: %s', ME.message));
end

% Subsystem screenshots (depth 1 only)
subs = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');
for i = 1:numel(subs)
    subPath = subs{i};
    subName = get_param(subPath, 'Name');

    % Skip if it's the model itself
    if strcmp(subPath, mdl)
        continue;
    end

    fname = fullfile(outputDir, ['model_' subName '.png']);
    try
        print(['-s' subPath], fname, '-dpng', '-r150');
        files{end+1} = fname; %#ok<AGROW>
        fprintf('saveModelScreenshots: %s\n', fname);
    catch ME
        builderConfig('warn', sprintf('saveModelScreenshots: %s failed: %s', subName, ME.message));
    end
end

fprintf('saveModelScreenshots: saved %d screenshots\n', numel(files));

end
