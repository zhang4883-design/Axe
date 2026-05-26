function nAdded = addEquationAnnotations(mdl, equations, varargin)
%ADDEQUATIONANNOTATIONS Add equation reference annotations below subsystems.
%   nAdded = addEquationAnnotations(mdl, equations)
%   nAdded = addEquationAnnotations(mdl, equations, 'FontSize', 9, 'Clear', true)
%
%   Places a short reference annotation below each subsystem indicating which
%   equation(s) it implements. Keeps the model clean and self-documenting.
%
%   Inputs:
%     mdl       — model name (must be loaded)
%     equations — struct array with fields:
%       .subsystem — name of the subsystem block (e.g., 'FluxLinkages')
%       .ref       — short reference string (e.g., 'Eq. 7', 'Eqs. 1-4', 'Table 2')
%                    PREFERRED — keeps annotations compact
%       .text      — (legacy) full equation text; used only if .ref is absent
%
%   Name-Value pairs:
%     'FontSize'  — annotation font size (default: 9)
%     'FontName'  — annotation font (default: 'Consolas')
%     'Clear'     — logical, remove existing annotations first (default: true)
%     'Offset'    — vertical offset below block in px (default: 15)
%     'Color'     — text color as [R G B] 0-1 (default: [0.2 0.2 0.6])
%     'Bracket'   — logical, wrap ref in brackets [Eq. 7] (default: true)
%     'Summary'   — char/string, model summary placed at top-left of diagram
%                   e.g., 'Induction Motor (dq frame)\nSource: Krause et al., 2002, Ch. 6'
%
%   Output:
%     nAdded — number of annotations placed
%
%   Example (preferred — short refs with summary):
%     eqs(1).subsystem = 'FluxLinkages';
%     eqs(1).ref = 'Eqs. 1-4';
%     eqs(2).subsystem = 'ElectromagneticTorque';
%     eqs(2).ref = 'Eq. 7';
%     eqs(3).subsystem = 'MechanicalDynamics';
%     eqs(3).ref = 'Eq. 10';
%     summary = sprintf('Induction Motor — dq Synchronous Frame\nSource: Krause et al., 2002, Ch. 6');
%     addEquationAnnotations('myModel', eqs, 'Summary', summary);
%
%   Example (legacy — full text):
%     eqs(1).subsystem = 'MechanicalDynamics';
%     eqs(1).text = 'wr'' = c2*(Te - TL)';
%     addEquationAnnotations('myModel', eqs);
%
%   See also: layoutSignalFlow, beautifyFlat

%% Parse inputs
p = inputParser;
p.addRequired('mdl', @ischar);
p.addRequired('equations', @isstruct);
p.addParameter('FontSize', 9, @isnumeric);
p.addParameter('FontName', 'Consolas', @ischar);
p.addParameter('Clear', true, @islogical);
p.addParameter('Offset', 15, @isnumeric);
p.addParameter('Color', [0.2 0.2 0.6], @isnumeric);
p.addParameter('Bracket', true, @islogical);
p.addParameter('Summary', '', @ischar);
p.parse(mdl, equations, varargin{:});

fontSize = p.Results.FontSize;
fontName = p.Results.FontName;
doClear = p.Results.Clear;
yOffset = p.Results.Offset;
textColor = p.Results.Color;
doBracket = p.Results.Bracket;
summaryText = p.Results.Summary;

nAdded = 0;

% Validate model is loaded
try
    get_param(mdl, 'Handle');
catch
    warning('addEquationAnnotations:modelNotLoaded', 'Model %s is not loaded', mdl);
    return;
end

%% Clear existing equation annotations if requested (preserve non-equation annotations)
if doClear
    anns = find_system(mdl, 'FindAll', 'on', 'Type', 'annotation');
    for i = 1:numel(anns)
        try
            txt = get_param(anns(i), 'Text');
            % Only delete annotations that look like equation refs: [Eq. ...] or [Eqs. ...]
            if startsWith(txt, '[Eq')
                delete(anns(i));
            end
        catch
        end
    end
end

%% Add summary annotation at top-left (above all blocks, no overlap)
if ~isempty(summaryText)
    allBlksTemp = find_system(mdl, 'SearchDepth', 1, 'Type', 'block');
    if ~isempty(allBlksTemp)
        % Get all block rects for overlap check
        posAll = cell2mat(cellfun(@(b) get_param(b,'Position'), allBlksTemp, 'Uni', false));
        minX = min(posAll(:,1));
        minY = min(posAll(:,2));

        sumFontSize = fontSize + 2;
        sumMargin = 50;  % vertical gap between summary bottom and topmost block

        annTag = 'eq_summary_0';
        try
            ann = Simulink.Annotation([mdl '/' annTag]);
            ann.Text = summaryText;
            ann.FontSize = sumFontSize;
            ann.FontName = fontName;
            ann.ForegroundColor = mat2str([0.1 0.1 0.1]);  % near-black

            % Place temporarily to get actual rendered bounds
            ann.Position = [minX, minY - 80];
            sumRect = get_param(ann.Handle, 'Position');
            sumH = sumRect(4) - sumRect(2);

            % Now place so bottom edge is sumMargin above topmost block
            sumY = minY - sumH - sumMargin;
            ann.Position = [minX, sumY];

            % Re-read and verify no overlap
            sumRect = get_param(ann.Handle, 'Position');
            for iter = 1:10
                overlapBi = false;
                for bi = 1:size(posAll, 1)
                    if rectsOverlap(sumRect, posAll(bi, :))
                        sumY = posAll(bi, 2) - sumH - sumMargin;
                        ann.Position = [minX, sumY];
                        sumRect = get_param(ann.Handle, 'Position');
                        overlapBi = true;
                        break;
                    end
                end
                if ~overlapBi, break; end
            end

            nAdded = nAdded + 1;
        catch ME
            fprintf('addEquationAnnotations: summary failed: %s\n', ME.message);
        end
    end
end

%% Gather all block bounding boxes at this level (for overlap avoidance)
allBlks = find_system(mdl, 'SearchDepth', 1, 'Type', 'block');
blkRects = zeros(numel(allBlks), 4);  % [x1 y1 x2 y2]
for bi = 1:numel(allBlks)
    blkRects(bi, :) = get_param(allBlks{bi}, 'Position');
end

% Track placed annotation bounding boxes for inter-annotation overlap check
placedAnns = zeros(0, 4);  % [x1 y1 x2 y2]

%% Add annotations below each subsystem
for i = 1:numel(equations)
    eq = equations(i);

    % Validate fields
    if ~isfield(eq, 'subsystem') || isempty(eq.subsystem)
        continue;
    end

    % Determine annotation text: prefer .ref, fall back to .text
    if isfield(eq, 'ref') && ~isempty(eq.ref)
        annText = eq.ref;
        if doBracket
            annText = ['[' annText ']'];
        end
    elseif isfield(eq, 'text') && ~isempty(eq.text)
        annText = eq.text;
    else
        continue;
    end

    blkPath = [mdl '/' eq.subsystem];
    try
        get_param(blkPath, 'Handle');
    catch
        fprintf('addEquationAnnotations: block %s not found, skipping.\n', eq.subsystem);
        continue;
    end

    % Get block position
    pos = get_param(blkPath, 'Position');
    blkCenterX = (pos(1) + pos(3)) / 2;

    % Create annotation first, then read actual bounds for placement
    annTag = sprintf('eq_%s_%d', regexprep(eq.subsystem, '[^a-zA-Z0-9]', ''), i);
    try
        ann = Simulink.Annotation([mdl '/' annTag]);
        ann.Text = annText;
        ann.FontSize = fontSize;
        ann.FontName = fontName;
        ann.ForegroundColor = mat2str(textColor);

        % Place temporarily to get actual width/height
        ann.Position = [0, 0];
        tmpRect = get_param(ann.Handle, 'Position');
        annW = tmpRect(3) - tmpRect(1);
        annH = tmpRect(4) - tmpRect(2);

        % Hard rule: name and annotation on the same side.
        % Default: use block's existing NamePlacement.
        % If that side overlaps a block, flip both name+annotation to the other side.
        namePlacement = get_param(blkPath, 'NamePlacement');
        nameAbove = strcmp(namePlacement, 'alternate');

        annX = round(blkCenterX - annW / 2);
        if nameAbove
            annY = pos(2) - yOffset - annH;
        else
            annY = pos(4) + yOffset;
        end

        % Check if default side overlaps any block — if so, try the other side
        testRect = [annX, annY, annX + annW, annY + annH];
        defaultOverlaps = false;
        for bi = 1:size(blkRects, 1)
            if rectsOverlap(testRect, blkRects(bi, :))
                defaultOverlaps = true;
                break;
            end
        end
        if defaultOverlaps
            % Try the other side
            if nameAbove
                altY = pos(4) + yOffset;
            else
                altY = pos(2) - yOffset - annH;
            end
            altRect = [annX, altY, annX + annW, altY + annH];
            altOverlaps = false;
            for bi = 1:size(blkRects, 1)
                if rectsOverlap(altRect, blkRects(bi, :))
                    altOverlaps = true;
                    break;
                end
            end
            if ~altOverlaps
                % Flip: other side is clear
                nameAbove = ~nameAbove;
                annY = altY;
                if nameAbove
                    set_param(blkPath, 'NamePlacement', 'alternate');
                else
                    set_param(blkPath, 'NamePlacement', 'normal');
                end
            end
            % If both sides overlap, keep default — nudge logic below will handle it
        end

        annRect = [annX, annY, annX + annW, annY + annH];

        % Rule: keep annotation at same Y (close to block name).
        % If overlap, nudge horizontally. Last resort: push away vertically.
        maxIter = 10;
        for iter = 1:maxIter
            overlap = false;
            for bi = 1:size(blkRects, 1)
                if rectsOverlap(annRect, blkRects(bi, :))
                    % Try nudge left of the overlapping block
                    tryX = blkRects(bi,1) - annW - 5;
                    tryRect = [tryX, annRect(2), tryX + annW, annRect(4)];
                    if tryX >= pos(1) - annW
                        annRect = tryRect;
                    else
                        % Try nudge right of the overlapping block
                        tryX = blkRects(bi,3) + 5;
                        tryRect = [tryX, annRect(2), tryX + annW, annRect(4)];
                        if tryX + annW <= pos(3) + annW * 2
                            annRect = tryRect;
                        else
                            % Last resort: push away vertically
                            if nameAbove
                                annRect = [annRect(1), blkRects(bi,2) - yOffset - annH, ...
                                           annRect(3), blkRects(bi,2) - yOffset];
                            else
                                annRect = [annRect(1), blkRects(bi,4) + yOffset, ...
                                           annRect(3), blkRects(bi,4) + yOffset + annH];
                            end
                        end
                    end
                    overlap = true;
                    break;
                end
            end
            if ~overlap, break; end
        end

        % Check overlap with previously placed annotations
        for iter = 1:maxIter
            overlap = false;
            for ai = 1:size(placedAnns, 1)
                if rectsOverlap(annRect, placedAnns(ai, :))
                    annRect = [annRect(1), placedAnns(ai,4) + 5, ...
                               annRect(3), placedAnns(ai,4) + 5 + annH];
                    overlap = true;
                    break;
                end
            end
            if ~overlap, break; end
        end

        % Apply final position (top-left corner of bounding rect)
        ann.Position = [annRect(1), annRect(2)];

        % Re-read actual final bounds
        annRect = get_param(ann.Handle, 'Position');
        placedAnns(end+1, :) = annRect; %#ok<AGROW>
        nAdded = nAdded + 1;
    catch ME
        fprintf('addEquationAnnotations: failed for %s: %s\n', eq.subsystem, ME.message);
    end
end

if nAdded > 0
    fprintf('addEquationAnnotations: added %d annotations to %s\n', nAdded, mdl);
end

end

%% Local helper — axis-aligned bounding box overlap test
function tf = rectsOverlap(a, b)
    tf = a(1) < b(3) && a(3) > b(1) && a(2) < b(4) && a(4) > b(2);
end
