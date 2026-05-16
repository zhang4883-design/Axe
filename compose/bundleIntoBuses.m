function busInfo = bundleIntoBuses(modelName, interfaces, connectionLog, mode)
%BUNDLEINTOBUSES Convert individual signal wires to typed Bus Objects.
%
%   busInfo = bundleIntoBuses(modelName, interfaces, connectionLog, mode)
%
%   Post-wiring step that bundles individual scalar lines between subsystems
%   into typed Simulink Bus Objects for readability. Only bundles signal-type
%   connections (not conserving or converter paths).
%
%   Inputs:
%     modelName     - string, top-level model name
%     interfaces    - struct array from buildInterface()
%     connectionLog - struct array from composeModel wiring step:
%                     .from (e.g., 'Body/vx'), .to, .type, .converter
%     mode          - string:
%                     'per_subsystem' — one bus per producing subsystem
%                     'auto' — only bundle if 3+ signals from same producer
%                              go to at least one common consumer
%
%   Output:
%     busInfo - struct with fields:
%       .buses       - struct array: .name, .producer, .elements, .consumers
%       .n_bundled   - number of individual wires replaced by buses
%       .n_buses     - number of bus objects created
%
%   Algorithm:
%     1. Group signal connections by producer (from_component)
%     2. For each producer with 3+ outgoing signals, create a bus
%     3. Inside producer subsystem: add Bus Creator, wire outputs to it
%     4. Replace multiple Outport blocks with single bus Outport
%     5. At top level: rewire to bus line
%     6. Inside each consumer: add Bus Selector, wire selected elements
%     7. Define Bus Object in model InitFcn
%
%   See also: composeModel, bus.md

busInfo = struct('buses', [], 'n_bundled', 0, 'n_buses', 0);

%% Step 1: Group signal connections by producer
% Only consider signal connections (not conserving, not converter-mediated)
producers = struct();  % map: producerName -> struct array of connections

for i = 1:numel(connectionLog)
    conn = connectionLog(i);
    if ~strcmp(conn.type, 'signal') || ~isempty(conn.converter)
        continue;
    end
    % Parse 'Component/Port' format
    slashIdx = strfind(conn.from, '/');
    if isempty(slashIdx), continue; end
    fromComp = conn.from(1:slashIdx(1)-1);
    fromPort = conn.from(slashIdx(1)+1:end);

    slashIdx = strfind(conn.to, '/');
    if isempty(slashIdx), continue; end
    toComp = conn.to(1:slashIdx(1)-1);
    toPort = conn.to(slashIdx(1)+1:end);

    % Add to producer group
    if ~isfield(producers, fromComp)
        producers.(fromComp) = struct('fromPort',{}, 'toComp',{}, 'toPort',{});
    end
    n = numel(producers.(fromComp)) + 1;
    producers.(fromComp)(n).fromPort = fromPort;
    producers.(fromComp)(n).toComp = toComp;
    producers.(fromComp)(n).toPort = toPort;
end

%% Step 2: Determine which producers qualify for bus bundling
producerNames = fieldnames(producers);
busSpecs = struct('name',{}, 'producer',{}, 'elements',{}, 'consumers',{});

for p = 1:numel(producerNames)
    prodName = producerNames{p};
    conns = producers.(prodName);

    % Count unique output ports from this producer
    uniquePorts = unique({conns.fromPort});
    nSignals = numel(uniquePorts);

    % Threshold: 3+ signals from same producer
    if strcmp(mode, 'per_subsystem')
        doBundle = nSignals >= 2;  % lower threshold in per_subsystem mode
    else
        doBundle = nSignals >= 3;
    end

    if ~doBundle, continue; end

    % Identify consumers
    consumerNames = unique({conns.toComp});

    % Create bus spec
    busName = [prodName 'Bus'];
    bs = struct();
    bs.name = busName;
    bs.producer = prodName;
    bs.elements = uniquePorts;
    bs.consumers = consumerNames;
    busSpecs(end+1) = bs; %#ok<AGROW>
end

if isempty(busSpecs)
    fprintf('bundleIntoBuses: No bundling needed (no producer has 3+ signals)\n');
    return;
end

fprintf('bundleIntoBuses: Creating %d bus(es) in "%s"\n', numel(busSpecs), modelName);

%% Step 3-7: Implement each bus
nBundled = 0;

% Collect Bus Object definitions for InitFcn
initFcnLines = {};

for b = 1:numel(busSpecs)
    bs = busSpecs(b);
    fprintf('  Bus "%s": %d elements from %s -> {%s}\n', ...
        bs.name, numel(bs.elements), bs.producer, strjoin(bs.consumers, ', '));

    subsysPath = [modelName '/' bs.producer];
    nElements = numel(bs.elements);

    %% Step 3a: Define Bus Object
    initFcnLines{end+1} = sprintf('%% Bus: %s (from %s)', bs.name, bs.producer); %#ok<AGROW>
    initFcnLines{end+1} = sprintf('%s = Simulink.Bus;', bs.name); %#ok<AGROW>
    initFcnLines{end+1} = sprintf('%s.Elements = Simulink.BusElement.empty(0,%d);', bs.name, nElements); %#ok<AGROW>
    for e = 1:nElements
        initFcnLines{end+1} = sprintf('%s.Elements(%d) = Simulink.BusElement;', bs.name, e); %#ok<AGROW>
        initFcnLines{end+1} = sprintf('%s.Elements(%d).Name = ''%s'';', bs.name, e, bs.elements{e}); %#ok<AGROW>
    end
    initFcnLines{end+1} = ''; %#ok<AGROW>

    %% Step 3b: Inside producer subsystem — add Bus Creator
    % Find existing Outport blocks for the bus elements
    bcName = [bs.name '_Creator'];
    bcPath = [subsysPath '/' bcName];

    try
        add_block('simulink/Signal Routing/Bus Creator', bcPath, ...
            'Inputs', num2str(nElements));
        set_param(bcPath, 'OutDataTypeStr', ['Bus: ' bs.name]);
    catch ME
        fprintf('    WARNING: Cannot add Bus Creator: %s\n', ME.message);
        continue;
    end

    % For each element, find the existing Outport and rewire
    % Current pattern: Outport block '<signal>' receives signal from internal block
    % New pattern: Internal signal -> Bus Creator input; Bus Creator -> single Bus Outport
    elementSources = cell(nElements, 1);  % store source port handles
    outportsToDelete = {};

    for e = 1:nElements
        elemName = bs.elements{e};
        % Find outport block with this name. odeBuilder uses various suffixes:
        %   - exact match (e.g., 'Fxt')
        %   - '_out' suffix for integrator taps (e.g., 'vx_out')
        %   - 'out' suffix for algebraic outputs (e.g., 'Fxtout')
        outBlk = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', elemName);
        if isempty(outBlk)
            outBlk = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', [elemName '_out']);
        end
        if isempty(outBlk)
            outBlk = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', [elemName 'out']);
        end
        if isempty(outBlk)
            fprintf('    WARNING: No Outport "%s" in %s\n', elemName, bs.producer);
            elementSources{e} = [];
            continue;
        end

        % Trace back: find the line feeding this Outport
        outPH = get_param(outBlk{1}, 'PortHandles');
        lh = get_param(outPH.Inport(1), 'Line');
        if lh == -1
            fprintf('    WARNING: Outport "%s" has no source line\n', elemName);
            elementSources{e} = [];
            continue;
        end
        srcPortH = get_param(lh, 'SrcPortHandle');
        elementSources{e} = srcPortH;
        outportsToDelete{end+1} = outBlk{1}; %#ok<AGROW>

        % Delete the line from source to old Outport
        delete_line(lh);
    end

    % Wire each source to Bus Creator inputs and name the lines
    bcPH = get_param(bcPath, 'PortHandles');
    for e = 1:nElements
        if isempty(elementSources{e}), continue; end
        try
            lh = add_line(subsysPath, elementSources{e}, bcPH.Inport(e));
            set_param(lh, 'Name', bs.elements{e});
        catch ME
            fprintf('    WARNING: Cannot wire %s to Bus Creator: %s\n', bs.elements{e}, ME.message);
        end
    end

    % Delete old individual Outport blocks
    for d = 1:numel(outportsToDelete)
        try
            delete_block(outportsToDelete{d});
        catch
        end
    end

    % Add single Bus Outport
    busOutName = bs.name;
    busOutPath = [subsysPath '/' busOutName];
    add_block('simulink/Sinks/Out1', busOutPath, ...
        'Position', [600, 100, 630, 114]);
    set_param(busOutPath, 'Port', '1');
    set_param(busOutPath, 'OutDataTypeStr', ['Bus: ' bs.name]);
    add_line(subsysPath, [bcName '/1'], [busOutName '/1'], 'autorouting', 'smart');

    % Renumber remaining Outports
    renumberOutports(subsysPath);

    %% Step 4: At top level — delete old individual wires, reconnect via bus
    % Delete all top-level lines from this producer's old outports
    prodPH = get_param(subsysPath, 'PortHandles');

    % Find the bus outport on the producer subsystem (it's the only one now, or find by bus)
    % The subsystem now has one outport for the bus. Get its port number.
    busOutBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport', 'Name', busOutName);
    if ~isempty(busOutBlks)
        busPortNum = str2double(get_param(busOutBlks{1}, 'Port'));
    else
        busPortNum = 1;
    end

    %% Step 5: Inside each consumer — add Bus Selector
    for ci = 1:numel(bs.consumers)
        consName = bs.consumers{ci};
        consPath = [modelName '/' consName];

        % Determine which elements this consumer needs
        conns = producers.(bs.producer);
        neededPorts = {};
        for cn = 1:numel(conns)
            if strcmp(conns(cn).toComp, consName) && ismember(conns(cn).fromPort, bs.elements)
                neededPorts{end+1} = conns(cn).fromPort; %#ok<AGROW>
            end
        end
        neededPorts = unique(neededPorts);
        if isempty(neededPorts), continue; end

        % Add Bus Selector inside consumer
        bsName = [bs.name '_Selector'];
        bsPath = [consPath '/' bsName];
        try
            add_block('simulink/Signal Routing/Bus Selector', bsPath);
            set_param(bsPath, 'OutputSignals', strjoin(neededPorts, ','));
        catch ME
            fprintf('    WARNING: Cannot add Bus Selector in %s: %s\n', consName, ME.message);
            continue;
        end

        % Add a new Inport for the bus inside consumer
        busInName = [bs.name '_In'];
        busInPath = [consPath '/' busInName];
        % Find next available port number
        existingIn = find_system(consPath, 'SearchDepth', 1, 'BlockType', 'Inport');
        nextPort = numel(existingIn) + 1;
        add_block('simulink/Sources/In1', busInPath, ...
            'Position', [30, 100, 60, 114]);
        set_param(busInPath, 'Port', num2str(nextPort));

        % Wire Inport -> Bus Selector
        add_line(consPath, [busInName '/1'], [bsName '/1'], 'autorouting', 'smart');

        % Wire Bus Selector outputs to the blocks that needed these signals
        % Each output of Bus Selector corresponds to one element in neededPorts order
        for np = 1:numel(neededPorts)
            elemName = neededPorts{np};
            % Find the internal block that was consuming this signal via old Inport
            % The old Inport named elemName should have lines going to internal blocks
            oldInBlks = find_system(consPath, 'SearchDepth', 1, 'BlockType', 'Inport', 'Name', elemName);
            if isempty(oldInBlks), continue; end

            % Get destinations of old Inport
            oldPH = get_param(oldInBlks{1}, 'PortHandles');
            if ~isempty(oldPH.Outport)
                oldLine = get_param(oldPH.Outport(1), 'Line');
                if oldLine ~= -1
                    dstPorts = get_param(oldLine, 'DstPortHandle');
                    delete_line(oldLine);

                    % Wire from Bus Selector output to all destinations
                    bsSelectorPH = get_param(bsPath, 'PortHandles');
                    for dp = 1:numel(dstPorts)
                        if dstPorts(dp) ~= -1
                            try
                                add_line(consPath, bsSelectorPH.Outport(np), dstPorts(dp));
                            catch
                            end
                        end
                    end
                end
            end

            % Delete old individual Inport
            try
                delete_block(oldInBlks{1});
            catch
            end
        end

        % Renumber inports
        renumberInports(consPath);

        % Wire at top level: producer bus outport -> consumer bus inport
        % Find the consumer's bus inport port number (after renumbering)
        busInBlks = find_system(consPath, 'SearchDepth', 1, 'BlockType', 'Inport', 'Name', busInName);
        if ~isempty(busInBlks)
            consPortNum = str2double(get_param(busInBlks{1}, 'Port'));
        else
            consPortNum = nextPort;
        end

        try
            add_line(modelName, sprintf('%s/%d', bs.producer, busPortNum), ...
                sprintf('%s/%d', consName, consPortNum), 'autorouting', 'smart');
            % Name the bus line
            prodTopPH = get_param(subsysPath, 'PortHandles');
            if busPortNum <= numel(prodTopPH.Outport)
                busLineH = get_param(prodTopPH.Outport(busPortNum), 'Line');
                if busLineH ~= -1
                    set_param(busLineH, 'Name', bs.name);
                end
            end
        catch ME
            fprintf('    WARNING: Cannot wire bus at top level (%s->%s): %s\n', ...
                bs.producer, consName, ME.message);
        end

        nBundled = nBundled + numel(neededPorts);
    end

end

%% Step 6: Delete dangling lines at top level
% When bundleIntoBuses deletes Outport blocks inside producer subsystems,
% the top-level lines from those (now-gone) ports become orphaned
% (SrcPortHandle = -1). Delete them all.
% IMPORTANT: Skip physical connection lines (Simscape) — deleting them
% breaks the physical network even if they appear "disconnected".
danglingLines = find_system(modelName, 'FindAll', 'on', 'SearchDepth', 1, 'Type', 'line');
nDeleted = 0;
for dl = numel(danglingLines):-1:1  % reverse order for safe deletion
    try
        src = get_param(danglingLines(dl), 'SrcPortHandle');
        if src == -1
            % Guard: check if destination is a physical port
            dst = get_param(danglingLines(dl), 'DstPortHandle');
            isPhysical = false;
            for di = 1:numel(dst)
                if dst(di) ~= -1
                    portType = get_param(dst(di), 'PortType');
                    if contains(portType, 'connection', 'IgnoreCase', true)
                        isPhysical = true; break;
                    end
                end
            end
            if ~isPhysical
                delete_line(danglingLines(dl));
                nDeleted = nDeleted + 1;
            end
        end
    catch
        % Line may already be gone (child segment of a deleted parent)
    end
end
if nDeleted > 0
    fprintf('  Cleaned up %d dangling line(s)\n', nDeleted);
end

%% Step 7: Write Bus Object definitions to model InitFcn
if ~isempty(initFcnLines)
    existingInit = get_param(modelName, 'InitFcn');
    busInit = strjoin(initFcnLines, newline);
    if isempty(existingInit)
        set_param(modelName, 'InitFcn', busInit);
    else
        set_param(modelName, 'InitFcn', [existingInit newline newline '% === Bus Definitions ===' newline busInit]);
    end
    fprintf('  Bus Object definitions written to InitFcn\n');
end

%% Also define buses in base workspace now (for immediate simulation)
try
    evalin('base', get_param(modelName, 'InitFcn'));
catch ME
    fprintf('  WARNING: Cannot eval InitFcn in base: %s\n', ME.message);
end

%% Output
busInfo.buses = busSpecs;
busInfo.n_bundled = nBundled;
busInfo.n_buses = numel(busSpecs);

fprintf('bundleIntoBuses: %d bus(es) created, %d wires bundled\n', ...
    busInfo.n_buses, busInfo.n_bundled);

end

%% ===== Local: Renumber Outport blocks sequentially =====
function renumberOutports(subsysPath)
    outBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Outport');
    for i = 1:numel(outBlks)
        set_param(outBlks{i}, 'Port', num2str(i));
    end
end

%% ===== Local: Renumber Inport blocks sequentially =====
function renumberInports(subsysPath)
    inBlks = find_system(subsysPath, 'SearchDepth', 1, 'BlockType', 'Inport');
    for i = 1:numel(inBlks)
        set_param(inBlks{i}, 'Port', num2str(i));
    end
end
