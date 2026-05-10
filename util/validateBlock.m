function [ok, msg] = validateBlock(library, params)
%VALIDATEBLOCK Verify a Simulink library path exists and params are valid.
%   [ok, msg] = validateBlock(library, params)
%
%   Checks:
%     1. Library path exists (can add_block from it)
%     2. Parameter names in params struct are valid for that block
%
%   Inputs:
%     library — full Simulink library path (e.g., 'simulink/Discontinuities/Saturation')
%     params  — (optional) struct of Name/Value pairs to validate
%
%   Outputs:
%     ok  — true if library exists and all param names are valid
%     msg — error/warning message (empty if ok)
%
%   Example:
%     [ok, msg] = validateBlock('simulink/Discontinuities/Saturation', ...
%                               struct('UpperLimit','25','LowerLimit','-25'));
%     % ok = true, msg = ''
%
%     [ok, msg] = validateBlock('simulink/Discontinuities/Saturation', ...
%                               struct('MaxLimit','25'));
%     % ok = false, msg = 'Unknown parameter "MaxLimit". Valid: UpperLimit, LowerLimit, ...'

ok = true;
msg = '';

if nargin < 2, params = struct(); end

% === Check 1: Library path exists ===
tempMdl = 'validateBlock_temp__';
try
    try close_system(tempMdl, 0); catch; end
    new_system(tempMdl);
    blkPath = [tempMdl '/test'];
    add_block(library, blkPath);
catch ME
    ok = false;
    msg = sprintf('Library path "%s" not found. Error: %s', library, ME.message);
    % Try to suggest correct path
    parts = strsplit(library, '/');
    lastPart = parts{end};
    suggestion = findBlock(lower(lastPart));
    if ~isempty(suggestion)
        msg = sprintf('%s\n  Did you mean: %s', msg, suggestion(1).library);
    end
    try close_system(tempMdl, 0); catch; end
    return;
end

% === Check 2: Parameter names valid ===
if ~isempty(fieldnames(params))
    paramNames = fieldnames(params);
    badParams = {};
    for k = 1:numel(paramNames)
        try
            set_param(blkPath, paramNames{k}, params.(paramNames{k}));
        catch ME
            if contains(ME.message, {'Invalid setting', 'Unrecognized', 'is not a parameter'})
                badParams{end+1} = paramNames{k}; %#ok<AGROW>
            else
                % Parameter name is valid but value is wrong
                badParams{end+1} = sprintf('%s (bad value: %s)', paramNames{k}, ME.message(1:min(60,end))); %#ok<AGROW>
            end
        end
    end

    if ~isempty(badParams)
        ok = false;
        % Get valid parameter names for suggestion
        dp = get_param(blkPath, 'DialogParameters');
        if isstruct(dp)
            validNames = fieldnames(dp);
            % Filter to commonly-used params (not display/internal ones)
            useful = validNames(~contains(validNames, {'DataType','OutMin','OutMax','StorageClass','Identifier','Attributes'}));
            msg = sprintf('Invalid parameter(s): %s\n  Valid params: %s', ...
                strjoin(badParams, ', '), strjoin(useful(1:min(15,end)), ', '));
        else
            msg = sprintf('Invalid parameter(s): %s', strjoin(badParams, ', '));
        end
    end
end

% Cleanup
try close_system(tempMdl, 0); catch; end

% Report
if ok
    fprintf('validateBlock: OK — %s with %d params\n', library, numel(fieldnames(params)));
else
    fprintf('validateBlock: FAILED — %s\n', msg);
end

end
