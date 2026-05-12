%% test_odeBuilder — Regression tests for odeBuilder
% Run: runtests('test_odeBuilder')

%% Test 1: Spring-mass-damper (2 ODE + 1 algebraic)
function test_spring_mass_damper()
    bdclose all;
    eqStr = '"\dot{x} = v" "\dot{v} = (-k*x - b*v + F)/m" "a = (-k*x - b*v + F)/m"';
    [c, m, cellEq, info] = odeBuilder(eqStr, 'test_smd_reg', ...
        'Params', struct('k',100,'b',10,'m',1,'F',0), ...
        'IC', struct('x',0.1,'v',0));

    % Structure checks
    assert(numel(cellEq) == 3, 'Expected 3 equations');
    assert(info.nODE == 2, 'Expected 2 ODEs');
    assert(info.nAlgebraic == 1, 'Expected 1 algebraic');
    assert(m.nodeToBlock.Count > 0, 'nodeToBlock should not be empty');
    assert(m.varNode.isKey('x'), 'x should be in varNode');
    assert(m.varNode.isKey('v'), 'v should be in varNode');
    assert(strcmp(get_param(m.varNode('x'), 'BlockType'), 'Integrator'), 'x should map to Integrator');

    % Simulate
    assignin('base', 'k', 100); assignin('base', 'b', 10);
    assignin('base', 'm', 1); assignin('base', 'F', 0);
    simOut = sim('test_smd_reg', 'StopTime', '2', 'Solver', 'ode45', 'SignalLogging', 'on');

    % Physics: x should decay to ~0, a(0) = -k*x0/m = -10
    x_sig = simOut.logsout.getElement('x1');
    assert(abs(x_sig.Values.Data(end)) < 0.01, 'x should decay to ~0');
    assert(abs(x_sig.Values.Data(1) - 0.1) < 1e-6, 'x IC should be 0.1');

    bdclose('test_smd_reg');
end

%% Test 2: Lorenz attractor (3 ODE, cross-products)
function test_lorenz()
    bdclose all;
    eqStr = '"\dot{x} = \sigma*(y - x)" "\dot{y} = x*(\rho - z) - y" "\dot{z} = x*y - \beta*z"';
    [~, ~, ~, info] = odeBuilder(eqStr, 'test_lorenz_reg', ...
        'Params', struct('sigma',10,'rho',28,'beta',8/3), ...
        'IC', struct('x',1,'y',1,'z',1));

    assert(info.nODE == 3);
    assert(info.nAlgebraic == 0);

    assignin('base', 'sigma', 10); assignin('base', 'rho', 28); assignin('base', 'beta', 8/3);
    simOut = sim('test_lorenz_reg', 'StopTime', '20', 'Solver', 'ode45', 'SignalLogging', 'on');

    % Lorenz: states should be bounded (chaotic but not divergent)
    x_sig = simOut.logsout.getElement('x1');
    assert(max(abs(x_sig.Values.Data)) < 50, 'Lorenz x should be bounded');
    assert(max(abs(x_sig.Values.Data)) > 5, 'Lorenz x should be chaotic (not stuck at 0)');

    bdclose('test_lorenz_reg');
end

%% Test 3: Pendulum (trig functions)
function test_pendulum()
    bdclose all;
    eqStr = '"\dot{\theta} = \omega" "\dot{\omega} = -g/L*\sin(\theta) - c/m*\omega"';
    [~, m, ~, info] = odeBuilder(eqStr, 'test_pend_reg', ...
        'Params', struct('g',9.81,'L',1,'c',0.5,'m',1), ...
        'IC', struct('theta',pi/4,'omega',0));

    assert(info.nODE == 2);
    assert(m.varNode.isKey('\theta'), 'theta should be in varNode');

    assignin('base', 'g', 9.81); assignin('base', 'L', 1);
    assignin('base', 'c', 0.5); assignin('base', 'm', 1);
    simOut = sim('test_pend_reg', 'StopTime', '10', 'Solver', 'ode45', 'SignalLogging', 'on');

    % Damped pendulum: theta should decay toward 0
    theta_sig = simOut.logsout.getElement('\theta1');
    assert(abs(theta_sig.Values.Data(1) - pi/4) < 1e-4, 'theta IC should be pi/4');
    assert(abs(theta_sig.Values.Data(end)) < 0.2, 'theta should decay with damping');

    bdclose('test_pend_reg');
end

%% Test 4: createHierarchy compatibility
function test_hierarchy_compat()
    bdclose all;
    eqStr = '"\dot{x} = v" "\dot{v} = (-k*x - b*v + F)/m" "a = (-k*x - b*v + F)/m"';
    [c, m, cellEq] = odeBuilder(eqStr, 'test_hier_reg', ...
        'Params', struct('k',100,'b',10,'m',1,'F',0), ...
        'IC', struct('x',0.1,'v',0));

    % createHierarchy interface requirements
    assert(isfield(c, 'nodeListOfEq'), 'c must have nodeListOfEq');
    assert(isa(m.nodeToBlock, 'containers.Map'), 'm.nodeToBlock must be containers.Map');
    assert(isa(m.varNode, 'containers.Map'), 'm.varNode must be containers.Map');
    assert(iscell(m.nonAlgVar), 'm.nonAlgVar must be cell');
    assert(iscell(m.outputVar), 'm.outputVar must be cell');

    % All handles valid
    keys = m.nodeToBlock.keys;
    for i = 1:numel(keys)
        h = m.nodeToBlock(keys{i});
        try
            get_param(h, 'Name');
        catch
            error('Invalid handle for node %d', keys{i});
        end
    end

    bdclose('test_hier_reg');
end

%% Test 5: Info mode
function test_info_mode()
    info = odeBuilder('info');
    assert(strcmp(info.name, 'odeBuilder'));
    assert(~isempty(info.capabilities));
    assert(any(strcmp(info.capabilities, 'ode')));
end

%% Test 6: Multi-layer algebraic chain (y1->y2->y3->ODE)
function test_algebraic_chain()
    bdclose all;
    eqStr = '"y1 = a*x" "y2 = y1 + b" "y3 = y2*c" "\dot{z} = y3"';
    [~, ~, ~, info] = odeBuilder(eqStr, 'test_chain_reg', ...
        'Params', struct('a',2,'b',3,'c',4,'x',1), ...
        'IC', struct('z',0));
    assert(info.nODE == 1);
    assert(info.nAlgebraic == 3);

    eval(get_param('test_chain_reg', 'InitFcn'));
    simOut = sim('test_chain_reg', 'StopTime', '1', 'Solver', 'ode45');
    z_sig = simOut.logsout.getElement('z1');
    % y1=2, y2=5, y3=20, dot{z}=20 -> z(1s)=20
    assert(abs(z_sig.Values.Data(end) - 20) < 0.1, ...
        sprintf('z(1s) should be 20, got %.3f', z_sig.Values.Data(end)));
    bdclose('test_chain_reg');
end

%% Test 7: Powertrain-style algebraic chain (F_aero->F_road->a->v)
function test_powertrain_chain()
    bdclose all;
    eqStr = ['"F_aero = rho*v*v/2" "F_roll = C_r*m*g" ' ...
             '"F_road = F_aero + F_roll" "a = (F_in - F_road)/m" "\dot{v} = a"'];
    [~, ~, ~, info] = odeBuilder(eqStr, 'test_chain2_reg', ...
        'Params', struct('rho',1.225,'C_r',0.012,'m',1600,'g',9.81,'F_in',2000), ...
        'IC', struct('v',0));
    assert(info.nODE == 1);
    assert(info.nAlgebraic == 4);

    eval(get_param('test_chain2_reg', 'InitFcn'));
    simOut = sim('test_chain2_reg', 'StopTime', '5', 'Solver', 'ode45');
    v_sig = simOut.logsout.getElement('v1');
    % F_roll=188.4, a0=(2000-188.4)/1600=1.13 -> v(5s)~5.5
    assert(v_sig.Values.Data(end) > 4.0, ...
        sprintf('v(5s) should be >4, got %.3f', v_sig.Values.Data(end)));
    bdclose('test_chain2_reg');
end
