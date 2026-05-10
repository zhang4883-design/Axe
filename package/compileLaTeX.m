function success = compileLaTeX(texFile)
%COMPILELATEX Compile a .tex file to PDF using pdflatex (MiKTeX).
%   success = compileLaTeX(texFile)
%
%   texFile — full path to the .tex file (e.g., 'C:/Users/.../output/report.tex')
%
%   Searches for pdflatex: first on system PATH, then common Windows MiKTeX
%   locations, then falls back to latexmk. Runs two passes for
%   cross-references. Cleans up auxiliary files. Opens the PDF on success.
%
%   Returns true if PDF was generated, false otherwise.
%
%   Usage:
%     success = compileLaTeX('/path/to/output/report.tex');

success = false;
[texDir, texName, ~] = fileparts(texFile);

if isempty(texDir)
    texDir = pwd;
end

% --- Find pdflatex ---
pdflatexCmd = '';

% 1) Try system PATH first (works on Linux/Mac and Windows with TeX in PATH)
[status, ~] = system('pdflatex --version');
if status == 0
    pdflatexCmd = 'pdflatex';
    fprintf('compileLaTeX: using system pdflatex\n');
end

% 2) If not on PATH, search common Windows MiKTeX locations
if isempty(pdflatexCmd) && ispc
    candidates = { ...
        fullfile(getenv('LOCALAPPDATA'), 'Programs', 'MiKTeX', 'miktex', 'bin', 'x64', 'pdflatex.exe'), ...
        'C:/Program Files/MiKTeX/miktex/bin/x64/pdflatex.exe', ...
        'C:/Program Files (x86)/MiKTeX/miktex/bin/x64/pdflatex.exe'};
    for k = 1:numel(candidates)
        if isfile(candidates{k})
            pdflatexCmd = ['"' candidates{k} '"'];
            fprintf('compileLaTeX: using MiKTeX pdflatex at %s\n', candidates{k});
            break;
        end
    end
end

% 3) Still not found — warn and return
if isempty(pdflatexCmd)
    builderConfig('warn', 'pdflatex not found on PATH or in common MiKTeX locations.');
end

% --- Compile ---
if ~isempty(pdflatexCmd)
    % Two passes for cross-references
    % Use /bin/sh -c for portability (tcsh doesn't support && or cd /d)
    if ispc
        cmd = sprintf('cd /d "%s" && %s -interaction=nonstopmode "%s.tex"', ...
            texDir, pdflatexCmd, texName);
    else
        cmd = sprintf('/bin/sh -c ''cd "%s" && %s -interaction=nonstopmode "%s.tex"''', ...
            texDir, pdflatexCmd, texName);
    end

    fprintf('compileLaTeX: pass 1...\n');
    [s1, out1] = system(cmd);

    fprintf('compileLaTeX: pass 2...\n');
    [s2, ~] = system(cmd);

    pdfFile = fullfile(texDir, [texName '.pdf']);
    if isfile(pdfFile)
        success = true;
        fprintf('compileLaTeX: PDF generated: %s\n', pdfFile);
    else
        fprintf('compileLaTeX: pdflatex failed (status %d/%d)\n', s1, s2);
        % Print last 20 lines of output for debugging
        outLines = strsplit(out1, newline);
        startLine = max(1, numel(outLines) - 20);
        fprintf('--- pdflatex output (last 20 lines) ---\n');
        for i = startLine:numel(outLines)
            fprintf('%s\n', outLines{i});
        end
    end
else
    % Try latexmk as fallback
    [status, ~] = system('latexmk --version');
    if status == 0
        if ispc
            cmd = sprintf('cd /d "%s" && latexmk -pdf -interaction=nonstopmode "%s.tex"', ...
                texDir, texName);
        else
            cmd = sprintf('/bin/sh -c ''cd "%s" && latexmk -pdf -interaction=nonstopmode "%s.tex"''', ...
                texDir, texName);
        end
        fprintf('compileLaTeX: using latexmk...\n');
        system(cmd);
        pdfFile = fullfile(texDir, [texName '.pdf']);
        if isfile(pdfFile)
            success = true;
            fprintf('compileLaTeX: PDF generated: %s\n', pdfFile);
        end
    else
        fprintf('compileLaTeX: no TeX compiler found. LaTeX report saved but not compiled.\n');
        return;
    end
end

% --- Clean auxiliary files ---
if success
    auxExts = {'.aux', '.log', '.out', '.toc', '.fls', '.fdb_latexmk', '.synctex.gz'};
    for i = 1:numel(auxExts)
        auxFile = fullfile(texDir, [texName auxExts{i}]);
        if isfile(auxFile)
            delete(auxFile);
        end
    end
    fprintf('compileLaTeX: cleaned auxiliary files\n');
end

% --- Open PDF ---
if success
    pdfFile = fullfile(texDir, [texName '.pdf']);
    if ispc
        system(sprintf('start "" "%s"', pdfFile));
    elseif ismac
        system(sprintf('open "%s"', pdfFile));
    else
        system(sprintf('xdg-open "%s"', pdfFile));
    end
end

end
