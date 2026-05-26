function nFixed = fixDiagonalLines(sys)
%FIXDIAGONALLINES Replace diagonal line segments with clean orthogonal routes.
%   nFixed = fixDiagonalLines(sys)
%
%   Iterates all lines in the given system level, detects segments where
%   both dx~=0 and dy~=0 (diagonal), deletes the line, and redraws it
%   with Simulink's orthogonal autorouter to get a clean path.
%
%   Idempotent — safe to call multiple times. Only modifies lines that
%   actually have diagonal segments.
%
%   Input:
%     sys — model name or block path (e.g., 'mymodel' or 'mymodel/Subsystem')
%
%   Output:
%     nFixed — number of lines that were corrected
%
%   Example:
%     fixDiagonalLines('mymodel');               % fix top-level
%     fixDiagonalLines('mymodel/Controller');    % fix inside subsystem

if nargin < 1
    error('fixDiagonalLines requires a system path argument.');
end

nFixed = 0;
lines = find_system(sys, 'SearchDepth', 1, 'FindAll', 'on', 'Type', 'line');

% Collect lines that need fixing first (deleting invalidates handles)
toFix = [];
for li = 1:numel(lines)
    try
        pts = get_param(lines(li), 'Points');
    catch
        continue;
    end
    if size(pts, 1) < 2, continue; end

    % Check if any segment is diagonal
    for p = 1:size(pts, 1) - 1
        dx = pts(p+1, 1) - pts(p, 1);
        dy = pts(p+1, 2) - pts(p, 2);
        if dx ~= 0 && dy ~= 0
            toFix(end+1) = lines(li); %#ok<AGROW>
            break;
        end
    end
end

% Fix each diagonal line
for i = 1:numel(toFix)
    lh = toFix(i);
    try
        srcPortH = get_param(lh, 'SrcPortHandle');
        dstPortH = get_param(lh, 'DstPortHandle');
        if srcPortH == -1 || all(dstPortH == -1)
            continue;
        end

        % Check if this is a child of a branched line (has a parent)
        parentH = get_param(lh, 'LineParent');
        if parentH ~= -1
            % Child segment — fix in-place by inserting orthogonal waypoints.
            % Do NOT delete (would destroy the parent's branch tree).
            pts = get_param(lh, 'Points');
            newPts = pts(1,:);  % start with first point (pinned branch point)
            for p = 1:size(pts,1)-1
                dx = pts(p+1,1) - pts(p,1);
                dy = pts(p+1,2) - pts(p,2);
                if dx ~= 0 && dy ~= 0
                    % Insert intermediate orthogonal point: vertical first, then horizontal
                    newPts(end+1,:) = [pts(p,1), pts(p+1,2)]; %#ok<AGROW>
                end
                newPts(end+1,:) = pts(p+1,:); %#ok<AGROW>
            end
            if size(newPts,1) ~= size(pts,1)
                set_param(lh, 'Points', newPts);
                nFixed = nFixed + 1;
            end
        elseif numel(dstPortH) >= 2
            % Parent of a branched line — fix children individually, not the tree.
            % Find all child lines and fix their diagonals in-place.
            childLines = find_system(sys, 'SearchDepth', 1, 'FindAll', 'on', 'Type', 'line');
            for ci = 1:numel(childLines)
                try
                    if get_param(childLines(ci), 'LineParent') ~= lh, continue; end
                    cpts = get_param(childLines(ci), 'Points');
                    if size(cpts,1) < 2, continue; end
                    newCpts = cpts(1,:);
                    hasDiag = false;
                    for p = 1:size(cpts,1)-1
                        dx = cpts(p+1,1) - cpts(p,1);
                        dy = cpts(p+1,2) - cpts(p,2);
                        if dx ~= 0 && dy ~= 0
                            newCpts(end+1,:) = [cpts(p,1), cpts(p+1,2)]; %#ok<AGROW>
                            hasDiag = true;
                        end
                        newCpts(end+1,:) = cpts(p+1,:); %#ok<AGROW>
                    end
                    if hasDiag
                        set_param(childLines(ci), 'Points', newCpts);
                    end
                catch
                end
            end
            nFixed = nFixed + 1;
        else
            % Simple unbranched line — delete and redraw with orthogonal autorouting
            delete_line(lh);
            add_line(sys, srcPortH, dstPortH, 'autorouting', 'on');
            nFixed = nFixed + 1;
        end
    catch
        % Line may have been invalidated by a prior delete — skip
    end
end

if nFixed > 0
    fprintf('fixDiagonalLines: corrected %d line(s) in %s\n', nFixed, sys);
end

end
