function results = verifyLinearization(A, paperEigs, opts)
%VERIFYLINEARIZATION Compare computed eigenvalues to paper-stated values.
%   results = verifyLinearization(A, paperEigs)
%   results = verifyLinearization(A, paperEigs, opts)
%
%   General eigenvalue/pole verification for any linear or linearizable
%   subsystem. Compares computed eigenvalues of A matrix to paper-stated
%   eigenvalues and returns PASS/CLOSE/FAIL per eigenvalue.
%
%   Inputs:
%     A          — State matrix (NxN). Can also be a struct with:
%                  .mdl — model name, .op — operating point (optional)
%                  In that case, the function linearizes the model.
%     paperEigs  — Vector of expected eigenvalues (complex allowed).
%                  If paper states time constants or natural frequencies,
%                  convert to eigenvalues before calling.
%     opts       — (optional) struct with:
%       .tol_percent — percent tolerance for PASS (default: 5)
%       .tol_close   — percent tolerance for CLOSE (default: 25)
%       .match_method — 'nearest' (default) or 'ordered'
%       .nondim_time  — if true, eigenvalues are in nondimensional time
%       .time_scale   — factor to convert nondim → physical (e.g., L/U)
%       .names        — cell array of eigenvalue names/descriptions
%       .verbose      — print results (default: true)
%
%   Output:
%     results — struct array (one per paper eigenvalue) with:
%       .name       — eigenvalue name/description
%       .expected   — paper eigenvalue
%       .computed   — matched computed eigenvalue
%       .error_pct  — percent error (magnitude-based)
%       .status     — 'PASS', 'CLOSE', or 'FAIL'
%       .stable     — true if Re(computed) < 0
%
%   Example:
%     % From paper: eigenvalues are -0.106, -0.742, -0.966
%     A = [...]; % 3x3 state matrix
%     paperEigs = [-0.106, -0.742, -0.966];
%     results = verifyLinearization(A, paperEigs);
%
%   Example with linearization:
%     sysInfo.mdl = 'my_model';
%     results = verifyLinearization(sysInfo, [-1.5, -0.3+0.5i, -0.3-0.5i]);

% Defaults
if nargin < 3, opts = struct(); end
if ~isfield(opts, 'tol_percent'), opts.tol_percent = 5; end
if ~isfield(opts, 'tol_close'), opts.tol_close = 25; end
if ~isfield(opts, 'match_method'), opts.match_method = 'nearest'; end
if ~isfield(opts, 'nondim_time'), opts.nondim_time = false; end
if ~isfield(opts, 'time_scale'), opts.time_scale = 1; end
if ~isfield(opts, 'verbose'), opts.verbose = true; end

% Handle linearization case
if isstruct(A) && isfield(A, 'mdl')
    A = linearizeModel(A);
end

% Compute eigenvalues
compEigs = eig(A);

% Scale if nondimensional
if opts.nondim_time && opts.time_scale ~= 1
    compEigs = compEigs / opts.time_scale;
end

% Ensure paperEigs is a column
paperEigs = paperEigs(:);
nPaper = numel(paperEigs);

% Generate names
if isfield(opts, 'names') && ~isempty(opts.names)
    names = opts.names;
else
    names = cell(nPaper, 1);
    for i = 1:nPaper
        if isreal(paperEigs(i))
            names{i} = sprintf('eig_%d (%.4g)', i, paperEigs(i));
        else
            names{i} = sprintf('eig_%d (%.4g%+.4gi)', i, real(paperEigs(i)), imag(paperEigs(i)));
        end
    end
end

% Match eigenvalues
if strcmp(opts.match_method, 'ordered')
    % Direct 1:1 mapping (paper order = computed order by magnitude)
    [~, sortIdx] = sort(abs(compEigs), 'ascend');
    [~, paperSortIdx] = sort(abs(paperEigs), 'ascend');
    matchedComp = zeros(nPaper, 1);
    for i = 1:nPaper
        if i <= numel(sortIdx)
            matchedComp(paperSortIdx(i)) = compEigs(sortIdx(i));
        else
            matchedComp(paperSortIdx(i)) = NaN;
        end
    end
else
    % Nearest match (Hungarian-style greedy)
    matchedComp = zeros(nPaper, 1);
    available = compEigs(:);
    for i = 1:nPaper
        if isempty(available)
            matchedComp(i) = NaN;
            continue;
        end
        distances = abs(available - paperEigs(i));
        [~, bestIdx] = min(distances);
        matchedComp(i) = available(bestIdx);
        available(bestIdx) = [];
    end
end

% Score each eigenvalue
results = struct('name',{},'expected',{},'computed',{},'error_pct',{},'status',{},'stable',{});
for i = 1:nPaper
    results(i).name = names{i};
    results(i).expected = paperEigs(i);
    results(i).computed = matchedComp(i);
    results(i).stable = real(matchedComp(i)) < 0;

    % Error metric: relative magnitude difference
    magExp = abs(paperEigs(i));
    magErr = abs(matchedComp(i) - paperEigs(i));
    if magExp == 0
        results(i).error_pct = magErr * 100;  % absolute for zero eigenvalue
    else
        results(i).error_pct = (magErr / magExp) * 100;
    end

    % Status
    if results(i).error_pct <= opts.tol_percent
        results(i).status = 'PASS';
    elseif results(i).error_pct <= opts.tol_close
        results(i).status = 'CLOSE';
    else
        results(i).status = 'FAIL';
    end
end

% Print results
if opts.verbose
    fprintf('\n=== EIGENVALUE VERIFICATION ===\n');
    fprintf('%-25s %15s %15s %8s %6s %7s\n', 'Name', 'Expected', 'Computed', 'Err%', 'Stable', 'Status');
    fprintf('%s\n', repmat('-', 1, 80));
    for i = 1:nPaper
        if isreal(results(i).expected) && isreal(results(i).computed)
            fprintf('%-25s %15.6g %15.6g %7.1f%% %6s %7s\n', ...
                results(i).name, results(i).expected, results(i).computed, ...
                results(i).error_pct, string(results(i).stable), results(i).status);
        else
            fprintf('%-25s %7.4g%+.4gi %7.4g%+.4gi %7.1f%% %6s %7s\n', ...
                results(i).name, ...
                real(results(i).expected), imag(results(i).expected), ...
                real(results(i).computed), imag(results(i).computed), ...
                results(i).error_pct, string(results(i).stable), results(i).status);
        end
    end
    fprintf('%s\n', repmat('-', 1, 80));
    nPass = sum(strcmp({results.status}, 'PASS'));
    nClose = sum(strcmp({results.status}, 'CLOSE'));
    nFail = sum(strcmp({results.status}, 'FAIL'));
    nUnstable = sum(~[results.stable]);
    fprintf('Summary: %d PASS, %d CLOSE, %d FAIL', nPass, nClose, nFail);
    if nUnstable > 0
        fprintf(' | WARNING: %d unstable eigenvalue(s)', nUnstable);
    end
    fprintf('\n');
end

end

%% Local function: linearize a Simulink model
function A = linearizeModel(sysInfo)
%LINEARIZEMODEL Linearize a Simulink model at operating point.
    mdl = sysInfo.mdl;
    if ~bdIsLoaded(mdl), load_system(mdl); end

    if isfield(sysInfo, 'op') && ~isempty(sysInfo.op)
        op = sysInfo.op;
    else
        % Find trim point (all derivatives = 0)
        op = operpoint(mdl);
    end

    if isfield(sysInfo, 'ios') && ~isempty(sysInfo.ios)
        ios = sysInfo.ios;
    else
        ios = getlinio(mdl);
        if isempty(ios)
            % Default: linearize entire model
            ios = linearize(mdl, op);
            A = ios.A;
            return;
        end
    end

    sys = linearize(mdl, op, ios);
    A = sys.A;
end
