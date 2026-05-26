function [pass, results, issues] = validateBuilderSchema(builderName, varargin)
%VALIDATEBUILDERSCHEMA Run self-tests on a builder schema file.
%
%   [pass, results] = validateBuilderSchema(builderName)
%   [pass, results] = validateBuilderSchema('all')
%   [~, valid, issues] = validateBuilderSchema(builderName, spec)
%
%   Mode 1: Run schema self-tests (no spec argument)
%     Loads <builderName>.schema.json, runs each test case, verifies that
%     validation results match expected outcomes.
%
%   Mode 2: Validate a spec against a builder schema (spec argument)
%     [~, valid, issues] = validateBuilderSchema('odeBuilder', mySpec)
%     Returns validation result for the given spec.
%
%   Mode 3: Run all builder schemas
%     [pass, results] = validateBuilderSchema('all')
%     Finds all .schema.json files and runs self-tests on each.
%
%   Inputs:
%     builderName - string: builder name (e.g., 'odeBuilder') or 'all'
%     spec        - (optional) struct to validate against the schema
%
%   Outputs (Mode 1/3):
%     pass    - logical, true if all self-tests passed
%     results - struct array with .name, .expected_valid, .actual_valid, .pass, .issues
%
%   Outputs (Mode 2):
%     pass    - schema struct (for compatibility with 3-output call)
%     results - logical, true if spec is valid
%     issues  - cell array of issue strings (only returned as 3rd output)
%
%   Example:
%     % Run self-tests on odeBuilder schema
%     [pass, results] = validateBuilderSchema('odeBuilder');
%
%     % Validate a spec before calling the builder
%     [~, valid, issues] = validateBuilderSchema('odeBuilder', mySpec);
%
%     % Run all schemas
%     [pass, results] = validateBuilderSchema('all');
%
%   See also: specSchema, odeBuilder, blocksetBuilder

schemaDir = fileparts(mfilename('fullpath'));

%% Mode 2: Validate spec against schema
if nargin >= 2 && isstruct(varargin{1})
    spec = varargin{1};
    schema = loadSchema(schemaDir, builderName);
    [valid, iss] = validateSpec(spec, schema);
    pass = schema;      % 1st output = schema struct
    results = valid;    % 2nd output = valid logical
    issues = iss;       % 3rd output = cell array of issues
    return;
end

issues = {};

%% Mode 1/3: Run self-tests
if strcmp(builderName, 'all')
    files = dir(fullfile(schemaDir, '*.schema.json'));
    allPass = true;
    allResults = struct('builder',{}, 'name',{}, 'expected_valid',{}, 'actual_valid',{}, 'pass',{}, 'issues',{});

    for fi = 1:numel(files)
        bName = strrep(files(fi).name, '.schema.json', '');
        [p, r] = runSelfTests(schemaDir, bName);
        if ~p, allPass = false; end
        for ri = 1:numel(r)
            r(ri).builder = bName;
        end
        allResults = [allResults, r]; %#ok<AGROW>
    end
    pass = allPass;
    results = allResults;
else
    [pass, results] = runSelfTests(schemaDir, builderName);
end

end

%% ========================================================================
function [pass, results] = runSelfTests(schemaDir, builderName)
    schema = loadSchema(schemaDir, builderName);

    if ~isfield(schema, 'tests') || isempty(schema.tests)
        fprintf('  [%s] No tests defined — skipping\n', builderName);
        pass = true;
        results = struct('name',{}, 'expected_valid',{}, 'actual_valid',{}, 'pass',{}, 'issues',{});
        return;
    end

    tests = schema.tests;
    % Handle cell array (jsondecode with heterogeneous structs) or struct array
    if iscell(tests)
        nTests = numel(tests);
        getTest = @(i) tests{i};
    else
        nTests = numel(tests);
        getTest = @(i) tests(i);
    end

    results = struct('name',cell(1,nTests), 'expected_valid',cell(1,nTests), ...
        'actual_valid',cell(1,nTests), 'pass',cell(1,nTests), 'issues',cell(1,nTests));

    for i = 1:nTests
        t = getTest(i);
        testSpec = t.spec;
        % jsondecode may give struct — convert if needed
        if iscell(testSpec), testSpec = testSpec{1}; end

        [valid, issues] = validateSpec(testSpec, schema);

        results(i).name = t.name;
        results(i).expected_valid = t.expect_valid;
        results(i).actual_valid = valid;
        results(i).issues = issues;

        % Check pass
        results(i).pass = (valid == t.expect_valid);

        % If expected to fail, check that the issue message contains expected text
        if isfield(t, 'expect_issue_contains') && ~isempty(t.expect_issue_contains) && ~valid
            hasExpectedIssue = any(contains(issues, t.expect_issue_contains, 'IgnoreCase', true));
            results(i).pass = results(i).pass && hasExpectedIssue;
            if ~hasExpectedIssue
                results(i).issues{end+1} = sprintf('TEST FAIL: expected issue containing "%s" not found', t.expect_issue_contains);
            end
        end
    end

    pass = all([results.pass]);

    % Print summary
    nPass = sum([results.pass]);
    if pass
        fprintf('  [%s] ✓ All %d tests passed\n', builderName, nTests);
    else
        fprintf('  [%s] ✗ %d/%d tests passed\n', builderName, nPass, nTests);
        for i = 1:nTests
            if ~results(i).pass
                fprintf('    FAIL: %s (expected valid=%d, got valid=%d)\n', ...
                    results(i).name, results(i).expected_valid, results(i).actual_valid);
                for j = 1:numel(results(i).issues)
                    fprintf('      %s\n', results(i).issues{j});
                end
            end
        end
    end
end

%% ========================================================================
function schema = loadSchema(schemaDir, builderName)
    schemaPath = fullfile(schemaDir, [builderName '.schema.json']);
    if ~exist(schemaPath, 'file')
        error('validateBuilderSchema:notFound', ...
            'Schema file not found: %s', schemaPath);
    end
    schema = jsondecode(fileread(schemaPath));
end

%% ========================================================================
function [valid, issues] = validateSpec(spec, schema)
    issues = {};

    if ~isfield(schema, 'fields') || isempty(schema.fields)
        valid = true;
        return;
    end

    fields = schema.fields;
    if iscell(fields), fields = [fields{:}]; end

    for k = 1:numel(fields)
        f = fields(k);

        % Skip element sub-fields (handled by parent validation)
        if contains(f.path, '(i).')
            continue;
        end

        % Check if field exists in spec
        fieldExists = isfield(spec, f.path);

        % Handle nested paths like 'opts.solver'
        parts = strsplit(f.path, '.');
        if numel(parts) == 2
            parentExists = isfield(spec, parts{1}) && isstruct(spec.(parts{1}));
            if parentExists
                fieldExists = isfield(spec.(parts{1}), parts{2});
            else
                fieldExists = false;
            end
        end

        % Required check
        if f.required && ~fieldExists
            issues{end+1} = sprintf('[ERROR] Missing required field: %s — %s', ...
                f.path, f.description); %#ok<AGROW>
            continue;
        end

        if ~fieldExists
            continue;
        end

        % Get value
        if isscalar(parts)
            val = spec.(f.path);
        else
            val = spec.(parts{1}).(parts{2});
        end

        % Type check
        typeIssue = checkFieldType(val, f.type, f.path);
        if ~isempty(typeIssue)
            issues{end+1} = typeIssue; %#ok<AGROW>
        end

        % For struct_array fields, validate elements
        if strcmp(f.type, 'struct_array') && isstruct(val) && numel(val) > 0
            issues = validateElements(val, f.path, fields, issues);
        end
    end

    valid = isempty(issues) || ~any(startsWith(issues, '[ERROR]'));
end

%% ========================================================================
function issues = validateElements(arr, parentPath, allFields, issues)
    % Find sub-field definitions for this parent
    prefix = [parentPath '(i).'];
    for k = 1:numel(allFields)
        f = allFields(k);
        if startsWith(f.path, prefix)
            childName = f.path(numel(prefix)+1:end);
            for ei = 1:numel(arr)
                hasField = isfield(arr(ei), childName);
                if hasField
                    fval = arr(ei).(childName);
                    % For char fields, empty string '' counts as present (semantically valid)
                    isMissing = isempty(fval) && ~ischar(fval) && ~isstring(fval);
                else
                    isMissing = true;
                end
                if f.required && (~hasField || isMissing)
                    issues{end+1} = sprintf('[ERROR] %s(%d).%s is required but missing — %s', ...
                        parentPath, ei, childName, f.description); %#ok<AGROW>
                elseif hasField && ~isMissing
                    typeIssue = checkFieldType(arr(ei).(childName), f.type, ...
                        sprintf('%s(%d).%s', parentPath, ei, childName));
                    if ~isempty(typeIssue)
                        issues{end+1} = typeIssue; %#ok<AGROW>
                    end
                end
            end
        end
    end
end

%% ========================================================================
function issue = checkFieldType(val, expectedType, fieldPath)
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
        case 'struct'
            if ~isstruct(val)
                % Allow struct from JSON (could be decoded differently)
                if ~isstruct(val)
                    issue = sprintf('[ERROR] %s must be struct, got %s', fieldPath, class(val));
                end
            end
            % Validate that struct values are numeric (for params/ic)
            if isstruct(val) && (contains(fieldPath, 'params') || contains(fieldPath, 'ic'))
                fnames = fieldnames(val);
                for fi = 1:numel(fnames)
                    v = val.(fnames{fi});
                    if ~isnumeric(v) && ~islogical(v)
                        issue = sprintf('[ERROR] %s.%s must be numeric, got %s', ...
                            fieldPath, fnames{fi}, class(v));
                        return;
                    end
                end
            end
        case {'struct_or_char'}
            if ~isstruct(val) && ~ischar(val) && ~isstring(val)
                issue = sprintf('[ERROR] %s must be struct or char, got %s', fieldPath, class(val));
            end
        case 'struct_array'
            if ~isstruct(val) && ~iscell(val)
                issue = sprintf('[ERROR] %s must be struct array, got %s', fieldPath, class(val));
            end
        case 'cell_of_char'
            if iscell(val)
                for ci = 1:numel(val)
                    if ~(ischar(val{ci}) || isstring(val{ci}))
                        issue = sprintf('[ERROR] %s{%d} must be char, got %s', fieldPath, ci, class(val{ci}));
                        return;
                    end
                end
            elseif isempty(val) && isnumeric(val)
                % Empty [] from jsondecode — accept as empty cell equivalent
            elseif ~ischar(val) && ~isstring(val)
                % Single string is okay (will be wrapped)
                issue = sprintf('[ERROR] %s must be cell of char or char, got %s', fieldPath, class(val));
            end
        case {'cell_of_char_or_struct_array'}
            if ~iscell(val) && ~isstruct(val) && ~ischar(val)
                issue = sprintf('[ERROR] %s must be cell, struct array, or char, got %s', fieldPath, class(val));
            end
        case 'cell'
            if ~iscell(val) && ~isnumeric(val)
                % Accept numeric arrays (jsondecode converts cell of vectors to matrix)
                issue = sprintf('[ERROR] %s must be cell, got %s', fieldPath, class(val));
            end
        case {'char_or_cell'}
            if ~ischar(val) && ~isstring(val) && ~iscell(val)
                issue = sprintf('[ERROR] %s must be char or cell, got %s', fieldPath, class(val));
            end
        case 'logical'
            if ~islogical(val) && ~isnumeric(val)
                issue = sprintf('[ERROR] %s must be logical, got %s', fieldPath, class(val));
            end
    end
end
