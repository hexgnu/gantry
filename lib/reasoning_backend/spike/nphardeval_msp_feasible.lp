% Real NPHardEval instance (Data_V1/MSP, complexity_level 1), the
% feasible counterpart to nphardeval_msp.lp's UNSAT result.

meeting(0;1).
slot(0;1;2;3).

attends(0, 1).
attends(1, 0). attends(1, 1).
attends(2, 1).

available(0, 0). available(0, 1). available(0, 2). available(0, 3).
available(1, 0). available(1, 3).
available(2, 0). available(2, 3).

1 { assign(M, S) : slot(S) } 1 :- meeting(M).
:- attends(P, M), assign(M, S), not available(P, S).
:- attends(P, M1), attends(P, M2), M1 != M2, assign(M1, S), assign(M2, S).

#show assign/2.
