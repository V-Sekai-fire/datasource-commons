% Budget-capped prototype fleet for the µ_cp slope under an MMO-shaped load.
% Async clients hide latency (thousands of in-flight commits per core), so spend the budget on
% CLUSTER cores to load, not on clients. Minimize $/hr for a fleet that can host the biggest config
% we want to test (a commit-proxy ladder up to N) plus a small async client tier.

int: budget_cents_hr = 250;
int: max_commit_proxies = 8;                              % top of the ladder we want to measure
int: slots_needed = max_commit_proxies + 3 + 3 + 3 + 6;  % cp + resolvers + logs + storage + stateless
int: cores_per = 4;  int: cost_cluster = 18;             % cluster VM = perf-4x (needs multi-proc entrypoint)
int: client_machines = 2;  int: cost_client = 10;        % 2× perf-2x async MMO clients = ample in-flight

var 1..16: cluster_machines;
constraint cluster_machines * cores_per >= slots_needed;  % enough process-slots to recruit the roles
var int: cost = cluster_machines * cost_cluster + client_machines * cost_client;
constraint cost <= budget_cents_hr;

solve minimize cost;

output [
  "cluster: \(cluster_machines)× perf-4x = \(cluster_machines*cores_per) fdbserver procs (hosts up to \(max_commit_proxies) commit proxies + roles)\n",
  "clients: \(client_machines)× perf-2x (async MMO generator)\n",
  "cost:    \(cost) cents/hr ≈ $\(cost div 100).\(cost mod 100)/hr → ~$\((cost*20) div 6000).\(((cost*20*10) div 6000) mod 10)0 for a 20-min run\n"
];
