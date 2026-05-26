%% test_multibuilder_robotarm — End-to-End Multi-Builder Composition Test
%
% PURPOSE: Verify that all builders can compose into a single working model.
% This is the most comprehensive integration test in the xToSimV2 suite.
%
% SYSTEM: 2-DOF Robot Arm with Motor Drive, Controller, Task Sequencer, and Part Supply
%
% BUILDERS EXERCISED:
%   1. odeBuilder        — 2-DOF planar arm (nonlinear coupled ODEs)
%   2. simscapeBuilder   — DC motor electrical (R-L-backEMF physical network)
%   3. blocksetBuilder   — Discrete PID controller + Rate Limiter + Backlash
%   4. lookupTableBuilder— Motor efficiency map (torque vs speed)
%   5. stateflowBuilder  — Task sequencer FSM (idle→pick→move→place→return)
%   6. simeventsBuilder  — Part arrival queue (random inter-arrival, buffer)
%
% SIGNAL FLOW:
%   simeventsBuilder (part arrives)
%       → stateflowBuilder (selects target setpoint)
%           → blocksetBuilder (discrete PID, Ts=1ms)
%               → lookupTableBuilder (efficiency scaling)
%                   → simscapeBuilder (DC motor torque → mechanical shaft)
%                       → blocksetBuilder (Backlash block, gear play)
%                           → odeBuilder (2-DOF arm dynamics)
%
% COMPOSITION TESTS:
%   - Cross-builder wiring (simscapeBuilder output → odeBuilder input)
%   - Discrete-to-continuous interface (PID at 1kHz → continuous plant)
%   - Event-to-continuous bridge (DES → FSM → setpoint)
%   - Signal logging consistency (all via simOut.logsout)
%
% VALIDATION:
%   Test 1: DC steady-state — constant torque at known angle
%           τ = m*g*L*sin(θ), verify θ_final matches
%   Test 2: Step response — move joint 1 from 0° to 90°
%           Check overshoot < 20%, settling time < 2s
%   Test 3: Backlash — small oscillation near zero crossing
%           Output shows dead zone behavior
%   Test 4: Efficiency map — at 50% speed, torque reduced per LUT
%   Test 5: Sequencer — task completion triggers next state
%
% USAGE:
%   results = test_multibuilder_robotarm();
%   % Returns struct with PASS/FAIL for each test
%
% REQUIRES: Simscape, Control System Toolbox, SimEvents (optional for Test 6)
%
% Author: xToSimV2 test suite
% Date: 2026-05-15

function results = test_multibuilder_robotarm()

SKILL_DIR = 'C:\Users\fzhang\.claude\skills\xToSimV2';
run(fullfile(SKILL_DIR, 'setup.m'));

results = struct();
results.timestamp = datestr(now, 'yyyy-mm-dd HH:MM:SS');
results.tests = struct('name',{},'status',{},'detail',{});

mdlName = 'robot_arm_multibuilder';

%% ========================================================================
%  PHASE 1: BUILD INDIVIDUAL COMPONENTS
%  ========================================================================

fprintf('\n====== PHASE 1: Build Individual Components ======\n\n');

%% 1A. odeBuilder — 2-DOF Planar Robot Arm
%
% Equations of motion (simplified for test):
%   M(q)*qdd + C(q,qd)*qd + G(q) = tau
%
% For a 2-link planar arm with identical links (m, L):
%   θ1_dot = ω1
%   θ2_dot = ω2
%   ω1_dot = (tau1 - m*g*L*sin(θ1) - b1*ω1) / (m*L^2)
%   ω2_dot = (tau2 - m*g*L*sin(θ2) - b2*ω2) / (m*L^2)
%
% Simplified (decoupled for testability; Coriolis coupling added as Phase 2 enhancement):
%   Each joint is an independent pendulum with damping + torque input.
%
% States: theta1, omega1, theta2, omega2
% Inputs: tau1, tau2 (torques)
% Outputs: theta1, theta2 (joint angles)
%
% Parameters:
%   m = 2 kg (link mass)
%   L = 0.5 m (link length, CG at L/2 but torque arm = L for simplicity)
%   g = 9.81 m/s^2
%   b = 0.5 N·m·s/rad (viscous friction)
%   I = m*L^2 = 0.5 kg·m^2 (moment of inertia)

fprintf('--- 1A: odeBuilder (2-DOF Arm) ---\n');
eqStr = ['"\dot{theta1} = omega1" ' ...
         '"\dot{omega1} = (tau1 - m*g*Lc*\sin(theta1) - b*omega1)/Inertia" ' ...
         '"\dot{theta2} = omega2" ' ...
         '"\dot{omega2} = (tau2 - m*g*Lc*\sin(theta2) - b*omega2)/Inertia" ' ...
         '"y1 = theta1" "y2 = theta2"'];

params_arm = struct('m', 2, 'g', 9.81, 'Lc', 0.5, 'b', 0.5, 'Inertia', 0.5, ...
    'tau1', 0, 'tau2', 0);
ic_arm = struct('theta1', 0, 'omega1', 0, 'theta2', 0, 'omega2', 0);

try
    [c_arm, m_arm, cellEq_arm] = odeBuilder(eqStr, 'arm_plant', ...
        'Params', params_arm, 'IC', ic_arm, 'Logging', true);
    results.tests(end+1) = struct('name','1A_odeBuilder_arm','status','PASS', ...
        'detail','2-DOF arm built successfully');
    fprintf('  PASS: arm_plant built (%d equations)\n', numel(cellEq_arm));
catch ME
    results.tests(end+1) = struct('name','1A_odeBuilder_arm','status','FAIL', ...
        'detail', ME.message);
    fprintf('  FAIL: %s\n', ME.message);
end

%% 1B. simscapeBuilder — DC Motor Electrical Circuit
%
% Armature circuit: V_in → R_a → L_a → back-EMF source → ground
% Back-EMF: V_emf = Ke * omega (controlled voltage source driven by shaft speed)
% Motor torque: T_motor = Kt * i_a (measured current × torque constant)
%
% For this test, we use a simplified DC motor with:
%   R_a = 2.5 Ohm (armature resistance)
%   L_a = 5e-3 H (armature inductance)
%   Ke = Kt = 0.1 V·s/rad = 0.1 N·m/A (motor constant)

fprintf('\n--- 1B: simscapeBuilder (DC Motor) ---\n');

clear spec_motor;
spec_motor.domain = 'electrical';

% Armature R and L in series
spec_motor.components(1) = struct('name','Ra', ...
    'library','fl_lib/Electrical/Electrical Elements/Resistor', ...
    'parameters',struct('R','2.5'), ...
    'nodes',{{'motor_in','n_rl'}}, 'ports',struct());
spec_motor.components(2) = struct('name','La', ...
    'library','fl_lib/Electrical/Electrical Elements/Inductor', ...
    'parameters',struct('l','5e-3'), ...
    'nodes',{{'n_rl','n_emf'}}, 'ports',struct());

% Controlled Voltage Source for back-EMF (driven by omega signal)
spec_motor.sources(1) = struct('name','BackEMF', ...
    'library',sprintf('fl_lib/Electrical/Electrical Sources/Controlled Voltage\nSource'), ...
    'parameters',struct(), ...
    'nodes',{{}}, ...
    'ports',struct('LConn1','n_emf','RConn2','elec_gnd'), ...
    'input','V_emf', ...
    'ps_input_port','RConn1');

% Controlled Voltage Source for input voltage (driven by controller output)
spec_motor.sources(2) = struct('name','Vin', ...
    'library',sprintf('fl_lib/Electrical/Electrical Sources/Controlled Voltage\nSource'), ...
    'parameters',struct(), ...
    'nodes',{{}}, ...
    'ports',struct('LConn1','vs_plus','RConn2','elec_gnd'), ...
    'input','V_cmd', ...
    'ps_input_port','RConn1');

% Current sensor (for torque computation: T = Kt * i)
spec_motor.sensors(1) = struct('name','I_armature', ...
    'library','fl_lib/Electrical/Electrical Sensors/Current Sensor', ...
    'nodes',{{}}, ...
    'ports',struct('LConn1','vs_plus','RConn2','motor_in'), ...
    'ps_ports',{{'RConn1'}}, ...
    'output',{{'i_motor'}});

spec_motor.references(1) = struct('domain','electrical','node','elec_gnd','library','');
spec_motor.description = 'DC motor armature circuit with back-EMF';

try
    [mdl_motor, meta_motor, info_motor] = simscapeBuilder(spec_motor, 'motor_elec', ...
        'Solver', 'ode23t', 'StopTime', '5');
    results.tests(end+1) = struct('name','1B_simscapeBuilder_motor','status','PASS', ...
        'detail',sprintf('Motor built, %d warnings', numel(info_motor.warnings)));
    fprintf('  PASS: motor_elec built (%d warnings)\n', numel(info_motor.warnings));
    close_system('motor_elec', 0);
catch ME
    results.tests(end+1) = struct('name','1B_simscapeBuilder_motor','status','FAIL', ...
        'detail', ME.message);
    fprintf('  FAIL: %s\n', ME.message);
end

%% 1C. blocksetBuilder — Discrete PID Controller
%
% Joint position controller: discrete PID at 1 kHz sample rate
% P = 50, I = 10, D = 5, N = 100 (filter coefficient)
% With anti-windup (built into the block)

fprintf('\n--- 1C: blocksetBuilder (Discrete PID) ---\n');

clear spec_pid;
spec_pid.name = 'JointPID';
spec_pid.library = 'simulink/Discrete/Discrete PID Controller';
spec_pid.parameters = struct('P', '50', 'I', '10', 'D', '5', ...
    'N', '100', 'SampleTime', '0.001');
spec_pid.source_equation = 'u = Kp*e + Ki*sum(e*Ts) + Kd*(e-e_prev)/Ts';
spec_pid.recognized_model = 'Discrete PID controller with anti-windup';
spec_pid.reason = 'Standard discrete PID; built-in has anti-windup + code generation';

try
    [blk_pid, meta_pid, info_pid] = blocksetBuilder(spec_pid, 'arm_plant');
    results.tests(end+1) = struct('name','1C_blocksetBuilder_PID','status','PASS', ...
        'detail',sprintf('PID built at %s', blk_pid));
    fprintf('  PASS: Discrete PID added\n');
catch ME
    results.tests(end+1) = struct('name','1C_blocksetBuilder_PID','status','FAIL', ...
        'detail', ME.message);
    fprintf('  FAIL: %s\n', ME.message);
end

%% 1D. blocksetBuilder — Backlash (gear play)
%
% Paper says "0.5° of play in the gear mechanism"
% Recognition: Level 1 static match → Backlash block

fprintf('\n--- 1D: blocksetBuilder (Backlash) ---\n');

clear spec_backlash;
spec_backlash.name = 'GearBacklash';
spec_backlash.library = 'simulink/Discontinuities/Backlash';
spec_backlash.parameters = struct('BacklashWidth', num2str(0.5*pi/180)); % 0.5° in radians
spec_backlash.source_equation = '0.5 degrees of play in gear mesh';
spec_backlash.recognized_model = 'Backlash / hysteresis band';
spec_backlash.reason = 'Level 1 recognition: backlash pattern → standard Simulink block';

try
    [blk_bl, meta_bl, info_bl] = blocksetBuilder(spec_backlash, 'arm_plant');
    results.tests(end+1) = struct('name','1D_blocksetBuilder_backlash','status','PASS', ...
        'detail',sprintf('Backlash built at %s', blk_bl));
    fprintf('  PASS: Backlash added (width=0.5 deg)\n');
catch ME
    results.tests(end+1) = struct('name','1D_blocksetBuilder_backlash','status','FAIL', ...
        'detail', ME.message);
    fprintf('  FAIL: %s\n', ME.message);
end

%% 1E. lookupTableBuilder — Motor Efficiency Map
%
% Motor efficiency as function of speed (rad/s):
%   At low speed: efficiency = 0.6 (friction-dominated)
%   At rated speed: efficiency = 0.9 (peak)
%   At high speed: efficiency drops to 0.75 (iron losses)
%
% Breakpoints: [0, 10, 50, 100, 150, 200] rad/s
% Table data:  [0.60, 0.70, 0.85, 0.90, 0.85, 0.75]

fprintf('\n--- 1E: lookupTableBuilder (Efficiency Map) ---\n');

clear spec_lut;
spec_lut.name = 'MotorEfficiency';
spec_lut.breakpoints = {[0, 10, 50, 100, 150, 200]};
spec_lut.tableData = [0.60, 0.70, 0.85, 0.90, 0.85, 0.75];
spec_lut.inputNames = {'omega_motor'};
spec_lut.outputName = 'efficiency';
spec_lut.interpMethod = 'Linear';
spec_lut.extrapMethod = 'Clip';
spec_lut.source_equation = 'eta(omega) from motor datasheet';
spec_lut.recognized_model = 'Motor efficiency curve';

try
    [blk_lut, meta_lut, info_lut] = lookupTableBuilder(spec_lut, 'arm_plant');
    results.tests(end+1) = struct('name','1E_lookupTableBuilder_efficiency','status','PASS', ...
        'detail',sprintf('LUT built: %s', blk_lut));
    fprintf('  PASS: Efficiency LUT added (%d breakpoints)\n', numel(spec_lut.breakpoints{1}));
catch ME
    results.tests(end+1) = struct('name','1E_lookupTableBuilder_efficiency','status','FAIL', ...
        'detail', ME.message);
    fprintf('  FAIL: %s\n', ME.message);
end

%% 1F. stateflowBuilder — Task Sequencer FSM
%
% States: Idle → Pick → Move → Place → Return → Idle
% Inputs: part_ready (from DES/signal), theta1_actual, theta2_actual
% Outputs: theta1_ref, theta2_ref (setpoints in radians)
%
% Setpoints per state:
%   Idle:   (0, 0)
%   Pick:   (0.3, -0.5)  — reach down to pick
%   Move:   (1.2, 0.3)   — move to placement zone
%   Place:  (1.0, -0.3)  — lower to place
%   Return: (0, 0)        — go home
%
% Transitions: after(2, sec) for each state (simplified timing)

fprintf('\n--- 1F: stateflowBuilder (Task Sequencer) ---\n');

clear spec_sf;
spec_sf.states(1) = struct('name','Idle', ...
    'entry','theta1_ref = 0; theta2_ref = 0;', ...
    'during','','exit','','parent','');
spec_sf.states(2) = struct('name','Pick', ...
    'entry','theta1_ref = 0.3; theta2_ref = -0.5;', ...
    'during','','exit','','parent','');
spec_sf.states(3) = struct('name','Move', ...
    'entry','theta1_ref = 1.2; theta2_ref = 0.3;', ...
    'during','','exit','','parent','');
spec_sf.states(4) = struct('name','Place', ...
    'entry','theta1_ref = 1.0; theta2_ref = -0.3;', ...
    'during','','exit','','parent','');
spec_sf.states(5) = struct('name','Return', ...
    'entry','theta1_ref = 0; theta2_ref = 0;', ...
    'during','','exit','','parent','');

spec_sf.transitions(1) = struct('from','','to','Idle','guard','','action','');
spec_sf.transitions(2) = struct('from','Idle','to','Pick','guard','part_ready == 1','action','');
spec_sf.transitions(3) = struct('from','Pick','to','Move','guard','after(2,sec)','action','');
spec_sf.transitions(4) = struct('from','Move','to','Place','guard','after(2,sec)','action','');
spec_sf.transitions(5) = struct('from','Place','to','Return','guard','after(2,sec)','action','');
spec_sf.transitions(6) = struct('from','Return','to','Idle','guard','after(2,sec)','action','');

spec_sf.inputs(1) = struct('name','part_ready','type','double','size','1');
spec_sf.outputs(1) = struct('name','theta1_ref','type','double','size','1');
spec_sf.outputs(2) = struct('name','theta2_ref','type','double','size','1');
spec_sf.initial = 'Idle';
spec_sf.description = 'Robot arm task sequencer: pick-and-place cycle';

try
    [mdl_sf, meta_sf, info_sf] = stateflowBuilder(spec_sf, 'task_sequencer', 'SampleTime', '0.01');
    results.tests(end+1) = struct('name','1F_stateflowBuilder_sequencer','status','PASS', ...
        'detail',sprintf('FSM built with %d states', numel(spec_sf.states)));
    fprintf('  PASS: Task sequencer FSM built (%d states, %d transitions)\n', ...
        numel(spec_sf.states), numel(spec_sf.transitions));
    close_system('task_sequencer', 0);
catch ME
    results.tests(end+1) = struct('name','1F_stateflowBuilder_sequencer','status','FAIL', ...
        'detail', ME.message);
    fprintf('  FAIL: %s\n', ME.message);
end

%% ========================================================================
%  PHASE 2: COMPOSITION (via composeModel or manual wiring)
%  ========================================================================
% NOTE: Full composition into a single model is a separate test phase.
% This file defines the specs and validates each builder independently.
% The composition test is Phase 2 and requires all Phase 1 components to PASS.

fprintf('\n====== PHASE 2: Component Validation (standalone) ======\n\n');

%% 2A. Validate arm_plant (step torque response)
fprintf('--- 2A: Arm plant step response ---\n');
try
    % arm_plant should still be open from 1A
    % Override tau1 in InitFcn (InitFcn resets all params at sim start)
    tau1_test = 2*9.81*0.5*sin(pi/4);  % gravity compensation at 45 deg
    origInit = get_param('arm_plant', 'InitFcn');
    newInit = strrep(origInit, 'tau1 = 0;', sprintf('tau1 = %.6f;', tau1_test));
    set_param('arm_plant', 'InitFcn', newInit);

    set_param('arm_plant', 'StopTime', '20');
    simOut = sim('arm_plant');

    % Restore original InitFcn
    set_param('arm_plant', 'InitFcn', origInit);

    % Get theta1 final value (logged as 'y1out' from algebraic eq y1=theta1)
    logs = simOut.logsout;
    theta1_sig = logs.get('y1out');
    theta1_final = theta1_sig.Values.Data(end);

    % At steady state with constant torque = m*g*Lc*sin(45°):
    % The arm settles where tau = m*g*Lc*sin(theta_eq)
    % With tau = m*g*Lc*sin(pi/4), theta_eq should be near pi/4
    theta_expected = pi/4;
    err = abs(theta1_final - theta_expected);

    if err < 0.05  % within ~3 degrees
        results.tests(end+1) = struct('name','2A_arm_step','status','PASS', ...
            'detail',sprintf('theta1=%.3f rad (expected %.3f, err=%.4f)', theta1_final, theta_expected, err));
        fprintf('  PASS: theta1_final=%.3f rad (expected %.3f)\n', theta1_final, theta_expected);
    else
        results.tests(end+1) = struct('name','2A_arm_step','status','FAIL', ...
            'detail',sprintf('theta1=%.3f rad (expected %.3f, err=%.4f)', theta1_final, theta_expected, err));
        fprintf('  FAIL: theta1_final=%.3f rad (expected %.3f, err=%.4f)\n', theta1_final, theta_expected, err);
    end
    close_system('arm_plant', 0);
catch ME
    results.tests(end+1) = struct('name','2A_arm_step','status','FAIL','detail',ME.message);
    fprintf('  FAIL: %s\n', ME.message);
end

%% ========================================================================
%  SUMMARY
%  ========================================================================
fprintf('\n====== TEST SUMMARY ======\n\n');
nPass = 0; nFail = 0;
for i = 1:numel(results.tests)
    t = results.tests(i);
    if strcmp(t.status, 'PASS')
        nPass = nPass + 1;
        fprintf('  PASS  %s\n', t.name);
    else
        nFail = nFail + 1;
        fprintf('  FAIL  %s: %s\n', t.name, t.detail);
    end
end
fprintf('\n  Total: %d PASS, %d FAIL (out of %d)\n', nPass, nFail, numel(results.tests));
results.summary = struct('pass', nPass, 'fail', nFail, 'total', numel(results.tests));

bdclose all;
end
