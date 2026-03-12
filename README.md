# RxDigital

A synthetic asset protocol on Stacks that lets users gain on-chain exposure to the digital therapeutics sector. Users lock STX as collateral to mint **rxDT** — a synthetic token priced against an oracle feed — and can redeem, transfer, or be liquidated according to on-chain collateral ratio rules.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Protocol Parameters](#protocol-parameters)
- [Contract Functions](#contract-functions)
  - [Initialization](#initialization)
  - [Oracle](#oracle)
  - [Position Management](#position-management)
  - [Liquidation](#liquidation)
  - [Token Transfers](#token-transfers)
  - [Admin](#admin)
  - [Read-Only](#read-only)
- [Error Codes](#error-codes)
- [Installation](#installation)
- [Deployment](#deployment)
- [Architecture Notes](#architecture-notes)

---

## Overview

RxDigital is a Clarity smart contract deployed on the Stacks blockchain. It implements a collateralized debt position (CDP) model where STX serves as collateral and **rxDT** is the synthetic token representing exposure to the digital therapeutics sector. An authorized oracle feeds the rxDT price in micro-STX per unit. Positions that fall below the liquidation threshold can be liquidated by any participant holding sufficient rxDT tokens, who receives a bonus in return.

---

## Features

- **Collateralized minting** — Lock STX at a minimum 150% collateral ratio to mint rxDT tokens.
- **Partial and full redemption** — Burn rxDT to reclaim STX collateral at any time, subject to ratio and cooldown constraints.
- **Permissioned oracle** — A designated oracle address pushes prices on-chain; staleness is enforced at a maximum of 6 blocks (~1 hour).
- **Liquidation engine** — Positions below 120% collateral ratio are open for liquidation, with a 10% bonus paid to the liquidator.
- **Protocol fee collection** — A 0.3% fee is charged on minting value and redemption withdrawals, accumulated in-contract and withdrawn by the owner.
- **ERC-20-style token operations** — Transfer, approve, transfer-from, and operator delegation for rxDT.
- **Emergency controls** — Owner can pause all operations and drain the contract in critical failure scenarios.
- **Estimation helpers** — Read-only functions for calculating maximum mintable tokens or minimum collateral required before submitting a transaction.

---

## Protocol Parameters

| Parameter | Value | Description |
|---|---|---|
| `MIN-COLLATERAL-RATIO` | 15000 bps (150%) | Minimum ratio required to open or maintain a position |
| `LIQUIDATION-RATIO` | 12000 bps (120%) | Collateral ratio below which a position can be liquidated |
| `LIQUIDATION-BONUS` | 1000 bps (10%) | Bonus collateral awarded to liquidators |
| `PROTOCOL-FEE-BPS` | 30 bps (0.3%) | Fee taken on mint value and collateral withdrawals |
| `MAX-ORACLE-AGE` | 6 blocks | Maximum age of an oracle price update before it is considered stale |
| `COOLDOWN-BLOCKS` | 2 blocks | Minimum block gap required between successive mint or redeem operations |
| `PRECISION` | 1e8 | Fixed-point precision used in price and ratio calculations |

---

## Contract Functions

### Initialization

#### `initialize`

```
(initialize (starting-price uint)) => (response bool uint)
```

Sets the initial rxDT oracle price and marks the contract as ready for use. Must be called once by the contract owner before any minting is permitted.

| Parameter | Type | Description |
|---|---|---|
| `starting-price` | `uint` | Initial rxDT price in micro-STX per unit (must be > 0) |

---

### Oracle

#### `update-price`

```
(update-price (new-price uint)) => (response uint uint)
```

Updates the on-chain rxDT price. Only callable by the address stored in `oracle-address`.

| Parameter | Type | Description |
|---|---|---|
| `new-price` | `uint` | New rxDT price in micro-STX per unit (must be > 0) |

#### `set-oracle-address`

```
(set-oracle-address (new-oracle principal)) => (response principal uint)
```

Reassigns the address authorized to push price updates. Owner only.

| Parameter | Type | Description |
|---|---|---|
| `new-oracle` | `principal` | The new oracle principal |

---

### Position Management

#### `mint-rxdt`

```
(mint-rxdt (collateral-amount uint) (mint-amount uint)) => (response {minted: uint, collateral: uint, ratio: uint} uint)
```

Opens a new position or adds to an existing one. Transfers STX from the caller to the contract and mints the requested rxDT amount. The resulting collateral ratio must be at or above `MIN-COLLATERAL-RATIO`. A cooldown of `COOLDOWN-BLOCKS` is enforced between calls.

| Parameter | Type | Description |
|---|---|---|
| `collateral-amount` | `uint` | micro-STX to deposit as collateral |
| `mint-amount` | `uint` | rxDT tokens to mint |

#### `add-collateral`

```
(add-collateral (collateral-amount uint)) => (response {collateral: uint, minted: uint} uint)
```

Deposits additional STX collateral into an existing position without minting new tokens. Useful for improving a position's health ratio ahead of a price drop.

| Parameter | Type | Description |
|---|---|---|
| `collateral-amount` | `uint` | micro-STX to add to the existing position |

#### `redeem-rxdt`

```
(redeem-rxdt (burn-amount uint) (withdraw-collateral uint)) => (response {burned: uint, returned: uint, fee: uint} uint)
```

Burns rxDT tokens and withdraws STX collateral. If tokens remain outstanding after redemption, the remaining collateral ratio must still meet `MIN-COLLATERAL-RATIO`. A protocol fee is deducted from the withdrawn collateral. Closes the position entirely if `burn-amount` equals the full minted balance.

| Parameter | Type | Description |
|---|---|---|
| `burn-amount` | `uint` | rxDT tokens to burn |
| `withdraw-collateral` | `uint` | micro-STX to withdraw from the position |

---

### Liquidation

#### `liquidate`

```
(liquidate (target principal) (burn-amount uint)) => (response {seized: uint, net-seize: uint, fee: uint, burned: uint} uint)
```

Liquidates an undercollateralized position. The caller must hold at least `burn-amount` rxDT tokens. The caller receives the equivalent collateral value plus a 10% liquidation bonus, minus the protocol fee. Seizure is capped at the available collateral in the position. A caller cannot liquidate their own position.

| Parameter | Type | Description |
|---|---|---|
| `target` | `principal` | Owner of the position to liquidate |
| `burn-amount` | `uint` | rxDT tokens the liquidator will burn (must be <= target's minted balance) |

---

### Token Transfers

#### `transfer`

```
(transfer (amount uint) (sender principal) (recipient principal)) => (response bool uint)
```

Transfers rxDT tokens from `sender` to `recipient`. The transaction sender must equal `sender`.

| Parameter | Type | Description |
|---|---|---|
| `amount` | `uint` | Number of rxDT tokens to transfer |
| `sender` | `principal` | Token source (must equal `tx-sender`) |
| `recipient` | `principal` | Token destination |

#### `transfer-from`

```
(transfer-from (amount uint) (owner principal) (recipient principal)) => (response bool uint)
```

Transfers rxDT on behalf of `owner` using a previously approved allowance. Deducts from the spender's allowance after a successful transfer.

| Parameter | Type | Description |
|---|---|---|
| `amount` | `uint` | Number of rxDT tokens to transfer |
| `owner` | `principal` | Token owner whose balance is debited |
| `recipient` | `principal` | Token destination |

#### `approve`

```
(approve (spender principal) (amount uint)) => (response bool uint)
```

Grants `spender` the right to transfer up to `amount` rxDT on the caller's behalf.

| Parameter | Type | Description |
|---|---|---|
| `spender` | `principal` | Address being approved |
| `amount` | `uint` | Maximum transferable allowance in rxDT units |

#### `revoke-approval`

```
(revoke-approval (spender principal)) => (response bool uint)
```

Sets the allowance for `spender` to zero, effectively cancelling any prior approval.

| Parameter | Type | Description |
|---|---|---|
| `spender` | `principal` | Address whose approval is revoked |

#### `set-operator`

```
(set-operator (operator principal) (approved bool)) => (response bool uint)
```

Grants or revokes full operator rights for `operator` to act on the caller's behalf.

| Parameter | Type | Description |
|---|---|---|
| `operator` | `principal` | Address to approve or revoke as operator |
| `approved` | `bool` | `true` to grant, `false` to revoke |

---

### Admin

#### `set-paused`

```
(set-paused (pause bool)) => (response bool uint)
```

Pauses or unpauses all user-facing operations. Owner only.

| Parameter | Type | Description |
|---|---|---|
| `pause` | `bool` | `true` to pause, `false` to resume |

#### `set-fee-recipient`

```
(set-fee-recipient (new-recipient principal)) => (response principal uint)
```

Updates the address that receives withdrawn protocol fees. Owner only.

| Parameter | Type | Description |
|---|---|---|
| `new-recipient` | `principal` | New fee recipient address |

#### `set-min-collateral`

```
(set-min-collateral (amount uint)) => (response uint uint)
```

Updates the minimum STX collateral (in micro-STX) required to open a position. Owner only.

| Parameter | Type | Description |
|---|---|---|
| `amount` | `uint` | New minimum collateral in micro-STX |

#### `withdraw-fees`

```
(withdraw-fees) => (response uint uint)
```

Transfers all accumulated protocol fees to the `fee-recipient` address and resets the fee accumulator to zero. Owner only.

#### `emergency-withdraw`

```
(emergency-withdraw (recipient principal)) => (response uint uint)
```

Drains the entire STX balance of the contract to `recipient`. Only callable by the owner while the contract is paused. Intended for critical failure scenarios only.

| Parameter | Type | Description |
|---|---|---|
| `recipient` | `principal` | Address to receive all contract STX |

---

### Read-Only

| Function | Parameters | Returns | Description |
|---|---|---|---|
| `get-balance` | `user: principal` | `uint` | rxDT token balance of a given user |
| `get-total-supply` | — | `uint` | Total rxDT tokens currently in circulation |
| `get-price` | — | `uint` | Current oracle price in micro-STX per rxDT unit |
| `get-price-age` | — | `uint` | Number of blocks elapsed since the last oracle update |
| `check-price-fresh` | — | `bool` | Whether the oracle price is within the staleness window |
| `get-position` | `user: principal` | `{collateral, minted, last-action}` | Full position details for a user |
| `get-collateral-ratio` | `user: principal` | `uint` | Current collateral ratio in basis points for a user's position |
| `is-liquidatable` | `user: principal` | `bool` | Whether a position is currently eligible for liquidation |
| `get-total-collateral` | — | `uint` | Total micro-STX locked across all positions |
| `get-protocol-fees` | — | `uint` | Accumulated but unwithdrawm protocol fees |
| `get-allowance` | `owner: principal, spender: principal` | `uint` | Approved rxDT spending allowance |
| `is-approved-operator` | `owner: principal, operator: principal` | `bool` | Whether an operator is approved for an owner |
| `get-liquidator-stats` | `liquidator: principal` | `uint` | Total collateral value seized by a liquidator |
| `get-config` | — | `{...}` | Snapshot of all protocol configuration values |
| `get-stats` | — | `{...}` | Snapshot of live protocol statistics |
| `estimate-mint` | `collateral-amount: uint` | `{max-mintable, price}` | Maximum rxDT mintable at exactly the minimum collateral ratio for a given STX deposit |
| `estimate-collateral-needed` | `rxdt-amount: uint` | `{min-collateral, price}` | Minimum STX collateral required to mint a given rxDT amount at the minimum ratio |

---

## Error Codes

| Code | Constant | Meaning |
|---|---|---|
| u1000 | `ERR-NOT-AUTHORIZED` | Caller is not permitted to perform this action |
| u1001 | `ERR-INVALID-AMOUNT` | Amount is zero, negative, or otherwise invalid |
| u1002 | `ERR-INSUFFICIENT-BALANCE` | Caller does not hold enough rxDT tokens |
| u1003 | `ERR-INSUFFICIENT-COLLATERAL` | Collateral is below the required minimum |
| u1004 | `ERR-POSITION-NOT-FOUND` | No active position exists for the target principal |
| u1005 | `ERR-BELOW-MIN-RATIO` | Operation would bring the collateral ratio below 150% |
| u1006 | `ERR-ORACLE-STALE` | Oracle price has not been updated within the allowed window |
| u1007 | `ERR-PAUSED` | Contract is currently paused |
| u1008 | `ERR-ALREADY-INITIALIZED` | `initialize` has already been called |
| u1009 | `ERR-LIQUIDATION-NOT-ALLOWED` | Position is above the liquidation threshold |
| u1010 | `ERR-ZERO-PRICE` | Price must be greater than zero |
| u1011 | `ERR-INVALID-RATIO` | Collateral ratio is outside acceptable bounds |
| u1012 | `ERR-TRANSFER-FAILED` | STX transfer failed |
| u1013 | `ERR-COOLDOWN-ACTIVE` | Operation attempted before the cooldown period has elapsed |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (for test scripts)
- [Git](https://git-scm.com/)

### Steps

1. Clone the repository:

```bash
git clone https://github.com/your-org/rxdigital.git
cd rxdigital
```

2. Install Clarinet (if not already installed):

```bash
brew install clarinet
```

Or via the installer script:

```bash
curl -L https://github.com/hirosystems/clarinet/releases/latest/download/clarinet-linux-x64.tar.gz | tar xz
sudo mv clarinet /usr/local/bin
```

3. Verify the installation:

```bash
clarinet --version
```

4. Check the contract:

```bash
clarinet check
```

5. Run the test suite:

```bash
clarinet test
```

---

## Deployment

### Local Devnet

Start a local Stacks devnet and deploy the contract:

```bash
clarinet devnet start
```

In a second terminal, deploy and initialize:

```bash
clarinet console
```

Inside the console:

```clarity
(contract-call? .rxdigital initialize u1000000)
```

This sets an initial rxDT price of 1,000,000 micro-STX (1 STX).

### Testnet

1. Ensure your `Clarinet.toml` has the correct testnet deployer address and that your wallet holds testnet STX.

2. Deploy to testnet:

```bash
clarinet deployments apply --testnet
```

3. After deployment, call `initialize` with the desired starting price from the contract owner address:

```bash
stx call initialize u<starting_price> \
  --contract-address <deployer>.<contract-name> \
  --network testnet \
  --fee 2000
```

### Mainnet

1. Audit the contract thoroughly before mainnet deployment.

2. Update `Clarinet.toml` with your mainnet deployer credentials.

3. Deploy:

```bash
clarinet deployments apply --mainnet
```

4. Immediately configure the oracle address to a dedicated, secured principal:

```clarity
(contract-call? .rxdigital set-oracle-address '<oracle-principal>)
```

5. Set the fee recipient:

```clarity
(contract-call? .rxdigital set-fee-recipient '<fee-wallet-principal>)
```

6. Initialize the contract with the live starting price:

```clarity
(contract-call? .rxdigital initialize u<price>)
```

---

## Architecture Notes

**Collateral ratio formula**

The collateral ratio in basis points is:

```
ratio = (collateral * price * 10000) / (minted * PRECISION)
```

where `PRECISION` is `1e8`. A ratio of `15000` equals 150%.

**Price representation**

Oracle prices are expressed as micro-STX per rxDT unit scaled by `PRECISION` (8 decimal places). For example, a price of `1_000_000_00` (1e8) means 1 rxDT = 1 STX.

**Fee accounting**

Protocol fees are accumulated in the `protocol-fees` data variable and are never automatically distributed. The owner must call `withdraw-fees` explicitly to transfer them to the `fee-recipient`.

**Cooldown enforcement**

A 2-block cooldown is enforced per-address between `mint-rxdt` and `redeem-rxdt` operations. This limits rapid cycling exploits within a single position.

**Oracle staleness**

If `update-price` has not been called within 6 blocks of the current chain height, all price-sensitive operations (`mint-rxdt`, `redeem-rxdt`, `liquidate`) will revert with `ERR-ORACLE-STALE`.