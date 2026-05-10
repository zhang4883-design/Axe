function results = findBlock(keyword)
%FINDBLOCK Search the live Simulink library for blocks matching a keyword.
%   results = findBlock(keyword)
%
%   Dynamically searches the Simulink library browser for blocks whose name
%   or path contains the keyword (case-insensitive). Returns library paths
%   that can be used with addProgrammaticBlocks type:'Block'.
%
%   Unlike a static table, this queries the actual MATLAB installation —
%   covering all installed toolboxes (Simscape, Aerospace, Motor Control, etc.).
%
%   Output:
%     results — struct array with fields:
%       .name     — block name
%       .library  — full Simulink library path
%       .parent   — parent library/sublibrary
%
%   Example:
%     results = findBlock('transport delay');
%     % results(1).library = 'simulink/Continuous/Transport Delay'
%     % results(2).library = 'simulink/Continuous/Variable Transport Delay'
%
%     results = findBlock('PID');
%     % results(1).library = 'simulink/Continuous/PID Controller'
%     % results(2).library = 'simulink/Continuous/PID Controller (2DOF)'
%
%   See also: getBlockInfo, validateBlock

results = struct('name', {}, 'library', {}, 'parent', {});

if nargin < 1 || isempty(keyword)
    fprintf('findBlock: provide a keyword to search\n');
    return;
end

keyword = char(keyword);

% === Search the simulink library ===
% find_system on 'simulink' searches the built-in library
% Use MatchFilter to suppress variant warnings; limit SearchDepth to 2
% to avoid returning internal sub-blocks inside masked subsystems.
try
    matches = find_system('simulink', 'SearchDepth', 2, ...
        'MatchFilter', @Simulink.match.allVariants, ...
        'RegExp', 'on', 'Name', ['(?i)' regexptranslate('escape', keyword)]);
catch ME
    % Library might not be loaded, or MatchFilter not supported
    try
        load_system('simulink');
        matches = find_system('simulink', 'SearchDepth', 2, ...
            'RegExp', 'on', 'Name', ['(?i)' regexptranslate('escape', keyword)]);
    catch
        fprintf('findBlock: cannot search simulink library: %s\n', ME.message);
        return;
    end
end

% Filter: only keep blocks (not the library root or sublibraries that are just containers)
for i = 1:numel(matches)
    path = matches{i};
    % Skip the root 'simulink' entry
    if strcmp(path, 'simulink'), continue; end

    % Check it's an actual block (has a BlockType, not just a library subsystem)
    try
        bt = get_param(path, 'BlockType');
    catch
        continue;
    end

    % Build the library path (what you'd pass to add_block)
    parts = strsplit(path, '/');
    name = parts{end};
    parent = strjoin(parts(1:end-1), '/');

    r.name = name;
    r.library = path;
    r.parent = parent;
    results(end+1) = r; %#ok<AGROW>
end

% === Also search other loaded libraries (Simscape, etc.) ===
loadedLibs = find_system('SearchDepth', 0, 'Type', 'block_diagram', 'LibraryType', 'BlockLibrary');
for li = 1:numel(loadedLibs)
    libName = loadedLibs{li};
    if strcmp(libName, 'simulink'), continue; end  % already searched

    try
        extraMatches = find_system(libName, 'SearchDepth', 2, ...
            'MatchFilter', @Simulink.match.allVariants, ...
            'RegExp', 'on', 'Name', ['(?i)' regexptranslate('escape', keyword)]);
    catch
        % Fallback without MatchFilter
        try
            extraMatches = find_system(libName, 'SearchDepth', 2, ...
                'RegExp', 'on', 'Name', ['(?i)' regexptranslate('escape', keyword)]);
        catch
            continue;
        end
    end

    for i = 1:numel(extraMatches)
        path = extraMatches{i};
        if strcmp(path, libName), continue; end
        try
            bt = get_param(path, 'BlockType'); %#ok<NASGU>
        catch
            continue;
        end
        parts = strsplit(path, '/');
        r.name = parts{end};
        r.library = path;
        r.parent = strjoin(parts(1:end-1), '/');
        results(end+1) = r; %#ok<AGROW>
    end
end

% === Display ===
if isempty(results)
    fprintf('findBlock: no matches for "%s"\n', keyword);
    fprintf('  Tip: try broader terms (e.g., "delay", "filter", "control", "gain")\n');
else
    fprintf('findBlock: %d match(es) for "%s"\n', numel(results), keyword);
    for i = 1:min(20, numel(results))
        fprintf('  [%d] %s\n', i, results(i).library);
    end
    if numel(results) > 20
        fprintf('  ... +%d more (showing first 20)\n', numel(results) - 20);
    end
    fprintf('\n  Use getBlockInfo(''%s'') for detailed port/param info.\n', results(1).library);
end

end
