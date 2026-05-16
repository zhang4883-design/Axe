function [mdl, meta, info] = simeventsBuilder(varargin)
%SIMEVENTSBUILDER Build SimEvents discrete-event simulation models from spec structs.
%
%   [mdl, meta, info] = simeventsBuilder(spec, modelName)
%   [mdl, meta, info] = simeventsBuilder(spec, modelName, Name, Value, ...)
%   info = simeventsBuilder('info')
%
%   Creates discrete-event simulation models using SimEvents (R2025b).
%   Builds entity flow networks: generators, queues, servers, switches,
%   gates, terminators — with optional signal I/O via Message Send/Receive.
%
%   Mode 1: Info query
%     info = simeventsBuilder('info')
%
%   Mode 2: Build
%     [mdl, meta, info] = simeventsBuilder(spec, modelName, ...)
%
%   Inputs:
%     spec - struct describing the discrete-event system:
%       .blocks       - struct array, one per DES block:
%           .name       - string, block instance name
%           .type       - string: 'generator', 'queue', 'server', 'terminator',
%                         'gate', 'output_switch', 'input_switch', 'delay',
%                         'resource_pool', 'resource_acquirer', 'resource_releaser',
%                         'batch_creator', 'batch_splitter', 'replicator',
%                         'entity_store', 'entity_find', 'entity_selector'
%           .parameters - (optional) struct of parameter name-value pairs
%           .actions    - (optional) struct with entry/exit/service actions:
%               .entry           - string, MATLAB action on entity entry
%               .exit            - string, MATLAB action on entity exit
%               .generate        - string, action when entity generated
%               .service_complete - string, action on service completion
%               .blocked         - string, action when blocked
%       .connections  - struct array for entity flow wiring:
%           .from       - string, source block name
%           .from_port  - (optional) integer, source output port (default: 1)
%           .to         - string, destination block name
%           .to_port    - (optional) integer, dest input port (default: 1)
%       .attributes   - (optional) struct array of entity attributes:
%           .name       - string, attribute name
%           .initial    - (optional) value or string, initial value
%       .signal_inputs  - (optional) struct array for Simulink->DES bridging:
%           .name       - string, Inport name (Simulink signal)
%           .target     - string, target block name
%           .target_port - (optional) integer, which input port on target
%           .use_message - (optional) logical, wrap in Message Send (default: false)
%       .signal_outputs - (optional) struct array for DES->Simulink bridging:
%           .name       - string, Outport name
%           .source     - string, source block name
%           .source_port - (optional) integer, which output port
%           .use_message - (optional) logical, unwrap via Message Receive (default: false)
%       .resources    - (optional) struct array of resource pools:
%           .name       - string, resource name
%           .amount     - integer, initial resource amount
%
%     --- Hybrid DES-Continuous fields (optional) ---
%       .simulink_functions - (optional) struct array for callable Simulink Functions:
%           .name       - string, function name (e.g., 'startFilling')
%           .arguments  - cell array of input argument names (e.g., {'capacity'})
%           .returns    - cell array of output argument names (e.g., {'fillLevel'})
%           .body       - struct array of blocks inside the function:
%               .name       - string, block name
%               .type       - string, block type (e.g., 'DataStoreWrite', 'Gain')
%               .library    - string, full library path
%               .parameters - struct of block parameters
%           .body_wiring - struct array of connections inside function:
%               .from       - string, source (use 'arg:name' for arguments)
%               .from_port  - integer
%               .to         - string, dest (use 'ret:name' for returns)
%               .to_port    - integer
%       .continuous_dynamics - (optional) struct array of continuous-time blocks:
%           .name       - string, block instance name
%           .type       - string: 'integrator', 'transfer_fcn', 'gain',
%                         'sum', 'constant', 'product', 'math_function'
%           .parameters - struct of block parameters
%       .continuous_wiring - (optional) struct array wiring continuous blocks:
%           .from       - string, source block name (or 'DataStoreRead:StoreName')
%           .from_port  - integer (default: 1)
%           .to         - string, dest block name (or 'DataStoreWrite:StoreName')
%           .to_port    - integer (default: 1)
%       .hit_crossings - (optional) struct array of threshold event detectors:
%           .name       - string, block name
%           .offset     - string, crossing threshold (default: '0')
%           .direction  - string: 'rising', 'falling', 'either' (default: 'rising')
%           .source     - string, continuous block feeding this detector
%           .source_port - integer (default: 1)
%           .target     - (optional) string, DES block to notify (via Message Send)
%           .target_port - (optional) integer
%       .data_stores  - (optional) struct array of shared data stores:
%           .name       - string, data store name
%           .initial_value - string, initial value (default: '0')
%
%       .description  - (optional) string
%
%     modelName - string, name for the Simulink model
%
%   Name-Value pairs:
%     'StopTime'    - string (default: '100')
%     'Layout'      - logical (default: true), auto-arrange blocks
%     'EntityType'  - string (default: 'Structured'), 'Structured' or 'Anonymous'
%
%   Outputs:
%     mdl  - string, model name
%     meta - struct with:
%       .model_name   - string
%       .blocks       - struct array with .name, .type, .block_path
%       .n_blocks     - integer
%       .n_connections - integer
%       .interface    - buildInterface-compatible struct
%     info - struct with:
%       .elapsed_s  - double
%       .warnings   - cell array
%
%   Example (M/M/1 queue):
%     spec.blocks(1) = struct('name','Arrivals','type','generator', ...
%         'parameters',struct('Period','2'), 'actions',struct());
%     spec.blocks(2) = struct('name','Buffer','type','queue', ...
%         'parameters',struct('Capacity','50','QueueType','FIFO'), 'actions',struct());
%     spec.blocks(3) = struct('name','Server','type','server', ...
%         'parameters',struct('ServiceTimeValue','1.5'), 'actions',struct());
%     spec.blocks(4) = struct('name','Sink','type','terminator', ...
%         'parameters',struct(), 'actions',struct());
%     spec.connections(1) = struct('from','Arrivals','from_port',1,'to','Buffer','to_port',1);
%     spec.connections(2) = struct('from','Buffer','from_port',1,'to','Server','to_port',1);
%     spec.connections(3) = struct('from','Server','from_port',1,'to','Sink','to_port',1);
%     [mdl, meta] = simeventsBuilder(spec, 'mm1_queue');
%
%   See also: stateflowBuilder, odeBuilder, simscapeBuilder

%% Mode 1: Info query
if nargin == 1 && ischar(varargin{1}) && strcmp(varargin{1}, 'info')
    mdl = struct();
    mdl.name = 'simeventsBuilder';
    mdl.description = 'Builds SimEvents discrete-event simulation models (queuing networks, resource allocation, manufacturing lines)';
    mdl.capabilities = {'queuing_networks', 'resource_allocation', ...
                        'manufacturing_lines', 'packet_networks', ...
                        'supply_chains', 'service_systems', ...
                        'entity_routing', 'batch_processing', ...
                        'hybrid_des_continuous', 'simulink_functions', ...
                        'hit_crossing_events', 'continuous_dynamics'};
    mdl.accepts = {'des_spec', 'queuing_spec', 'process_flow_spec'};
    mdl.requires = {'blocks', 'connections'};
    mdl.block_types = {'generator', 'queue', 'server', 'terminator', ...
                       'gate', 'output_switch', 'input_switch', 'delay', ...
                       'resource_pool', 'resource_acquirer', 'resource_releaser', ...
                       'batch_creator', 'batch_splitter', 'replicator', ...
                       'entity_store', 'entity_find', 'entity_selector', ...
                       'message_send', 'message_receive', 'discrete_event_chart'};
    mdl.hybrid_fields = {'simulink_functions', 'continuous_dynamics', ...
                         'continuous_wiring', 'hit_crossings', 'data_stores'};
    meta = []; info = [];
    return;
end

%% Mode 2: Build
tStart = tic;
warnings = {};

% Parse inputs
p = inputParser;
p.addRequired('spec', @isstruct);
p.addRequired('modelName', @ischar);
p.addParameter('StopTime', '100', @ischar);
p.addParameter('Layout', true, @islogical);
p.addParameter('EntityType', 'Structured', @ischar);
p.parse(varargin{:});

spec = p.Results.spec;
modelName = p.Results.modelName;
stopTime = p.Results.StopTime;
doLayout = p.Results.Layout;
entityType = p.Results.EntityType;

% Validate required fields
assert(isfield(spec, 'blocks') && ~isempty(spec.blocks), ...
    'simeventsBuilder:missingField', 'spec.blocks is required');
assert(isfield(spec, 'connections') && ~isempty(spec.connections), ...
    'simeventsBuilder:missingField', 'spec.connections is required');

% Defaults
if ~isfield(spec, 'attributes'), spec.attributes = []; end
if ~isfield(spec, 'signal_inputs'), spec.signal_inputs = []; end
if ~isfield(spec, 'signal_outputs'), spec.signal_outputs = []; end
if ~isfield(spec, 'resources'), spec.resources = []; end
% Hybrid DES-continuous defaults
if ~isfield(spec, 'simulink_functions'), spec.simulink_functions = []; end
if ~isfield(spec, 'continuous_dynamics'), spec.continuous_dynamics = []; end
if ~isfield(spec, 'continuous_wiring'), spec.continuous_wiring = []; end
if ~isfield(spec, 'hit_crossings'), spec.hit_crossings = []; end
if ~isfield(spec, 'data_stores'), spec.data_stores = []; end

% Determine if hybrid mode
isHybrid = ~isempty(spec.simulink_functions) || ~isempty(spec.continuous_dynamics) || ...
           ~isempty(spec.hit_crossings) || ~isempty(spec.data_stores);

%% License check
if ~license('test', 'SimEvents')
    mdl = '';
    meta = struct('fallback', true, 'missing_toolbox', 'SimEvents', ...
        'message', 'SimEvents not licensed.');
    info = struct('elapsed_s', toc(tStart), 'fallback', true, ...
        'warnings', {{'SimEvents not licensed'}});
    fprintf('simeventsBuilder: SimEvents not licensed.\n');
    return;
end

%% Create model
if bdIsLoaded(modelName)
    close_system(modelName, 0);
end
new_system(modelName);
open_system(modelName);

fprintf('simeventsBuilder: Creating "%s" (%d blocks, %d connections)\n', ...
    modelName, numel(spec.blocks), numel(spec.connections));

%% Add DES blocks
blockPaths = containers.Map();  % name -> block path
blockMeta = struct('name', {}, 'type', {}, 'block_path', {});

yPos = 100;
xPos = 100;
xSpacing = 200;

for i = 1:numel(spec.blocks)
    blk = spec.blocks(i);
    blkPath = [modelName '/' blk.name];

    % Get library path for this block type
    libPath = getLibraryPath(blk.type);
    if isempty(libPath)
        warnings{end+1} = sprintf('Unknown block type "%s" for "%s"', blk.type, blk.name); %#ok<AGROW>
        continue;
    end

    % Add block
    try
        add_block(libPath, blkPath, 'Position', [xPos, yPos, xPos+100, yPos+60]);
    catch ME
        warnings{end+1} = sprintf('Cannot add "%s" (%s): %s', blk.name, blk.type, ME.message); %#ok<AGROW>
        continue;
    end

    % Set entity type on generators
    if strcmp(blk.type, 'generator')
        try
            set_param(blkPath, 'EntityType', entityType);
        catch
        end
    end

    % Set parameters
    if isfield(blk, 'parameters') && isstruct(blk.parameters) && ~isempty(fieldnames(blk.parameters))
        setBlockParams(blkPath, blk.parameters, blk.name, warnings);
    end

    % Set actions
    if isfield(blk, 'actions') && isstruct(blk.actions) && ~isempty(fieldnames(blk.actions))
        setBlockActions(blkPath, blk.actions, blk.type, blk.name, warnings);
    end

    % Set attributes on generators
    if strcmp(blk.type, 'generator') && ~isempty(spec.attributes)
        setGeneratorAttributes(blkPath, spec.attributes, blk.name, warnings);
    end

    blockPaths(blk.name) = blkPath;
    blockMeta(end+1).name = blk.name; %#ok<AGROW>
    blockMeta(end).type = blk.type;
    blockMeta(end).block_path = blkPath;

    xPos = xPos + xSpacing;
    fprintf('  [%d/%d] %s «%s»\n', i, numel(spec.blocks), blk.name, blk.type);
end

%% Add resource pools (top-level, not in entity flow)
if ~isempty(spec.resources)
    rpY = yPos + 150;
    for i = 1:numel(spec.resources)
        res = spec.resources(i);
        rpName = ['Pool_' matlab.lang.makeValidName(res.name)];
        rpPath = [modelName '/' rpName];
        add_block('sldelib/Resource Pool', rpPath, ...
            'Position', [100 + (i-1)*200, rpY, 200 + (i-1)*200, rpY+40], ...
            'ResourceName', res.name, ...
            'ResourceAmount', num2str(res.amount));
        fprintf('  Resource Pool: %s (amount=%d)\n', res.name, res.amount);
    end
end

%% Hybrid: Data Stores (shared state between DES and continuous domains)
if ~isempty(spec.data_stores)
    dsY = yPos + 250;
    for i = 1:numel(spec.data_stores)
        ds = spec.data_stores(i);
        dsName = matlab.lang.makeValidName(ds.name);
        dsPath = [modelName '/' dsName];
        initVal = '0';
        if isfield(ds, 'initial_value') && ~isempty(ds.initial_value)
            if isnumeric(ds.initial_value)
                initVal = num2str(ds.initial_value);
            else
                initVal = char(ds.initial_value);
            end
        end
        add_block('simulink/Signal Routing/Data Store Memory', dsPath, ...
            'Position', [100 + (i-1)*180, dsY, 220 + (i-1)*180, dsY+30], ...
            'DataStoreName', ds.name, ...
            'InitialValue', initVal);
        fprintf('  Data Store: %s = %s\n', ds.name, initVal);
    end
end

%% Hybrid: Simulink Functions (callable from entity actions)
if ~isempty(spec.simulink_functions)
    sfcnY = yPos + 320;
    simFcnLib = sprintf('simulink/User-Defined\nFunctions/Simulink Function');
    for i = 1:numel(spec.simulink_functions)
        sf = spec.simulink_functions(i);
        sfPath = [modelName '/' sf.name];
        add_block(simFcnLib, sfPath, ...
            'Position', [100 + (i-1)*300, sfcnY, 350 + (i-1)*300, sfcnY+120]);

        % Delete the default u->y line (Simulink Function comes pre-wired)
        defaultLines = find_system(sfPath, 'FindAll', 'on', 'SearchDepth', 1, 'Type', 'line');
        for dl = 1:numel(defaultLines)
            try delete_line(defaultLines(dl)); catch; end
        end

        % Configure function name on TriggerPort
        set_param([sfPath '/f'], 'FunctionName', sf.name);

        % Configure input arguments
        if isfield(sf, 'arguments') && ~isempty(sf.arguments)
            % First argument is the default 'u' block
            set_param([sfPath '/u'], 'ArgumentName', sf.arguments{1});
            % Additional arguments need new ArgIn blocks
            for ai = 2:numel(sf.arguments)
                argPath = [sfPath '/' sf.arguments{ai}];
                add_block('simulink/Ports & Subsystems/ArgIn', argPath, ...
                    'Position', [50, 40 + ai*50, 100, 60 + ai*50], ...
                    'ArgumentName', sf.arguments{ai});
            end
        end

        % Configure output returns
        if isfield(sf, 'returns') && ~isempty(sf.returns)
            set_param([sfPath '/y'], 'ArgumentName', sf.returns{1});
            for ri = 2:numel(sf.returns)
                retPath = [sfPath '/' sf.returns{ri}];
                add_block('simulink/Ports & Subsystems/ArgOut', retPath, ...
                    'Position', [350, 40 + ri*50, 400, 60 + ri*50], ...
                    'ArgumentName', sf.returns{ri});
            end
        end

        % Add body blocks inside function
        if isfield(sf, 'body') && ~isempty(sf.body)
            for bi = 1:numel(sf.body)
                bb = sf.body(bi);
                bbPath = [sfPath '/' bb.name];
                try
                    add_block(bb.library, bbPath, ...
                        'Position', [150 + (bi-1)*100, 50, 230 + (bi-1)*100, 80]);
                    % Set parameters on body block
                    if isfield(bb, 'parameters') && isstruct(bb.parameters)
                        pFields = fieldnames(bb.parameters);
                        for pi = 1:numel(pFields)
                            pVal = bb.parameters.(pFields{pi});
                            if isnumeric(pVal)
                                set_param(bbPath, pFields{pi}, num2str(pVal));
                            else
                                set_param(bbPath, pFields{pi}, char(pVal));
                            end
                        end
                    end
                catch ME
                    warnings{end+1} = sprintf('SimFcn %s body block %s: %s', sf.name, bb.name, ME.message); %#ok<AGROW>
                end
            end
        end

        % Wire body connections
        if isfield(sf, 'body_wiring') && ~isempty(sf.body_wiring)
            for wi = 1:numel(sf.body_wiring)
                bw = sf.body_wiring(wi);
                % Resolve 'arg:name' and 'ret:name' to actual block names
                fromBlk = resolveSimFcnRef(bw.from, sf);
                toBlk = resolveSimFcnRef(bw.to, sf);
                fromPort = 1;
                toPort = 1;
                if isfield(bw, 'from_port') && ~isempty(bw.from_port)
                    fromPort = bw.from_port;
                end
                if isfield(bw, 'to_port') && ~isempty(bw.to_port)
                    toPort = bw.to_port;
                end
                try
                    add_line(sfPath, sprintf('%s/%d', fromBlk, fromPort), ...
                        sprintf('%s/%d', toBlk, toPort), 'autorouting', 'smart');
                catch ME
                    warnings{end+1} = sprintf('SimFcn %s wire %s->%s: %s', sf.name, fromBlk, toBlk, ME.message); %#ok<AGROW>
                end
            end
        end

        fprintf('  Simulink Function: %s(%s) -> %s\n', sf.name, ...
            strjoin(sf.arguments, ', '), strjoin(sf.returns, ', '));
    end
end

%% Hybrid: Continuous dynamics blocks
contBlockPaths = containers.Map();  % name -> path for wiring
if ~isempty(spec.continuous_dynamics)
    contY = yPos + 480;
    contX = 100;
    contSpacing = 160;
    for i = 1:numel(spec.continuous_dynamics)
        cd = spec.continuous_dynamics(i);
        cdPath = [modelName '/' cd.name];
        cdLib = getContinuousLibPath(cd.type);
        if isempty(cdLib)
            warnings{end+1} = sprintf('Unknown continuous type "%s" for "%s"', cd.type, cd.name); %#ok<AGROW>
            continue;
        end
        try
            add_block(cdLib, cdPath, ...
                'Position', [contX + (i-1)*contSpacing, contY, ...
                             contX + (i-1)*contSpacing + 80, contY + 40]);
            % Set parameters
            if isfield(cd, 'parameters') && isstruct(cd.parameters) && ~isempty(fieldnames(cd.parameters))
                pFields = fieldnames(cd.parameters);
                for pi = 1:numel(pFields)
                    pVal = cd.parameters.(pFields{pi});
                    if isnumeric(pVal)
                        set_param(cdPath, pFields{pi}, num2str(pVal));
                    else
                        set_param(cdPath, pFields{pi}, char(pVal));
                    end
                end
            end
            contBlockPaths(cd.name) = cdPath;
            fprintf('  Continuous: %s «%s»\n', cd.name, cd.type);
        catch ME
            warnings{end+1} = sprintf('Continuous block %s: %s', cd.name, ME.message); %#ok<AGROW>
        end
    end
end

%% Hybrid: Continuous wiring (including DataStoreRead/Write references)
if ~isempty(spec.continuous_wiring)
    for i = 1:numel(spec.continuous_wiring)
        cw = spec.continuous_wiring(i);
        fromPort = 1;
        toPort = 1;
        if isfield(cw, 'from_port') && ~isempty(cw.from_port), fromPort = cw.from_port; end
        if isfield(cw, 'to_port') && ~isempty(cw.to_port), toPort = cw.to_port; end

        % Handle DataStoreRead:Name syntax — create DSR block on the fly
        fromBlk = resolveContinuousRef(cw.from, modelName, contBlockPaths, 'read', warnings);
        toBlk = resolveContinuousRef(cw.to, modelName, contBlockPaths, 'write', warnings);

        if isempty(fromBlk) || isempty(toBlk)
            warnings{end+1} = sprintf('Continuous wire %d: unresolved ref (%s -> %s)', i, cw.from, cw.to); %#ok<AGROW>
            continue;
        end
        try
            add_line(modelName, sprintf('%s/%d', fromBlk, fromPort), ...
                sprintf('%s/%d', toBlk, toPort), 'autorouting', 'smart');
        catch ME
            warnings{end+1} = sprintf('Continuous wire %s->%s: %s', fromBlk, toBlk, ME.message); %#ok<AGROW>
        end
    end
end

%% Hybrid: Hit Crossing blocks (continuous -> event bridge)
if ~isempty(spec.hit_crossings)
    hcLib = sprintf('simulink/Discontinuities/Hit \nCrossing');
    hcY = yPos + 560;
    for i = 1:numel(spec.hit_crossings)
        hc = spec.hit_crossings(i);
        hcPath = [modelName '/' hc.name];
        offset = '0';
        direction = 'rising';
        if isfield(hc, 'offset') && ~isempty(hc.offset)
            if isnumeric(hc.offset), offset = num2str(hc.offset);
            else, offset = char(hc.offset); end
        end
        if isfield(hc, 'direction') && ~isempty(hc.direction)
            direction = char(hc.direction);
        end
        try
            add_block(hcLib, hcPath, ...
                'Position', [100 + (i-1)*200, hcY, 180 + (i-1)*200, hcY+40], ...
                'HitCrossingOffset', offset, ...
                'HitCrossingDirection', direction);

            % Wire source signal to Hit Crossing
            if isfield(hc, 'source') && ~isempty(hc.source)
                srcPort = 1;
                if isfield(hc, 'source_port') && ~isempty(hc.source_port)
                    srcPort = hc.source_port;
                end
                srcBlk = char(hc.source);
                % Resolve DataStoreRead if needed
                if startsWith(srcBlk, 'DataStoreRead:')
                    srcBlk = resolveContinuousRef(srcBlk, modelName, contBlockPaths, 'read', warnings);
                elseif contBlockPaths.isKey(srcBlk)
                    srcBlk = get_param(contBlockPaths(srcBlk), 'Name');
                end
                if ~isempty(srcBlk)
                    try
                        add_line(modelName, sprintf('%s/%d', srcBlk, srcPort), ...
                            [hc.name '/1'], 'autorouting', 'smart');
                    catch ME
                        warnings{end+1} = sprintf('HitCross %s source wire: %s', hc.name, ME.message); %#ok<AGROW>
                    end
                end
            end

            % Wire Hit Crossing output to DES target via Message Send
            if isfield(hc, 'target') && ~isempty(hc.target)
                msgName = [hc.name '_MsgSend'];
                msgPath = [modelName '/' msgName];
                add_block('sldelib/Message Send', msgPath, ...
                    'Position', [200 + (i-1)*200, hcY+60, 280 + (i-1)*200, hcY+90]);
                add_line(modelName, [hc.name '/1'], [msgName '/1'], 'autorouting', 'smart');

                % Wire message to target DES block
                if blockPaths.isKey(hc.target)
                    tgtPort = 1;
                    if isfield(hc, 'target_port') && ~isempty(hc.target_port)
                        tgtPort = hc.target_port;
                    end
                    try
                        add_line(modelName, [msgName '/1'], ...
                            sprintf('%s/%d', hc.target, tgtPort), 'autorouting', 'smart');
                    catch ME
                        warnings{end+1} = sprintf('HitCross %s target wire: %s', hc.name, ME.message); %#ok<AGROW>
                    end
                end
            end

            contBlockPaths(hc.name) = hcPath;
            fprintf('  Hit Crossing: %s (offset=%s, dir=%s)\n', hc.name, offset, direction);
        catch ME
            warnings{end+1} = sprintf('Hit Crossing %s: %s', hc.name, ME.message); %#ok<AGROW>
        end
    end
end

%% Wire entity connections
nWired = 0;
for i = 1:numel(spec.connections)
    conn = spec.connections(i);

    if ~blockPaths.isKey(conn.from)
        warnings{end+1} = sprintf('Connection %d: source "%s" not found', i, conn.from); %#ok<AGROW>
        continue;
    end
    if ~blockPaths.isKey(conn.to)
        warnings{end+1} = sprintf('Connection %d: dest "%s" not found', i, conn.to); %#ok<AGROW>
        continue;
    end

    fromPort = 1;
    toPort = 1;
    if isfield(conn, 'from_port') && ~isempty(conn.from_port)
        fromPort = conn.from_port;
    end
    if isfield(conn, 'to_port') && ~isempty(conn.to_port)
        toPort = conn.to_port;
    end

    srcStr = sprintf('%s/%d', conn.from, fromPort);
    dstStr = sprintf('%s/%d', conn.to, toPort);

    try
        add_line(modelName, srcStr, dstStr, 'autorouting', 'smart');
        nWired = nWired + 1;
    catch ME
        warnings{end+1} = sprintf('Wire %s->%s failed: %s', srcStr, dstStr, ME.message); %#ok<AGROW>
    end
end
fprintf('  Connections: %d/%d wired\n', nWired, numel(spec.connections));

%% Signal inputs (Simulink -> DES bridging)
inputNames = {};
if ~isempty(spec.signal_inputs)
    inY = yPos + 100;
    for i = 1:numel(spec.signal_inputs)
        si = spec.signal_inputs(i);
        inportPath = [modelName '/' si.name];
        add_block('simulink/Sources/In1', inportPath, ...
            'Position', [30, inY, 60, inY+20]);
        inputNames{end+1} = si.name; %#ok<AGROW>

        % If use_message, add Message Send to convert signal to message
        if isfield(si, 'use_message') && si.use_message
            msgName = [si.name '_MsgSend'];
            msgPath = [modelName '/' msgName];
            add_block('sldelib/Message Send', msgPath, ...
                'Position', [100, inY-5, 170, inY+25]);
            add_line(modelName, [si.name '/1'], [msgName '/1'], 'autorouting', 'smart');

            % Wire message to target
            if blockPaths.isKey(si.target)
                tgtPort = 1;
                if isfield(si, 'target_port') && ~isempty(si.target_port)
                    tgtPort = si.target_port;
                end
                try
                    add_line(modelName, [msgName '/1'], ...
                        sprintf('%s/%d', si.target, tgtPort), 'autorouting', 'smart');
                catch ME
                    warnings{end+1} = sprintf('Signal input %s wire failed: %s', si.name, ME.message); %#ok<AGROW>
                end
            end
        else
            % Direct signal connection (for blocks that accept signals)
            if isfield(si, 'target') && blockPaths.isKey(si.target)
                tgtPort = 1;
                if isfield(si, 'target_port') && ~isempty(si.target_port)
                    tgtPort = si.target_port;
                end
                try
                    add_line(modelName, [si.name '/1'], ...
                        sprintf('%s/%d', si.target, tgtPort), 'autorouting', 'smart');
                catch ME
                    warnings{end+1} = sprintf('Signal input %s wire failed: %s', si.name, ME.message); %#ok<AGROW>
                end
            end
        end
        inY = inY + 50;
    end
end

%% Signal outputs (DES -> Simulink bridging)
outputNames = {};
nextOutport = 1;  % Explicit port counter for deterministic ordering
if ~isempty(spec.signal_outputs)
    outY = yPos + 100;
    outX = xPos + 100;
    for i = 1:numel(spec.signal_outputs)
        so = spec.signal_outputs(i);
        outportPath = [modelName '/' so.name];

        % Enable statistics port if needed (localRAG: probe live block)
        if isfield(so, 'source') && blockPaths.isKey(so.source)
            srcPort = 1;
            if isfield(so, 'source_port') && ~isempty(so.source_port)
                srcPort = so.source_port;
            end
            srcBlkPath = blockPaths(so.source);
            statParam = '';
            if isfield(so, 'stat_param') && ~isempty(so.stat_param)
                statParam = so.stat_param;
            end
            [srcPort, statWarn] = enableStatPort(srcBlkPath, srcPort, statParam);
            if ~isempty(statWarn)
                warnings{end+1} = statWarn; %#ok<AGROW>
            end
        else
            srcPort = 1;
        end

        if isfield(so, 'use_message') && so.use_message
            % Add Message Receive to convert message to signal
            msgName = [so.name '_MsgRecv'];
            msgPath = [modelName '/' msgName];
            try
                add_block('sldelib/Message Receive', msgPath, ...
                    'Position', [outX, outY-5, outX+70, outY+25]);
                add_block('simulink/Sinks/Out1', outportPath, ...
                    'Position', [outX+100, outY, outX+130, outY+20]);
                set_param(outportPath, 'Port', num2str(nextOutport));
                outputNames{end+1} = so.name; %#ok<AGROW>
                nextOutport = nextOutport + 1;

                % Wire source to message receive
                if isfield(so, 'source') && blockPaths.isKey(so.source)
                    try
                        add_line(modelName, sprintf('%s/%d', so.source, srcPort), ...
                            [msgName '/1'], 'autorouting', 'smart');
                    catch ME
                        warnings{end+1} = sprintf('Signal output %s source wire failed: %s', so.name, ME.message); %#ok<AGROW>
                    end
                end
                try
                    add_line(modelName, [msgName '/1'], [so.name '/1'], 'autorouting', 'smart');
                catch ME
                    warnings{end+1} = sprintf('Signal output %s outport wire failed: %s', so.name, ME.message); %#ok<AGROW>
                end
            catch ME
                warnings{end+1} = sprintf('Signal output %s block creation failed: %s', so.name, ME.message); %#ok<AGROW>
            end
        else
            % Direct signal output (from blocks that produce signals)
            try
                add_block('simulink/Sinks/Out1', outportPath, ...
                    'Position', [outX+100, outY, outX+130, outY+20]);
                set_param(outportPath, 'Port', num2str(nextOutport));
                outputNames{end+1} = so.name; %#ok<AGROW>
                nextOutport = nextOutport + 1;

                if isfield(so, 'source') && blockPaths.isKey(so.source)
                    try
                        add_line(modelName, sprintf('%s/%d', so.source, srcPort), ...
                            [so.name '/1'], 'autorouting', 'smart');
                    catch ME
                        warnings{end+1} = sprintf('Signal output %s wire failed: %s', so.name, ME.message); %#ok<AGROW>
                    end
                end
            catch ME
                warnings{end+1} = sprintf('Signal output %s block creation failed: %s', so.name, ME.message); %#ok<AGROW>
            end
        end
        outY = outY + 50;
    end
end

%% Configure model
if isHybrid
    set_param(modelName, 'Solver', 'ode45');
    fprintf('  Solver: ode45 (hybrid DES-continuous mode)\n');
else
    set_param(modelName, 'Solver', 'VariableStepDiscrete');
end
set_param(modelName, 'StopTime', stopTime);

%% Layout
if doLayout
    try
        Simulink.BlockDiagram.arrangeSystem(modelName);
    catch ME
        warnings{end+1} = sprintf('Auto-arrange failed: %s', ME.message); %#ok<AGROW>
    end
end

%% Save
save_system(modelName);
fprintf('simeventsBuilder: Model "%s" saved.\n', modelName);

%% Build outputs
mdl = modelName;

meta = struct();
meta.model_name = modelName;
meta.blocks = blockMeta;
meta.n_blocks = numel(spec.blocks);
meta.n_connections = nWired;
meta.fallback = false;
meta.traceability = struct();
meta.traceability.builder = 'simeventsBuilder';
meta.traceability.timestamp = datestr(now, 'yyyy-mm-dd HH:MM:SS');
if isfield(spec, 'description')
    meta.traceability.description = spec.description;
end

% Build standardized interface
meta.interface = buildSimeventsInterface(modelName, inputNames, outputNames);

info = struct();
info.elapsed_s = toc(tStart);
info.warnings = warnings;
info.n_blocks = numel(spec.blocks);
info.n_connections = nWired;
info.fallback = false;

if ~isempty(warnings)
    fprintf('  Warnings:\n');
    for w = 1:numel(warnings)
        fprintf('    %s\n', warnings{w});
    end
end
end

%% ===================================================================
%  LOCAL FUNCTIONS
%  ===================================================================

function libPath = getLibraryPath(blockType)
%GETLIBRARYPATH Map block type string to SimEvents library path.
    switch blockType
        case 'generator'
            libPath = 'sldelib/Entity Generator';
        case 'queue'
            libPath = 'sldelib/Entity Queue';
        case 'server'
            libPath = 'sldelib/Entity Server';
        case 'terminator'
            libPath = 'sldelib/Entity Terminator';
        case 'gate'
            libPath = 'sldelib/Entity Gate';
        case 'output_switch'
            libPath = sprintf('sldelib/Entity\nOutput Switch');
        case 'input_switch'
            libPath = sprintf('sldelib/Entity\nInput Switch');
        case 'delay'
            libPath = sprintf('sldelib/Entity\nTransport Delay');
        case 'resource_pool'
            libPath = 'sldelib/Resource Pool';
        case 'resource_acquirer'
            libPath = sprintf('sldelib/Resource\nAcquirer');
        case 'resource_releaser'
            libPath = sprintf('sldelib/Resource\nReleaser');
        case 'batch_creator'
            libPath = sprintf('sldelib/Entity Batch\nCreator');
        case 'batch_splitter'
            libPath = sprintf('sldelib/Entity Batch\nSplitter');
        case 'replicator'
            libPath = 'sldelib/Entity Replicator';
        case 'entity_store'
            libPath = 'sldelib/Entity Store';
        case 'entity_find'
            libPath = 'sldelib/Entity Find';
        case 'entity_selector'
            libPath = 'sldelib/Entity Selector';
        case 'message_send'
            libPath = 'sldelib/Message Send';
        case 'message_receive'
            libPath = 'sldelib/Message Receive';
        case 'discrete_event_chart'
            libPath = 'sldelib/Discrete-Event Chart';
        otherwise
            libPath = '';
    end
end

function setBlockParams(blkPath, parameters, blkName, warnings)
%SETBLOCKPARAMS Set parameters on a SimEvents block.
    paramNames = fieldnames(parameters);
    for i = 1:numel(paramNames)
        pName = paramNames{i};
        pVal = parameters.(pName);
        try
            if isnumeric(pVal)
                set_param(blkPath, pName, num2str(pVal));
            else
                set_param(blkPath, pName, char(pVal));
            end
        catch ME
            warnings{end+1} = sprintf('Cannot set %s.%s: %s', blkName, pName, ME.message); %#ok<SETNU>
        end
    end
end

function setBlockActions(blkPath, actions, blockType, blkName, warnings)
%SETBLOCKACTIONS Set MATLAB action code on SimEvents blocks.
    actionMap = struct( ...
        'entry', 'EntryAction', ...
        'exit', 'ExitAction', ...
        'generate', 'GenerateAction', ...
        'service_complete', 'ServiceCompleteAction', ...
        'blocked', 'BlockedAction');

    actionFields = fieldnames(actions);
    for i = 1:numel(actionFields)
        aField = actionFields{i};
        aCode = actions.(aField);
        if isempty(aCode), continue; end

        if isfield(actionMap, aField)
            paramName = actionMap.(aField);
        else
            paramName = aField;  % try direct
        end

        try
            set_param(blkPath, paramName, char(aCode));
        catch ME
            warnings{end+1} = sprintf('Cannot set action %s.%s: %s', blkName, aField, ME.message); %#ok<SETNU>
        end
    end
end

function setGeneratorAttributes(blkPath, attributes, blkName, warnings)
%SETGENERATORATTRIBUTES Configure entity attributes on a generator.
%   In R2025b, EntityType='Structured' uses AttributeName and
%   AttributeInitialValue for a single attribute. Multiple attributes
%   require the Entity Type dialog.
    if numel(attributes) >= 1
        try
            set_param(blkPath, 'AttributeName', attributes(1).name);
            if isfield(attributes(1), 'initial') && ~isempty(attributes(1).initial)
                val = attributes(1).initial;
                if isnumeric(val)
                    set_param(blkPath, 'AttributeInitialValue', num2str(val));
                else
                    set_param(blkPath, 'AttributeInitialValue', char(val));
                end
            end
        catch ME
            warnings{end+1} = sprintf('Cannot set attribute on %s: %s', blkName, ME.message); %#ok<SETNU>
        end
    end
end

function libPath = getContinuousLibPath(blockType)
%GETCONTINUOUSLIBPATH Map continuous block type to library path.
    switch blockType
        case 'integrator'
            libPath = 'simulink/Continuous/Integrator';
        case 'transfer_fcn'
            libPath = 'simulink/Continuous/Transfer Fcn';
        case 'gain'
            libPath = 'simulink/Math Operations/Gain';
        case 'sum'
            libPath = 'simulink/Math Operations/Sum';
        case 'constant'
            libPath = 'simulink/Sources/Constant';
        case 'product'
            libPath = 'simulink/Math Operations/Product';
        case 'math_function'
            libPath = 'simulink/Math Operations/Math Function';
        case 'scope'
            libPath = 'simulink/Sinks/Scope';
        case 'data_store_read'
            libPath = 'simulink/Signal Routing/Data Store Read';
        case 'data_store_write'
            libPath = 'simulink/Signal Routing/Data Store Write';
        case 'switch'
            libPath = 'simulink/Signal Routing/Switch';
        case 'saturation'
            libPath = 'simulink/Discontinuities/Saturation';
        case 'abs'
            libPath = 'simulink/Math Operations/Abs';
        case 'mux'
            libPath = 'simulink/Signal Routing/Mux';
        case 'demux'
            libPath = 'simulink/Signal Routing/Demux';
        otherwise
            libPath = '';
    end
end

function blkName = resolveSimFcnRef(ref, sf)
%RESOLVESIMFCNREF Resolve 'arg:name' or 'ret:name' to actual block name inside function.
    ref = char(ref);
    if startsWith(ref, 'arg:')
        argName = ref(5:end);
        % First arg uses default 'u' block name (renamed via ArgumentName)
        if numel(sf.arguments) >= 1 && strcmp(argName, sf.arguments{1})
            blkName = 'u';
        else
            blkName = argName;
        end
    elseif startsWith(ref, 'ret:')
        retName = ref(5:end);
        if numel(sf.returns) >= 1 && strcmp(retName, sf.returns{1})
            blkName = 'y';
        else
            blkName = retName;
        end
    else
        blkName = ref;  % regular block name
    end
end

function blkName = resolveContinuousRef(ref, modelName, contBlockPaths, mode, warnings)
%RESOLVECONTINUOUSREF Resolve block reference for continuous wiring.
%   Handles 'DataStoreRead:StoreName' and 'DataStoreWrite:StoreName' by
%   creating the corresponding block on the fly.
    ref = char(ref);
    if startsWith(ref, 'DataStoreRead:')
        storeName = ref(15:end);
        dsrName = ['DSR_' matlab.lang.makeValidName(storeName)];
        dsrPath = [modelName '/' dsrName];
        if ~contBlockPaths.isKey(dsrName)
            try
                % Find a free position
                add_block('simulink/Signal Routing/Data Store Read', dsrPath, ...
                    'DataStoreName', storeName);
                contBlockPaths(dsrName) = dsrPath; %#ok<NASGU>
            catch ME
                warnings{end+1} = sprintf('Cannot create DSR for %s: %s', storeName, ME.message); %#ok<SETNU>
                blkName = '';
                return;
            end
        end
        blkName = dsrName;
    elseif startsWith(ref, 'DataStoreWrite:')
        storeName = ref(16:end);
        dswName = ['DSW_' matlab.lang.makeValidName(storeName)];
        dswPath = [modelName '/' dswName];
        if ~contBlockPaths.isKey(dswName)
            try
                add_block('simulink/Signal Routing/Data Store Write', dswPath, ...
                    'DataStoreName', storeName);
                contBlockPaths(dswName) = dswPath; %#ok<NASGU>
            catch ME
                warnings{end+1} = sprintf('Cannot create DSW for %s: %s', storeName, ME.message); %#ok<SETNU>
                blkName = '';
                return;
            end
        end
        blkName = dswName;
    elseif contBlockPaths.isKey(ref)
        blkName = get_param(contBlockPaths(ref), 'Name');
    else
        % Try as a raw block name in model
        try
            get_param([modelName '/' ref], 'Handle');
            blkName = ref;
        catch
            blkName = '';
        end
    end
end

function iface = buildSimeventsInterface(modelName, inputNames, outputNames)
%BUILDSIMEVENTSINTERFACE Generate buildInterface-compatible struct.
    inputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, ...
        'domain',{}, 'port_id',{});
    for i = 1:numel(inputNames)
        inputPorts(i).name = inputNames{i};
        inputPorts(i).type = 'signal';
        inputPorts(i).unit = '';
        inputPorts(i).port_index = i;
        inputPorts(i).domain = '';
        inputPorts(i).port_id = '';
    end

    outputPorts = struct('name',{}, 'type',{}, 'unit',{}, 'port_index',{}, ...
        'domain',{}, 'port_id',{});
    for i = 1:numel(outputNames)
        outputPorts(i).name = outputNames{i};
        outputPorts(i).type = 'signal';
        outputPorts(i).unit = '';
        outputPorts(i).port_index = i;
        outputPorts(i).domain = '';
        outputPorts(i).port_id = '';
    end

    ports = struct();
    ports.inputs = inputPorts;
    ports.outputs = outputPorts;
    ports.conserving = struct('name',{}, 'domain',{}, 'port_id',{}, 'direction',{});

    iface = buildInterface('SimEvents', 'simeventsBuilder', modelName, ports);
end

%% ===== enableStatPort: LocalRAG probing for statistics ports =====
function [actualPort, warnMsg] = enableStatPort(blkPath, requestedPort, statParam)
%ENABLESTATPORT Ensure a SimEvents block's statistics output port exists.
%
%   Uses localRAG pattern: probes the live block to discover and enable
%   statistics ports rather than relying on a static mapping table.
%
%   If statParam is specified, enables that parameter directly.
%   Otherwise, probes: enables stat toggles one at a time until the
%   requested port index exists.
%
%   Inputs:
%     blkPath       - full block path in model
%     requestedPort - desired output port number
%     statParam     - (optional) specific DialogParameter name to enable
%
%   Outputs:
%     actualPort - port number to wire to (may differ from requested if
%                  multiple stats enabled)
%     warnMsg    - warning string if something went wrong, '' otherwise

    warnMsg = '';
    actualPort = requestedPort;

    % Check if requested port already exists
    ph = get_param(blkPath, 'PortHandles');
    if requestedPort <= numel(ph.Outport)
        return;  % Port already exists, nothing to do
    end

    % Strategy 1: Direct enable if stat_param provided
    if ~isempty(statParam)
        try
            set_param(blkPath, statParam, 'on');
            ph = get_param(blkPath, 'PortHandles');
            if requestedPort <= numel(ph.Outport)
                return;
            end
            % Port still doesn't exist — fall through to probing
        catch ME
            warnMsg = sprintf('enableStatPort: set_param(%s, %s, on) failed: %s', ...
                blkPath, statParam, ME.message);
            return;
        end
    end

    % Strategy 2: Probe — discover stat toggles and enable incrementally
    portsBefore = numel(ph.Outport);
    statToggles = getStatToggles(blkPath);

    if isempty(statToggles)
        warnMsg = sprintf('enableStatPort: no stat toggles found on %s (port %d missing)', ...
            blkPath, requestedPort);
        return;
    end

    for k = 1:numel(statToggles)
        paramName = statToggles{k};
        currentVal = get_param(blkPath, paramName);
        if strcmp(currentVal, 'on')
            continue;  % Already enabled
        end
        try
            set_param(blkPath, paramName, 'on');
        catch
            continue;  % Not settable in current config, skip
        end
        ph = get_param(blkPath, 'PortHandles');
        if requestedPort <= numel(ph.Outport)
            actualPort = requestedPort;
            return;  % Requested port now exists
        end
    end

    % All toggles enabled but port still doesn't exist
    ph = get_param(blkPath, 'PortHandles');
    if numel(ph.Outport) > portsBefore
        % Some ports appeared — use the last one as best guess
        actualPort = numel(ph.Outport);
        warnMsg = sprintf('enableStatPort: enabled all stats on %s, port %d not found, using port %d', ...
            blkPath, requestedPort, actualPort);
    else
        warnMsg = sprintf('enableStatPort: no new ports appeared on %s after enabling stats', blkPath);
    end
end

%% ===== getStatToggles: Discover statistic toggle parameters =====
function toggles = getStatToggles(blkPath)
%GETSTATTTOGGLES Find DialogParameters that are on/off statistics toggles.
%
%   SimEvents convention: statistic parameters have names matching patterns
%   like 'NumberOf...', 'Average...', 'Utilization', 'Pending...',
%   and accept 'on'/'off' values.

    toggles = {};
    try
        dp = get_param(blkPath, 'DialogParameters');
    catch
        return;
    end
    if isempty(dp), return; end

    paramNames = fieldnames(dp);
    % Patterns that indicate a statistics toggle
    statPatterns = {'NumberOf', 'Average', 'Utilization', 'Pending', ...
        'NumberEntities', 'BlockedEntity', 'NumEntities'};

    for i = 1:numel(paramNames)
        pName = paramNames{i};
        pInfo = dp.(pName);
        % Must be an 'on'/'off' type parameter
        if ~isfield(pInfo, 'Type') || ~strcmp(pInfo.Type, 'boolean')
            % Also check enum with on/off values
            if isfield(pInfo, 'Enum') && any(strcmp(pInfo.Enum, 'on'))
                % Enum-style toggle — OK
            else
                continue;
            end
        end
        % Check if name matches stat patterns
        isStatParam = false;
        for sp = 1:numel(statPatterns)
            if contains(pName, statPatterns{sp}, 'IgnoreCase', true)
                isStatParam = true;
                break;
            end
        end
        if isStatParam
            toggles{end+1} = pName; %#ok<AGROW>
        end
    end

    % Fallback: if no pattern-matched params found, try ALL boolean params
    % (some blocks use non-standard names)
    if isempty(toggles)
        for i = 1:numel(paramNames)
            pName = paramNames{i};
            pInfo = dp.(pName);
            if isfield(pInfo, 'Type') && strcmp(pInfo.Type, 'boolean')
                % Skip common non-stat booleans
                if any(strcmpi(pName, {'Commented','AttributeForwarding','SortEntities'}))
                    continue;
                end
                toggles{end+1} = pName; %#ok<AGROW>
            end
        end
    end
end
