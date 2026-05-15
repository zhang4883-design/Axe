function prof = createXToSimProfile(varargin)
%CREATEXTOSIMPROFILE Create or load the xToSimV2 System Composer profile.
%
%   prof = createXToSimProfile()
%   prof = createXToSimProfile('ForceRecreate', true)
%
%   Idempotent: if the profile XML already exists, loads it.
%   Otherwise creates it with all builder stereotypes and saves.
%
%   The profile defines stereotypes for each xToSimV2 builder type,
%   applied to System Composer architecture components to tag which
%   builder will construct them.
%
%   Stereotypes:
%     Component stereotypes:
%       OdeComponent       — equations_ref, states
%       CpsComponent       — modes_count (double)
%       SimscapeComponent  — domain, topology_nodes
%       BlocksetComponent  — library_path
%       LookupComponent    — dimensions, data_source
%
%     Connector stereotypes:
%       SignalBoundary     — conversion (none/SL2PS/PS2SL)
%
%   Output:
%     prof - systemcomposer.profile.Profile object (open, ready to use)
%
%   See also: generateArchitecture, verifyArchitecture, executePlan

p = inputParser;
p.addParameter('ForceRecreate', false, @islogical);
p.parse(varargin{:});
forceRecreate = p.Results.ForceRecreate;

%% Profile path
skillDir = fileparts(fileparts(mfilename('fullpath')));  % up from compose/
profPath = fullfile(skillDir, 'xToSimV2_profile.xml');

%% Load existing if available
if ~forceRecreate && isfile(profPath)
    try
        prof = systemcomposer.profile.Profile.load(profPath);
        fprintf('createXToSimProfile: Loaded existing profile (%d stereotypes)\n', ...
            numel(prof.Stereotypes));
        return;
    catch
        % File corrupted or incompatible — recreate
        fprintf('createXToSimProfile: Existing profile failed to load, recreating...\n');
    end
end

%% Create fresh profile
% Close any existing open profile with this name
try
    existing = systemcomposer.profile.Profile.find('xToSimV2');
    if ~isempty(existing)
        close(existing);
    end
catch
end

prof = systemcomposer.profile.Profile.createProfile('xToSimV2');
prof.Description = 'xToSimV2 multi-builder architecture profile. Tags components with their target builder and key metadata.';

%% Component stereotypes

% OdeComponent — continuous dynamics from LaTeX equations
st = addStereotype(prof, 'OdeComponent', 'AppliesTo', 'Component');
addProperty(st, 'equations_ref', 'Type', 'string');   % e.g., 'Eq. 1-3 (Section 2)'
addProperty(st, 'states', 'Type', 'string');           % e.g., 'v, x, theta'

% CpsComponent — hybrid/switched dynamics (Stateflow + odeBuilder)
st = addStereotype(prof, 'CpsComponent', 'AppliesTo', 'Component');
addProperty(st, 'modes_count', 'Type', 'double');      % number of discrete modes

% SimscapeComponent — physical network (Simscape)
st = addStereotype(prof, 'SimscapeComponent', 'AppliesTo', 'Component');
addProperty(st, 'domain', 'Type', 'string');           % electrical, translational, etc.
addProperty(st, 'topology_nodes', 'Type', 'string');   % e.g., 'n1, n2, gnd'

% BlocksetComponent — standard built-in Simulink blocks
st = addStereotype(prof, 'BlocksetComponent', 'AppliesTo', 'Component');
addProperty(st, 'library_path', 'Type', 'string');     % e.g., 'vdynblks/Tires/...'

% LookupComponent — empirical data / lookup tables
st = addStereotype(prof, 'LookupComponent', 'AppliesTo', 'Component');
addProperty(st, 'dimensions', 'Type', 'string');       % '1D', '2D', 'nD'
addProperty(st, 'data_source', 'Type', 'string');      % e.g., 'Fig. 7 digitized'

%% Connector stereotypes

% SignalBoundary — marks domain-crossing connections
st = addStereotype(prof, 'SignalBoundary', 'AppliesTo', 'Connector');
addProperty(st, 'conversion', 'Type', 'string');       % 'none', 'SL2PS', 'PS2SL'

%% Save
save(prof, profPath);
fprintf('createXToSimProfile: Created and saved (%d stereotypes) -> %s\n', ...
    numel(prof.Stereotypes), profPath);

end
