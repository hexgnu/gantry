% Real NPHardEval instance (Data_V1/MSP, complexity_level 5), not
% invented data. Source: github.com/casmlab/NPHardEval, Apache-2.0.
% Meeting Scheduling Problem: assign each meeting to one time slot such
% that every participant's meetings land in their own available slots
% and never collide with each other.

meeting(0;1;2;3;4;5).
slot(0;1;2;3;4;5;6;7).

attends(0, 4). attends(0, 3).
attends(1, 4). attends(1, 1). attends(1, 5). attends(1, 3). attends(1, 2). attends(1, 0).
attends(2, 4). attends(2, 0). attends(2, 3). attends(2, 5). attends(2, 1). attends(2, 2).
attends(3, 3). attends(3, 1). attends(3, 0).
attends(4, 4). attends(4, 2). attends(4, 3). attends(4, 5). attends(4, 1). attends(4, 0).
attends(5, 4). attends(5, 3). attends(5, 0). attends(5, 1). attends(5, 5).
attends(6, 4). attends(6, 5).

available(0, 4).
available(1, 4). available(1, 5). available(1, 6). available(1, 7).
available(2, 1). available(2, 2).
available(3, 0). available(3, 1). available(3, 2). available(3, 4). available(3, 7).
available(4, 0). available(4, 4). available(4, 5).
available(5, 0). available(5, 1). available(5, 3). available(5, 4). available(5, 6). available(5, 7).
available(6, 2). available(6, 5). available(6, 6). available(6, 7).

1 { assign(M, S) : slot(S) } 1 :- meeting(M).

% A meeting can only be scheduled in a slot every attending participant
% actually has available.
:- attends(P, M), assign(M, S), not available(P, S).

% A participant can't be in two meetings at the same slot.
:- attends(P, M1), attends(P, M2), M1 != M2, assign(M1, S), assign(M2, S).

#show assign/2.
