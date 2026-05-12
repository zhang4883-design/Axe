function nInserted = insertAlgebraicConstraints(mdl, loops)
%INSERTALGEBRAICCONSTRAINTS Insert Algebraic Constraint blocks at loop boundaries.
%   nInserted = insertAlgebraicConstraints(mdl, loops)
%
%   Resolves algebraic loops between subsystems by inserting Algebraic
%   Constraint blocks on specified signals. This allows Simulink's built-in
%   algebraic loop solver to compute the simultaneous solution instead of
%   approximating with Memory blocks (which introduce one-step delay).
%
%   Inputs:
%     mdl   — name of the open Simulink model
%     loops — struct array, each with fields:
%       .signal        — name of the signal to constrain (for annotation)
%       .from          — source block/subsystem name (e.g., 'Engine')
%       .from_port     — (optional) source output port number (default: 1)
%       .to            — destination block/subsystem name (e.g., 'Transmission')
%       .to_port       — (optional) destination input port number (default: 1)
%       .initial_guess — (optional) initial guess for solver (default: '0')
%       .tolerance     — (optional) solver tolerance (default: 'auto')
%
%   The function:
%     1. Finds the line connecting .from (outport) to .to (inport)
%     2. Deletes that line
%     3. Inserts an Algebraic Constraint block (f(z) = z mode) in between
%     4. Wires: from -> AC input, AC output -> to
%     5. Names the AC block 'AC_<signal>' for clarity
%
%   The Algebraic Constraint block in f(z) = z mode passes the signal
%   through while marking itself as the algebraic variable in the loop.
%   Simulink's solver then handles the simultaneous computation.
%
%   When to use (vs Memory block):
%     - Algebraic Constraint: true algebraic coupling where delay is
%       unacceptable (torque/speed, force/velocity, voltage/current)
%     - Memory block: "fast dynamics" where 1-step delay is acceptable,
%       or when the algebraic solver fails to converge
%
%   Example:
%     loops(1).signal = 'T_engine';
%     loops(1).from = 'Engine';
%     loops(1).from_port = 1;
%     loops(1).to = 'Transmission';
%     loops(1).to_port = 2;
%     loops(1).initial_guess = '50';
%     nInserted = insertAlgebraicConstraints('my_model', loops);
%
%   See also: addProgrammaticBlocks, verifyConnections

nInserted = 0;

if isempty(loops)
    return;
end

for i = 1:numel(loops)
    lp = loops(i);

    % Defaults
    if ~isfield(lp, 'from_port') || isempty(lp.from_port), lp.from_port = 1; end
    if ~isfield(lp, 'to_port') || isempty(lp.to_port), lp.to_port = 1; end
    if ~isfield(lp, 'initial_guess') || isempty(lp.initial_guess), lp.initial_guess = '0'; end
    if ~isfield(lp, 'tolerance') || isempty(lp.tolerance), lp.tolerance = 'auto'; end

    % Find source and destination blocks
    fromPath = [mdl '/' lp.from];
    toPath = [mdl '/' lp.to];

    if ~existBlock(fromPath)
        fprintf('insertAlgebraicConstraints: source %s not found, skipping.\n', lp.from);
        continue;
    end
    if ~existBlock(toPath)
        fprintf('insertAlgebraicConstraints: destination %s not found, skipping.\n', lp.to);
        continue;
    end

    % Get port handles
    fromPH = get_param(fromPath, 'PortHandles');
    toPH = get_param(toPath, 'PortHandles');

    if lp.from_port > numel(fromPH.Outport)
        fprintf('insertAlgebraicConstraints: %s has no outport %d, skipping.\n', lp.from, lp.from_port);
        continue;
    end
    if lp.to_port > numel(toPH.Inport)
        fprintf('insertAlgebraicConstraints: %s has no inport %d, skipping.\n', lp.to, lp.to_port);
        continue;
    end

    srcPort = fromPH.Outport(lp.from_port);
    dstPort = toPH.Inport(lp.to_port);

    % Find and delete the existing line between from and to (if it exists)
    lineH = get_param(dstPort, 'Line');
    if lineH ~= -1
        % Verify this line comes from the expected source
        lineSrc = get_param(lineH, 'SrcPortHandle');
        if lineSrc == srcPort
            delete_line(lineH);
        else
            % Line comes from somewhere else — don't delete, wire fresh
            fprintf('insertAlgebraicConstraints: %s->%s not directly connected, inserting in-line.\n', ...
                lp.from, lp.to);
        end
    end

    % Create Algebraic Constraint block
    acName = sprintf('AC_%s', lp.signal);
    acPath = [mdl '/' acName];

    % Avoid name collision
    suffix = 0;
    while existBlock(acPath)
        suffix = suffix + 1;
        acName = sprintf('AC_%s_%d', lp.signal, suffix);
        acPath = [mdl '/' acName];
    end

    % Position: midpoint between source and destination
    fromPos = get_param(fromPath, 'Position');
    toPos = get_param(toPath, 'Position');
    midX = round((fromPos(3) + toPos(1)) / 2);
    midY = round((fromPos(2) + fromPos(4)) / 2);
    acW = 40; acH = 40;
    acPos = [midX - acW/2, midY - acH/2, midX + acW/2, midY + acH/2];

    add_block('simulink/Math Operations/Algebraic Constraint', acPath, ...
        'Constraint', 'f(z) = z', ...
        'InitialGuess', lp.initial_guess, ...
        'Tolerance', lp.tolerance, ...
        'Position', acPos);

    % Wire: from -> AC, AC -> to
    acPH = get_param(acPath, 'PortHandles');
    try
        add_line(mdl, srcPort, acPH.Inport(1), 'autorouting', 'smart');
        add_line(mdl, acPH.Outport(1), dstPort, 'autorouting', 'smart');
        nInserted = nInserted + 1;
        fprintf('insertAlgebraicConstraints: inserted %s between %s and %s (guess=%s)\n', ...
            acName, lp.from, lp.to, lp.initial_guess);
    catch ME
        fprintf('insertAlgebraicConstraints: wiring failed for %s: %s\n', acName, ME.message);
        % Clean up the block if wiring failed
        try delete_block(acPath); catch, end
    end
end

fprintf('insertAlgebraicConstraints: %d constraint(s) inserted.\n', nInserted);
end

% =========================================================================
function exists = existBlock(blkPath)
    try
        get_param(blkPath, 'Handle');
        exists = true;
    catch
        exists = false;
    end
end
