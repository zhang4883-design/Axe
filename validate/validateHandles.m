function result = validateHandles(mdl, blockNames)
%VALIDATEHANDLES Verify that named blocks exist in a Simulink model.
%   result = validateHandles(mdl, blockNames)
%
%   Checks that each block path exists before helpers operate on them.
%   In strict mode (builderConfig), throws an error on first missing block.
%   In permissive mode, prints warnings and returns only valid paths.
%
%   Inputs:
%     mdl        — model name (must be loaded)
%     blockNames — cell array of block names (e.g., {'FluxLinkages', 'MechanicalDynamics'})
%                  or full paths (e.g., {'mdl/FluxLinkages'})
%
%   Output:
%     result     — struct with fields:
%       .valid   — cell array of existing block paths
%       .missing — cell array of missing block paths
%       .ok      — true if all blocks exist
%
%   Usage:
%     r = validateHandles(mdl, {'FluxLinkages', 'CurrentAlgebra', 'MechanicalDynamics'});
%     if ~r.ok
%         fprintf('Missing blocks: %s\n', strjoin(r.missing, ', '));
%     end
%
%     % Or just guard at function entry — throws in strict mode:
%     validateHandles(mdl, {'FluxLinkages', 'CurrentAlgebra'});

result.valid = {};
result.missing = {};

for i = 1:numel(blockNames)
    name = blockNames{i};
    % If not already a full path, prefix with model name
    if ~contains(name, '/')
        blkPath = [mdl '/' name];
    else
        blkPath = name;
    end

    try
        get_param(blkPath, 'Handle');
        result.valid{end+1} = blkPath;
    catch
        result.missing{end+1} = blkPath;
    end
end

result.ok = isempty(result.missing);

if ~result.ok
    msg = sprintf('Missing blocks in %s: %s', mdl, strjoin(result.missing, ', '));
    builderConfig('warn', msg);
end

end
