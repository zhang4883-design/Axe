function nRenamed = renameHierarchyPorts(mdl, cellEq, hierarchy)
%RENAMEHIERARCHYPORTS Rename subsystem ports to physical signal names.
%   nRenamed = renameHierarchyPorts(mdl, cellEq, hierarchy)
%
%   Uses cellEq (equation strings from odeBuilder) to determine the physical
%   variable name for each port. Outports get the LHS variable name of their
%   equation. Inports get the name of the signal feeding them (traced from
%   the source subsystem's outport).
%
%   Inputs:
%     mdl       — model name (open in Simulink)
%     cellEq    — cell array of equation strings (3rd output of odeBuilder)
%     hierarchy — struct array with .name, .equations fields
%
%   Outport naming rules:
%     ODE equation "\dot{x} = ..."  → outport name = "x"
%     Algebraic "y = f(...)"        → outport name = "y"
%
%   Inport naming rules:
%     Trace the signal line feeding the inport back to its source block.
%     If source is another subsystem's outport → use that outport's name.
%     If source is a top-level block → use that block's name.

nRenamed = 0;

% --- Step 1: Build equation index → variable name mapping ---
eqVarNames = cell(1, numel(cellEq));
for i = 1:numel(cellEq)
    eq = strtrim(cellEq{i});
    if startsWith(eq, '\dot{')
        % ODE: \dot{varname} = ... → output is the state "varname"
        tok = regexp(eq, '\\dot\{(\w+)\}', 'tokens', 'once');
        if ~isempty(tok)
            eqVarNames{i} = tok{1};
        end
    else
        % Algebraic: varname = ... → output is "varname"
        tok = regexp(eq, '^(\w+)\s*=', 'tokens', 'once');
        if ~isempty(tok)
            eqVarNames{i} = tok{1};
        end
    end
end

% --- Step 2: Rename Outports by tracing internal source ---
for g = 1:numel(hierarchy)
    subPath = [mdl '/' hierarchy(g).name];
    try
        get_param(subPath, 'Handle');
    catch
        continue;
    end

    outports = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Outport');

    % Build expected outport names from this group's equations (fallback)
    expectedNames = {};
    for eq = hierarchy(g).equations
        if eq >= 1 && eq <= numel(eqVarNames) && ~isempty(eqVarNames{eq})
            expectedNames{end+1} = eqVarNames{eq}; %#ok<AGROW>
        end
    end

    for i = 1:numel(outports)
        currentName = get_param(outports{i}, 'Name');
        % Skip ports that already have meaningful names (not In*/Out*)
        if isempty(regexp(currentName, '^(In|Out)\d*$', 'once'))
            continue;
        end

        % Trace internal source: what block feeds this Outport?
        newName = '';
        obPC = get_param(outports{i}, 'PortConnectivity');
        if ~isempty(obPC) && ~isempty(obPC(1).SrcBlock) && obPC(1).SrcBlock > 0
            srcH = obPC(1).SrcBlock;
            try
                srcType = get_param(srcH, 'BlockType');
                srcName = get_param(srcH, 'Name');
                if strcmp(srcType, 'Integrator')
                    % ODE state: integrator name minus trailing "1"
                    newName = regexprep(srcName, '1$', '');
                elseif strcmp(srcType, 'Constant')
                    % Parameter constant — use as-is
                    newName = srcName;
                end
            catch
            end
        end

        % Fallback: if couldn't trace, use sequential equation match
        if isempty(newName)
            portNum = str2double(get_param(outports{i}, 'Port'));
            if portNum >= 1 && portNum <= numel(expectedNames)
                newName = expectedNames{portNum};
            end
        end

        if ~isempty(newName) && ~strcmp(newName, currentName)
            try
                set_param(outports{i}, 'Name', newName);
                nRenamed = nRenamed + 1;
            catch
                % Name collision — rename the conflicting internal block instead
                conflictPath = [subPath '/' newName];
                try
                    set_param(conflictPath, 'Name', [newName '_int']);
                    set_param(outports{i}, 'Name', newName);
                    nRenamed = nRenamed + 1;
                catch
                end
            end
        end
    end
end

% --- Step 3: Rename Inports by tracing signal source ---
for g = 1:numel(hierarchy)
    subPath = [mdl '/' hierarchy(g).name];
    try
        subH = get_param(subPath, 'PortHandles');
    catch
        continue;
    end

    inports = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Inport');

    for i = 1:numel(inports)
        currentName = get_param(inports{i}, 'Name');
        % Skip ports that already have meaningful names
        if isempty(regexp(currentName, '^(In|Out)\d*$', 'once'))
            continue;
        end

        % Get the port number of this inport
        portNum = str2double(get_param(inports{i}, 'Port'));
        if isnan(portNum) || portNum > numel(subH.Inport)
            continue;
        end

        % Trace the line feeding this inport at the top level
        lineH = get_param(subH.Inport(portNum), 'Line');
        if lineH == -1, continue; end

        srcPortH = get_param(lineH, 'SrcPortHandle');
        if srcPortH == -1, continue; end

        % Get source block
        srcBlkH = get_param(srcPortH, 'Parent');
        srcBlkPath = getfullname(srcBlkH);
        srcBlkType = get_param(srcBlkH, 'BlockType');

        % Determine signal name
        signalName = '';
        if strcmp(srcBlkType, 'SubSystem')
            % Source is another subsystem — get its outport name
            srcPortNum = get_param(srcPortH, 'PortNumber');
            srcOuts = find_system(srcBlkPath, 'SearchDepth', 1, 'BlockType', 'Outport');
            for j = 1:numel(srcOuts)
                if str2double(get_param(srcOuts{j}, 'Port')) == srcPortNum
                    signalName = get_param(srcOuts{j}, 'Name');
                    break;
                end
            end
        elseif strcmp(srcBlkType, 'Integrator')
            % Source is a top-level integrator
            signalName = get_param(srcBlkH, 'Name');
            % Strip trailing "1" from odeBuilder naming (e.g., "wr1" → "wr")
            signalName = regexprep(signalName, '1$', '');
        else
            % Other block — use block name
            signalName = get_param(srcBlkH, 'Name');
        end

        if ~isempty(signalName) && ~strcmp(signalName, currentName)
            try
                set_param(inports{i}, 'Name', signalName);
                nRenamed = nRenamed + 1;
            catch
                % Name collision — rename the conflicting internal block instead
                conflictPath = [subPath '/' signalName];
                try
                    set_param(conflictPath, 'Name', [signalName '_int']);
                    set_param(inports{i}, 'Name', signalName);
                    nRenamed = nRenamed + 1;
                catch
                end
            end
        end
    end
end

if nRenamed > 0
    fprintf('renameHierarchyPorts: renamed %d ports to physical signal names\n', nRenamed);
end

end
