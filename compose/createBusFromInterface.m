function [busObj, elements] = createBusFromInterface(iface)
%CREATEBUSFROMINTERFACE Convert an interface definition to a Simulink.Bus object.
%
%   [busObj, elements] = createBusFromInterface(iface)
%
%   Takes a single interface definition (from plan.interfaces) and produces
%   a fully configured Simulink.Bus object ready for the base workspace.
%
%   Input:
%     iface - struct with:
%       .name       - string, bus type name (e.g., 'AircraftState')
%       .elements   - struct array with fields:
%           .name       - string, element name (e.g., 'pos')
%           .type       - string, data type (default: 'double')
%           .dimensions - numeric, dimensions (default: 1)
%           .unit       - string, engineering unit (default: '')
%           .description - string, optional description
%
%   Outputs:
%     busObj   - Simulink.Bus object (fully configured)
%     elements - struct array (normalized version of iface.elements)
%
%   Example:
%     iface.name = 'AircraftState';
%     iface.elements = struct('name',{'pos','vel','att','rates','on_ground'}, ...
%         'type',{'double','double','double','double','logical'}, ...
%         'dimensions',{[1,3],[1,3],[1,3],[1,3],1}, ...
%         'unit',{'m','m/s','rad','rad/s',''});
%     [busObj, elems] = createBusFromInterface(iface);
%     assignin('base', iface.name, busObj);  % make available for simulation
%
%   See also: architectureBuilder, wireBusCreator, composeModel

%% Validate input
assert(isfield(iface, 'name') && ~isempty(iface.name), ...
    'Interface must have a .name field');
assert(isfield(iface, 'elements') && ~isempty(iface.elements), ...
    'Interface "%s" must have a non-empty .elements field', iface.name);

nElements = numel(iface.elements);

%% Normalize elements
elements = struct('name',{}, 'type',{}, 'dimensions',{}, 'unit',{}, 'description',{});

for i = 1:nElements
    elem = iface.elements(i);

    % Name is required
    assert(isfield(elem, 'name') && ~isempty(elem.name), ...
        'Interface "%s" element %d must have a .name', iface.name, i);

    elements(i).name = elem.name;

    % Type defaults to 'double'
    if isfield(elem, 'type') && ~isempty(elem.type)
        elements(i).type = elem.type;
    else
        elements(i).type = 'double';
    end

    % Dimensions defaults to 1
    if isfield(elem, 'dimensions') && ~isempty(elem.dimensions)
        elements(i).dimensions = elem.dimensions;
    else
        elements(i).dimensions = 1;
    end

    % Unit defaults to ''
    if isfield(elem, 'unit') && ~isempty(elem.unit)
        elements(i).unit = elem.unit;
    else
        elements(i).unit = '';
    end

    % Description defaults to ''
    if isfield(elem, 'description') && ~isempty(elem.description)
        elements(i).description = elem.description;
    else
        elements(i).description = '';
    end
end

%% Create Simulink.Bus object
busObj = Simulink.Bus;
busObj.Description = sprintf('Bus type: %s (%d elements)', iface.name, nElements);

busElements = Simulink.BusElement.empty(0, nElements);
for i = 1:nElements
    busElements(i) = Simulink.BusElement;
    busElements(i).Name = elements(i).name;

    % Map type strings to Simulink data types
    switch lower(elements(i).type)
        case 'double'
            busElements(i).DataType = 'double';
        case 'single'
            busElements(i).DataType = 'single';
        case {'logical', 'bool', 'boolean'}
            busElements(i).DataType = 'boolean';
        case 'int32'
            busElements(i).DataType = 'int32';
        case 'uint32'
            busElements(i).DataType = 'uint32';
        case 'int16'
            busElements(i).DataType = 'int16';
        case 'uint16'
            busElements(i).DataType = 'uint16';
        case 'int8'
            busElements(i).DataType = 'int8';
        case 'uint8'
            busElements(i).DataType = 'uint8';
        otherwise
            busElements(i).DataType = 'double';
    end

    % Set dimensions
    dims = elements(i).dimensions;
    if isscalar(dims)
        busElements(i).Dimensions = dims;
    else
        busElements(i).Dimensions = dims;
    end

    % Set unit (if non-empty)
    if ~isempty(elements(i).unit)
        busElements(i).Unit = elements(i).unit;
    end

    % Set description
    if ~isempty(elements(i).description)
        busElements(i).Description = elements(i).description;
    end
end

busObj.Elements = busElements;

end
