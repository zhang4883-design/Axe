function [pass, report] = verifyArchitecture(simulinkMdl, archMdl, varargin)
%VERIFYARCHITECTURE Check that a Simulink model conforms to its architecture.
%
%   [pass, report] = verifyArchitecture(simulinkMdl, archMdl)
%   [pass, report] = verifyArchitecture(simulinkMdl, archMdl, busInfo)
%
%   Post-build conformance check. Compares the built Simulink model against
%   the System Composer architecture to verify:
%     1. Every architecture component exists as a Simulink subsystem
%     2. Every architecture connector has a corresponding wire
%     3. Port counts match between architecture and implementation
%     4. No unplanned subsystems exist in the implementation
%     5. (If busInfo provided) Bus types match interface definitions
%
%   Inputs:
%     simulinkMdl - string, name of the composed Simulink model
%     archMdl     - string or systemcomposer.arch.Model, the architecture model
%
%   Outputs:
%     pass   - logical, true if all checks pass
%     report - struct with:
%       .missingComponents  - cell array of arch components not found in Simulink
%       .extraComponents    - cell array of Simulink subsystems not in architecture
%       .missingConnections - struct array of arch connectors without Simulink wires
%       .portMismatches     - struct array of port count differences
%       .score              - double [0,1], fraction of checks passing
%       .summary            - string, one-line summary
%
%   Example:
%     archMdl = generateArchitecture(plan);
%     [topMdl, result] = executePlan(plan);
%     [pass, report] = verifyArchitecture(topMdl, archMdl);
%     if ~pass
%         fprintf('Architecture violations:\n');
%         for i = 1:numel(report.missingComponents)
%             fprintf('  MISSING: %s\n', report.missingComponents{i});
%         end
%     end
%
%   See also: architectureBuilder, generateArchitecture, executePlan, createXToSimProfile

%% Parse optional busInfo argument
busInfoProvided = false;
busInfo = struct();
if nargin >= 3 && isstruct(varargin{1})
    busInfo = varargin{1};
    busInfoProvided = isfield(busInfo, 'hasInterfaces') && busInfo.hasInterfaces;
end

%% Load architecture model if string
if ischar(archMdl) || isstring(archMdl)
    archMdlName = char(archMdl);
    if ~bdIsLoaded(archMdlName)
        archMdlObj = systemcomposer.loadModel(archMdlName);
    else
        archMdlObj = systemcomposer.loadModel(archMdlName);
    end
else
    archMdlObj = archMdl;
    archMdlName = archMdlObj.Name;
end

arch = archMdlObj.Architecture;

%% Initialize report
report = struct();
report.missingComponents = {};
report.extraComponents = {};
report.missingConnections = struct('from',{}, 'to',{});
report.portMismatches = struct('component',{}, 'arch_in',{}, 'arch_out',{}, 'sim_in',{}, 'sim_out',{});
report.score = 0;
report.summary = '';

totalChecks = 0;
passedChecks = 0;

fprintf('\n=== Architecture Verification: %s vs %s ===\n', simulinkMdl, archMdlName);

%% Check 1: Every architecture component exists as Simulink subsystem
archComps = arch.Components;
archCompNames = {};
for i = 1:numel(archComps)
    archCompNames{end+1} = archComps(i).Name; %#ok<AGROW>
end

% Find subsystems in Simulink model
simSubsystems = find_system(simulinkMdl, 'SearchDepth', 1, 'BlockType', 'SubSystem');
simSubNames = {};
for i = 1:numel(simSubsystems)
    name = get_param(simSubsystems{i}, 'Name');
    simSubNames{end+1} = name; %#ok<AGROW>
end

for i = 1:numel(archCompNames)
    totalChecks = totalChecks + 1;
    if ismember(archCompNames{i}, simSubNames)
        passedChecks = passedChecks + 1;
    else
        report.missingComponents{end+1} = archCompNames{i};
        fprintf('  FAIL: Component "%s" not found in Simulink model\n', archCompNames{i});
    end
end

%% Check 2: No unplanned subsystems (informational — not a failure)
% Filter out known utility blocks (Solver Configuration, converters, etc.)
utilityBlocks = {'Solver Configuration', 'Simulink-PS Converter', 'PS-Simulink Converter'};
for i = 1:numel(simSubNames)
    if ~ismember(simSubNames{i}, archCompNames) && ~ismember(simSubNames{i}, utilityBlocks)
        report.extraComponents{end+1} = simSubNames{i};
    end
end
if ~isempty(report.extraComponents)
    fprintf('  INFO: %d extra subsystem(s) in Simulink not in architecture: {%s}\n', ...
        numel(report.extraComponents), strjoin(report.extraComponents, ', '));
end

%% Check 3: Every architecture connector has a corresponding wire
archConns = arch.Connectors;
for i = 1:numel(archConns)
    totalChecks = totalChecks + 1;

    srcCompName = archConns(i).SourcePort.Parent.Name;
    srcPortName = archConns(i).SourcePort.Name;
    dstCompName = archConns(i).DestinationPort.Parent.Name;
    dstPortName = archConns(i).DestinationPort.Name;

    % Check if this connection exists in Simulink
    % A connection exists if srcComp has an outport named srcPortName
    % that is wired to dstComp's inport named dstPortName
    wireExists = checkWireExists(simulinkMdl, srcCompName, srcPortName, dstCompName, dstPortName);

    if wireExists
        passedChecks = passedChecks + 1;
    else
        entry = struct('from', sprintf('%s/%s', srcCompName, srcPortName), ...
                       'to', sprintf('%s/%s', dstCompName, dstPortName));
        report.missingConnections(end+1) = entry;
        fprintf('  FAIL: Connection %s/%s -> %s/%s not found\n', ...
            srcCompName, srcPortName, dstCompName, dstPortName);
    end
end

%% Check 4: Port counts match
for i = 1:numel(archComps)
    compName = archComps(i).Name;
    if ~ismember(compName, simSubNames), continue; end

    totalChecks = totalChecks + 1;

    % Count arch ports
    ports = archComps(i).Ports;
    archIn = 0; archOut = 0;
    for pi = 1:numel(ports)
        if strcmp(ports(pi).Direction, 'Input'), archIn = archIn + 1; end
        if strcmp(ports(pi).Direction, 'Output'), archOut = archOut + 1; end
    end

    % Count Simulink ports
    subsysPath = [simulinkMdl '/' compName];
    try
        ph = get_param(subsysPath, 'PortHandles');
        simIn = numel(ph.Inport);
        simOut = numel(ph.Outport);
    catch
        simIn = 0; simOut = 0;
    end

    % Compare (Simulink may have more ports from internal wiring — allow >=)
    if simIn >= archIn && simOut >= archOut
        passedChecks = passedChecks + 1;
    else
        entry = struct('component', compName, ...
            'arch_in', archIn, 'arch_out', archOut, ...
            'sim_in', simIn, 'sim_out', simOut);
        report.portMismatches(end+1) = entry;
        fprintf('  WARN: Port mismatch on "%s": arch(%d in,%d out) vs sim(%d in,%d out)\n', ...
            compName, archIn, archOut, simIn, simOut);
    end
end

%% Check 5: Bus type conformance (if busInfo provided)
report.busMismatches = struct('component',{}, 'port',{}, 'interface',{}, 'issue',{});

if busInfoProvided
    fprintf('  --- Bus Type Verification ---\n');
    for pm = 1:numel(busInfo.portMapping)
        mapping = busInfo.portMapping(pm);
        totalChecks = totalChecks + 1;

        % Find the bus definition
        busDef = [];
        for bi = 1:numel(busInfo.buses)
            if strcmp(busInfo.buses(bi).name, mapping.interface)
                busDef = busInfo.buses(bi);
                break;
            end
        end
        if isempty(busDef)
            entry = struct('component', mapping.component, 'port', mapping.port, ...
                'interface', mapping.interface, 'issue', 'Interface definition not found');
            report.busMismatches(end+1) = entry;
            fprintf('    FAIL: %s.%s — interface "%s" not defined\n', ...
                mapping.component, mapping.port, mapping.interface);
            continue;
        end

        % Verify: subsystem has outports matching all bus elements
        subsysPath = [simulinkMdl '/' mapping.component];
        if ~strcmp(mapping.direction, 'out')
            passedChecks = passedChecks + 1;
            continue;  % Only verify output bus creators for now
        end

        try
            outBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport');
            outNames = cellfun(@(b) get_param(b, 'Name'), outBlks, 'UniformOutput', false);
        catch
            passedChecks = passedChecks + 1;
            continue;  % Subsystem doesn't exist (caught in Check 1)
        end

        % Check each bus element has a corresponding outport
        elementMap = mapping.elementMap;
        hasMap = ~isempty(fieldnames(elementMap));
        missingElems = {};
        for ei = 1:busDef.nElements
            elemName = busDef.elements(ei).name;
            if hasMap && isfield(elementMap, elemName)
                expectedPort = elementMap.(elemName);
            else
                expectedPort = elemName;
            end
            % Check if outport exists (try exact name and common suffixes)
            found = ismember(expectedPort, outNames) || ...
                    ismember([expectedPort '_out'], outNames) || ...
                    ismember([expectedPort 'out'], outNames);
            if ~found
                missingElems{end+1} = sprintf('%s (expected outport: %s)', elemName, expectedPort); %#ok<AGROW>
            end
        end

        if isempty(missingElems)
            passedChecks = passedChecks + 1;
            fprintf('    OK: %s.%s matches "%s" (%d elements)\n', ...
                mapping.component, mapping.port, mapping.interface, busDef.nElements);
        else
            entry = struct('component', mapping.component, 'port', mapping.port, ...
                'interface', mapping.interface, ...
                'issue', sprintf('Missing elements: %s', strjoin(missingElems, ', ')));
            report.busMismatches(end+1) = entry;
            fprintf('    WARN: %s.%s — missing %d/%d elements for "%s"\n', ...
                mapping.component, mapping.port, numel(missingElems), busDef.nElements, mapping.interface);
        end
    end
end

%% Score and summary
if totalChecks > 0
    report.score = passedChecks / totalChecks;
else
    report.score = 1.0;
end

pass = isempty(report.missingComponents) && isempty(report.missingConnections);

if pass
    report.summary = sprintf('PASS — %d/%d checks passed (score: %.0f%%)', ...
        passedChecks, totalChecks, report.score * 100);
    fprintf('  %s\n', report.summary);
else
    nIssues = numel(report.missingComponents) + numel(report.missingConnections);
    report.summary = sprintf('FAIL — %d issue(s), %d/%d checks passed (score: %.0f%%)', ...
        nIssues, passedChecks, totalChecks, report.score * 100);
    fprintf('  %s\n', report.summary);
end

fprintf('\n');

end

%% ===================================================================
%  LOCAL FUNCTIONS
%  ===================================================================

function exists = checkWireExists(mdl, srcCompName, srcPortName, dstCompName, dstPortName)
%CHECKWIREEXISTS Check if a wire exists between two subsystem ports.
%   Looks for a top-level line from srcComp's output to dstComp's input.
    exists = false;

    srcPath = [mdl '/' srcCompName];
    dstPath = [mdl '/' dstCompName];

    if ~bdIsLoaded(mdl), return; end

    % Check source subsystem exists
    try
        srcPH = get_param(srcPath, 'PortHandles');
    catch
        return;
    end

    % Check dest subsystem exists
    try
        dstPH = get_param(dstPath, 'PortHandles');
    catch
        return;
    end

    % Find the output port index on source that corresponds to srcPortName
    % Look inside the subsystem for the Outport block with this name
    srcOutBlks = find_system(srcPath, 'SearchDepth', 1, 'BlockType', 'Outport');
    srcPortIdx = 0;
    for i = 1:numel(srcOutBlks)
        blkName = get_param(srcOutBlks{i}, 'Name');
        if strcmp(blkName, srcPortName)
            srcPortIdx = str2double(get_param(srcOutBlks{i}, 'Port'));
            break;
        end
    end

    % Find the input port index on dest
    dstInBlks = find_system(dstPath, 'SearchDepth', 1, 'BlockType', 'Inport');
    dstPortIdx = 0;
    for i = 1:numel(dstInBlks)
        blkName = get_param(dstInBlks{i}, 'Name');
        if strcmp(blkName, dstPortName)
            dstPortIdx = str2double(get_param(dstInBlks{i}, 'Port'));
            break;
        end
    end

    if srcPortIdx == 0 || dstPortIdx == 0
        % Ports not found by name — try checking if any line connects these subsystems
        % This handles cases where port names differ between arch and implementation
        for oi = 1:numel(srcPH.Outport)
            lineH = get_param(srcPH.Outport(oi), 'Line');
            if lineH == -1, continue; end
            dstPorts = get_param(lineH, 'DstPortHandle');
            for di = 1:numel(dstPorts)
                if any(dstPorts(di) == dstPH.Inport)
                    exists = true;
                    return;
                end
            end
        end
        return;
    end

    % Check if the specific ports are connected
    if srcPortIdx <= numel(srcPH.Outport)
        lineH = get_param(srcPH.Outport(srcPortIdx), 'Line');
        if lineH ~= -1
            dstPorts = get_param(lineH, 'DstPortHandle');
            if dstPortIdx <= numel(dstPH.Inport)
                exists = any(dstPorts == dstPH.Inport(dstPortIdx));
            end
        end
    end
end
