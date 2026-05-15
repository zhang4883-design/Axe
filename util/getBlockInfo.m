function info = getBlockInfo(library)
%GETBLOCKINFO Extract block documentation from a live Simulink installation.
%   info = getBlockInfo(library)
%
%   Instantiates the block in a temporary model and extracts:
%     - Block description (physics/math)
%     - Port count and labels (signal ports)
%     - Physical port domains (Simscape blocks — via domain probing)
%     - Dialog parameters (filtered to physics-relevant ones)
%     - Parameter enum options
%
%   For Simscape blocks, automatically probes each physical port (LConn/RConn)
%   against domain references to determine whether it is electrical, translational,
%   rotational, thermal, hydraulic, or physical_signal. This eliminates guessing
%   port mappings for unknown blocks.
%
%   This replaces a static lookup table by querying the real Simulink library.
%   The LLM reads this output to understand port contracts and wiring.
%
%   Input:
%     library — full Simulink library path (e.g., 'simulink/Continuous/PID Controller')
%
%   Output:
%     info — struct with fields:
%       .library      — the library path (echo back)
%       .blockType    — Simulink BlockType string
%       .description  — BlockDescription text (math/physics of the block)
%       .ports        — struct with .numInputs, .numOutputs, .numLConn, .numRConn
%       .isSimscape   — true if block has physical (conserving/PS) ports
%       .physicalPorts — (Simscape only) struct array:
%                        .id ('LConn1','RConn2',...), .side, .index, .domain
%                        Domain is one of: 'electrical', 'translational',
%                        'rotational', 'thermal', 'hydraulic', 'physical_signal',
%                        or 'unknown'
%       .portLabels   — struct with .inputs{}, .outputs{} (cell arrays of label strings)
%       .params       — struct array of physics-relevant parameters:
%                       .name, .value, .type, .options (enum values if any)
%       .isMasked     — true if block is a masked subsystem
%
%   Example (Simulink):
%     info = getBlockInfo('simulink/Continuous/PID Controller');
%     % info.params includes Controller, P, I, D, N, AntiWindupMode, etc.
%
%   Example (Simscape — multi-domain):
%     info = getBlockInfo('fl_lib/Electrical/Electrical Elements/Translational Electromechanical Converter');
%     % info.physicalPorts:
%     %   LConn1 = electrical, LConn2 = translational
%     %   RConn1 = electrical, RConn2 = translational
%
%   Example (Simscape — controlled source with PS input):
%     info = getBlockInfo('fl_lib/Electrical/Electrical Sources/Controlled Voltage Source');
%     % info.physicalPorts:
%     %   LConn1 = electrical, RConn1 = physical_signal, RConn2 = electrical

info = struct();
info.library = library;

% Create temp model
tempMdl = 'getBlockInfo_temp__';
try close_system(tempMdl, 0); catch; end
try
    new_system(tempMdl);
    blkPath = [tempMdl '/blk'];
    add_block(library, blkPath);
catch ME
    info.error = sprintf('Cannot add block "%s": %s', library, ME.message);
    try close_system(tempMdl, 0); catch; end
    return;
end

% === Block type ===
info.blockType = get_param(blkPath, 'BlockType');

% === Description ===
info.description = get_param(blkPath, 'BlockDescription');

% === Mask check ===
info.isMasked = strcmp(get_param(blkPath, 'Mask'), 'on');

% === Ports ===
ports = get_param(blkPath, 'Ports');
info.ports.numInputs = ports(1);
info.ports.numOutputs = ports(2);

% === Port labels ===
info.portLabels.inputs = repmat({''}, 1, ports(1));
info.portLabels.outputs = repmat({''}, 1, ports(2));

if info.isMasked
    % Extract port labels from MaskDisplay commands
    try
        maskDisp = get_param(blkPath, 'MaskDisplay');
        % If MaskDisplay calls a function, try to evaluate it
        if contains(maskDisp, 'port_label')
            labelStr = maskDisp;
        else
            % Try to evaluate the display command to get the string
            try
                h = get_param(blkPath, 'Handle');
                labelStr = evalc('eval(maskDisp)');
            catch
                labelStr = maskDisp;
            end
        end
        % Parse port_label('input', N, 'label') calls
        [tokens] = regexp(labelStr, 'port_label\s*\(\s*''(input|output)''\s*,\s*(\d+)\s*,\s*''([^'']*?)''', 'tokens');
        for k = 1:numel(tokens)
            tok = tokens{k};
            direction = tok{1};
            portNum = str2double(tok{2});
            label = regexprep(tok{3}, '\\rm', '');  % strip \rm formatting
            if strcmp(direction, 'input') && portNum <= ports(1)
                info.portLabels.inputs{portNum} = label;
            elseif strcmp(direction, 'output') && portNum <= ports(2)
                info.portLabels.outputs{portNum} = label;
            end
        end
    catch
        % Port labels unavailable
    end
end

% === Physical ports (Simscape) ===
ph = get_param(blkPath, 'PortHandles');
nLConn = 0; nRConn = 0;
if isfield(ph, 'LConn'), nLConn = numel(ph.LConn); end
if isfield(ph, 'RConn'), nRConn = numel(ph.RConn); end
info.ports.numLConn = nLConn;
info.ports.numRConn = nRConn;
info.isSimscape = (nLConn + nRConn) > 0;

if info.isSimscape
    % Domain-probe each physical port to determine its domain
    info.physicalPorts = struct('id', {}, 'side', {}, 'index', {}, 'domain', {});

    % Add reference blocks for each domain to probe against
    domainRefs = {
        'electrical',       'fl_lib/Electrical/Electrical Elements/Electrical Reference'
        'translational',    'fl_lib/Mechanical/Translational Elements/Mechanical Translational Reference'
        'rotational',       'fl_lib/Mechanical/Rotational Elements/Mechanical Rotational Reference'
        'thermal',          'fl_lib/Thermal/Thermal Elements/Thermal Reference'
        'hydraulic',        'fl_lib/Hydraulic/Hydraulic Elements/Hydraulic Reference'
    };

    % Add PS-Simulink converter to test Physical Signal ports
    psTestPath = [tempMdl '/ps_test'];
    try
        add_block('nesl_utility/PS-Simulink Converter', psTestPath);
        hasPSBlock = true;
    catch
        hasPSBlock = false;
    end

    % Add domain references
    refPaths = {};
    refDomains = {};
    for d = 1:size(domainRefs, 1)
        refName = sprintf('ref_%s', domainRefs{d, 1});
        refPath = [tempMdl '/' refName];
        try
            add_block(domainRefs{d, 2}, refPath);
            refPaths{end+1} = refPath; %#ok<AGROW>
            refDomains{end+1} = domainRefs{d, 1}; %#ok<AGROW>
        catch
            % Domain library not available (no license)
        end
    end

    % Probe each LConn port
    for lp = 1:nLConn
        portId = sprintf('LConn%d', lp);
        domain = probePortDomain(tempMdl, 'blk', portId, refPaths, refDomains, psTestPath, hasPSBlock);
        info.physicalPorts(end+1) = struct('id', portId, 'side', 'left', ...
            'index', lp, 'domain', domain);
    end

    % Probe each RConn port
    for rp = 1:nRConn
        portId = sprintf('RConn%d', rp);
        domain = probePortDomain(tempMdl, 'blk', portId, refPaths, refDomains, psTestPath, hasPSBlock);
        info.physicalPorts(end+1) = struct('id', portId, 'side', 'right', ...
            'index', rp, 'domain', domain);
    end
end

% === Dialog parameters (filtered) ===
dp = get_param(blkPath, 'DialogParameters');
paramNames = fieldnames(dp);

% Filter out noise: data type, code generation, internal params
skipPatterns = {'DataType', 'OutMin', 'OutMax', 'Accum', 'ProdOut', ...
    'RndMeth', 'LockScale', 'SaturateOnInteger', 'StateIdentifier', ...
    'MustResolve', 'StateAttributes', 'CopyOut', 'ConstantOut', ...
    'PProdOut', 'IProdOut', 'DProdOut', 'NProdOut', ...
    'PGainOut', 'IGainOut', 'DGainOut', 'NGainOut', ...
    'SumOut', 'SumI1', 'SumI2', 'SumI3', 'SumI4', 'SumD', 'SumNum', 'SumDen', ...
    'SumAccum', 'IntegratorOut', 'FilterOut', 'FilterDiff', ...
    'ReciprocalOut', 'DivideOut', 'UdiffTs', 'NTsProd', 'UintegralTs', ...
    'UngainTs', 'ClampingZero', 'FilterDenConstant', 'PCopyOut', 'NCopyOut', ...
    'KbOut', 'KtOut', 'SaturationOut', 'Differentiator'};

params = struct('name', {}, 'value', {}, 'type', {}, 'options', {});
for i = 1:numel(paramNames)
    pn = paramNames{i};

    % Skip internal/codegen params
    skip = false;
    for j = 1:numel(skipPatterns)
        if contains(pn, skipPatterns{j})
            skip = true; break;
        end
    end
    if skip, continue; end

    % Get value
    val = get_param(blkPath, pn);
    if ~ischar(val) || numel(val) > 80
        continue;  % Skip non-string or very long values
    end

    p = dp.(pn);
    entry.name = pn;
    entry.value = val;
    entry.type = p.Type;
    if isfield(p, 'Enum') && ~isempty(p.Enum)
        entry.options = p.Enum;
    else
        entry.options = {};
    end
    params(end+1) = entry; %#ok<AGROW>
end
info.params = params;

% === Cleanup ===
close_system(tempMdl, 0);

% === Print summary ===
fprintf('getBlockInfo: %s\n', library);
fprintf('  Type: %s | Masked: %s | Ports: %d in, %d out', ...
    info.blockType, mat2str(info.isMasked), info.ports.numInputs, info.ports.numOutputs);
if info.isSimscape
    fprintf(' | Physical: %d LConn, %d RConn', info.ports.numLConn, info.ports.numRConn);
end
fprintf('\n');
if ~isempty(info.description)
    descShort = info.description(1:min(120, end));
    if numel(info.description) > 120, descShort = [descShort '...']; end
    fprintf('  Desc: %s\n', descShort);
end

% Physical port domains (Simscape)
if info.isSimscape && ~isempty(info.physicalPorts)
    fprintf('  Physical ports:\n');
    for k = 1:numel(info.physicalPorts)
        pp = info.physicalPorts(k);
        fprintf('    %-8s  domain: %s\n', pp.id, pp.domain);
    end
end

% Signal port labels
hasLabels = false;
for k = 1:numel(info.portLabels.inputs)
    if ~isempty(info.portLabels.inputs{k}), hasLabels = true; break; end
end
if hasLabels
    fprintf('  Signal port labels:\n');
    for k = 1:numel(info.portLabels.inputs)
        lbl = info.portLabels.inputs{k};
        if isempty(lbl), lbl = '(signal)'; end
        fprintf('    In %d: %s\n', k, lbl);
    end
    for k = 1:numel(info.portLabels.outputs)
        lbl = info.portLabels.outputs{k};
        if isempty(lbl), lbl = '(signal)'; end
        fprintf('    Out %d: %s\n', k, lbl);
    end
end
fprintf('  Params (%d):\n', numel(info.params));
for k = 1:min(15, numel(info.params))
    if ~isempty(info.params(k).options)
        fprintf('    %-30s = %-15s [%s]\n', info.params(k).name, ...
            info.params(k).value, strjoin(info.params(k).options, '|'));
    else
        fprintf('    %-30s = %s\n', info.params(k).name, info.params(k).value);
    end
end
if numel(info.params) > 15
    fprintf('    ... +%d more\n', numel(info.params) - 15);
end

end

%% ===== Local function: Domain probe =====
function domain = probePortDomain(mdl, blkName, portId, refPaths, refDomains, psTestPath, hasPSBlock)
%PROBEPORTDOMAIN Determine the physical domain of a Simscape port by trial connection.
%   Tries connecting the port to each domain reference. Simscape enforces
%   domain matching at connection time — a successful connection reveals the domain.
%   Also tests for Physical Signal (PS) ports via PS-Simulink converter.

domain = 'unknown';
srcPort = sprintf('%s/%s', blkName, portId);

% Try each domain reference
for d = 1:numel(refPaths)
    refName = get_param(refPaths{d}, 'Name');
    dstPort = sprintf('%s/LConn1', refName);
    try
        lh = add_line(mdl, srcPort, dstPort);
        % Success — this port matches this domain
        delete_line(lh);
        domain = refDomains{d};
        return;
    catch
        % Domain mismatch — try next
    end
end

% Try Physical Signal (PS) — connect to PS-Simulink converter LConn1
if hasPSBlock
    psName = get_param(psTestPath, 'Name');
    dstPort = sprintf('%s/LConn1', psName);
    try
        lh = add_line(mdl, srcPort, dstPort);
        delete_line(lh);
        domain = 'physical_signal';
        return;
    catch
        % Not a PS port either
    end
end

end
