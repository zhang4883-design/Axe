function result = builderConfig(action, value)
%BUILDERCONFIG Central configuration and warning dispatcher for builder helpers.
%   builderConfig(action, value)
%
%   Manages strict/permissive mode for the builder pipeline. In strict mode,
%   warnings become errors (fail fast). In permissive mode, warnings are
%   printed and execution continues.
%
%   Usage:
%     builderConfig('strict', true);   % Enable strict mode
%     builderConfig('strict', false);  % Enable permissive mode (default)
%     isStrict = builderConfig('strict');  % Query current mode
%     builderConfig('warn', 'something went wrong');  % Dispatch warning/error
%     builderConfig('warn', 'block %s missing: %s', blockName, ME.message);
%
%   Strict mode: autonomous runs default to permissive, interactive/test to strict.
%
%   Pipeline setup:
%     builderConfig('strict', true);   % at start of interactive/test run
%     builderConfig('strict', false);  % at start of autonomous run

persistent strictMode;
if isempty(strictMode)
    strictMode = false;  % default: permissive (autonomous-friendly)
end

switch action
    case 'strict'
        if nargin < 2
            % Query
            result = strictMode;
        else
            % Set
            strictMode = logical(value);
            if strictMode
                fprintf('builderConfig: STRICT mode — warnings become errors\n');
            else
                fprintf('builderConfig: permissive mode — warnings are printed\n');
            end
            result = strictMode;
        end

    case 'warn'
        % value is the message (may have sprintf args after it)
        if nargin < 2
            value = 'unknown warning';
        end
        if strictMode
            error('builderConfig:strict', 'STRICT: %s', value);
        else
            fprintf('  WARNING: %s\n', value);
        end
        result = [];

    otherwise
        error('builderConfig:badAction', 'Unknown action: %s', action);
end

end
