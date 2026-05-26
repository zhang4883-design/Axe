function [schema, valid, issues] = specSchema(input, mode)
%SPECSCHEMA Validate extraction, plan, or combined spec structs.
%
%   schema = specSchema()                     — returns combined schema
%   schema = specSchema('extraction')         — returns extraction schema
%   schema = specSchema('plan')               — returns plan schema
%
%   [~, valid, issues] = specSchema(struct)   — auto-detect and validate
%   [~, valid, issues] = specSchema(struct, 'extraction') — validate as extraction
%   [~, valid, issues] = specSchema(struct, 'plan')       — validate as plan
%
%   The schema system supports three modes:
%     - 'extraction': validates against extractionSchema.json (what the system IS)
%     - 'plan':       validates against planSchema.json (how we BUILD it)
%     - 'combined':   validates against specSchema.json (legacy combined format)
%
%   Auto-detection:
%     - Has .components + .wiring → 'plan'
%     - Has .equations_raw_latex or .states → 'extraction'
%     - Has .plan_decisions → 'combined' (legacy)
%     - Otherwise → 'extraction' (default)
%
%   See also: validateBuilderSchema, validatePlan, executePlan

schemaDir = fileparts(mfilename('fullpath'));

%% Mode: return schema definition (no validation)
if nargin == 0
    schema = loadAndConvert(fullfile(schemaDir, 'specSchema.json'));
    valid = true;
    issues = {};
    return;
end

if nargin == 1 && ischar(input) && ~isstruct(input)
    % specSchema('extraction') or specSchema('plan')
    switch input
        case 'extraction'
            schema = loadAndConvert(fullfile(schemaDir, 'extractionSchema.json'));
        case 'plan'
            schema = loadAndConvert(fullfile(schemaDir, 'planSchema.json'));
        otherwise
            schema = loadAndConvert(fullfile(schemaDir, 'specSchema.json'));
    end
    valid = true;
    issues = {};
    return;
end

%% Validation mode
spec = input;

% Determine which schema to use
if nargin >= 2 && ischar(mode)
    schemaMode = mode;
else
    schemaMode = detectMode(spec);
end

switch schemaMode
    case 'extraction'
        raw = jsondecode(fileread(fullfile(schemaDir, 'extractionSchema.json')));
    case 'plan'
        raw = jsondecode(fileread(fullfile(schemaDir, 'planSchema.json')));
    otherwise
        raw = jsondecode(fileread(fullfile(schemaDir, 'specSchema.json')));
end

schema = jsonToSchema(raw);
[valid, issues] = validateAgainstSchema(spec, schema, raw);

end

%% ========================================================================
function mode = detectMode(spec)
    if isfield(spec, 'components') && isfield(spec, 'wiring')
        mode = 'plan';
    elseif isfield(spec, 'plan_decisions')
        mode = 'combined';
    else
        mode = 'extraction';
    end
end

%% ========================================================================
function schema = loadAndConvert(jsonPath)
    raw = jsondecode(fileread(jsonPath));
    schema = jsonToSchema(raw);
end

%% ========================================================================
function schema = jsonToSchema(raw)
    fields = raw.fields;
    n = numel(fields);
    schema = struct('field',cell(1,n), 'type',cell(1,n), 'required',cell(1,n), ...
        'default',cell(1,n), 'consumers',cell(1,n), 'description',cell(1,n));

    for k = 1:n
        f = fields(k);
        schema(k).field = f.path;
        schema(k).type = f.type;
        schema(k).required = f.required;
        if isfield(f, 'default')
            if isempty(f.default) || (isnumeric(f.default) && isscalar(f.default) && isnan(f.default))
                schema(k).default = [];
            else
                schema(k).default = f.default;
            end
        else
            schema(k).default = [];
        end
        if iscell(f.consumers)
            schema(k).consumers = f.consumers;
        else
            schema(k).consumers = {f.consumers};
        end
        schema(k).description = f.description;
    end
end

%% ========================================================================
function [valid, issues] = validateAgainstSchema(spec, schema, raw)
    issues = {};

    for k = 1:numel(schema)
        s = schema(k);

        if contains(s.field, '(i).')
            continue;
        end

        parts = strsplit(s.field, '.');
        if isscalar(parts)
            val = getNestedField(spec, parts{1});
            fieldExists = isfield(spec, parts{1});
        elseif numel(parts) == 2
            parentField = parts{1};
            childField = parts{2};
            parentExists = isfield(spec, parentField) && ~isempty(spec.(parentField));
            if parentExists && isstruct(spec.(parentField))
                fieldExists = isfield(spec.(parentField), childField);
                if fieldExists
                    val = spec.(parentField).(childField);
                else
                    val = [];
                    fieldExists = false;
                end
            else
                fieldExists = false;
                val = [];
            end
        else
            continue;
        end

        if s.required && ~fieldExists
            if numel(parts) == 2 && ~isfield(spec, parts{1})
                continue;
            end
            issues{end+1} = sprintf('[ERROR] Missing required field: %s — needed by: %s', ...
                s.field, strjoin(s.consumers, ', ')); %#ok<AGROW>
            continue;
        end

        if ~fieldExists
            continue;
        end

        typeIssue = checkType(val, s.type, s.field);
        if ~isempty(typeIssue)
            issues{end+1} = typeIssue; %#ok<AGROW>
        end

        if (strcmp(s.type, 'struct_array') || strcmp(s.type, 'struct_array_or_cell')) && ~isempty(val)
            if iscell(val)
                % skip heterogeneous cell
            elseif isstruct(val) && numel(val) > 0
                issues = validateElements(val, s.field, raw, issues);
            end
        end
    end

    valid = ~any(startsWith(issues, '[ERROR]'));
end

%% ========================================================================
function issues = validateElements(arr, parentField, raw, issues)
    elemKey = [parentField '(i)'];
    if ~isfield(raw, 'element_schemas')
        return;
    end

    es = raw.element_schemas;
    % Find matching element schema (handle jsondecode field name mangling)
    esFields = fieldnames(es);
    elemKeyField = '';
    for fi = 1:numel(esFields)
        candidate = esFields{fi};
        candidateNorm = strrep(strrep(strrep(candidate, '_', ''), '(', ''), ')', '');
        keyNorm = strrep(strrep(strrep(strrep(elemKey, '_', ''), '(', ''), ')', ''), '.', '');
        if strcmpi(candidateNorm, keyNorm)
            elemKeyField = candidate;
            break;
        end
    end

    if isempty(elemKeyField)
        return;
    end

    elemSchema = es.(elemKeyField);
    if iscell(elemSchema)
        elemSchema = [elemSchema{:}];
    end
    if ~isstruct(elemSchema)
        return;
    end

    for ei = 1:numel(arr)
        for si = 1:numel(elemSchema)
            childName = elemSchema(si).path;
            childType = elemSchema(si).type;
            childRequired = elemSchema(si).required;

            hasField = isfield(arr(ei), childName);
            if hasField
                fval = arr(ei).(childName);
                isMissing = isempty(fval) && ~ischar(fval) && ~isstring(fval);
            else
                isMissing = true;
            end

            if childRequired && (~hasField || isMissing)
                issues{end+1} = sprintf('[ERROR] %s(%d).%s is required but missing/empty', ...
                    parentField, ei, childName); %#ok<AGROW>
            elseif hasField && ~isMissing
                typeIssue = checkType(arr(ei).(childName), childType, ...
                    sprintf('%s(%d).%s', parentField, ei, childName));
                if ~isempty(typeIssue)
                    issues{end+1} = typeIssue; %#ok<AGROW>
                end
            end
        end
    end
end

%% ========================================================================
function issue = checkType(val, expectedType, fieldPath)
    issue = '';
    switch expectedType
        case 'char'
            if ~(ischar(val) || isstring(val))
                issue = sprintf('[ERROR] %s must be char/string, got %s', fieldPath, class(val));
            end
        case 'numeric'
            if ~isnumeric(val)
                issue = sprintf('[ERROR] %s must be numeric, got %s', fieldPath, class(val));
            end
        case 'numeric_array'
            if ~isnumeric(val)
                issue = sprintf('[ERROR] %s must be numeric array, got %s', fieldPath, class(val));
            end
        case 'logical'
            if ~islogical(val) && ~isnumeric(val)
                issue = sprintf('[ERROR] %s must be logical, got %s', fieldPath, class(val));
            end
        case 'cell_of_char'
            if ~iscell(val)
                if ischar(val) || isstring(val)
                    % single string ok
                elseif isempty(val) && isnumeric(val)
                    % empty [] from jsondecode ok
                else
                    issue = sprintf('[ERROR] %s must be cell of char, got %s', fieldPath, class(val));
                end
            else
                for ci = 1:numel(val)
                    if ~(ischar(val{ci}) || isstring(val{ci}))
                        issue = sprintf('[ERROR] %s{%d} must be char, got %s', fieldPath, ci, class(val{ci}));
                        return;
                    end
                end
            end
        case 'struct'
            if ~isstruct(val)
                issue = sprintf('[ERROR] %s must be struct, got %s', fieldPath, class(val));
            end
        case 'struct_array'
            if ~isstruct(val)
                if iscell(val)
                    % jsondecode cell of structs ok
                else
                    issue = sprintf('[ERROR] %s must be struct array, got %s', fieldPath, class(val));
                end
            end
        case 'struct_array_or_cell'
            if ~isstruct(val) && ~iscell(val)
                issue = sprintf('[ERROR] %s must be struct array or cell, got %s', fieldPath, class(val));
            end
        case 'any'
            % no check
    end
end

%% ========================================================================
function val = getNestedField(s, fieldPath)
    val = [];
    if isfield(s, fieldPath)
        val = s.(fieldPath);
    end
end
