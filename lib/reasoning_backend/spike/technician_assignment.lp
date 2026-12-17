% Synthetic technician-assignment spike (ADR-0023's reasoning-backend wire
% contract, exercised directly against clingo first before wiring OCaml).
%
% Genuinely NP-hard, not just bipartite matching: assignment (which tech
% does which job) AND sequencing (travel-feasible order across slots)
% both matter simultaneously -- a Generalized Assignment Problem with
% routing constraints, same shape as vehicle routing with time windows.

technician(t1; t2; t3; t4).
job(j1; j2; j3; j4; j5; j6; j7; j8; j9; j10).
slot(1; 2; 3).
zone(z1; z2; z3).

% Zone adjacency: a technician can move between adjacent zones across
% consecutive slots; same zone always adjacent to itself.
adjacent(Z, Z) :- zone(Z).
adjacent(z1, z2). adjacent(z2, z1).
adjacent(z2, z3). adjacent(z3, z2).
% z1 and z3 are NOT adjacent -- crossing requires passing through z2,
% i.e. cannot go directly z1 -> z3 in one slot transition.

cert(cert_generator; cert_hvac; cert_dc_plant).

certified(t1, cert_generator). certified(t1, cert_hvac).
certified(t2, cert_hvac). certified(t2, cert_dc_plant).
certified(t3, cert_generator). certified(t3, cert_dc_plant).
certified(t4, cert_generator). certified(t4, cert_hvac). certified(t4, cert_dc_plant).

requires(j1, cert_generator). job_zone(j1, z1). job_slot(j1, 1).
requires(j2, cert_hvac).      job_zone(j2, z1). job_slot(j2, 1).
requires(j3, cert_dc_plant).  job_zone(j3, z2). job_slot(j3, 1).
requires(j4, cert_generator). job_zone(j4, z2). job_slot(j4, 2).
requires(j5, cert_hvac).      job_zone(j5, z2). job_slot(j5, 2).
requires(j6, cert_dc_plant).  job_zone(j6, z3). job_slot(j6, 2).
requires(j7, cert_generator). job_zone(j7, z3). job_slot(j7, 3).
requires(j8, cert_hvac).      job_zone(j8, z1). job_slot(j8, 3).
requires(j9, cert_dc_plant).  job_zone(j9, z1). job_slot(j9, 3).
requires(j10, cert_generator). job_zone(j10, z2). job_slot(j10, 3).

% Each job gets at most one technician (not every job need be covered --
% that's the optimization: maximize coverage subject to feasibility).
{ assign(J, T) : technician(T), certified(T, C) } 1 :- job(J), requires(J, C).

% A technician can do at most one job per slot.
:- assign(J1, T), assign(J2, T), job_slot(J1, S), job_slot(J2, S), J1 != J2.

% Travel feasibility: if a technician does jobs in consecutive slots,
% the zones must be adjacent (can't teleport across a non-adjacent zone).
:- assign(J1, T), assign(J2, T),
   job_slot(J1, S1), job_slot(J2, S2), S2 = S1 + 1,
   job_zone(J1, Z1), job_zone(J2, Z2),
   not adjacent(Z1, Z2).

% Objective: maximize number of jobs covered.
#maximize { 1,J : assign(J, _) }.

#show assign/2.
