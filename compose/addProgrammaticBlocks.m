function nWired = addProgrammaticBlocks(mdl, blocks)
%ADDPROGRAMMATICBLOCKS Wire programmatic blocks into a hierarchical model.
%   nWired = addProgrammaticBlocks(mdl, blocks)
%
%   Handles the WIRING of blocks that have already been created by the LLM
%   (via add_block). The LLM creates blocks directly — this function only
%   does the fiddly subsystem-boundary wiring (replace_constant, subsystem
%   inport/outport routing) that benefits from automation.
%
%   Inputs:
%     mdl    — name of the open Simulink model
%     blocks — struct array, each with fields:
%
%       .name     — block name (must already exist in the model)
%       .inputs   — (optional) struct array of input connections:
%           .signal  — source block name or 'SubsysName/portName'
%           .source  — 'block' (default): wire from .signal outport
%                      'subsystem_outport': .signal is 'Subsys/portName'
%                      'constant': auto-create Constant named '<signal>_const'
%                      'clock': auto-create/share a Clock block
%           .port    — (optional) source output port number (default: 1)
%       .outputs  — (optional) struct array of output connections:
%           .port    — output port number on this block (default: 1)
%           .target  — destination: block name, 'SubsysName/portNum', or
%                      'replace_constant:SubsysName/ConstName'
%           .target_port — (optional) destination input port (default: 1)
%       .terminate — (optional) array of output port numbers to terminate
%
%   The LLM is responsible for:
%     - Calling add_block with the correct library path
%     - Setting all block parameters (set_param)
%     - Writing MATLAB Function block scripts (sfroot)
%   This function is responsible for:
%     - replace_constant wiring (Constant → Inport conversion inside subsystems)
%     - Routing signals across subsystem boundaries
%     - Terminating unused ports
%
%   Usage:
%     % LLM creates blocks directly:
%     add_block('built-in/Step', [mdl '/Step_TL'], 'Time','2','After','200');
%     add_block('simulink/Sources/Constant', [mdl '/Vi'], 'Value','460');
%     add_block('simulink/User-Defined Functions/MATLAB Function', [mdl '/Inverter_dq']);
%     % ... set scripts, params, etc.
%
%     % Then wire them:
%     blocks(1).name = 'Inverter_dq';
%     blocks(1).outputs(1) = struct('port',1,'target','replace_constant:FluxLinkages/vds');
%     blocks(1).outputs(2) = struct('port',2,'target','replace_constant:FluxLinkages/vqs');
%     blocks(1).inputs(1) = struct('signal','FluxLinkages','source','subsystem_outport','port',5);
%     blocks(1).inputs(2) = struct('signal','Vi','source','block','port',1);
%
%     blocks(2).name = 'Step_TL';
%     blocks(2).outputs(1) = struct('port',1,'target','replace_constant:MechanicalDynamics/TL');
%
%     nWired = addProgrammaticBlocks(mdl, blocks);

nWired = 0;

fprintf('addProgrammaticBlocks: wiring %d blocks in %s\n', numel(blocks), mdl);

% Validate model is loaded
try
    get_param(mdl, 'Handle');
catch
    warning('addProgrammaticBlocks:modelNotLoaded', 'Model %s is not loaded', mdl);
    return;
end

% Validate all blocks exist and are not empty subsystems
for i = 1:numel(blocks)
    blkPath = [mdl '/' blocks(i).name];
    try
        get_param(blkPath, 'Handle');
    catch
        warning('addProgrammaticBlocks:blockMissing', ...
            'Block %s does not exist in %s. Create it with add_block first.', ...
            blocks(i).name, mdl);
        continue;
    end
    % Guard: empty subsystems with external ports are not valid targets
    % Exception: MATLAB Function blocks are SubSystems with Stateflow inside
    blkType = get_param(blkPath, 'BlockType');
    if strcmp(blkType, 'SubSystem')
        sfBlockType = get_param(blkPath, 'SFBlockType');
        if ~strcmp(sfBlockType, 'MATLAB Function')
            internalBlks = find_system(blkPath, 'SearchDepth', 1, 'Type', 'block');
            internalBlks(strcmp(internalBlks, blkPath)) = [];
            if isempty(internalBlks)
                error('addProgrammaticBlocks:emptySubsystem', ...
                    'Block "%s" is an EMPTY SubSystem (0 internal blocks). Cannot wire to it — implement it first with add_block/set_param inside, or use a MATLAB Function block.', ...
                    blocks(i).name);
            end
        end
    end
end

% === Pass 1: Handle replace_constant targets ===
for i = 1:numel(blocks)
    b = blocks(i);
    blkPath = [mdl '/' b.name];
    if ~isfield(b, 'outputs') || isempty(b.outputs), continue; end

    for oi = 1:numel(b.outputs)
        out = b.outputs(oi);
        if ~isfield(out, 'target') || isempty(out.target), continue; end
        if ~startsWith(out.target, 'replace_constant:'), continue; end

        % Parse: replace_constant:SubsysName/ConstName
        spec = out.target(length('replace_constant:')+1:end);
        parts = strsplit(spec, '/');
        if numel(parts) == 2
            subName = parts{1};
            constName = parts{2};
            subPath = [mdl '/' subName];
            constPath = [subPath '/' constName];
        elseif numel(parts) == 1
            constName = parts{1};
            subPath = mdl;
            constPath = [mdl '/' constName];
        else
            warning('addProgrammaticBlocks:badSpec', 'Bad replace_constant spec: %s', out.target);
            continue;
        end

        try
            % Save position and consumers of the Constant block
            constPos = get_param(constPath, 'Position');
            cPH = get_param(constPath, 'PortHandles');
            cLine = get_param(cPH.Outport(1), 'Line');
            dstPorts = [];
            if cLine ~= -1
                dstPorts = get_param(cLine, 'DstPortHandle');
                delete_line(cLine);
            end
            delete_block(constPath);

            outPort = 1;
            if isfield(out, 'port'), outPort = out.port; end

            if strcmp(subPath, mdl)
                % Flat model: wire source block output directly to consumers
                srcPH = get_param(blkPath, 'PortHandles');
                if outPort > numel(srcPH.Outport), outPort = 1; end
                for j = 1:numel(dstPorts)
                    if dstPorts(j) ~= -1
                        add_line(mdl, srcPH.Outport(outPort), dstPorts(j), 'autorouting', 'smart');
                    end
                end
                fprintf('  Replaced %s with direct wire from %s/%d\n', constName, b.name, outPort);
            else
                % Hierarchical: replace Constant with Inport inside subsystem
                add_block('simulink/Sources/In1', constPath, 'Position', constPos);
                newPH = get_param(constPath, 'PortHandles');
                for j = 1:numel(dstPorts)
                    if dstPorts(j) ~= -1
                        add_line(subPath, newPH.Outport(1), dstPorts(j), 'autorouting', 'smart');
                    end
                end

                % Wire from source block to the new subsystem inport at top level
                subInPH = get_param(subPath, 'PortHandles');
                inpBlks = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Inport');
                for j = 1:numel(inpBlks)
                    if strcmp(get_param(inpBlks{j}, 'Name'), constName)
                        tgtPort = str2double(get_param(inpBlks{j}, 'Port'));
                        if tgtPort <= numel(subInPH.Inport)
                            srcPH = get_param(blkPath, 'PortHandles');
                            if outPort > numel(srcPH.Outport), outPort = 1; end
                            add_line(mdl, srcPH.Outport(outPort), subInPH.Inport(tgtPort), ...
                                'autorouting', 'smart');
                        end
                        break;
                    end
                end
                fprintf('  Replaced %s/%s with Inport, wired from %s/%d\n', subName, constName, b.name, outPort);
            end
            nWired = nWired + 1;
        catch ME
            warning('addProgrammaticBlocks:replaceConstFailed', ...
                'replace_constant failed for %s: %s', spec, ME.message);
        end
    end
end

% === Pass 2: Wire inputs ===
for i = 1:numel(blocks)
    b = blocks(i);
    blkPath = [mdl '/' b.name];
    if ~isfield(b, 'inputs') || isempty(b.inputs), continue; end

    try
        blkPH = get_param(blkPath, 'PortHandles');
    catch
        continue;  % block doesn't exist
    end

    for ii = 1:numel(b.inputs)
        inp = b.inputs(ii);
        srcType = 'block';
        if isfield(inp, 'source'), srcType = inp.source; end
        srcPort = 1;
        if isfield(inp, 'port'), srcPort = inp.port; end

        try
            switch srcType
                case 'clock'
                    clockPath = [mdl '/Clock'];
                    try get_param(clockPath, 'Handle');
                    catch, add_block('built-in/Clock', clockPath); end
                    srcPH = get_param(clockPath, 'PortHandles');
                    add_line(mdl, srcPH.Outport(1), blkPH.Inport(ii), 'autorouting', 'smart');

                case 'constant'
                    constName = [inp.signal '_const'];
                    constPath = [mdl '/' constName];
                    try get_param(constPath, 'Handle');
                    catch, add_block('simulink/Sources/Constant', constPath, 'Value', inp.signal); end
                    srcPH = get_param(constPath, 'PortHandles');
                    add_line(mdl, srcPH.Outport(1), blkPH.Inport(ii), 'autorouting', 'smart');

                case 'subsystem_outport'
                    % signal is 'SubsysName/portName' — find the port number
                    parts = strsplit(inp.signal, '/');
                    subPath = [mdl '/' parts{1}];
                    srcPH = get_param(subPath, 'PortHandles');
                    if numel(parts) > 1
                        % Try to find by outport name
                        outs = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Outport');
                        found = false;
                        for j = 1:numel(outs)
                            if strcmp(get_param(outs{j}, 'Name'), parts{2})
                                pNum = str2double(get_param(outs{j}, 'Port'));
                                add_line(mdl, srcPH.Outport(pNum), blkPH.Inport(ii), 'autorouting', 'smart');
                                found = true;
                                break;
                            end
                        end
                        if ~found && srcPort <= numel(srcPH.Outport)
                            add_line(mdl, srcPH.Outport(srcPort), blkPH.Inport(ii), 'autorouting', 'smart');
                        end
                    else
                        if srcPort <= numel(srcPH.Outport)
                            add_line(mdl, srcPH.Outport(srcPort), blkPH.Inport(ii), 'autorouting', 'smart');
                        end
                    end

                otherwise  % 'block'
                    srcBlkPath = [mdl '/' inp.signal];
                    srcPH = get_param(srcBlkPath, 'PortHandles');
                    if srcPort <= numel(srcPH.Outport)
                        add_line(mdl, srcPH.Outport(srcPort), blkPH.Inport(ii), 'autorouting', 'smart');
                    end
            end
            nWired = nWired + 1;
            fprintf('  Wired: %s -> %s/%d\n', inp.signal, b.name, ii);
        catch ME
            warning('addProgrammaticBlocks:wireFailed', ...
                'Failed to wire input %d of %s from %s: %s', ii, b.name, inp.signal, ME.message);
        end
    end
end

% === Pass 3: Wire outputs (non-replace_constant) ===
for i = 1:numel(blocks)
    b = blocks(i);
    blkPath = [mdl '/' b.name];
    if ~isfield(b, 'outputs') || isempty(b.outputs), continue; end

    try
        blkPH = get_param(blkPath, 'PortHandles');
    catch
        continue;
    end

    for oi = 1:numel(b.outputs)
        out = b.outputs(oi);
        if ~isfield(out, 'target') || isempty(out.target), continue; end
        if startsWith(out.target, 'replace_constant:'), continue; end  % already handled

        outPort = 1;
        if isfield(out, 'port'), outPort = out.port; end
        tgtPort = 1;
        if isfield(out, 'target_port'), tgtPort = out.target_port; end

        try
            tgtPath = [mdl '/' out.target];
            tgtPH = get_param(tgtPath, 'PortHandles');
            if outPort <= numel(blkPH.Outport) && tgtPort <= numel(tgtPH.Inport)
                add_line(mdl, blkPH.Outport(outPort), tgtPH.Inport(tgtPort), ...
                    'autorouting', 'smart');
                nWired = nWired + 1;
                fprintf('  Wired: %s/%d -> %s/%d\n', b.name, outPort, out.target, tgtPort);
            end
        catch ME
            warning('addProgrammaticBlocks:wireFailed', ...
                'Failed to wire %s/%d -> %s: %s', b.name, outPort, out.target, ME.message);
        end
    end
end

% === Pass 4: Terminate unused outputs ===
for i = 1:numel(blocks)
    b = blocks(i);
    if ~isfield(b, 'terminate') || isempty(b.terminate), continue; end

    blkPath = [mdl '/' b.name];
    try
        blkPH = get_param(blkPath, 'PortHandles');
    catch
        continue;
    end

    for ti = 1:numel(b.terminate)
        portNum = b.terminate(ti);
        termName = sprintf('Term_%s_%d', b.name, portNum);
        termPath = [mdl '/' termName];
        try
            add_block('simulink/Sinks/Terminator', termPath);
            termPH = get_param(termPath, 'PortHandles');
            add_line(mdl, blkPH.Outport(portNum), termPH.Inport(1), 'autorouting', 'smart');
            nWired = nWired + 1;
            fprintf('  Terminated: %s/%d\n', b.name, portNum);
        catch ME
            warning('addProgrammaticBlocks:terminateFailed', ...
                'Failed to terminate %s/%d: %s', b.name, portNum, ME.message);
        end
    end
end

fprintf('addProgrammaticBlocks: %d connections wired\n', nWired);

end
