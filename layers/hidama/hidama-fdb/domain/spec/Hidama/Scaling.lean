/-!
# hidama — MMOG commit-scaling capacity model (spec)

Sizes a single logical store for a target **single-row** commit rate (batching rows per commit is a
non-goal, so `rows/s = commits/s`). The MMO shape is what makes this different from a uniform
benchmark: load is driven by players, conflicts retry, and zone hotspots skew load onto one
shard — so capacity is provisioned for the hottest shard and the tail-latency SLA, not the average.

`#eval`s at the bottom size the 400K-single-row-commits/s flagship. Service rates `mu*` are planning
constants to be calibrated by a hotspot-shaped load run (watch `performance_limited_by`).
-/

namespace Hidama

/-- Ceiling to a whole process count. -/
def ceilNat (x : Float) : Nat := (Float.ceil x).toUInt64.toNat

/-- Player/zone-driven demand. One durable commit = one row; reads are interest-scoped. -/
structure Workload where
  players          : Float  -- concurrent players
  commitsPerPlayer : Float  -- durable single-row commits/s each
  readsPerCommit   : Float  -- reads issued per commit
  deriving Repr

/-- The MMO corrections a uniform benchmark omits. -/
structure MMOFactors where
  rhoSLA       : Float  -- utilization ceiling; low for playable p99 tail
  retryFrac    : Float  -- commits lost to zone write-write conflict
  shardBalance : Float  -- min/mean shard load; <1 means a hot zone pins one shard
  deriving Repr

/-- Per-process service rates (commits/s, or reads/s for storage) and replication. -/
structure Roles where
  muCommitProxy : Float
  muResolver    : Float
  muTlog        : Float
  muStorage     : Float
  replication   : Float
  deriving Repr

/-- A provisioned cluster: role counts plus the demand/capacity it was sized against. -/
structure Plan where
  demand           : Float
  requiredCapacity : Float
  nCommitProxy     : Nat
  nResolver        : Nat
  nTlog            : Nat
  nStorage         : Nat
  nStateless       : Nat
  totalProcesses   : Nat
  deriving Repr

/-- Offered commit rate: the whole player population, no batching to hide behind. -/
def demand (w : Workload) : Float := w.players * w.commitsPerPlayer

/-- Capacity to provision: goodput must clear demand after retries and hotspot skew, with SLA
    headroom. Dividing by each factor <1 inflates the requirement — the honest direction. -/
def requiredCapacity (w : Workload) (f : MMOFactors) : Float :=
  demand w / (f.rhoSLA * (1.0 - f.retryFrac) * f.shardBalance)

/-- Size each role off the required capacity; tlog and storage carry `replication` copies. -/
def sizeCluster (w : Workload) (f : MMOFactors) (r : Roles) : Plan :=
  let cap := requiredCapacity w f
  let readCap := (demand w * w.readsPerCommit) / f.rhoSLA
  let nCP  := ceilNat (cap / r.muCommitProxy)
  let nRes := ceilNat (cap / r.muResolver)
  let nTlog := ceilNat (r.replication * cap / r.muTlog)
  let nSS  := ceilNat (r.replication * readCap / r.muStorage)
  let nStateless := 6  -- GRV proxies, cluster controller, data distributor, ratekeeper
  { demand := demand w, requiredCapacity := cap,
    nCommitProxy := nCP, nResolver := nRes, nTlog := nTlog, nStorage := nSS,
    nStateless := nStateless,
    totalProcesses := nCP + nRes + nTlog + nSS + nStateless }

/-- The pipeline ceiling is its slowest stage; storage caps the read side. -/
def fmin (a b : Float) : Float := if a ≤ b then a else b

def commitCeiling (p : Plan) (r : Roles) : Float :=
  let a := p.nCommitProxy.toFloat * r.muCommitProxy
  let b := p.nResolver.toFloat * r.muResolver
  let c := (p.nTlog.toFloat * r.muTlog) / r.replication
  fmin a (fmin b c)

/-- Sanity: a plan must actually clear the offered demand. -/
def meetsDemand (p : Plan) (r : Roles) : Bool := commitCeiling p r ≥ p.demand

-- 400K flagship: 100K players × 4 durable commits/s, 9 interest-reads per commit.
def flagship : Workload := { players := 100000.0, commitsPerPlayer := 4.0, readsPerCommit := 9.0 }

-- MMO shape: cool for tail latency, 10% conflict retries, a hot zone at 60% shard balance.
def mmo : MMOFactors := { rhoSLA := 0.5, retryFrac := 0.1, shardBalance := 0.6 }

-- Planning rates (commits/s per single-threaded process; storage in reads/s), triple replication.
def rates : Roles :=
  { muCommitProxy := 100000.0, muResolver := 120000.0, muTlog := 100000.0,
    muStorage := 150000.0, replication := 3.0 }

#eval demand flagship                       -- 400000
#eval requiredCapacity flagship mmo          -- demand inflated by SLA/retry/hotspot
#eval sizeCluster flagship mmo rates
#eval meetsDemand (sizeCluster flagship mmo rates) rates   -- true

end Hidama
