function [pass, issues] = validateReport(rpt)
%VALIDATEREPORT Check that a report struct meets quality requirements.
%   [pass, issues] = validateReport(rpt)
%
%   Checks:
%   1. At least 3 tests defined
%   2+3. At least 1 comparison table OR 1 paper figure reference (either suffices)
%   4. All tests have PASS/CLOSE/FAIL scoring or comparison table
%   5. Model screenshot referenced
%   6. Ambiguities section populated
%   7. At least 1 test is NOT circular (not testing controller setpoints)
%   8. Model files listed (rpt.files non-empty)
%   9. At least 1 test has a figure
%
%   Returns:
%     pass   — logical, true if all checks pass
%     issues — cell array of issue descriptions (empty if pass=true)

issues = {};

% --- Check 1: At least 3 tests ---
if ~isfield(rpt, 'tests') || isempty(rpt.tests)
    issues{end+1} = 'No tests defined (minimum 3 required)';
elseif numel(rpt.tests) < 3
    issues{end+1} = sprintf('Only %d tests defined (minimum 3 required)', numel(rpt.tests));
end

% --- Check 2+3: At least 1 comparison table OR 1 paper figure reference ---
% (Simple papers may have tables but no plots, or plots but no numeric table.
%  Either one is sufficient evidence of paper comparison.)
hasComparison = false;
hasPaperFig = false;
if isfield(rpt, 'tests')
    for i = 1:numel(rpt.tests)
        if isfield(rpt.tests(i), 'comparison') && ~isempty(rpt.tests(i).comparison)
            hasComparison = true;
        end
        if isfield(rpt.tests(i), 'caption') && ~isempty(rpt.tests(i).caption)
            if contains(lower(rpt.tests(i).caption), 'fig') || ...
               contains(lower(rpt.tests(i).caption), 'paper') || ...
               contains(lower(rpt.tests(i).caption), 'cf.')
                hasPaperFig = true;
            end
        end
        if isfield(rpt.tests(i), 'name') && contains(lower(rpt.tests(i).name), 'cf.')
            hasPaperFig = true;
        end
    end
end
if ~hasComparison && ~hasPaperFig
    issues{end+1} = 'No test has a comparison table OR references a paper figure (need at least one)';
end

% --- Check 4: All tests have results or comparison ---
if isfield(rpt, 'tests')
    for i = 1:numel(rpt.tests)
        t = rpt.tests(i);
        hasResults = isfield(t, 'results') && ~isempty(t.results);
        hasComp = isfield(t, 'comparison') && ~isempty(t.comparison);
        if ~hasResults && ~hasComp
            issues{end+1} = sprintf('Test "%s" has no results or comparison table', t.name);
        end
    end
end

% --- Check 5: Model screenshot ---
if ~isfield(rpt, 'model_figure') || isempty(rpt.model_figure)
    issues{end+1} = 'No model_figure (model screenshot) specified';
end

% --- Check 6: Ambiguities populated ---
if ~isfield(rpt, 'ambiguities') || isempty(rpt.ambiguities)
    issues{end+1} = 'Ambiguities section is empty (must document decisions)';
end

% --- Check 7: At least 1 non-circular test ---
% A test is considered non-circular if it has 'results' with expected values
% from physics/paper (not from a setpoint). We check by looking for keywords
% that suggest independent validation.
hasNonCircular = false;
if isfield(rpt, 'tests')
    for i = 1:numel(rpt.tests)
        t = rpt.tests(i);
        % Open-loop tests, straight-line, eigenvalue tests are non-circular
        name_lower = lower(t.name);
        if contains(name_lower, 'open-loop') || contains(name_lower, 'straight') || ...
           contains(name_lower, 'eigenvalue') || contains(name_lower, 'step') || ...
           contains(name_lower, 'locked') || contains(name_lower, 'no-load') || ...
           contains(name_lower, 'free')
            hasNonCircular = true;
            break;
        end
        % Check description for physics-based validation
        if isfield(t, 'description') && ~isempty(t.description)
            desc_lower = lower(t.description);
            if contains(desc_lower, 'physics') || contains(desc_lower, 'equilibrium') || ...
               contains(desc_lower, 'analytic') || contains(desc_lower, 'expected from')
                hasNonCircular = true;
                break;
            end
        end
    end
end
if ~hasNonCircular
    issues{end+1} = 'No clearly non-circular test found (need open-loop or physics-based test)';
end

% --- Check 8: Model files listed ---
if ~isfield(rpt, 'files') || isempty(rpt.files)
    issues{end+1} = 'No files listed (rpt.files missing — Section 9 will be empty)';
end

% --- Check 9: At least 1 test has a figure ---
% (Also warn if schematic exists in figDir but rpt.schematic is missing or
%  points to the cartoon file instead of the technical diagram)

% --- Check 10: Schematic not confused with overview_image ---
if isfield(rpt, 'schematic') && isfield(rpt, 'overview_image')
    if isstruct(rpt.schematic) && isstruct(rpt.overview_image)
        if strcmp(rpt.schematic.file, rpt.overview_image.file)
            issues{end+1} = 'schematic and overview_image point to the same file (one should be FBD, other cartoon)';
        end
    end
end
hasFigure = false;
if isfield(rpt, 'tests')
    for i = 1:numel(rpt.tests)
        if isfield(rpt.tests(i), 'figure') && ~isempty(rpt.tests(i).figure)
            hasFigure = true;
            break;
        end
    end
end
if ~hasFigure
    issues{end+1} = 'No test has an associated figure';
end

% --- Summary ---
pass = isempty(issues);
if pass
    fprintf('validateReport: PASS (all checks satisfied)\n');
else
    fprintf('validateReport: FAIL (%d issues)\n', numel(issues));
    for i = 1:numel(issues)
        fprintf('  [%d] %s\n', i, issues{i});
    end
end

end
