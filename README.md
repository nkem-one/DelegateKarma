# DelegateKarma

A Clarity smart contract deployed on the Stacks blockchain that quantifies DAO governance participation depth, proposal engagement, and voting consistency per address. Each participant earns a composite karma score derived from their on-chain governance actions, rewarding consistent, high-quality participation over passive or sporadic involvement.

---

## Table of Contents

- [Overview](#overview)
- [Karma Score Model](#karma-score-model)
- [Features](#features)
- [Contract Architecture](#contract-architecture)
  - [Constants](#constants)
  - [Data Structures](#data-structures)
  - [Error Codes](#error-codes)
- [Contract Functions](#contract-functions)
  - [Administrative](#administrative)
  - [Participant Registration](#participant-registration)
  - [Delegation](#delegation)
  - [Proposal Management](#proposal-management)
  - [Voting](#voting)
  - [Read-Only Getters](#read-only-getters)
- [Installation](#installation)
- [Running Tests](#running-tests)
- [Deployment](#deployment)
- [Usage Examples](#usage-examples)
- [Security Considerations](#security-considerations)

---

## Overview

DelegateKarma is a governance reputation layer built in Clarity for the Stacks ecosystem. Rather than treating all governance participants equally, it assigns each registered address a dynamic karma score that reflects the depth and consistency of their participation. The score is recalculated on-chain using live state, making it tamper-resistant and fully transparent.

The contract manages its own proposal lifecycle, vote recording, and delegation graph, so it can operate as a standalone governance module or alongside an existing DAO framework.

---

## Karma Score Model

Karma is a composite integer score built from five weighted inputs:

| Activity | Weight |
|---|---|
| Proposal created | +500 per proposal |
| Vote cast | +100 per vote |
| Vote streak bonus | +50 per consecutive active period |
| Delegating voting power | +25 (one-time per delegation) |
| Receiving a delegation | +75 per unique delegator |
| Early vote bonus | +30 for voting in first 10% of proposal window |

### Participation Rate Multiplier

After base karma is accumulated, a participation rate multiplier is applied at read time:

- Rate = `periods-participated / max(current-period, 1)` expressed in basis points (0-10000).
- Multiplier range: **0.5x** (inactive) to **2.0x** (perfect attendance).
- Formula: `adjusted-karma = (base-karma * (5000 + (rate * 15000 / 10000))) / 10000`

### Streak Layer

A streak layer is added on top of the adjusted karma:

- `streak-layer = (current-streak * 50 * 100) / 10000`

### Streak Multiplier (Internal)

Used when computing streak bonuses on votes:

- Starts at 1.0x, increases by 0.1x per consecutive period.
- Hard capped at **10x**.

---

## Features

- **Composite karma scoring** - combines proposals, votes, streaks, and delegation into a single on-chain score.
- **Period-based streak tracking** - consecutive governance periods with at least one action increase the streak multiplier.
- **Early-vote incentive** - participants who vote in the first 10% of a proposal window earn a bonus.
- **Bidirectional delegation rewards** - both the delegator and the delegatee earn karma when a delegation is established.
- **Participation rate multiplier** - long-term consistent participants receive a score multiplier up to 2x.
- **Authorized submitter list** - up to 10 principals can be granted proposal and period-advance authority alongside the contract owner.
- **Non-transferable scores** - karma is address-bound and cannot be transferred or traded.
- **Per-period karma ledger** - total karma distributed per period is stored for off-chain analytics.
- **Snapshot read-only scoring** - `compute-karma-score` and `get-rank-metrics` return current scores without writing state.

---

## Contract Architecture

### Constants

| Constant | Value | Description |
|---|---|---|
| `WEIGHT-PROPOSAL-CREATED` | 500 | Karma awarded for creating a proposal |
| `WEIGHT-VOTE-CAST` | 100 | Karma awarded for casting a vote |
| `WEIGHT-STREAK-BONUS` | 50 | Karma per period in an active streak |
| `WEIGHT-DELEGATE-OUT` | 25 | Karma for delegating to another participant |
| `WEIGHT-DELEGATE-IN` | 75 | Karma per unique delegator received |
| `WEIGHT-EARLY-VOTE-BONUS` | 30 | Karma for voting in the first 10% of a proposal window |
| `BLOCKS-PER-PERIOD` | 144 | Approximately one day on Stacks mainnet |
| `MAX-STREAK-MULTIPLIER` | 10 | Upper bound for streak multiplier (10x) |

### Data Structures

**`participants` map** — keyed by principal, stores per-address governance state:

| Field | Type | Description |
|---|---|---|
| `registered-at-block` | uint | Block height of registration |
| `total-proposals` | uint | Lifetime proposals created |
| `total-votes` | uint | Lifetime votes cast |
| `total-karma` | uint | Accumulated raw karma |
| `current-streak` | uint | Active consecutive-period streak |
| `longest-streak` | uint | All-time longest streak |
| `last-active-period` | uint | Most recent period with activity |
| `delegate` | optional principal | Current delegatee |
| `delegator-count` | uint | Number of principals delegating to this address |
| `periods-participated` | uint | Total periods with at least one action |

**`proposals` map** — keyed by proposal ID:

| Field | Type | Description |
|---|---|---|
| `proposer` | principal | Address that created the proposal |
| `title` | string-ascii 128 | Proposal title |
| `description` | string-ascii 512 | Proposal description |
| `start-block` | uint | Block height when proposal was created |
| `end-block` | uint | Block height when voting closes |
| `period` | uint | Governance period of creation |
| `vote-count-for` | uint | Votes in favour |
| `vote-count-against` | uint | Votes against |
| `vote-count-abstain` | uint | Abstentions |
| `is-open` | bool | Whether voting is still open |
| `karma-awarded` | bool | Whether karma has been finalized |

**`votes` map** — keyed by `{voter, proposal-id}`:

| Field | Type | Description |
|---|---|---|
| `vote-option` | string-ascii 8 | `"for"`, `"against"`, or `"abstain"` |
| `voted-at-block` | uint | Block height of the vote |
| `is-early` | bool | Whether the vote fell in the early window |
| `karma-earned` | uint | Total karma awarded for this vote |

**Additional maps:**

- `delegations` — delegator principal to delegatee principal.
- `period-participation` — `{participant, period}` to bool, used for streak tracking.
- `period-karma-totals` — period number to total karma distributed in that period.

### Error Codes

| Constant | Code | Description |
|---|---|---|
| `ERR-NOT-OWNER` | u100 | Caller is not the contract owner |
| `ERR-NOT-AUTHORIZED` | u101 | Caller lacks authorization |
| `ERR-ALREADY-VOTED` | u102 | Voter has already voted on this proposal |
| `ERR-PROPOSAL-NOT-FOUND` | u103 | Proposal ID does not exist |
| `ERR-PROPOSAL-CLOSED` | u104 | Proposal is no longer open for voting |
| `ERR-INVALID-PARAM` | u105 | A parameter value is out of range or malformed |
| `ERR-SELF-DELEGATE` | u106 | A participant attempted to delegate to themselves |
| `ERR-ALREADY-REGISTERED` | u107 | Principal is already registered |
| `ERR-NOT-REGISTERED` | u108 | Principal is not registered |
| `ERR-PERIOD-NOT-CLOSED` | u109 | Not enough blocks have elapsed to advance the period |

---

## Contract Functions

### Administrative

#### `initialize`

```
(initialize (governance-tk principal)) -> (response bool uint)
```

One-time setup call that must be made by the contract owner immediately after deployment. Sets the governance token principal and anchors the period start block to the current Stacks block height. Subsequent calls will fail because `CONTRACT-OWNER` is bound at deploy time.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `governance-tk` | principal | The principal of the associated governance token contract |

**Authorization:** Contract owner only.

---

#### `add-authorized-submitter`

```
(add-authorized-submitter (submitter principal)) -> (response bool uint)
```

Adds a principal to the authorized submitters list. Authorized submitters can create proposals, close proposals, and advance the governance period. The list is capped at 10 principals.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `submitter` | principal | The principal to authorize |

**Authorization:** Contract owner only.

---

#### `advance-period`

```
(advance-period) -> (response uint uint)
```

Advances the stored current period to the period calculated from the current block height. Reverts if insufficient blocks have elapsed since the last advance. Returns the new period number on success.

**Authorization:** Contract owner or authorized submitter.

---

### Participant Registration

#### `register`

```
(register) -> (response bool uint)
```

Registers `tx-sender` as a governance participant. Initializes all karma and streak counters to zero. Registration is required before calling any other participant-facing function. Each address may only register once.

**Parameters:** None.

---

### Delegation

#### `delegate-to`

```
(delegate-to (delegatee principal)) -> (response bool uint)
```

Delegates the caller's governance weight to another registered participant. If a previous delegation exists, it is automatically removed and the old delegatee's count is decremented. Awards `WEIGHT-DELEGATE-OUT` (25) karma to the delegator and `WEIGHT-DELEGATE-IN` (75) karma to the delegatee.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `delegatee` | principal | The registered participant to delegate to |

**Constraints:** Both parties must be registered. Self-delegation is rejected.

---

#### `undelegate`

```
(undelegate) -> (response bool uint)
```

Removes the caller's existing delegation. Decrements the former delegatee's `delegator-count` and clears the `delegate` field on the caller's record. Returns `ERR-NOT-REGISTERED` if no delegation exists.

**Parameters:** None.

---

### Proposal Management

#### `create-proposal`

```
(create-proposal
  (title (string-ascii 128))
  (description (string-ascii 512))
  (duration-blocks uint)
) -> (response uint uint)
```

Creates a new governance proposal and awards `WEIGHT-PROPOSAL-CREATED` (500) karma to the proposer. Returns the new proposal ID. Also updates the proposer's streak and period-participation records.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `title` | string-ascii 128 | Short title for the proposal |
| `description` | string-ascii 512 | Detailed description of the proposal |
| `duration-blocks` | uint | Number of blocks the voting window should remain open (1 to 1440) |

**Constraints:** Caller must be registered. `duration-blocks` must be between 1 and 1440 (approximately 10 days).

---

#### `close-proposal`

```
(close-proposal (proposal-id uint)) -> (response bool uint)
```

Marks an open proposal as closed, preventing further votes. Can be called before the `end-block` is reached if an early close is needed.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `proposal-id` | uint | The ID of the proposal to close |

**Authorization:** Contract owner, authorized submitter, or the original proposer.

---

### Voting

#### `cast-vote`

```
(cast-vote (proposal-id uint) (vote-option (string-ascii 8))) -> (response uint uint)
```

Casts a vote on an open proposal. Returns the total karma earned for this vote on success. Karma is calculated as:

```
vote-karma = WEIGHT-VOTE-CAST
           + (WEIGHT-EARLY-VOTE-BONUS if early)
           + (current-streak * WEIGHT-STREAK-BONUS)
```

Each address may vote once per proposal. Voting also updates the participant's streak, period-participation flag, and lifetime vote count.

**Parameters:**

| Name | Type | Description |
|---|---|---|
| `proposal-id` | uint | The ID of the proposal to vote on |
| `vote-option` | string-ascii 8 | Must be exactly `"for"`, `"against"`, or `"abstain"` |

**Constraints:** Caller must be registered. Proposal must be open and within its voting window. Duplicate votes are rejected.

---

### Read-Only Getters

#### `get-participant`

```
(get-participant (addr principal)) -> (optional {...})
```

Returns the full participant record for an address, or `none` if not registered.

---

#### `get-proposal`

```
(get-proposal (proposal-id uint)) -> (optional {...})
```

Returns the full proposal record for a given ID, or `none` if the proposal does not exist.

---

#### `get-vote`

```
(get-vote (voter principal) (proposal-id uint)) -> (optional {...})
```

Returns the vote record for a given voter and proposal combination, or `none` if no vote was cast.

---

#### `get-delegation`

```
(get-delegation (delegator principal)) -> (optional principal)
```

Returns the delegatee for a given delegator, or `none` if no delegation is active.

---

#### `get-period-participation`

```
(get-period-participation (addr principal) (period uint)) -> bool
```

Returns `true` if the given address participated in the specified governance period, `false` otherwise.

---

#### `get-current-period-info`

```
(get-current-period-info) -> {...}
```

Returns a tuple with the current governance period context:

| Field | Description |
|---|---|
| `period` | Current computed period number |
| `start-block` | Block height when the contract was initialized |
| `current-block` | Current Stacks block height |
| `blocks-per-period` | Constant period length in blocks (144) |
| `blocks-into-period` | Blocks elapsed since the start of the current period |

---

#### `get-global-stats`

```
(get-global-stats) -> {...}
```

Returns global contract statistics:

| Field | Description |
|---|---|
| `total-proposals` | Lifetime number of proposals created |
| `total-karma-distributed` | Lifetime karma awarded across all participants |
| `current-period` | Current governance period |
| `governance-token` | Principal of the associated governance token |

---

#### `get-period-karma`

```
(get-period-karma (period uint)) -> uint
```

Returns the total karma distributed during a specific governance period.

---

#### `get-participation-rate`

```
(get-participation-rate (addr principal)) -> uint
```

Returns the participation rate for an address in basis points (0-10000), where 10000 represents 100%. Calculated as `periods-participated / max(current-period, 1) * 10000`.

---

#### `compute-karma-score`

```
(compute-karma-score (addr principal)) -> uint
```

Computes and returns the full karma score for an address as a read-only snapshot. Applies the participation rate multiplier and streak layer on top of base karma. Does not modify any state.

---

#### `karma-of`

```
(karma-of (addr principal)) -> uint
```

Convenience alias for `compute-karma-score`. Returns the current karma score for any address.

---

#### `get-rank-metrics`

```
(get-rank-metrics (addr principal)) -> (optional {...})
```

Returns a comprehensive tuple of all ranking-relevant metrics for an address in a single call. Returns `none` if the address is not registered.

| Field | Description |
|---|---|
| `addr` | The queried address |
| `karma-score` | Full computed karma score |
| `total-proposals` | Lifetime proposals created |
| `total-votes` | Lifetime votes cast |
| `current-streak` | Current active streak in periods |
| `longest-streak` | All-time longest streak |
| `participation-rate-bp` | Participation rate in basis points |
| `delegator-count` | Number of principals delegating to this address |
| `has-delegate` | Whether this address has an active delegation |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0.0 or later
- [Node.js](https://nodejs.org/) v18 or later (for Clarinet JS SDK tests)
- A Stacks wallet (for mainnet or testnet deployment)

### Clone and Set Up

```bash
git clone https://github.com/your-org/delegate-karma.git
cd delegate-karma
```

### Initialize a Clarinet Project

If you are adding this contract to a new project:

```bash
clarinet new delegate-karma
cd delegate-karma
```

Place the contract source file at:

```
contracts/delegate-karma.clar
```

Register it in `Clarinet.toml`:

```toml
[contracts.delegate-karma]
path = "contracts/delegate-karma.clar"
clarity_version = 2
epoch = "2.5"
```

### Install Dependencies

```bash
npm install
```

---

## Running Tests

Clarinet ships with a built-in test runner. Write tests in TypeScript using the Clarinet SDK under the `tests/` directory.

```bash
# Run all tests
clarinet test

# Run with coverage
clarinet test --coverage

# Check contract syntax
clarinet check
```

A minimal test session against the simnet can also be launched interactively:

```bash
clarinet console
```

Inside the console you can call contract functions directly:

```
>> (contract-call? .delegate-karma register)
>> (contract-call? .delegate-karma create-proposal "Test Proposal" "A description" u288)
>> (contract-call? .delegate-karma cast-vote u1 "for")
>> (contract-call? .delegate-karma karma-of tx-sender)
```

---

## Deployment

### Testnet Deployment

1. Configure your testnet account in `settings/Testnet.toml`:

```toml
[network]
name = "testnet"

[accounts.deployer]
mnemonic = "your-24-word-mnemonic-phrase here"
```

2. Deploy using the Clarinet CLI:

```bash
clarinet deployments generate --testnet
clarinet deployments apply --testnet
```

3. After deployment, call `initialize` with the governance token principal to anchor the contract:

```bash
stx call delegate-karma initialize \
  --arg 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM.my-governance-token' \
  --network testnet \
  --fee 2000
```

### Mainnet Deployment

1. Ensure you have sufficient STX for deployment fees.
2. Audit the contract thoroughly before proceeding.
3. Generate and review the deployment plan:

```bash
clarinet deployments generate --mainnet
```

4. Apply the deployment:

```bash
clarinet deployments apply --mainnet
```

5. Immediately call `initialize` to anchor the period start block as close to deployment as possible:

```bash
stx call delegate-karma initialize \
  --arg 'SP2C2YFP12AJZB4MABJBAJ55XECVS7E4PMMZ89YZR.my-governance-token' \
  --network mainnet \
  --fee 5000
```

6. Optionally add authorized submitters:

```bash
stx call delegate-karma add-authorized-submitter \
  --arg 'SP2C2YFP12AJZB4MABJBAJ55XECVS7E4PMMZ89YZR.governance-multisig' \
  --network mainnet \
  --fee 2000
```

---

## Usage Examples

### Register and Vote

```clarity
;; Register as a participant
(contract-call? .delegate-karma register)

;; Create a proposal (voting open for ~2 days)
(contract-call? .delegate-karma create-proposal
  "Increase treasury allocation"
  "Proposal to allocate 10% of treasury to development grants."
  u288
)

;; Vote on proposal 1
(contract-call? .delegate-karma cast-vote u1 "for")

;; Check your karma score
(contract-call? .delegate-karma karma-of tx-sender)
```

### Delegation

```clarity
;; Delegate to another participant
(contract-call? .delegate-karma delegate-to
  'SP2C2YFP12AJZB4MABJBAJ55XECVS7E4PMMZ89YZR
)

;; Remove delegation
(contract-call? .delegate-karma undelegate)
```

### Query Rank Metrics

```clarity
;; Get all ranking data for an address
(contract-call? .delegate-karma get-rank-metrics
  'SP2C2YFP12AJZB4MABJBAJ55XECVS7E4PMMZ89YZR
)

;; Get per-period karma totals
(contract-call? .delegate-karma get-period-karma u3)

;; Get current period context
(contract-call? .delegate-karma get-current-period-info)
```

---

## Security Considerations

- **Period anchoring** - `initialize` must be called immediately after deployment. Delaying this call shifts the period boundaries and may misalign streak calculations.
- **Single-vote enforcement** - the `votes` map keyed by `{voter, proposal-id}` ensures no double-voting. This is enforced at the contract level regardless of the caller.
- **Authorized submitter cap** - the submitter list is capped at 10 principals via `as-max-len?`. Attempts to exceed this limit return `ERR-INVALID-PARAM`.
- **Self-delegation** - explicitly rejected via `ERR-SELF-DELEGATE` to prevent trivial karma farming through `WEIGHT-DELEGATE-IN`.
- **Integer arithmetic** - all arithmetic uses unsigned integers. Division results are truncated toward zero. The `safe-add` helper is used throughout but does not protect against overflow in the absence of a Clarity overflow check; verify large cumulative values remain within `uint` bounds under expected participation volumes.
- **Karma is read-time computed** - `compute-karma-score` reflects state at the time of the call. Frontends should treat scores as snapshots rather than cached values.
- **Contract owner key management** - `CONTRACT-OWNER` is set to `tx-sender` at deploy time and cannot be changed. Secure the deploying wallet accordingly.