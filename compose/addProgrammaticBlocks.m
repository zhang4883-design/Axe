function nAdded = addProgrammaticBlocks(mdl, blocks)
%ADDPROGRAMMATICBLOCKS Add Phase 8 blocks from a declarative spec.
%   nAdded = addProgrammaticBlocks(mdl, blocks)
%
%   Adds MATLAB Function blocks, Constants, Terminators, and wiring from a
%   declarative struct array. Replaces manual add_block/add_line scripts
%   with a data-driven approach for deterministic, fast Phase 8 execution.
%
%   Inputs:
%     mdl    — name of the open Simulink model
%     blocks — struct array, each with fields:
%
%       .name     — block name (e.g., 'Inverter_dq')
%       .type     — block type: 'MATLABFunction', 'Constant', 'Terminator',
%                   'Step', 'Integrator', 'Gain', 'Sum', 'Product',
%                   'FromWorkspace', 'Fcn', 'Mux', 'Block'
%       .code     — (MATLABFunction only) function code string
%       .value    — parameter value string:
%                   Constant: workspace variable name (e.g., 'Vi')
%                   Step: string for 'After' value, OR struct with fields
%                         .StepTime, .Before, .After (all strings)
%                   Integrator: IC string (e.g., '0')
%                   Gain: gain value string (e.g., 'Km')
%                   Sum/Product: inputs string (e.g., '+-', '**')
%                   Fcn: expression string (e.g., 'atan2(u(1), u(2))')
%                   Mux: number of inputs as string (e.g., '3')
%       .library  — (Block only) full Simulink library path
%                   (e.g., 'simulink/Discontinuities/Saturation')
%       .params   — (Block only) struct of Name/Value parameter pairs
%                   (e.g., struct('UpperLimit','25','LowerLimit','-25'))
%       .inputs   — (optional) struct array of input connections:
%           .signal  — signal name or block/port spec (e.g., 'thetaE/1')
%           .source  — 'block' (default): .signal is a block name, connect
%                      from its outport 1 (or .port if specified)
%                      'subsystem_outport': .signal is '<SubsysName>/<portNum>'
%                      'constant': auto-creates a Constant block named
%                      '<signal>_const' with Value=signal and wires it
%                      'clock': auto-creates a single Clock block and wires
%                      from it (shared across all inputs that request it)
%           .port    — (optional) source output port number (default: 1)
%       .outputs  — (optional) struct array of output connections:
%           .port    — output port number on this block (default: 1)
%           .target  — destination: block name or '<SubsysName>/<portNum>'
%                      If target is 'replace_constant:<SubsysPath>/<ConstName>',
%                      replaces the named Constant block inside a subsystem
%                      with an Inport and wires from this block's output.
%           .target_port — (optional) destination input port (default: 1)
%       .terminate — (optional) array of output port numbers to terminate
%
%   After adding all blocks and wiring, forces a diagram update so MATLAB
%   Function block ports are finalized.
%
%   Usage:
%     blocks(1).name = 'Inverter_dq';
%     blocks(1).type = 'MATLABFunction';
%     blocks(1).code = 'function [vds, vqs] = Inverter_dq(thetaE, Vi)\n...';
%     blocks(1).inputs(1) = struct('signal','thetaE','source','block','port',1);
%     blocks(1).inputs(2) = struct('signal','Vi_const','source','block','port',1);
%     blocks(1).outputs(1) = struct('port',1,'target','replace_constant:FluxLinkages/vds','target_port',1);
%     blocks(1).outputs(2) = struct('port',2,'target','replace_constant:FluxLinkages/vqs','target_port',1);
%
%     blocks(2).name = 'Vi_const';
%     blocks(2).type = 'Constant';
%     blocks(2).value = 'Vi';
%
%     nAdded = addProgrammaticBlocks(mdl, blocks);

nAdded = 0;

fprintf('addProgrammaticBlocks: adding %d blocks to %s\n', numel(blocks), mdl);

% Validate model is loaded
try
    get_param(mdl, 'Handle');
catch
    builderConfig('warn', sprintf('Model %s is not loaded', mdl));
    return;
end

% === Pass 1: Create all blocks ===
for i = 1:numel(blocks)
    b = blocks(i);
    blkPath = [mdl '/' b.name];

    % Skip if already exists
    try
        get_param(blkPath, 'Handle');
        fprintf('  %s already exists, skipping creation\n', b.name);
        continue;
    catch  % block does not exist — proceed to create it
    end

    switch b.type
        case 'MATLABFunction'
            add_block('simulink/User-Defined Functions/MATLAB Function', blkPath);
            sf = sfroot;
            chart = sf.find('-isa', 'Stateflow.EMChart', 'Path', blkPath);
            if ~isempty(chart)
                chart.Script = b.code;
            end
            fprintf('  Added MATLABFunction: %s\n', b.name);

        case 'Constant'
            add_block('simulink/Sources/Constant', blkPath, 'Value', b.value);
            fprintf('  Added Constant: %s = %s\n', b.name, b.value);

        case 'Step'
            add_block('built-in/Step', blkPath);
            if isfield(b, 'value')
                if isstruct(b.value)
                    % Struct with named fields: StepTime, Before, After
                    if isfield(b.value, 'StepTime')
                        set_param(blkPath, 'Time', b.value.StepTime);
                    end
                    if isfield(b.value, 'Before')
                        set_param(blkPath, 'Before', b.value.Before);
                    end
                    if isfield(b.value, 'After')
                        set_param(blkPath, 'After', b.value.After);
                    end
                else
                    % Scalar string: treat as 'After' value
                    set_param(blkPath, 'After', b.value);
                end
            end
            if isfield(b, 'step_time')
                set_param(blkPath, 'Time', b.step_time);
            end
            fprintf('  Added Step: %s\n', b.name);

        case 'Integrator'
            add_block('built-in/Integrator', blkPath);
            if isfield(b, 'value')
                set_param(blkPath, 'InitialCondition', b.value);
            end
            fprintf('  Added Integrator: %s\n', b.name);

        case 'Gain'
            add_block('built-in/Gain', blkPath);
            if isfield(b, 'value')
                set_param(blkPath, 'Gain', b.value);
            end
            fprintf('  Added Gain: %s\n', b.name);

        case 'Sum'
            add_block('built-in/Sum', blkPath);
            if isfield(b, 'value')
                set_param(blkPath, 'Inputs', b.value);
            end
            fprintf('  Added Sum: %s\n', b.name);

        case 'Product'
            add_block('built-in/Product', blkPath);
            if isfield(b, 'value')
                set_param(blkPath, 'Inputs', b.value);
            end
            fprintf('  Added Product: %s\n', b.name);

        case 'FromWorkspace'
            add_block('simulink/Sources/From Workspace', blkPath, ...
                'VariableName', b.value, 'SampleTime', '0', 'Interpolate', 'on');
            fprintf('  Added FromWorkspace: %s (%s)\n', b.name, b.value);

        case 'Fcn'
            add_block('simulink/User-Defined Functions/Fcn', blkPath, 'Expr', b.value);
            % Fcn blocks with u(1),u(2)... need a Mux; add it automatically
            if isfield(b, 'inputs') && numel(b.inputs) > 1
                muxName = [b.name '_Mux'];
                muxPath = [mdl '/' muxName];
                add_block('simulink/Signal Routing/Mux', muxPath, ...
                    'Inputs', num2str(numel(b.inputs)));
                muxPH = get_param(muxPath, 'PortHandles');
                blkPHi = get_param(blkPath, 'PortHandles');
                add_line(mdl, muxPH.Outport(1), blkPHi.Inport(1), 'autorouting', 'smart');
                fprintf('  Added Mux: %s (%d inputs)\n', muxName, numel(b.inputs));
                % Redirect block inputs to the Mux instead
                b.mux_name = muxName;
                blocks(i).mux_name = muxName;
            end
            fprintf('  Added Fcn: %s = %s\n', b.name, b.value);

        case 'Mux'
            nInputs = '2';
            if isfield(b, 'value'), nInputs = b.value; end
            add_block('simulink/Signal Routing/Mux', blkPath, 'Inputs', nInputs);
            fprintf('  Added Mux: %s (%s inputs)\n', b.name, nInputs);

        case 'Terminator'
            add_block('simulink/Sinks/Terminator', blkPath);
            fprintf('  Added Terminator: %s\n', b.name);

        case 'Block'
            % Generic block: b.library is the full library path,
            % b.params is an optional struct of Name/Value pairs.
            add_block(b.library, blkPath);
            if isfield(b, 'params') && isstruct(b.params)
                paramNames = fieldnames(b.params);
                for k = 1:numel(paramNames)
                    set_param(blkPath, paramNames{k}, b.params.(paramNames{k}));
                end
            end
            fprintf('  Added Block: %s (%s)\n', b.name, b.library);

        otherwise
            builderConfig('warn', sprintf('unknown block type %s for %s', b.type, b.name));
            continue;
    end
    nAdded = nAdded + 1;
end

% === Force diagram update so MATLAB Function ports are correct ===
hasMatlabFcn = false;
for i = 1:numel(blocks)
    if strcmp(blocks(i).type, 'MATLABFunction')
        hasMatlabFcn = true;
        break;
    end
end
if hasMatlabFcn
    try
        set_param(mdl, 'SimulationCommand', 'update');
        fprintf('  Diagram updated (MATLAB Function ports finalized)\n');
    catch ME
        builderConfig('warn', sprintf('diagram update failed: %s', ME.message));
    end
end

% === Pass 2: Handle replace_constant targets ===
for i = 1:numel(blocks)
    b = blocks(i);
    if ~isfield(b, 'outputs') || isempty(b.outputs), continue; end
    for oi = 1:numel(b.outputs)
        out = b.outputs(oi);
        if ~isfield(out, 'target') || isempty(out.target), continue; end
        if ~startsWith(out.target, 'replace_constant:'), continue; end

        % Parse: replace_constant:SubsysName/ConstName (hierarchical)
        %    or: replace_constant:ConstName (flat model — no subsystem)
        spec = out.target(length('replace_constant:')+1:end);
        parts = strsplit(spec, '/');
        if numel(parts) == 2
            subName = parts{1};
            constName = parts{2};
            subPath = [mdl '/' subName];
            constPath = [subPath '/' constName];
        elseif numel(parts) == 1
            % Flat model: Constant is at top level
            constName = parts{1};
            subPath = mdl;
            constPath = [mdl '/' constName];
        else
            builderConfig('warn', sprintf('bad replace_constant spec: %s', out.target));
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

            if strcmp(subPath, mdl)
                % Flat model: wire source block output directly to consumers
                srcBlkPath = [mdl '/' b.name];
                srcPH = get_param(srcBlkPath, 'PortHandles');
                srcOutPort = out.port;
                if srcOutPort > numel(srcPH.Outport)
                    srcOutPort = 1;
                end
                for j = 1:numel(dstPorts)
                    if dstPorts(j) ~= -1
                        add_line(mdl, srcPH.Outport(srcOutPort), dstPorts(j), 'autorouting', 'smart');
                    end
                end
                fprintf('  Replaced Constant %s with direct wire from %s\n', constName, b.name);
            else
                % Hierarchical model: replace Constant with Inport
                add_block('simulink/Sources/In1', constPath, 'Position', constPos);
                newPH = get_param(constPath, 'PortHandles');
                for j = 1:numel(dstPorts)
                    if dstPorts(j) ~= -1
                        add_line(subPath, newPH.Outport(1), dstPorts(j), 'autorouting', 'smart');
                    end
                end
                fprintf('  Replaced Constant %s/%s with Inport\n', get_param(subPath,'Name'), constName);
            end
        catch ME
            builderConfig('warn', sprintf('replace_constant failed for %s: %s', spec, ME.message));
        end
    end
end

% === Pass 3: Wire inputs ===
for i = 1:numel(blocks)
    b = blocks(i);
    blkPath = [mdl '/' b.name];
    if ~isfield(b, 'inputs') || isempty(b.inputs), continue; end

    % If this Fcn block has a Mux, wire inputs to the Mux ports instead
    if isfield(b, 'mux_name') && ~isempty(b.mux_name)
        blkPH = get_param([mdl '/' b.mux_name], 'PortHandles');
    else
        blkPH = get_param(blkPath, 'PortHandles');
    end

    for ii = 1:numel(b.inputs)
        inp = b.inputs(ii);
        srcType = 'block';
        if isfield(inp, 'source'), srcType = inp.source; end
        srcPort = 1;
        if isfield(inp, 'port'), srcPort = inp.port; end

        try
            if strcmp(srcType, 'clock')
                % Auto-create a shared Clock block
                clockPath = [mdl '/Clock'];
                try
                    get_param(clockPath, 'Handle');
                catch
                    add_block('built-in/Clock', clockPath);
                    fprintf('  Auto-created Clock block\n');
                end
                srcPH = get_param(clockPath, 'PortHandles');
                add_line(mdl, srcPH.Outport(1), blkPH.Inport(ii), 'autorouting', 'smart');
                fprintf('  Wired: Clock/1 -> %s/%d\n', b.name, ii);
            elseif strcmp(srcType, 'constant')
                % Auto-create a Constant block for this signal
                constName = [inp.signal '_const'];
                constPath = [mdl '/' constName];
                try
                    get_param(constPath, 'Handle');
                catch
                    % Block does not exist yet — create it
                    add_block('simulink/Sources/Constant', constPath, ...
                        'Value', inp.signal);
                    fprintf('  Auto-created Constant: %s = %s\n', constName, inp.signal);
                end
                srcPH = get_param(constPath, 'PortHandles');
                add_line(mdl, srcPH.Outport(1), blkPH.Inport(ii), 'autorouting', 'smart');
                fprintf('  Wired: %s/1 -> %s/%d\n', constName, b.name, ii);
            else
                srcBlkPath = [mdl '/' inp.signal];
                srcPH = get_param(srcBlkPath, 'PortHandles');
                if srcPort <= numel(srcPH.Outport)
                    add_line(mdl, srcPH.Outport(srcPort), blkPH.Inport(ii), 'autorouting', 'smart');
                    fprintf('  Wired: %s/%d -> %s/%d\n', inp.signal, srcPort, b.name, ii);
                end
            end
        catch ME
            builderConfig('warn', sprintf('failed to wire input %d of %s from %s: %s', ...
                ii, b.name, inp.signal, ME.message));
        end
    end
end

% === Pass 4: Wire outputs (non-replace_constant) ===
for i = 1:numel(blocks)
    b = blocks(i);
    blkPath = [mdl '/' b.name];
    if ~isfield(b, 'outputs') || isempty(b.outputs), continue; end

    blkPH = get_param(blkPath, 'PortHandles');

    for oi = 1:numel(b.outputs)
        out = b.outputs(oi);
        if startsWith(out.target, 'replace_constant:')
            % Already handled in Pass 2, now wire from this block's output
            % to the subsystem's new Inport
            spec = out.target(length('replace_constant:')+1:end);
            parts = strsplit(spec, '/');
            if numel(parts) == 1
                % Flat model: Pass 2 already wired directly, skip
                continue;
            end
            subName = parts{1};
            subPath = [mdl '/' subName];

            try
                subInPH = get_param(subPath, 'PortHandles');
                % Find which inport corresponds to the replaced constant
                % (it's the last one added)
                inpBlks = find_system(subPath, 'SearchDepth', 1, 'BlockType', 'Inport');
                for j = 1:numel(inpBlks)
                    if strcmp(get_param(inpBlks{j}, 'Name'), parts{2})
                        tgtPort = str2double(get_param(inpBlks{j}, 'Port'));
                        if tgtPort <= numel(subInPH.Inport)
                            outPort = 1;
                            if isfield(out, 'port'), outPort = out.port; end
                            add_line(mdl, blkPH.Outport(outPort), subInPH.Inport(tgtPort), ...
                                'autorouting', 'smart');
                            fprintf('  Wired: %s/%d -> %s (Inport %s)\n', ...
                                b.name, outPort, subName, parts{2});
                        end
                        break;
                    end
                end
            catch ME
                builderConfig('warn', sprintf('failed to wire output to %s: %s', subName, ME.message));
            end
        else
            % Direct target: block name or subsystem/port
            outPort = 1;
            if isfield(out, 'port'), outPort = out.port; end
            tgtPort = 1;
            if isfield(out, 'target_port'), tgtPort = out.target_port; end

            try
                tgtPath = [mdl '/' out.target];
                tgtPH = get_param(tgtPath, 'PortHandles');
                add_line(mdl, blkPH.Outport(outPort), tgtPH.Inport(tgtPort), ...
                    'autorouting', 'smart');
                fprintf('  Wired: %s/%d -> %s/%d\n', b.name, outPort, out.target, tgtPort);
            catch ME
                builderConfig('warn', sprintf('failed to wire %s/%d -> %s: %s', ...
                    b.name, outPort, out.target, ME.message));
            end
        end
    end
end

% === Pass 5: Terminate unused outputs ===
for i = 1:numel(blocks)
    b = blocks(i);
    if ~isfield(b, 'terminate') || isempty(b.terminate), continue; end

    blkPath = [mdl '/' b.name];
    blkPH = get_param(blkPath, 'PortHandles');

    for ti = 1:numel(b.terminate)
        portNum = b.terminate(ti);
        termName = sprintf('Term_%s_%d', b.name, portNum);
        termPath = [mdl '/' termName];
        try
            add_block('simulink/Sinks/Terminator', termPath);
            termPH = get_param(termPath, 'PortHandles');
            add_line(mdl, blkPH.Outport(portNum), termPH.Inport(1), 'autorouting', 'smart');
            fprintf('  Terminated: %s/%d\n', b.name, portNum);
        catch ME
            builderConfig('warn', sprintf('failed to terminate %s/%d: %s', b.name, portNum, ME.message));
        end
    end
end

fprintf('addProgrammaticBlocks: added %d blocks\n', nAdded);

end
