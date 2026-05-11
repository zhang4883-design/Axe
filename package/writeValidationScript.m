function scriptFile = writeValidationScript(outputDir, mdl, tests, spec)
%WRITEVALIDATIONSCRIPT Generate a standalone run_validation.m script.
%   scriptFile = writeValidationScript(outputDir, mdl, tests, spec)
%
%   Generates a MATLAB script that reproduces all validation results
%   without Claude. The script:
%   1. Loads the model
%   2. Runs all test scenarios
%   3. Generates all figures
%   4. Prints PASS/CLOSE/FAIL summary
%   5. Generates the report
%
%   Inputs:
%     outputDir — directory to write the script
%     mdl       — Simulink model name
%     tests     — struct array of test configurations, each with:
%         .name        — test name
%         .description — what the test does
%         .stop_time   — simulation duration (seconds)
%         .setup_code  — cell array of MATLAB statements to configure the test
%                        (e.g., set CommandGen mode, set ICs)
%         .extract_code — cell array of MATLAB statements to extract results
%         .plot_code   — cell array of MATLAB statements to create figures
%         .checks      — struct array: .name, .expected, .expression, .unit, .source
%                        (.expression is MATLAB code string that evaluates to simulated value)
%     spec      — spec struct (used for model name, parameters)
%
%   Output:
%     scriptFile — full path to generated run_validation.m

if ~isfolder(outputDir), mkdir(outputDir); end
scriptFile = fullfile(outputDir, 'run_validation.m');

% Build the script content
lines = {};
lines{end+1} = '%% run_validation.m — Standalone validation script';
lines{end+1} = sprintf('%% Model: %s', mdl);
lines{end+1} = sprintf('%% Generated: %s', datestr(now, 'yyyy-mm-dd HH:MM')); %#ok<TNOW1,DATST>
lines{end+1} = '% Reproduces all validation tests and figures.';
lines{end+1} = '% Run this script to verify model behavior without Claude.';
lines{end+1} = '';
lines{end+1} = '%% Setup';
lines{end+1} = 'clc; close all;';
lines{end+1} = sprintf('mdl = ''%s'';', mdl);
lines{end+1} = 'if ~bdIsLoaded(mdl), load_system(mdl); end';
lines{end+1} = sprintf('figDir = fullfile(fileparts(mfilename(''fullpath'')), ''figures'');');
lines{end+1} = 'if ~isfolder(figDir), mkdir(figDir); end';
lines{end+1} = '';
lines{end+1} = 'fprintf(''\\n=== Validation: %s ===\\n\\n'', mdl);';
lines{end+1} = '';

% Initialize test results collection
lines{end+1} = '%% Initialize results';
lines{end+1} = 'allTests = struct(''name'',{},''expected'',{},''simulated'',{},''unit'',{},''source'',{});';
lines{end+1} = '';

% Generate each test section
for i = 1:numel(tests)
    t = tests(i);
    lines{end+1} = sprintf('%%%% Test %d: %s', i, t.name);
    lines{end+1} = sprintf('fprintf(''--- Test %d: %s ---\\n'');', i, t.name);

    % Setup code
    if isfield(t, 'setup_code') && ~isempty(t.setup_code)
        setup = t.setup_code;
        if ischar(setup), setup = {setup}; end
        for j = 1:numel(setup)
            lines{end+1} = setup{j};
        end
    end

    % Run simulation
    lines{end+1} = sprintf('set_param(mdl, ''StopTime'', ''%g'');', t.stop_time);
    lines{end+1} = sprintf('simOut%d = sim(mdl);', i);
    lines{end+1} = '';

    % Extract code
    if isfield(t, 'extract_code') && ~isempty(t.extract_code)
        extract = t.extract_code;
        if ischar(extract), extract = {extract}; end
        for j = 1:numel(extract)
            lines{end+1} = extract{j};
        end
    end
    lines{end+1} = '';

    % Checks
    if isfield(t, 'checks') && ~isempty(t.checks)
        for j = 1:numel(t.checks)
            c = t.checks(j);
            idx = sprintf('numel(allTests)+1');
            lines{end+1} = sprintf('allTests(%s).name = ''%s'';', idx, c.name);
            lines{end+1} = sprintf('allTests(%s).expected = %g;', idx, c.expected);
            lines{end+1} = sprintf('allTests(%s).simulated = %s;', idx, c.expression);
            lines{end+1} = sprintf('allTests(%s).unit = ''%s'';', idx, c.unit);
            lines{end+1} = sprintf('allTests(%s).source = ''%s'';', idx, c.source);
        end
    end
    lines{end+1} = '';

    % Plot code
    if isfield(t, 'plot_code') && ~isempty(t.plot_code)
        plotCode = t.plot_code;
        if ischar(plotCode), plotCode = {plotCode}; end
        for j = 1:numel(plotCode)
            lines{end+1} = plotCode{j};
        end
    end
    lines{end+1} = '';
end

% Final scoring
lines{end+1} = '%% Scoring';
lines{end+1} = 'fprintf(''\\n=== VALIDATION SUMMARY ===\\n'');';
lines{end+1} = 'fprintf(''%-30s %12s %12s %8s %8s\\n'', ''Test'', ''Expected'', ''Simulated'', ''Error%'', ''Status'');';
lines{end+1} = 'fprintf(''%s\\n'', repmat(''-'',1,78));';
lines{end+1} = 'nPass = 0; nClose = 0; nFail = 0;';
lines{end+1} = 'for i = 1:numel(allTests)';
lines{end+1} = '    e = allTests(i).expected; s = allTests(i).simulated;';
lines{end+1} = '    if e == 0, err = abs(s); else, err = abs((s-e)/e)*100; end';
lines{end+1} = '    if err <= 5, status = ''PASS''; nPass = nPass+1;';
lines{end+1} = '    elseif err <= 25, status = ''CLOSE''; nClose = nClose+1;';
lines{end+1} = '    else, status = ''FAIL''; nFail = nFail+1; end';
lines{end+1} = '    fprintf(''%-30s %12.4g %12.4g %7.1f%% %8s\\n'', allTests(i).name, e, s, err, status);';
lines{end+1} = 'end';
lines{end+1} = 'fprintf(''%s\\n'', repmat(''-'',1,78));';
lines{end+1} = 'fprintf(''Summary: %d PASS, %d CLOSE, %d FAIL\\n'', nPass, nClose, nFail);';
lines{end+1} = '';
lines{end+1} = 'fprintf(''\\nFigures saved to: %s\\n'', figDir);';
lines{end+1} = 'fprintf(''Done.\\n'');';

% Write file
scriptStr = strjoin(lines, newline);
fid = fopen(scriptFile, 'w', 'n', 'UTF-8');
fprintf(fid, '%s\n', scriptStr);
fclose(fid);
fprintf('writeValidationScript: wrote %s (%d lines)\n', scriptFile, numel(lines));

end
