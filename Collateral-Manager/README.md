# Debt Consolidation Vault

A Clarity smart contract on the Stacks blockchain that enables borrowers to consolidate multiple high-interest debts into a single collateralized loan. The protocol supports structured monthly repayments, on-chain credit scoring, automated payment tracking, and collateral liquidation upon default.

---

## Overview

The Debt Consolidation Vault allows a borrower to register multiple source debts under one consolidated loan record. The borrower deposits collateral, pays a platform fee at origination, and services the loan through scheduled monthly payments. The protocol tracks each payment on-chain, adjusts an in-protocol credit score per borrower, and releases collateral upon full repayment. If a loan becomes sufficiently overdue, the contract admin may liquidate the collateral and mark the loan as defaulted.

---

## Features

- Consolidation of up to 10 source debts into a single loan
- Fixed monthly payment schedule with configurable interest rate and term
- On-chain credit scoring that rewards on-time payments and penalises late or missed payments
- Prepayment support with configurable penalty rate
- Collateral lockup with automatic release on full repayment
- Collateral liquidation by admin after a defined overdue threshold
- Borrower profile tracking across all loans
- Protocol pause/unpause mechanism
- Configurable platform fee taken at loan origination
- Emergency withdrawal function for the contract admin

---

## Constants

| Constant | Value | Description |
|---|---|---|
| `max-annual-rate-bps` | 5000 | Maximum annual interest rate in basis points (50%) |
| `max-loan-term-months` | 360 | Maximum loan term in months (30 years) |
| `min-consolidation-amount` | 1,000,000 | Minimum total debt amount in microSTX |
| `bps-denominator` | 10,000 | Basis point denominator |
| `max-emergency-withdrawal` | 10,000,000,000 | Cap on a single emergency withdrawal |
| `blocks-per-month` | 144 | Approximate Stacks blocks per month |
| `max-source-debts` | 10 | Maximum number of source debts per loan |
| `default-credit-score` | 500 | Starting credit score for new borrowers |
| `min-credit-score` | 0 | Floor for credit score |
| `max-credit-score` | 1000 | Ceiling for credit score |
| `credit-score-reward` | 10 | Credit score increment for on-time payment |
| `credit-score-penalty` | 20 | Credit score decrement for late payment |
| `liquidation-threshold-blocks` | 4320 | Blocks overdue before liquidation is permitted |
| `default-credit-penalty` | 200 | Credit score decrement applied on default |
| `max-platform-fee-bps` | 1000 | Maximum platform fee in basis points (10%) |
| `min-collateral-ratio` | 2 | Minimum collateral-to-principal ratio (2x) |

---

## Data Structures

### `loan-registry` (map: `uint` -> loan record)

Stores the full state of each consolidation loan.

| Field | Type | Description |
|---|---|---|
| `borrower` | `principal` | Address of the borrower |
| `principal-amount` | `uint` | Original consolidated debt amount |
| `outstanding-balance` | `uint` | Remaining unpaid principal |
| `interest-rate-bps` | `uint` | Annual interest rate in basis points |
| `term-months` | `uint` | Total loan term in months |
| `monthly-payment` | `uint` | Computed fixed monthly payment amount |
| `created-at-block` | `uint` | Block height at loan creation |
| `next-payment-block` | `uint` | Block height when next payment is due |
| `payments-made` | `uint` | Count of payments completed |
| `status` | `string-ascii 20` | Loan status: `active`, `paid`, or `defaulted` |
| `collateral-amount` | `uint` | STX locked as collateral |
| `prepayment-penalty-bps` | `uint` | Penalty rate for early settlement |

### `debt-sources` (map: `{ loan-id, index }` -> debt record)

Stores each individual source debt associated with a loan.

| Field | Type | Description |
|---|---|---|
| `creditor` | `principal` | Address of the original creditor |
| `principal` | `uint` | Amount owed to this creditor |
| `interest-rate-bps` | `uint` | Interest rate on this source debt |
| `description` | `string-ascii 100` | Human-readable description of the debt |

### `payment-ledger` (map: `{ loan-id, sequence }` -> payment record)

Stores a record of every payment made against a loan.

| Field | Type | Description |
|---|---|---|
| `total-paid` | `uint` | Total amount transferred in this payment |
| `principal-paid` | `uint` | Portion applied to principal |
| `interest-paid` | `uint` | Portion applied to interest |
| `paid-at-block` | `uint` | Block height at time of payment |
| `balance-after` | `uint` | Outstanding balance after this payment |

### `borrower-profiles` (map: `principal` -> profile record)

Stores aggregate borrower statistics and credit score.

| Field | Type | Description |
|---|---|---|
| `total-loans` | `uint` | Total loans ever opened |
| `active-loans` | `uint` | Currently active loans |
| `total-borrowed` | `uint` | Cumulative principal borrowed |
| `total-repaid` | `uint` | Cumulative amount repaid |
| `credit-score` | `uint` | Current on-chain credit score (0–1000) |

---

## Public Functions

### `open-consolidation-loan`

Opens a new consolidation loan. The borrower transfers collateral and a platform fee at origination.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `total-debt-amount` | `uint` | Total consolidated debt in microSTX |
| `interest-rate-bps` | `uint` | Annual interest rate in basis points |
| `term-months` | `uint` | Loan duration in months |
| `collateral` | `uint` | STX amount to lock as collateral |
| `prepayment-penalty-bps` | `uint` | Penalty rate for early settlement |
| `source-debts` | `list 10 { creditor, amount, interest-rate, description }` | List of source debts being consolidated |

**Returns** `(ok uint)` — the new loan ID.

**Validations**
- Protocol must not be paused
- `total-debt-amount` must meet `min-consolidation-amount`
- `interest-rate-bps` must not exceed `max-annual-rate-bps`
- `term-months` must be between 1 and `max-loan-term-months`
- `collateral` must be at least `total-debt-amount / min-collateral-ratio`
- `source-debts` list must be non-empty, valid, and contain at most 10 entries

---

### `make-payment`

Submits a monthly payment against an active loan. Calculates the interest-due portion and applies the remainder to principal. Releases collateral automatically when the balance reaches zero.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `loan-id` | `uint` | Target loan ID |
| `payment-amount` | `uint` | Amount being paid in microSTX |

**Returns** `(ok { remaining-balance, principal-paid, interest-paid, next-payment-due })`

**Validations**
- Caller must be the loan owner
- Loan must be `active`
- `payment-amount` must be at least the computed `monthly-payment`

---

### `settle-early`

Pays off the remaining balance before the end of the loan term. Applies a prepayment penalty if configured. At least one prior payment must have been made before early settlement is permitted.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `loan-id` | `uint` | Target loan ID |

**Returns** `(ok { balance-cleared, penalty-paid, total-paid })`

---

### `liquidate-collateral`

Admin-only. Transfers the borrower's locked collateral to the contract admin and marks the loan as `defaulted`. Callable only after the loan has been overdue for more than `liquidation-threshold-blocks` blocks.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `loan-id` | `uint` | Target loan ID |

**Returns** `(ok true)`

---

### `set-platform-fee`

Admin-only. Updates the platform fee charged at loan origination.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `new-fee-bps` | `uint` | New fee in basis points (max 1000) |

**Returns** `(ok true)`

---

### `pause-protocol`

Admin-only. Prevents new loans from being opened. Existing loans are unaffected.

**Returns** `(ok true)`

---

### `unpause-protocol`

Admin-only. Re-enables loan origination.

**Returns** `(ok true)`

---

### `emergency-withdraw`

Admin-only. Withdraws a specified amount from the contract balance. Capped at `max-emergency-withdrawal` per call.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `amount` | `uint` | Amount to withdraw in microSTX |

**Returns** `(ok true)`

---

## Read-Only Functions

| Function | Description |
|---|---|
| `get-loan (loan-id)` | Returns the full loan record for a given ID |
| `get-source-debt (loan-id index)` | Returns a specific source debt entry |
| `get-payment (loan-id sequence)` | Returns a specific payment record |
| `get-borrower-profile (borrower)` | Returns the borrower's profile, defaulting to initial values if not found |
| `get-next-loan-id` | Returns the next loan ID to be assigned |
| `get-total-protocol-debt` | Returns the cumulative protocol debt across all loans |
| `is-payment-overdue (loan-id)` | Returns `true` if the loan's next payment block has passed |
| `get-remaining-payments (loan-id)` | Returns the number of payments remaining on a loan |
| `get-total-interest-cost (loan-id)` | Returns the total interest cost over the full loan term |
| `is-admin` | Returns `true` if the caller is the contract admin |
| `is-loan-owner (loan-id)` | Returns `true` if the caller is the borrower on the given loan |

---

## Credit Scoring

Every borrower has an on-chain credit score initialised at `500` and bounded between `0` and `1000`.

- A payment made on or before `next-payment-block` increments the score by `10`.
- A payment made after `next-payment-block` decrements the score by `20`.
- A default event (via `liquidate-collateral`) decrements the score by `200`.

---

## Error Codes

| Constant | Code | Condition |
|---|---|---|
| `ERR-UNAUTHORIZED-ACCESS` | u100 | Caller is not authorised, or protocol is paused |
| `ERR-INVALID-PAYMENT-AMOUNT` | u101 | Payment amount is zero, below minimum, or debt list is invalid |
| `ERR-LOAN-NOT-FOUND` | u102 | No loan exists for the given ID |
| `ERR-INVALID-INTEREST-RATE` | u105 | Interest rate or fee exceeds the allowed maximum |
| `ERR-INVALID-LOAN-TERM` | u106 | Loan term is zero or exceeds the maximum |
| `ERR-LOAN-NOT-ACTIVE` | u108 | Operation requires an active loan |
| `ERR-EARLY-SETTLEMENT-BLOCKED` | u109 | Early settlement attempted before any payment has been made |
| `ERR-INSUFFICIENT-COLLATERAL` | u110 | Collateral does not meet the minimum 2x ratio |

---

## Monthly Payment Formula

The fixed monthly payment is computed using a standard amortisation formula:

```
monthly_rate = annual_rate_bps / (12 * 10000)

payment = principal * (monthly_rate * (1 + monthly_rate)^term)
          / ((1 + monthly_rate)^term - 1)
```

If the interest rate is zero, the payment is computed as `principal / term-months`.

---

## Loan Lifecycle

```
open-consolidation-loan
        |
        v
    [active]
        |
   make-payment (monthly)
        |
   balance == 0 ---------> [paid] + collateral returned to borrower
        |
   overdue > liquidation-threshold-blocks
        |
   liquidate-collateral --> [defaulted] + collateral transferred to admin
```

---