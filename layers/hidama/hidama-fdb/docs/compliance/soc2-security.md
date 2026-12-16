# SOC 2 Security (Common Criteria) — controls mapping and gap analysis

> Starting deliverable of the SOC 2 Type II track. Maps the AICPA Trust Services Criteria
> **Security** category (Common Criteria CC1–CC9) to this architecture, states the gap for each,
> names the control to build and the evidence an auditor would ask for, then ranks the work.
> Availability (A1) and Confidentiality (C1) are noted as later deltas.
>
> **This is a readiness document, not a claim of compliance.** Much of the architecture is
> *designed* or *partially built*, not *operating*. Each row is marked honestly. SOC 2 Type II
> attests that controls **operated effectively over a period** — none of these controls has an
> operating history yet, so today the honest posture is "pre-readiness."

Scope of this document: the customer-facing stack of Plan B — static Next.js frontends, the thin
Elixir edge/control-plane, the hidama relational-logic engine on FoundationDB (FlowRV + REBAC +
guarded commits), OpenBao, the QUIC/HTTP-3 edge, and the CI/change path. The gameplay/FlowRV
determinism work is in scope only where it bears on security.

---

## 1. What SOC 2 is, and what this track commits to

**SOC 2** is an attestation report issued by a licensed CPA against the AICPA **Trust Services
Criteria (TSC)** — TSP Section 100, *2017 Trust Services Criteria with Revised Points of Focus
(2022)*. The 2022 revision changed only the **points of focus** (the illustrative "how you might
meet this" items), not the criteria themselves; the criteria are stable and still governing in
2026. The criteria text is licensed by the AICPA and is not reproduced verbatim here; each row
below paraphrases the requirement and cites secondary control references.

The TSC has five categories: **Security, Availability, Processing Integrity, Confidentiality,
Privacy.** **Security is the only required category** and is expressed as the **Common Criteria
(CC1–CC9)**, which every report includes. This track scopes **Security + Availability +
Confidentiality** (Privacy deferred until PII/GDPR obligations grow; Processing Integrity is a
latent strength of the proven engine but not formally scoped). The Common Criteria themselves are:

| Series | Name | Origin |
|--------|------|--------|
| **CC1** | Control environment | COSO principle 1–5 |
| **CC2** | Communication and information | COSO 13–15 |
| **CC3** | Risk assessment | COSO 6–9 |
| **CC4** | Monitoring of controls | COSO 16–17 |
| **CC5** | Control activities | COSO 10–12 |
| **CC6** | Logical and physical access controls | TSC supplemental (CC6.1–CC6.8) |
| **CC7** | System operations | TSC supplemental (CC7.1–CC7.5) |
| **CC8** | Change management | TSC supplemental (CC8.1) |
| **CC9** | Risk mitigation | TSC supplemental (CC9.1–CC9.2) |

CC1–CC5 carry the 17 COSO 2013 internal-control principles; CC6–CC9 are the IT/cybersecurity
supplement added in 2017.

### Type I vs Type II

- **Type I** — the auditor opines on whether controls are **suitably designed** at a single point
  in time ("as of" a date). It is a design test only.
- **Type II** — the auditor also tests whether those controls **operated effectively over a
  period** (commonly 3–12 months; 6 months is the usual first-report window — there is no fixed
  AICPA minimum, the service auditor sets the approach). Type II is what enterprise buyers ask for,
  and it requires **evidence produced repeatedly across the period**: access-review records,
  change tickets, incident logs, audit-log samples, training records sampled by the auditor.

The practical consequence for this stack: a control is not "done" when it is built; it is "done"
when it has been **running and generating evidence for the whole observation window**. That is why
the gap backlog (§5) front-loads the controls that need the longest operating history
(access reviews, audit logging, change tickets) — the clock does not start until they run.

---

## 2. The architecture under audit (security-bearing components)

Grounded in `docs/design/the-design.md`, `docs/design/edge-transport.md`,
`docs/design/scaling-consistency.md` (REBAC contract), `docs/RFD.md`, and Plan B's compliance and
security-core notes.

- **OpenBao on FDB (the security core).** Transit (HMAC/sign/encrypt — keys never leave Bao); auth
  methods (OIDC to Discord/Google/GitHub, TOTP engine, approle for service-to-service); policies
  (coarse authz); PKI (private CA for TLS/mTLS certs); **audit devices** (tamper-evident,
  hash-chained logs). Service secrets live in Bao KV, not env files. Already operated on this desk
  (`weftspun-bao` on `weftspun-fdb`).
- **The relational-logic engine / REBAC on FoundationDB.** Zanzibar-style relationship-based access
  control as relations in the store; authority decisions are **strict-serializable guarded
  commits** — the REBAC check runs inside the commit at the host ECALL boundary ("the store is the
  referee"). The `check` is **formalized in Lean** (soundness + monotonicity) as the machine-checked
  oracle; the runtime engine is verified against it. Capabilities are **scoped, TTL'd macaroons**
  (caveats + HMAC chain, RFD66606-2288) minted from a REBAC check (RFD66606-2200).
- **Frontend split (security by exposure).** (1) static public customer/marketing site — engine
  queried at build time only, never in the live request path; (2) public self-service portal —
  static SPA, live, **per-customer-scoped macaroons** (own data only); (3) internal staff/ops
  console — separate deployable, **broad scopes, VPN/SSO/IP-allowlisted, not public, code not
  shipped to the public servers** (OWASP administrative-interface separation).
- **Edge transport.** Two legitimate TLS terminators (the authenticating Elixir gateway on a public
  CA; the owning `fdbserver` on the OpenBao private-CA root, pinned by our own clients) plus an XDP
  L4 steerer that holds no key and never decrypts. The routable Connection-ID is itself a capability
  (minted with the macaroon). See `docs/design/edge-transport.md`.
- **Auth flows.** Client-side **OIDC Authorization-Code + PKCE** in the SPA (public clients, no
  server secret); presigned uploads to SeaweedFS/Tigris (browser uploads direct, engine/gateway
  signs); **no transactional email** (identity providers already verify email — removes the main
  egress dependency).
- **Three access layers and the machine layout (decided 2026-12-06).** The separation of duties is
  three layers, each with its own access path:
  - **Storefront:** the static site. It is a store page, holds only the play server's host name, and
    has no live path to the engine.
  - **Play:** clients reach the game only over HTTP/3. No client links or holds FoundationDB access.
  - **Customer and support:** through contract-zone-backend, over HTTPS.

  Each FDB machine runs fdbserver plus two sidecars: the HTTP/3 gateway (play) and contract-zone-backend.
  Zone-backend is instanced per machine with no consensus of its own; any shared state is in FDB.

  FoundationDB 8 has no tenants, so a cluster has no access control inside it. The separation is
  therefore by cluster, and both clusters run on the same machines:

  | Cluster | Holds | Client certificate held by |
  |---|---|---|
  | game | islands, physics, play state | the gateway sidecar and the zone-backend sidecar |
  | customer | accounts, support records, and OpenBao's storage in its own subspace | the zone-backend sidecar and OpenBao |

  - **Isolation:** each cluster's `tls_verify_peers` trusts only its own CA. Each fdbserver and sidecar
    runs as its own OS user, with its own cluster file and ports.
  - **Bao's storage subspace.** Bao's storage is a subspace of the customer cluster, and everything in
    it is encrypted by Bao's barrier (AES-256-GCM, keyring locked by the transit seal).
    - Zone-backend's customer certificate can reach those keys but cannot read them, and Bao detects
      any change to them.
    - Zone-backend could still delete or overwrite them, which is an availability risk. FDB backups of
      the customer cluster are the recovery control.
    - **Why a subspace and not a third cluster:**
      - one fewer fdbserver, cluster file, CA, rotation, monitoring target and upgrade per machine;
      - a lower idle overhead per machine;
      - one backup snapshot restores customer ciphertext together with the Transit keys that decrypt
        it, from the same moment.
    - **What it costs:**
      - **Shared failure.** If the customer cluster is down, Bao is down: no certificate renewals, staff
        logins or new macaroon root keys. Play continues on open connections and cached grants until
        certificates (hours) and grants expire.
      - **Shared upgrades and load.** A customer-cluster upgrade also touches Bao, so zone-backend's
        batch work (exports, reports) is rate-limited.
      - **Start order.** The customer cluster comes up first, then Bao, then everything that needs a
        fresh certificate.
  - **Bao's own FDB certificate** comes from a root that does not depend on FDB (long-lived, or issued
    by the raft-backed seal Bao), so a Bao outage cannot deadlock FDB and Bao at bootstrap.
  - **Access runs one way:** zone-backend may reach game state (bans, restores), and every such write is
    logged with the staff identity. The gateway never reaches the customer cluster, and so never reaches
    Bao's storage.
  - **Staff access:** a separate mTLS listener on zone-backend, which is not public, with a short-lived
    staff certificate issued by Bao after OIDC+MFA plus a broad-scope macaroon. Customers use
    zone-backend's public HTTPS listener with per-customer macaroons.
  - **Customer personal data** is envelope-encrypted with Bao Transit before it is written, so the
    customer cluster's data files hold ciphertext for those fields. Root on a host is the remaining
    shared trust boundary. If an auditor wants more, the customer cluster moves to its own machines.
- **Change management.** CI build pipeline; code review; `.claude/approvals.yml` policy; sentence-case
  atomic commits; no direct-to-prod deploy; build-time Node separated from a Node-free runtime.
- **Monitoring.** OpenTelemetry → collector → AppSignal for security events (auth success/failure,
  capability use, admin actions), alongside OpenBao audit devices.

### System boundary (what the eventual audit scopes in)

The production FDB clusters (game, and customer with OpenBao's storage subspace, isolated by TLS peer
verification on shared machines; see the three access layers above), OpenBao, the HTTP/3 gateway and zone-backend sidecars,
the Elixir edge/control-plane, the `fdbserver` HTTP/3 data plane, the XDP steerer, the CI pipeline,
and the static-site hosting/CDN. **Subservice organizations** (carve-out or inclusive): the compute hosting provider
(compute), the object store if managed (Tigris / Cloudflare R2), the OIDC identity providers
(Discord/Google/GitHub), Cloudflare (Turnstile / CDN). Each needs its own vendor assessment (CC9.2).

### Status legend

| Mark | Meaning |
|------|---------|
| **IMPL** | Implemented and in use today (may still lack an operating *period*) |
| **PART** | Partially built / built on this desk but not in a production, evidence-producing form |
| **DSGN** | Designed / decided in a plan or RFD, not built |
| **NONE** | Not started — no design, no artifact |

A SOC 2 Type II control additionally needs an **operating period**; even an IMPL control starts at
zero operating history until it runs in the audited production system and emits evidence.

---

## 3. Common Criteria mapping and gap analysis (CC1–CC9)

Format per criterion: **(a)** what it requires · **(b)** what the architecture provides ·
**(c)** the gap · **(d)** the control to implement · **(e)** the evidence/artifact an auditor wants.

### CC1 — Control environment (integrity, governance, structure, accountability) — status: **NONE/DSGN**

- **(a) Requires.** Demonstrate a commitment to integrity and ethical values; board/governance
  oversight independent of management; defined organizational structure, authorities and
  responsibilities; commitment to competence; and that individuals are **held accountable** for
  internal-control responsibilities (COSO 1–5).
- **(b) Provides.** The commit convention and `.claude/approvals.yml` are the seed of a defined
  change-authority structure. The copyright/attribution discipline (iFire as the named copyright
  holder) is a governance artifact. Code-level discipline (naming, comment density, atomic commits)
  evidences an engineering-standards culture.
- **(c) Gap.** No written policies, no org chart or role/responsibility matrix, no code of conduct,
  no competence/hiring criteria, no evidence of oversight by anyone independent. This is a
  people-and-process criterion and the architecture does not satisfy it — a solo/small-team project
  has to **construct** the governance artifacts.
- **(d) Control.** Author the baseline policy set (information-security policy, code of conduct,
  roles-and-responsibilities / RACI, acceptable-use); define who approves what; record background
  checks / confidentiality agreements for anyone with production access.
- **(e) Evidence.** Signed policies with a review/approval date; org/role matrix; acknowledgement
  records; onboarding checklist; `.claude/approvals.yml` plus its enforcement history.

### CC2 — Communication and information — status: **PART/DSGN**

- **(a) Requires.** Obtain/generate relevant quality information to support internal control (CC2.1);
  communicate internally the information and control responsibilities needed to function (CC2.2);
  communicate with external parties about matters affecting control (CC2.3).
- **(b) Provides.** The RFD corpus (`docs/rfd/`, `SERIALS.md`), design docs, HANDOFF.md and the
  plan files are a strong **internal** information/communication substrate — decisions are written,
  serial-numbered and version-controlled. OpenTelemetry/AppSignal is the pipeline for operational
  information quality.
- **(c) Gap.** No external-facing security communication (status page, security.txt, vulnerability
  disclosure contact, customer notification process); internal security responsibilities are
  implicit in the docs, not stated as "who is responsible for X control."
- **(d) Control.** Publish a security contact / disclosure policy (`security.txt`, a disclosure
  inbox); write a short internal "control responsibilities" note tying each CC area to an owner;
  stand up a status/incident-comms channel.
- **(e) Evidence.** Published disclosure policy; the responsibilities note; sample internal
  decision records (the RFDs already serve); a customer-notification template.

### CC3 — Risk assessment — status: **DSGN**

- **(a) Requires.** Specify objectives clearly enough to assess risk (CC3.1); identify and analyze
  risks to objectives and decide how to manage them (CC3.2); **consider fraud** (CC3.3); identify
  and assess **changes** that could significantly affect the system of controls (CC3.4).
- **(b) Provides.** The plans and RFDs contain substantial *implicit* risk analysis (the "reality
  check / big gaps", "honest magnitude", the determinism/BUGGIFY gate, the subprocessor list in the
  compliance note). The security-core decision (concentrate scrutiny in OpenBao + FDB + the gateway,
  firewall the bespoke engine) is itself a documented risk-mitigation rationale.
- **(c) Gap.** No formal, maintained **risk register** (asset → threat → likelihood × impact →
  treatment → owner), no fraud-risk consideration, no periodic re-assessment cadence.
- **(d) Control.** Create and maintain a risk register; run a documented risk assessment at least
  annually and on major change; include a fraud/abuse section (account takeover, capability misuse,
  insider).
- **(e) Evidence.** The risk register with dates and owners; meeting notes / sign-off of each
  assessment; the change-triggered re-assessment entries.

### CC4 — Monitoring of controls — status: **PART/DSGN**

- **(a) Requires.** Select, develop and perform ongoing and/or separate **evaluations** to
  ascertain whether controls are present and functioning (CC4.1); evaluate and **communicate
  deficiencies** in a timely manner to those responsible for corrective action (CC4.2).
- **(b) Provides.** OpenTelemetry/AppSignal gives continuous operational monitoring; the OpenBao
  audit devices give a tamper-evident record that control actions happened; CI is a continuous
  automated check of the build path.
- **(c) Gap.** No **control-effectiveness** monitoring distinct from system monitoring (e.g.,
  "are access reviews actually happening on schedule?"); no internal audit / self-assessment
  cadence; no deficiency-tracking log.
- **(d) Control.** Define a monitoring calendar (quarterly access review, log review, vendor review);
  a lightweight internal control self-assessment; a deficiency/remediation tracker.
- **(e) Evidence.** Completed review checklists with dates and reviewer; the deficiency tracker with
  open/closed items; alerting-rule configuration and sample fired alerts.

### CC5 — Control activities — status: **DSGN**

- **(a) Requires.** Select and develop control activities that mitigate risks to acceptable levels
  (CC5.1); select and develop **general controls over technology** (CC5.2); deploy controls through
  **policies and procedures** (CC5.3).
- **(b) Provides.** The technical control activities exist as design (REBAC checks, guarded commits,
  macaroon scoping, CI gates, Bao policies). The security-core architecture is a deliberate
  control-selection rationale.
- **(c) Gap.** Controls are mostly *technical and undocumented-as-policy*. CC5 wants each control
  tied to a risk and **written as a procedure** someone follows. The policy layer is missing.
- **(d) Control.** For each risk in the CC3 register, document the mitigating control activity and
  its procedure; write the technology general-controls (access, change, operations) as SOPs.
- **(e) Evidence.** The control/procedure documents; mapping from risk register → control → owner →
  evidence type; sign-off that procedures are in use.

### CC6 — Logical and physical access controls — status: mixed (DEEP DIVE, see §4) — **DSGN/PART with real design strength**

- **(a) Requires (CC6.1–CC6.8).** Inventory and classify assets and restrict logical access
  (CC6.1, incl. encryption of data at rest and key protection); register/authorize credentials for
  new users and remove them when no longer needed, with periodic review (CC6.2); role-based,
  owner-approved access changes with segregation of duties (CC6.3); physical access to facilities
  (CC6.4); render data unreadable before disposal (CC6.5); protect **external boundaries** —
  restrict channels, protect credentials crossing the boundary, require **additional authentication
  from outside**, monitored boundary defenses (CC6.6); **encrypt data in transit** / protect
  removable media (CC6.7); prevent/detect **unauthorized and malicious software** (CC6.8).
- **(b) Provides.** This is the design's strongest area — the whole "security-core" instinct lands
  here. Per-customer-scoped macaroons (least privilege by construction); the portal/console
  exposure split with VPN/SSO/IP-allowlist on the console (CC6.1/6.3/6.6); REBAC + the Lean-proven
  `check` as the authorization oracle (CC6.3); OIDC + TOTP/passkeys for authentication incl. MFA on
  external access (CC6.6); OpenBao Transit for encryption and PKI for TLS/mTLS, keys never leaving
  Bao (CC6.1 key protection); end-to-end TLS termination model with private-CA pinning on the
  authoritative path (CC6.6/6.7); FDB encryption-at-rest intent (CC6.1). Full treatment in §4.
- **(c) Gap.** Almost all of it is *designed, not operating*: no deployed MFA enforcement, no
  joiner/mover/leaver process or access-review record (CC6.2/6.3), FDB encryption-at-rest is
  asserted not configured/verified, no boundary monitoring/IDS or endpoint anti-malware (CC6.6/6.8),
  no documented data-disposal (CC6.5), physical access is inherited from the hosting provider and must be
  carved out (CC6.4). The macaroon HMAC is a non-cryptographic stand-in in the Lean spec today.
- **(d)/(e)** See §4 for CC6.1–CC6.8 row by row.

### CC7 — System operations — status: **PART/DSGN**

- **(a) Requires.** Detect configuration vulnerabilities and anomalies through monitoring (CC7.1);
  monitor for **anomalies and unauthorized/malicious activity** (CC7.2); evaluate security events to
  decide if they are incidents (CC7.3); **respond to and contain** incidents (CC7.4); **recover**
  and apply lessons learned, remediate root cause (CC7.5).
- **(b) Provides.** OpenTelemetry/AppSignal security-event pipeline (auth successes/failures,
  capability use, admin actions); OpenBao audit devices as the tamper-evident operational log; the
  deterministic engine makes **replay** of the authority path possible (strong root-cause story);
  CI catches a class of config regressions.
- **(c) Gap.** No written **incident-response runbook**, no severity/escalation definitions, no
  detection rules/alerting tuned for security (vs ops), no vulnerability-scanning or
  patch-management process, no on-call/containment procedure, no post-incident review template. The
  deterministic engine tick is deliberately audit-free (for determinism) — fine, because the
  edge/auth/capability path is where the security log lives, but this must be stated so it is not
  read as a logging gap.
- **(d) Control.** Write the IR runbook (detect → triage → contain → eradicate → recover → learn)
  with severities and roles; define security alerting rules over the OTel/Bao-audit stream;
  stand up dependency/vulnerability scanning in CI and an OS/patch cadence; a post-incident
  review template.
- **(e) Evidence.** The IR runbook; alerting-rule config + sample alerts; a sample (even tabletop)
  incident ticket from detection to post-mortem; vulnerability-scan reports; patch records; a
  retained, tamper-evident audit-log sample showing the hash chain.

### CC8 — Change management — status: **PART** (relatively strong)

- **(a) Requires (CC8.1).** Authorize, design, develop/acquire, configure, document, test, approve
  and implement **changes** to infrastructure, data, software and procedures to meet objectives.
- **(b) Provides.** This is the second-strongest area. CI build pipeline; mandatory code review;
  `.claude/approvals.yml` as a codified change-authorization policy; sentence-case atomic commits
  giving a clean, auditable history; no direct-to-prod deploy; build-time Node separated from the
  Node-free runtime (segregation of build and run); everything is version-controlled including the
  design decisions (RFDs).
- **(c) Gap.** No written change-management **policy** that ties the tooling together; test evidence
  and approval are implicit in PRs rather than recorded as a checklist; no defined emergency-change
  procedure; no separation between who develops and who deploys to production (segregation of duties
  in deploy); infrastructure change (hosting config, Bao policy, FDB config) is not clearly inside the
  same gated flow as code.
- **(d) Control.** Write the change-management policy referencing the existing PR/CI/approvals flow;
  require a test + review + approval record on every production change (extend `approvals.yml`
  coverage to infra and Bao-policy changes); define emergency-change and rollback procedures;
  separate deploy authority from author where feasible.
- **(e) Evidence.** The policy; a sample of merged PRs showing review + passing CI + approval + a
  linked change ticket; the `approvals.yml` policy history; deploy logs; rollback example.

### CC9 — Risk mitigation — status: **PART/DSGN**

- **(a) Requires.** Identify, select and develop risk-mitigation activities for **business
  disruptions** (CC9.1 — incl. considering insurance / risk transfer); assess and manage risks
  from **vendors and business partners** (CC9.2).
- **(b) Provides (CC9.1).** The availability architecture is itself a disruption-mitigation: the
  static public site survives an engine outage (build-time data, stale-but-serving); FDB continuous
  backup/restore (the S3 deep-history path) is the DR substrate; strict-serializable commits and
  deterministic replay bound data-corruption risk.
- **(b) Provides (CC9.2).** Plan B already enumerates the subprocessor set (the hosting provider, Discord/GitHub/
  Google OAuth, Cloudflare Turnstile, the object store, Overte/Basis) with the data each touches —
  this is the start of a vendor register.
- **(c) Gap.** CC9.1: no tested DR runbook, no RTO/RPO targets, no BCP, insurance not considered.
  CC9.2: the subprocessor list is not a maintained **register** with risk tiers, no DPAs/contracts
  on file, no review of each vendor's own SOC 2 / security posture, no recurring vendor review.
- **(d) Control.** Turn the subprocessor list into a maintained vendor register with risk tier, data
  touched, contract/DPA link and each vendor's attestation; set a vendor-review cadence; set RTO/RPO
  and write + test the DR runbook (CC9.1 overlaps A1.2/A1.3); consider cyber-insurance.
- **(e) Evidence.** The vendor register; collected vendor SOC 2 reports/DPAs; vendor-review records;
  the DR test report with achieved RTO/RPO; insurance policy if obtained.

---

## 4. CC6 deep dive — logical access (the core of this security-core design)

CC6 is where this architecture is most deliberately built, so it gets a row per sub-criterion. The
unifying idea: **least privilege by construction** (per-customer-scoped, TTL'd capabilities checked
by a machine-verified oracle inside a strict-serializable commit), **separation by exposure** (the
public portal vs the VPN/SSO-gated console whose code never ships to public servers), and **a mature
crypto/auth core** (OpenBao Transit + PKI + OIDC/TOTP) rather than anything hand-rolled.

| Sub | Requires (paraphrase) | Architecture provides | Status | Gap → control | Evidence an auditor wants |
|-----|-----------------------|-----------------------|--------|---------------|---------------------------|
| **CC6.1** | Inventory/classify assets; restrict logical access via access-control software/architecture; encrypt data at rest; protect keys. | REBAC relations as the access-control architecture; OpenBao Transit holds keys (never leave Bao) + PKI; FDB encryption-at-rest intent; the engine depends only on the FDB-shaped `Storage` port (clean isolation). | **PART/DSGN** | FDB encryption-at-rest is asserted, not configured or verified; no asset inventory/classification. → Configure + verify FDB at-rest encryption with Bao-managed keys; produce an asset inventory with data-classification. | Encryption config + key-management procedure (Bao); asset inventory with classification; a demo that access is denied without a valid capability. |
| **CC6.2** | Register and authorize credentials before access; remove when no longer needed; review periodically. | OIDC federates identity (Discord/Google/GitHub); capabilities are TTL'd macaroons minted from a REBAC check, so grants **expire by construction**; accounts are engine relations. | **DSGN** | No joiner/mover/leaver process; no periodic access review; no deprovisioning record. → Define provisioning/deprovisioning workflow; schedule quarterly access reviews. | Access-review records (who reviewed, when, what changed); a sample provisioning + deprovisioning ticket; TTL/expiry policy for capabilities. |
| **CC6.3** | Role-based, owner-approved access; segregation of incompatible duties; periodic review of roles/rules. | REBAC `IS_MEMBER_OF` + `role_grants` + `DELEGATED_TO` (roles/delegation as relations); per-customer scopes; the **Lean-proven `check`** is the authorization oracle and the runtime is verified against it; console = broad scopes, portal = own-data scopes. | **DSGN (strong)** | Roles/rules not yet enumerated for production; no periodic role review; segregation-of-duties for staff/admin not defined. → Enumerate production roles; schedule role reviews; document SoD for ops. | The role catalog; role-review records; the Lean `check` soundness theorem as design evidence; a test showing a customer scope cannot read another customer's data. |
| **CC6.4** | Authorize/remove/review **physical** access to facilities. | No owned facilities — compute is a hosting provider; the object store is self-hosted or managed. | **DSGN (carve-out)** | Physical security is the provider's; must be carved out to the hosting provider's own SOC 2 / ISO report. → Obtain and file the hosting provider's (and any managed store's) attestation; document the carve-out. | The hosting provider's SOC 2 / ISO report on file; the carve-out statement in the system description; any staff-workstation physical policy. |
| **CC6.5** | Render data unreadable before disposing of physical assets. | Cloud/ephemeral infra; OpenBao unseal via the hosting provider's KMS means a destroyed volume is cryptographically inert; Bao Transit keys gate readability. | **DSGN** | No written media-disposal/crypto-erase procedure; depends on provider for physical media. → Document crypto-erase + key-destruction as the disposal control; inherit provider media destruction. | Data-disposal procedure; key-destruction records; provider media-destruction attestation. |
| **CC6.6** | Protect external boundaries: restrict channels, protect credentials crossing the boundary, **require additional authentication from outside**, monitored boundary defenses. | Terminator model (public-CA gateway vs private-CA pinned `fdbserver`; XDP steerer never decrypts); **MFA** via TOTP/passkeys (WebAuthn) for external access; OIDC SSO; console behind VPN/SSO/IP-allowlist; mTLS + client-cert allowlisting on the authoritative path. | **DSGN (strong) / PART** | MFA not enforced in a deployed system; no boundary monitoring / IDS / WAF; VPN/allowlist for the console not stood up. → Enforce MFA; deploy boundary monitoring/alerting; stand up the console VPN/SSO/IP-allowlist. | MFA-enforcement config + a sample challenge; firewall/allowlist rules; IDS/boundary-alert config + sample events; the console network-isolation proof (unreachable from public internet). |
| **CC6.7** | Encrypt data in transit; protect removable media / endpoints. | TLS 1.3 everywhere (QUIC/HTTP-3); end-to-end to the owning `fdbserver`; intra-cluster mTLS; private-CA pinning; presigned-URL uploads over TLS. | **DSGN/PART** | TLS is designed/partly running but not verified end-to-end in production; no endpoint/removable-media policy for staff devices. → Verify TLS config (versions, ciphers, HSTS) in production; write an endpoint policy. | TLS scan/config report; cert inventory + rotation evidence (Bao PKI); endpoint policy. |
| **CC6.8** | Prevent/detect unauthorized and malicious software. | Node-free runtime (smaller attack surface); build-time-only Node; Nix-reproducible builds; BUGGIFY-gated determinism rejects non-deterministic (tampered) authority code; signed/pinned dependencies via the flake. | **DSGN/PART** | No runtime integrity monitoring, no dependency-vulnerability scanning, no endpoint anti-malware. → Add dependency/SCA scanning to CI; file-integrity/runtime monitoring on hosts; document the reproducible-build integrity story as the control. | SCA/vuln-scan reports; reproducible-build attestation; integrity-monitoring config; the pinned-flake lockfile as evidence of controlled software provenance. |

**CC6 bottom line.** The *design* is genuinely strong and auditor-legible — least privilege via
scoped capabilities, a machine-checked authorization oracle, separation by exposure, and a reused
mature crypto/auth core are all things auditors reward. **But nothing here is operating yet**, and
three things are specifically unproven: (1) the macaroon HMAC is a non-cryptographic stand-in in the
Lean spec and must become real crypto (OpenBao Transit) before it is a control; (2) FDB
encryption-at-rest is asserted, not configured and verified; (3) MFA, access reviews and boundary
monitoring exist only as intent. CC6 is where to start precisely because its design is ready to be
turned into operating, evidence-producing controls.

---

## 5. Compact controls matrix

| CC | Area | Design strength | Status | Top gap |
|----|------|-----------------|--------|---------|
| CC1 | Control environment | low | NONE/DSGN | No policies, governance, accountability artifacts |
| CC2 | Communication / information | medium | PART/DSGN | No external security comms / disclosure policy |
| CC3 | Risk assessment | medium | DSGN | No maintained risk register; no fraud consideration |
| CC4 | Monitoring of controls | medium | PART/DSGN | No control-effectiveness evaluation cadence |
| CC5 | Control activities | medium | DSGN | Controls not written as policies/procedures |
| **CC6** | **Logical & physical access** | **high** | **DSGN/PART** | **MFA/access-review/at-rest-encryption not operating; macaroon HMAC is a stand-in** |
| CC7 | System operations | medium | PART/DSGN | No IR runbook; no security alerting / vuln scanning |
| CC8 | Change management | high | PART | No written policy; infra/Bao changes not in the gated flow |
| CC9 | Risk mitigation | medium | PART/DSGN | No vendor register/DPAs; untested DR; no RTO/RPO |

Design strength = how much the architecture *already answers* the criterion if operated and
documented. Status = how close to an evidence-producing control today.

---

## 6. Availability (A1) and Confidentiality (C1) — later deltas

Scoped in this track but deferred behind Security. Flagged here, detailed later.

### Availability — A1.1–A1.3

- **A1.1 (capacity).** Monitor and manage processing capacity to meet objectives. *Have:* the
  capacity/delivery design (`docs/design/capacity-delivery.md`, commit-scaling) and OTel metrics.
  *Gap:* capacity thresholds/alerts and a written capacity plan.
- **A1.2 (backup / environmental / recovery infra).** *Have:* the headline availability win — the
  static public site survives an engine outage (build-time data), plus FDB continuous
  backup/restore to S3. *Gap:* backups must be scheduled, monitored and **restore-tested**; DR
  infrastructure documented.
- **A1.3 (recovery testing).** *Gap:* no tested DR runbook, no RTO/RPO, no SLA. This is the main
  Availability lift and overlaps CC9.1.

### Confidentiality — C1.1–C1.2

- **C1.1 (identify and protect confidential information).** *Have:* the scoped-capability
  least-privilege model + encryption in transit/at rest are the protection mechanism. *Gap:* a
  **data-classification scheme** (what is confidential, who may see it) is not written.
- **C1.2 (dispose of confidential information).** *Gap:* a **retention and deletion** policy for
  accounts and user data (overlaps CC6.5 crypto-erase). No transactional email simplifies the PII
  footprint but does not remove the need for a retention/deletion policy.

Processing Integrity is a latent bonus (strict-serializable engine + machine-checked Lean spec +
deterministic replay) but is not formally scoped here.

---

## 7. Prioritized gap backlog — the "start with security" to-do list

Ranked by **(audit impact × operating-period urgency) ÷ effort**. The ordering is driven by one
Type II fact: controls that must *run for the whole observation window* have to start **first**,
even if other work is technically easier, because the audit clock does not start until they are
operating and emitting evidence.

**Tier 0 — start the Type II clock (do these first; they need the longest operating history)**

1. **Audit logging in production (CC7.2/CC7.3, CC6).** Turn on OpenBao audit devices + the
   OTel/AppSignal security-event stream in the real production system, with tamper-evident
   retention. *Why first:* every other control's evidence is a log entry; the auditor samples across
   the whole period. Low effort, highest leverage.
2. **Access provisioning + quarterly access review (CC6.2/CC6.3).** Define joiner/mover/leaver and
   run the first access review. *Why first:* "periodic review over the period" is unfakeable
   after-the-fact; you need ≥2 cycles in a 6-month window. Low-medium effort.
3. **Change-management policy over the existing flow (CC8.1).** Write the policy that formalizes the
   PR/CI/`approvals.yml` flow and require a review+test+approval record per prod change; extend it to
   infra/Bao changes. *Why first:* changes accumulate across the whole period; the tooling already
   exists, so this is mostly documentation + record-keeping. Low effort, high impact.

**Tier 1 — core security controls (the CC6 design made real)**

4. **Make the capability crypto real (CC6.1/CC6.3).** Replace the `Macaroon.lean` stand-in HMAC with
   OpenBao Transit-backed signing; prove mint/verify end-to-end. *Why:* until this is real crypto the
   central access control is not a control. Medium effort.

   Measured cost (spike, contract-zone-backend branch `spike/bao-fdb-certs-transit`):
   - one Transit call is about 0.75 ms p50 on localhost TLS;
   - a batch of 100 operations takes 1.45 ms (66K/s), and Bao refuses batches of 800 or more items;
   - so a macaroon is verified once per grant and the grant is cached, as RFD 2288 says, never per
     request;
   - customer field encryption is batched, or uses envelope encryption with a cached data key.
5. **Enforce MFA + stand up the console isolation (CC6.6).** Deploy OIDC + TOTP/passkeys enforcement;
   put the staff/ops console behind VPN/SSO/IP-allowlist with its code off the public servers.
   Medium effort, high audit impact (CC6.6 is a headline).
6. **Configure + verify encryption at rest and in transit (CC6.1/CC6.7).** Turn on and verify FDB
   at-rest encryption with Bao-managed keys; verify TLS config end-to-end; evidence cert
   rotation via Bao PKI. Medium effort.

   Measured (same spike):
   - An FDB 8 client loads a renewed certificate only when its `TLS_CERT_REFRESH_DELAY_SECONDS` timer
     fires, never on reconnect. A renewed certificate with the default timer failed after the old one
     expired; with a 5 s timer, it reconnected.
   - Every FDB process must set that knob well below the certificate lifetime.
   - An open connection survives its certificate's expiry, so certificate lifetime limits new
     connections only.

**Tier 2 — the paper the auditor reads (policies & governance)**

7. **Baseline policy set (CC1/CC5).** Information-security policy, code of conduct,
   roles/responsibilities, acceptable-use, access-control policy. Medium effort, unblocks CC1/CC5.
8. **Risk register + annual assessment incl. fraud (CC3).** Low-medium effort.
9. **Incident-response runbook + security alerting + vuln scanning (CC7.1/7.4/7.5, CC6.8).**
   Medium effort; a tabletop incident produces the first evidence.
10. **Vendor/subprocessor register + DPAs + vendor SOC 2 collection (CC9.2).** Turn Plan B's list
    into a maintained register; collect the hosting provider's attestations (also satisfies CC6.4
    physical carve-out). Low-medium effort.

**Tier 3 — availability/confidentiality + closeout**

11. **DR runbook with RTO/RPO + restore test (CC9.1 / A1.2 / A1.3).** Medium effort.
12. **Data-classification + retention/deletion policy (C1.1/C1.2, CC6.5).** Low-medium effort.
13. **Monitoring-of-controls cadence + deficiency tracker (CC4).** Low effort; ties the program
    together.
14. **Readiness assessment with a SOC 2 auditor, then select the observation window.** Only after
    Tier 0–1 are operating.

**Sequencing note.** Tier 0 can start immediately because the mechanisms (Bao audit, OTel, CI/PRs)
already exist — it is configuration + discipline, not build. Tier 1 is the real engineering. Tiers
2–3 are mostly writing. The engine's deep build-out (Plan B Phase 0 spikes) is **not** on the SOC 2
critical path: the security-bearing controls live in OpenBao, FDB, the edge and the change pipeline,
all of which can be hardened and evidenced before the bespoke engine earns the live path.

---

## 8. Honest magnitude

Today the stack is **pre-readiness**, not compliant. The *architecture* is unusually strong for a
Security audit where it counts (CC6 least-privilege-by-construction, CC8 change discipline, a reused
mature crypto/auth core instead of anything hand-rolled, a machine-checked authorization oracle),
and that is a real head start auditors reward. But SOC 2 Type II grades **operating effectiveness
over a period**, and nothing here has an operating history, the policy/governance layer (CC1–CC5,
CC9) is largely unwritten, and three specific technical claims (capability crypto, at-rest
encryption, MFA) are intent rather than operating controls. The shortest honest path is Tier 0 of
§7 — start the audit clock on logging, access reviews and change records now, because those are the
controls you cannot backfill — then make the CC6 design real, then write the paper.

---

## Sources

Framework structure grounded against (criteria text is AICPA-licensed and paraphrased, not quoted):

- [AICPA & CIMA — 2017 Trust Services Criteria with Revised Points of Focus (2022)](https://www.aicpa-cima.com/resources/article/2017-trust-services-criteria-with-revised-points-of-focus-2022) — the authoritative source (TSP Section 100).
- [Deloitte DART — TSP Section 100, 2017 Trust Services Criteria](https://dart.deloitte.com/USDART/home/auditing/aicpa/trust-services-principles-criteria-illustrations/aicpa-trust-services-principles-criteria/trust-services-criteria/tsp-section-100-2017-trust-services)
- [SmartSuite — AICPA TSC 2017 (POF 2022) framework reference](https://www.smartsuite.com/frameworks/aicpa-tsc-2017-pof-2022) — category/criteria structure, A1 and C1 summaries.
- [Hicomply — SOC 2 Controls CC6 Logical and Physical Access](https://hicomply.com/hub/soc-2-controls-cc6-logical-and-physical-access-controls) — CC6.1–CC6.8 breakdown.
- [Teleport (goteleport.com) — SOC 2 compliance mapping](https://goteleport.com/docs/zero-trust-access/compliance-frameworks/soc2/) — CC6/CC7/CC8 points of focus mapped to technical controls.
- [ISMS.online — Logical and Physical Access Controls CC6.1](https://www.isms.online/soc-2/controls/logical-and-physical-access-controls-cc6-1-explained/)
- [Drata — SOC 2 Type 1 vs Type 2](https://drata.com/grc-central/soc-2/type-1-vs-type-2) and [Secureframe — SOC 2 Type 1 vs Type 2](https://secureframe.com/hub/soc-2/type-1-vs-type-2) — Type I vs Type II and observation-period practice.
- [KirkpatrickPrice — SOC 2 Academy: Protection Through Logical Access](https://kirkpatrickprice.com/video/soc-2-academy-protection-logical-access) — CC6 points-of-focus commentary.

Architecture grounded against (in-repo): `docs/design/the-design.md`,
`docs/design/edge-transport.md`, `docs/design/scaling-consistency.md` (REBAC contract),
`docs/RFD.md`, `docs/rfd/SERIALS.md`, and Plan B's "Compliance — SOC 2 Type II" and security-core
notes.
