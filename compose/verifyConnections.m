function allPass = verifyConnections(mdl)
%VERIFYCONNECTIONS Check that all subsystem ports are connected.
%   allPass = verifyConnections(mdl)
%
%   After hierarchy creation (Phase 11), this function checks every
%   subsystem's Inport and Outport at the top level to ensure nothing
%   is unconnected. Must PASS before proceeding to Phase 12.
%
%   Common failures and fixes:
%     - createHierarchy deleted outports it thought were unused -> re-add
%     - Te or inter-subsystem signals not wired after hierarchy -> add_line
%     - Equation form inlined away a variable -> go back to Phase 5e
%
%   Inputs:
%     mdl — name of the open Simulink model (hierarchical)
%
%   Output:
%     allPass — true if every subsystem port is connected, false otherwise
%
%   Usage:
%     assert(verifyConnections('my_model'), 'Fix connections before Phase 8');

allPass = true;

subs = find_system(mdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');

fprintf('=== Connection Audit: %s ===\n', mdl);

for s = 1:numel(subs)
    subName = get_param(subs{s}, 'Name');
    subPH = get_param(subs{s}, 'PortHandles');

    % Check Inports
    for p = 1:numel(subPH.Inport)
        lh = get_param(subPH.Inport(p), 'Line');
        if lh == -1
            % Try to get the internal Inport block name for context
            inpName = getInportName(subs{s}, p);
            fprintf('  FAIL: %s Inport %d (%s) UNCONNECTED\n', subName, p, inpName);
            allPass = false;
        end
    end

    % Check Outports
    for p = 1:numel(subPH.Outport)
        lh = get_param(subPH.Outport(p), 'Line');
        hasDst = false;
        if lh ~= -1
            dp = get_param(lh, 'DstPortHandle');
            if ~isempty(dp) && any(dp ~= -1)
                hasDst = true;
            end
        end
        if ~hasDst
            outName = getOutportName(subs{s}, p);
            fprintf('  FAIL: %s Outport %d (%s) UNCONNECTED\n', subName, p, outName);
            allPass = false;
        end
    end
end

if allPass
    fprintf('Connection audit PASSED — all ports connected.\n');
else
    fprintf('Connection audit FAILED — fix before Phase 8.\n');
end

end

% =========================================================================
function name = getInportName(subPath, portNum)
%GETINPORTNAME Get the name of the Inport block at a given port number.
    inps = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Inport');
    name = sprintf('In%d', portNum);
    for i = 1:numel(inps)
        if str2double(get_param(inps{i}, 'Port')) == portNum
            name = get_param(inps{i}, 'Name');
            return;
        end
    end
end

% =========================================================================
function name = getOutportName(subPath, portNum)
%GETOUTPORTNAME Get the name of the Outport block at a given port number.
    outs = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Outport');
    name = sprintf('Out%d', portNum);
    for i = 1:numel(outs)
        if str2double(get_param(outs{i}, 'Port')) == portNum
            name = get_param(outs{i}, 'Name');
            return;
        end
    end
end
