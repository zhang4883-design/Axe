function [mdlName, busInDef, busOutDef] = wrapBlocksetBlock(libraryPath, varargin)
%WRAPBLOCKSETBLOCK Wrap a vector-port blockset block with bus interfaces.
%
%   [mdlName, busInDef, busOutDef] = wrapBlocksetBlock(libraryPath, Name, Value)
%
%   When a library block has vector ports (e.g., Forces[3], Moments[3] on the
%   6DOF block), this function wraps it in a subsystem model with typed bus
%   interfaces. The result is a model with:
%     - N bus input ports (Bus → BusSelector → Mux → block vector input)
%     - M bus output ports (block vector output → Demux → BusCreator → Bus)
%
%   This ensures all ports at the composition layer are scalar-compatible or
%   bus-typed, eliminating Mux/Demux at the top-level wiring stage.
%
%   Inputs:
%     libraryPath - string, full Simulink library path to the block
%                   e.g., 'aerolib6dof/6DoF (Euler Angles)'
%
%   Name-Value pairs:
%     'Name'         - string, component name (default: derived from libraryPath)
%     'Parameters'   - struct, block mask parameter name-value pairs
%     'InputBuses'   - struct array defining bus inputs:
%         .portIndex    - which block input port this bus feeds (1-based)
%         .busName      - string, bus type name (e.g., 'ForcesAndMoments')
%         .elements     - struct array: .name, .dimensions (default 1), .type (default 'double'),
%                         .description (optional, short phrase for diagnostics)
%     'OutputBuses'  - struct array defining bus outputs:
%         .portIndex    - which block output port(s) to pack (can be array for multi-port merge)
%         .busName      - string, bus type name (e.g., 'AircraftState')
%         .elements     - struct array: .name, .dimensions (default 1), .type (default 'double'),
%                         .description (optional, short phrase for diagnostics)
%         .portMap      - cell array mapping block output ports to element groups:
%                         e.g., {5, [1 2 3]; 6, [4 5 6]; 3, [7 8 9]; 2, [10 11 12]}
%                         means: output port 5 → elements 1-3, port 6 → elements 4-6, etc.
%     'ModelName'    - string, name for the wrapper model (default: lower(Name)+'_wrapped')
%
%   Outputs:
%     mdlName   - string, name of created/saved wrapper model
%     busInDef  - struct array of Simulink.Bus objects created (input buses)
%     busOutDef - struct array of Simulink.Bus objects created (output buses)
%
%   Example (6DOF Euler Angles):
%     inBus.portIndex = 1;  % Maps to both port 1 (Forces) and port 2 (Moments)
%     inBus.busName = 'ForcesAndMoments';
%     inBus.elements = struct('name',{'Fx','Fy','Fz','Lroll','Mpitch','Nyaw'},...
%                             'dimensions',{1,1,1,1,1,1});
%     inBus.portMap = {1, [1 2 3]; 2, [4 5 6]};  % First 3 → port 1, last 3 → port 2
%
%     outBus.portIndex = [5 6 3 2];  % Vb, pqr, Euler, Xe
%     outBus.busName = 'AircraftState';
%     outBus.elements = struct('name',{'u','v','w','p','q','r','phi','theta','psi','x_e','y_e','z_e'},...
%                              'dimensions',{1,1,1,1,1,1,1,1,1,1,1,1});
%     outBus.portMap = {5,[1 2 3]; 6,[4 5 6]; 3,[7 8 9]; 2,[10 11 12]};
%
%     [mdl, ~, ~] = wrapBlocksetBlock('aerolib6dof/6DoF (Euler Angles)', ...
%         'Name', 'Dynamics_6DOF', ...
%         'Parameters', struct('Mass','65000','Inertia','eye(3)'), ...
%         'InputBuses', inBus, 'OutputBuses', outBus);
%
%   See also: blocksetBuilder, internalizeBusOutput, internalizeBusInput, composeModel

%% Parse inputs
p = inputParser;
p.addRequired('libraryPath', @ischar);
p.addParameter('Name', '', @ischar);
p.addParameter('Parameters', struct(), @isstruct);
p.addParameter('InputBuses', struct([]), @isstruct);
p.addParameter('OutputBuses', struct([]), @isstruct);
p.addParameter('ModelName', '', @ischar);
p.parse(libraryPath, varargin{:});

params = p.Results.Parameters;
inputBuses = p.Results.InputBuses;
outputBuses = p.Results.OutputBuses;
compName = p.Results.Name;
mdlName = p.Results.ModelName;

% Derive defaults
if isempty(compName)
    [~, compName] = fileparts(libraryPath);
    compName = matlab.lang.makeValidName(compName);
end
if isempty(mdlName)
    mdlName = [lower(matlab.lang.makeValidName(compName)) '_wrapped'];
end

%% Create model
if bdIsLoaded(mdlName)
    close_system(mdlName, 0);
end
new_system(mdlName);
open_system(mdlName);

%% Add the library block
blkPath = [mdlName '/' compName];
add_block(libraryPath, blkPath, 'Position', [350, 100, 450, 300]);

% Set parameters
paramFields = fieldnames(params);
for i = 1:numel(paramFields)
    val = params.(paramFields{i});
    if isnumeric(val), val = mat2str(val); end
    set_param(blkPath, paramFields{i}, val);
end

%% Create input bus definitions and wire input side
busInDef = struct('name',{}, 'busObject',{});

for bi = 1:numel(inputBuses)
    ib = inputBuses(bi);
    nElem = numel(ib.elements);

    % Create Simulink.Bus object
    busObj = Simulink.Bus;
    busElems = Simulink.BusElement.empty(0, nElem);
    for e = 1:nElem
        busElems(e) = Simulink.BusElement;
        busElems(e).Name = ib.elements(e).name;
        if isfield(ib.elements, 'dimensions') && ~isempty(ib.elements(e).dimensions)
            busElems(e).Dimensions = ib.elements(e).dimensions;
        end
    end
    busObj.Elements = busElems;
    assignin('base', ib.busName, busObj);
    busInDef(bi).name = ib.busName;
    busInDef(bi).busObject = busObj;

    % Add typed Inport
    inName = ib.busName;
    inPath = [mdlName '/' inName];
    add_block('simulink/Sources/In1', inPath, 'Position', [30, 100+150*(bi-1), 60, 114+150*(bi-1)]);
    set_param(inPath, 'OutDataTypeStr', ['Bus: ' ib.busName]);

    % Add Bus Selector
    bsName = ['BusSelector_' ib.busName];
    bsPath = [mdlName '/' bsName];
    elemNames = strjoin({ib.elements.name}, ',');
    add_block('simulink/Signal Routing/Bus Selector', bsPath, ...
        'Position', [120, 80+150*(bi-1), 125, 120+150*(bi-1)+nElem*20]);
    set_param(bsPath, 'OutputSignals', elemNames);
    add_line(mdlName, [inName '/1'], [bsName '/1'], 'autorouting', 'smart');

    % Wire Bus Selector outputs to block input ports via Mux
    if isfield(ib, 'portMap') && ~isempty(ib.portMap)
        % portMap: cell {blockPort, elementIndices; blockPort, elementIndices; ...}
        portMap = ib.portMap;
        nGroups = size(portMap, 1);
        for g = 1:nGroups
            targetPort = portMap{g, 1};
            elemIdx = portMap{g, 2};
            nMuxInputs = numel(elemIdx);

            % Add Mux
            muxName = sprintf('Mux_%s_p%d', ib.busName, targetPort);
            muxPath = [mdlName '/' muxName];
            muxY = 80 + 150*(bi-1) + (g-1)*60;
            add_block('simulink/Signal Routing/Mux', muxPath, ...
                'Inputs', num2str(nMuxInputs), ...
                'Position', [230, muxY, 235, muxY+nMuxInputs*20]);

            % Wire Bus Selector outputs to Mux inputs
            for m = 1:nMuxInputs
                add_line(mdlName, [bsName '/' num2str(elemIdx(m))], ...
                    [muxName '/' num2str(m)], 'autorouting', 'smart');
            end

            % Wire Mux output to block port
            add_line(mdlName, [muxName '/1'], ...
                [compName '/' num2str(targetPort)], 'autorouting', 'smart');
        end
    else
        % Simple case: all elements mux to single port
        muxName = ['Mux_' ib.busName];
        muxPath = [mdlName '/' muxName];
        muxY = 80 + 150*(bi-1);
        add_block('simulink/Signal Routing/Mux', muxPath, ...
            'Inputs', num2str(nElem), ...
            'Position', [230, muxY, 235, muxY+nElem*20]);
        for e = 1:nElem
            add_line(mdlName, [bsName '/' num2str(e)], ...
                [muxName '/' num2str(e)], 'autorouting', 'smart');
        end
        add_line(mdlName, [muxName '/1'], ...
            [compName '/' num2str(ib.portIndex)], 'autorouting', 'smart');
    end
end

%% Create output bus definitions and wire output side
busOutDef = struct('name',{}, 'busObject',{});

for bo = 1:numel(outputBuses)
    ob = outputBuses(bo);
    nElem = numel(ob.elements);

    % Create Simulink.Bus object
    busObj = Simulink.Bus;
    busElems = Simulink.BusElement.empty(0, nElem);
    for e = 1:nElem
        busElems(e) = Simulink.BusElement;
        busElems(e).Name = ob.elements(e).name;
        if isfield(ob.elements, 'dimensions') && ~isempty(ob.elements(e).dimensions)
            busElems(e).Dimensions = ob.elements(e).dimensions;
        end
    end
    busObj.Elements = busElems;
    assignin('base', ob.busName, busObj);
    busOutDef(bo).name = ob.busName;
    busOutDef(bo).busObject = busObj;

    % Add Bus Creator
    bcName = [ob.busName '_Creator'];
    bcPath = [mdlName '/' bcName];
    bcY = 50 + 150*(bo-1);
    add_block('simulink/Signal Routing/Bus Creator', bcPath, ...
        'Inputs', num2str(nElem), ...
        'Position', [620, bcY, 630, bcY+nElem*22]);
    set_param(bcPath, 'OutDataTypeStr', ['Bus: ' ob.busName]);

    % Demux block outputs and wire to Bus Creator
    if isfield(ob, 'portMap') && ~isempty(ob.portMap)
        portMap = ob.portMap;
        nGroups = size(portMap, 1);
        bcPH = get_param(bcPath, 'PortHandles');

        for g = 1:nGroups
            srcPort = portMap{g, 1};
            elemIdx = portMap{g, 2};
            nDemuxOutputs = numel(elemIdx);

            % Add Demux
            demuxName = sprintf('Demux_%s_p%d', ob.busName, srcPort);
            demuxPath = [mdlName '/' demuxName];
            demuxY = bcY + (g-1)*70;
            add_block('simulink/Signal Routing/Demux', demuxPath, ...
                'Outputs', num2str(nDemuxOutputs), ...
                'Position', [520, demuxY, 525, demuxY+nDemuxOutputs*20]);

            % Wire block output port to Demux
            add_line(mdlName, [compName '/' num2str(srcPort)], ...
                [demuxName '/1'], 'autorouting', 'smart');

            % Wire Demux outputs to Bus Creator inputs (with signal names)
            demuxPH = get_param(demuxPath, 'PortHandles');
            for m = 1:nDemuxOutputs
                bcIdx = elemIdx(m);
                lh = add_line(mdlName, demuxPH.Outport(m), bcPH.Inport(bcIdx), 'autorouting', 'smart');
                set_param(lh, 'Name', ob.elements(bcIdx).name);
            end
        end
    end

    % Add typed Outport
    outName = ob.busName;
    outPath = [mdlName '/' outName];
    add_block('simulink/Sinks/Out1', outPath, ...
        'Position', [700, bcY + nElem*11 - 7, 730, bcY + nElem*11 + 7]);
    bcPH = get_param(bcPath, 'PortHandles');
    outPortPH = get_param(outPath, 'PortHandles');
    add_line(mdlName, bcPH.Outport(1), outPortPH.Inport(1), 'autorouting', 'smart');
end

%% Arrange and save
try
    Simulink.BlockDiagram.arrangeSystem(mdlName);
catch
end
save_system(mdlName);

fprintf('wrapBlocksetBlock: "%s" wrapped as "%s"\n', compName, mdlName);
fprintf('  Input buses: %d', numel(inputBuses));
for i = 1:numel(inputBuses)
    fprintf(' [%s: %d elem]', inputBuses(i).busName, numel(inputBuses(i).elements));
end
fprintf('\n  Output buses: %d', numel(outputBuses));
for i = 1:numel(outputBuses)
    fprintf(' [%s: %d elem]', outputBuses(i).busName, numel(outputBuses(i).elements));
end
fprintf('\n');

end
