% hidama — MMOG single-row-commit cluster sizing, cost-minimized.
% Capacity params come from the Lean model (Hidama/Scaling.lean #eval): a single logical store
% sized for 400K single-row commits/s under the MMO shape (SLA rho=0.5, 10% retry, 0.6 hot-shard).
% MiniZinc chooses minimal role counts AND the cheapest machine fleet that hosts them at >=4GB/core.

int: required_capacity = 1481482;   % commits/s to provision (demand 400K inflated by the MMO factors)
int: read_demand_hdr   = 7200000;   % reads/s with SLA headroom = 400000 * 9 / 0.5
int: R        = 3;                   % triple replication
int: mu_cp    = 100000;              % per-process service rates (calibrate later)
int: mu_res   = 120000;
int: mu_tlog  = 100000;
int: mu_ss    = 150000;
int: n_stateless = 6;                % GRV proxies, cluster controller, DD, ratekeeper

% role process counts (one single-threaded role per core)
var 1..200:  n_cp;
var 1..200:  n_res;
var 1..400:  n_tlog;
var 1..1000: n_ss;
constraint n_cp   * mu_cp   >= required_capacity;
constraint n_res  * mu_res  >= required_capacity;
constraint n_tlog * mu_tlog >= R * required_capacity;    % every commit persisted to R tlogs
constraint n_ss   * mu_ss   >= R * read_demand_hdr;       % reads served from R replicas
var int: P = n_cp + n_res + n_tlog + n_ss + n_stateless;

% machine catalog: cores (=4GB each), fixed $/machine, per-core $. Bigger VMs amortize the fixed cost.
enum VM = { perf2, perf4, perf8, perf16 };
array[VM] of int: cores  = [2, 4, 8, 16];
array[VM] of int: base_c = [3, 3, 3, 3];     % cents/hr fixed per machine
array[VM] of int: core_c = [6, 6, 6, 6];     % cents/hr per dedicated vCPU (+4GB)
array[VM] of var 0..1000: nvm;
constraint sum(v in VM)(nvm[v] * cores[v]) >= P;         % enough core-slots for every process
var int: cost = sum(v in VM)(nvm[v] * (base_c[v] + cores[v] * core_c[v]));

solve minimize cost;

output [
  "roles:    cp=\(n_cp)  res=\(n_res)  tlog=\(n_tlog)  ss=\(n_ss)  stateless=\(n_stateless)\n",
  "processes P=\(P)\n",
  "fleet:    " ++ concat([ "\(nvm[v])x \(v)  " | v in VM where fix(nvm[v]) > 0 ]) ++ "\n",
  "cores:    \(sum(v in VM)(fix(nvm[v]) * cores[v])) (>= P)\n",
  "cost:     \(cost) cents/hr  ≈ $\(cost div 100).\(cost mod 100)/hr\n"
];
