function writeSpecJSON(outputDir, spec)
%WRITESPECJSON Write spec JSON and create output directory in one call.
%   writeSpecJSON(outputDir, spec) creates the output directory structure
%   and writes the spec JSON file. This collapses multiple file operations
%   into a single MATLAB call to minimize tool-call overhead.
%
%   outputDir - base output directory (e.g., './output' or fullfile(pwd, 'output'))
%   spec      - struct with fields matching the spec JSON schema:
%       paper_id, paper_title, paper_authors, paper_journal,
%       chapter_id, section_id, section_title, model_name,
%       model_type, states, inputs, outputs, parameters,
%       equations_raw_latex, equations_normalized_latex, equations_builder,
%       components, physical_subsystems, simulation_setup,
%       validation_targets, validation_figures, artifacts,
%       parameter_source, ambiguities, status
%
%   Optional fields:
%       artifacts - struct array with .type, .language, .pages, .role,
%                   .name, .description (from Phase 1b artifact inventory)
%       parameter_source - char: 'code_appendix'|'table'|'prose'|'inferred'
%
%   The function:
%     1. Creates outputDir and chapter subdirectory
%     2. Writes the spec JSON using jsonencode with pretty formatting
%     3. Optionally writes model_summary.md and model_map.json if
%        spec has 'summary' and 'model_map' fields

% Create directory structure
chapterDir = fullfile(outputDir, sprintf('chapter_%02d', ...
    tonum(spec.chapter_id)));
if ~isfolder(chapterDir)
    mkdir(chapterDir);
end

% Record pipeline start time (for auto-computing report duration)
if ~isfield(spec, 'pipeline_start_time') || isempty(spec.pipeline_start_time)
    spec.pipeline_start_time = datestr(now, 'yyyy-mm-dd HH:MM:SS'); %#ok<TNOW1,DATST>
end

% Build the spec struct for JSON output (strip non-spec fields)
jsonSpec = rmfield_if_exists(spec, {'summary', 'model_map'});

% Write spec JSON
specFile = fullfile(chapterDir, ...
    sprintf('section_%02d_spec.json', tonum(spec.section_id)));
jsonText = jsonencode(jsonSpec, 'PrettyPrint', true);
fid = fopen(specFile, 'w');
fwrite(fid, jsonText);
fclose(fid);
fprintf('Wrote: %s\n', specFile);

% Optionally write model_summary.md
if isfield(spec, 'summary') && ~isempty(spec.summary)
    summaryFile = fullfile(outputDir, 'model_summary.md');
    fid = fopen(summaryFile, 'w');
    fwrite(fid, spec.summary);
    fclose(fid);
    fprintf('Wrote: %s\n', summaryFile);
end

% Optionally write model_map.json
if isfield(spec, 'model_map') && ~isempty(spec.model_map)
    mapFile = fullfile(outputDir, 'model_map.json');
    mapText = jsonencode(spec.model_map, 'PrettyPrint', true);
    fid = fopen(mapFile, 'w');
    fwrite(fid, mapText);
    fclose(fid);
    fprintf('Wrote: %s\n', mapFile);
end

end

function n = tonum(v)
%TONUM Convert char/string to double, or return as-is if already numeric.
    if isnumeric(v)
        n = double(v);
    else
        n = str2double(v);
    end
end

function s = rmfield_if_exists(s, fields)
    for i = 1:numel(fields)
        if isfield(s, fields{i})
            s = rmfield(s, fields{i});
        end
    end
end
