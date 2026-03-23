;; Debt Consolidation Vault
;; A protocol that enables borrowers to consolidate multiple high-interest debts into a single
;; collateralized loan with structured monthly repayments, on-chain credit scoring,
;; automated payment tracking, and collateral liquidation on default.

(define-constant contract-admin tx-sender)
(define-constant ERR-UNAUTHORIZED-ACCESS (err u100))
(define-constant ERR-INVALID-PAYMENT-AMOUNT (err u101))
(define-constant ERR-LOAN-NOT-FOUND (err u102))
(define-constant ERR-INVALID-INTEREST-RATE (err u105))
(define-constant ERR-INVALID-LOAN-TERM (err u106))
(define-constant ERR-LOAN-NOT-ACTIVE (err u108))
(define-constant ERR-EARLY-SETTLEMENT-BLOCKED (err u109))
(define-constant ERR-INSUFFICIENT-COLLATERAL (err u110))

(define-constant max-annual-rate-bps u5000)
(define-constant max-loan-term-months u360)
(define-constant min-consolidation-amount u1000000)
(define-constant bps-denominator u10000)
(define-constant max-emergency-withdrawal u10000000000)
(define-constant blocks-per-month u144)
(define-constant max-source-debts u10)
(define-constant default-credit-score u500)
(define-constant min-credit-score u0)
(define-constant max-credit-score u1000)
(define-constant credit-score-reward u10)
(define-constant credit-score-penalty u20)
(define-constant liquidation-threshold-blocks u4320)
(define-constant default-credit-penalty u200)
(define-constant max-platform-fee-bps u1000)
(define-constant min-collateral-ratio u2)

(define-data-var next-loan-id uint u1)
(define-data-var is-paused bool false)
(define-data-var total-protocol-debt uint u0)
(define-data-var platform-fee-bps uint u100)

(define-map loan-registry
  uint
  {
    borrower: principal,
    principal-amount: uint,
    outstanding-balance: uint,
    interest-rate-bps: uint,
    term-months: uint,
    monthly-payment: uint,
    created-at-block: uint,
    next-payment-block: uint,
    payments-made: uint,
    status: (string-ascii 20),
    collateral-amount: uint,
    prepayment-penalty-bps: uint
  }
)

(define-map debt-sources
  { loan-id: uint, index: uint }
  {
    creditor: principal,
    principal: uint,
    interest-rate-bps: uint,
    description: (string-ascii 100)
  }
)

(define-map payment-ledger
  { loan-id: uint, sequence: uint }
  {
    total-paid: uint,
    principal-paid: uint,
    interest-paid: uint,
    paid-at-block: uint,
    balance-after: uint
  }
)

(define-map borrower-profiles
  principal
  {
    total-loans: uint,
    active-loans: uint,
    total-borrowed: uint,
    total-repaid: uint,
    credit-score: uint
  }
)

(define-read-only (is-admin)
  (is-eq tx-sender contract-admin)
)

(define-read-only (is-loan-owner (loan-id uint))
  (match (map-get? loan-registry loan-id)
    loan-data (is-eq tx-sender (get borrower loan-data))
    false
  )
)

(define-read-only (get-loan (loan-id uint))
  (map-get? loan-registry loan-id)
)

(define-read-only (get-source-debt (loan-id uint) (index uint))
  (map-get? debt-sources { loan-id: loan-id, index: index })
)

(define-read-only (get-payment (loan-id uint) (sequence uint))
  (map-get? payment-ledger { loan-id: loan-id, sequence: sequence })
)

(define-read-only (get-borrower-profile (borrower principal))
  (default-to
    { total-loans: u0, active-loans: u0, total-borrowed: u0, total-repaid: u0, credit-score: default-credit-score }
    (map-get? borrower-profiles borrower)
  )
)

(define-read-only (get-next-loan-id)
  (var-get next-loan-id)
)

(define-read-only (get-total-protocol-debt)
  (var-get total-protocol-debt)
)

(define-read-only (is-payment-overdue (loan-id uint))
  (match (map-get? loan-registry loan-id)
    loan-data (and
      (is-eq (get status loan-data) "active")
      (>= stacks-block-height (get next-payment-block loan-data)))
    false
  )
)

(define-read-only (get-remaining-payments (loan-id uint))
  (match (map-get? loan-registry loan-id)
    loan-data (- (get term-months loan-data) (get payments-made loan-data))
    u0
  )
)

(define-read-only (get-total-interest-cost (loan-id uint))
  (match (map-get? loan-registry loan-id)
    loan-data (- (* (get monthly-payment loan-data) (get term-months loan-data)) (get principal-amount loan-data))
    u0
  )
)

(define-private (calculate-monthly-payment (principal uint) (annual-rate-bps uint) (term-months uint))
  (let (
    (monthly-rate (/ annual-rate-bps (* u12 bps-denominator)))
  )
    (if (is-eq monthly-rate u0)
      (/ principal term-months)
      (let (
        (compound-factor (pow (+ bps-denominator monthly-rate) term-months))
      )
        (/ (* principal (* monthly-rate compound-factor))
           (- compound-factor bps-denominator))
      )
    )
  )
)

(define-private (calculate-interest-due (balance uint) (annual-rate-bps uint))
  (/ (* balance annual-rate-bps) (* u12 bps-denominator))
)

(define-private (calculate-prepayment-penalty (remaining-balance uint) (penalty-rate-bps uint))
  (/ (* remaining-balance penalty-rate-bps) bps-denominator)
)

(define-private (update-credit-score (borrower principal) (on-time bool))
  (let (
    (profile (get-borrower-profile borrower))
    (current-score (get credit-score profile))
    (new-score (if on-time
      (if (> (+ current-score credit-score-reward) max-credit-score)
        max-credit-score
        (+ current-score credit-score-reward))
      (if (< current-score credit-score-penalty)
        min-credit-score
        (- current-score credit-score-penalty))))
  )
    (map-set borrower-profiles borrower
      (merge profile { credit-score: new-score })
    )
  )
)

(define-private (get-debt-amount (debt { creditor: principal, amount: uint, interest-rate: uint, description: (string-ascii 100) }))
  (get amount debt)
)

(define-private (is-valid-debt-entry (debt { creditor: principal, amount: uint, interest-rate: uint, description: (string-ascii 100) }))
  (and
    (> (get amount debt) u0)
    (<= (get interest-rate debt) max-annual-rate-bps)
    (> (len (get description debt)) u0)
  )
)

(define-private (validate-debt-list (debts (list 10 { creditor: principal, amount: uint, interest-rate: uint, description: (string-ascii 100) })))
  (and
    (> (len debts) u0)
    (<= (len debts) max-source-debts)
    (> (fold + (map get-debt-amount debts) u0) u0)
    (is-eq (len (filter is-valid-debt-entry debts)) (len debts))
  )
)

(define-private (save-debt
  (loan-id uint)
  (debt (optional { creditor: principal, amount: uint, interest-rate: uint, description: (string-ascii 100) }))
  (index uint)
)
  (match debt
    debt-data (map-set debt-sources
      { loan-id: loan-id, index: index }
      {
        creditor: (get creditor debt-data),
        principal: (get amount debt-data),
        interest-rate-bps: (get interest-rate debt-data),
        description: (get description debt-data)
      })
    true
  )
)

(define-private (store-debt-sources
  (loan-id uint)
  (debts (list 10 { creditor: principal, amount: uint, interest-rate: uint, description: (string-ascii 100) }))
)
  (begin
    (save-debt loan-id (element-at debts u0) u0)
    (save-debt loan-id (element-at debts u1) u1)
    (save-debt loan-id (element-at debts u2) u2)
    (save-debt loan-id (element-at debts u3) u3)
    (save-debt loan-id (element-at debts u4) u4)
    (save-debt loan-id (element-at debts u5) u5)
    (save-debt loan-id (element-at debts u6) u6)
    (save-debt loan-id (element-at debts u7) u7)
    (save-debt loan-id (element-at debts u8) u8)
    (save-debt loan-id (element-at debts u9) u9)
    true
  )
)

(define-public (pause-protocol)
  (begin
    (asserts! (is-admin) ERR-UNAUTHORIZED-ACCESS)
    (var-set is-paused true)
    (ok true)
  )
)

(define-public (unpause-protocol)
  (begin
    (asserts! (is-admin) ERR-UNAUTHORIZED-ACCESS)
    (var-set is-paused false)
    (ok true)
  )
)

(define-public (set-platform-fee (new-fee-bps uint))
  (begin
    (asserts! (is-admin) ERR-UNAUTHORIZED-ACCESS)
    (asserts! (<= new-fee-bps max-platform-fee-bps) ERR-INVALID-INTEREST-RATE)
    (var-set platform-fee-bps new-fee-bps)
    (ok true)
  )
)

(define-public (open-consolidation-loan
  (total-debt-amount uint)
  (interest-rate-bps uint)
  (term-months uint)
  (collateral uint)
  (prepayment-penalty-bps uint)
  (source-debts (list 10 { creditor: principal, amount: uint, interest-rate: uint, description: (string-ascii 100) }))
)
  (let (
    (loan-id (var-get next-loan-id))
    (platform-fee (/ (* total-debt-amount (var-get platform-fee-bps)) bps-denominator))
    (borrower-profile (get-borrower-profile tx-sender))
  )
    (asserts! (not (var-get is-paused)) ERR-UNAUTHORIZED-ACCESS)
    (asserts! (>= total-debt-amount min-consolidation-amount) ERR-INVALID-PAYMENT-AMOUNT)
    (asserts! (<= interest-rate-bps max-annual-rate-bps) ERR-INVALID-INTEREST-RATE)
    (asserts! (and (> term-months u0) (<= term-months max-loan-term-months)) ERR-INVALID-LOAN-TERM)
    (asserts! (<= prepayment-penalty-bps max-platform-fee-bps) ERR-INVALID-INTEREST-RATE)
    (asserts! (>= collateral (/ total-debt-amount min-collateral-ratio)) ERR-INSUFFICIENT-COLLATERAL)
    (asserts! (validate-debt-list source-debts) ERR-INVALID-PAYMENT-AMOUNT)
    (let (
      (monthly-payment (calculate-monthly-payment total-debt-amount interest-rate-bps term-months))
    )
      (try! (stx-transfer? collateral tx-sender (as-contract tx-sender)))
      (try! (stx-transfer? platform-fee tx-sender contract-admin))
      (map-set loan-registry loan-id
        {
          borrower: tx-sender,
          principal-amount: total-debt-amount,
          outstanding-balance: total-debt-amount,
          interest-rate-bps: interest-rate-bps,
          term-months: term-months,
          monthly-payment: monthly-payment,
          created-at-block: stacks-block-height,
          next-payment-block: (+ stacks-block-height blocks-per-month),
          payments-made: u0,
          status: "active",
          collateral-amount: collateral,
          prepayment-penalty-bps: prepayment-penalty-bps
        }
      )
      (store-debt-sources loan-id source-debts)
      (map-set borrower-profiles tx-sender
        {
          total-loans: (+ (get total-loans borrower-profile) u1),
          active-loans: (+ (get active-loans borrower-profile) u1),
          total-borrowed: (+ (get total-borrowed borrower-profile) total-debt-amount),
          total-repaid: (get total-repaid borrower-profile),
          credit-score: (get credit-score borrower-profile)
        }
      )
      (var-set next-loan-id (+ loan-id u1))
      (var-set total-protocol-debt (+ (var-get total-protocol-debt) total-debt-amount))
      (ok loan-id)
    )
  )
)

(define-public (make-payment (loan-id uint) (payment-amount uint))
  (let (
    (loan (unwrap! (map-get? loan-registry loan-id) ERR-LOAN-NOT-FOUND))
    (balance (get outstanding-balance loan))
    (interest-due (calculate-interest-due balance (get interest-rate-bps loan)))
    (principal-paid (if (> payment-amount interest-due)
      (- payment-amount interest-due)
      u0))
    (new-balance (if (>= principal-paid balance)
      u0
      (- balance principal-paid)))
    (sequence (+ (get payments-made loan) u1))
    (paid-on-time (<= stacks-block-height (get next-payment-block loan)))
  )
    (asserts! (is-loan-owner loan-id) ERR-UNAUTHORIZED-ACCESS)
    (asserts! (is-eq (get status loan) "active") ERR-LOAN-NOT-ACTIVE)
    (asserts! (> payment-amount u0) ERR-INVALID-PAYMENT-AMOUNT)
    (asserts! (>= payment-amount (get monthly-payment loan)) ERR-INVALID-PAYMENT-AMOUNT)
    (try! (stx-transfer? payment-amount tx-sender (as-contract tx-sender)))
    (map-set payment-ledger
      { loan-id: loan-id, sequence: sequence }
      {
        total-paid: payment-amount,
        principal-paid: principal-paid,
        interest-paid: interest-due,
        paid-at-block: stacks-block-height,
        balance-after: new-balance
      }
    )
    (map-set loan-registry loan-id
      (merge loan {
        outstanding-balance: new-balance,
        payments-made: sequence,
        next-payment-block: (+ stacks-block-height blocks-per-month),
        status: (if (is-eq new-balance u0) "paid" "active")
      })
    )
    (update-credit-score (get borrower loan) paid-on-time)
    (let (
      (profile (get-borrower-profile (get borrower loan)))
    )
      (map-set borrower-profiles (get borrower loan)
        (merge profile {
          total-repaid: (+ (get total-repaid profile) payment-amount),
          active-loans: (if (is-eq new-balance u0)
            (- (get active-loans profile) u1)
            (get active-loans profile))
        })
      )
    )
    (if (is-eq new-balance u0)
      (try! (as-contract (stx-transfer? (get collateral-amount loan) tx-sender (get borrower loan))))
      true
    )
    (ok {
      remaining-balance: new-balance,
      principal-paid: principal-paid,
      interest-paid: interest-due,
      next-payment-due: (+ stacks-block-height blocks-per-month)
    })
  )
)

(define-public (settle-early (loan-id uint))
  (let (
    (loan (unwrap! (map-get? loan-registry loan-id) ERR-LOAN-NOT-FOUND))
    (remaining-balance (get outstanding-balance loan))
    (penalty (calculate-prepayment-penalty remaining-balance (get prepayment-penalty-bps loan)))
    (settlement-total (+ remaining-balance penalty))
  )
    (asserts! (is-loan-owner loan-id) ERR-UNAUTHORIZED-ACCESS)
    (asserts! (is-eq (get status loan) "active") ERR-LOAN-NOT-ACTIVE)
    (asserts! (> (get payments-made loan) u0) ERR-EARLY-SETTLEMENT-BLOCKED)
    (try! (stx-transfer? settlement-total tx-sender (as-contract tx-sender)))
    (map-set loan-registry loan-id
      (merge loan { outstanding-balance: u0, status: "paid" })
    )
    (try! (as-contract (stx-transfer? (get collateral-amount loan) tx-sender (get borrower loan))))
    (let (
      (profile (get-borrower-profile (get borrower loan)))
    )
      (map-set borrower-profiles (get borrower loan)
        (merge profile {
          total-repaid: (+ (get total-repaid profile) settlement-total),
          active-loans: (- (get active-loans profile) u1)
        })
      )
    )
    (ok {
      balance-cleared: remaining-balance,
      penalty-paid: penalty,
      total-paid: settlement-total
    })
  )
)

(define-public (liquidate-collateral (loan-id uint))
  (let (
    (loan (unwrap! (map-get? loan-registry loan-id) ERR-LOAN-NOT-FOUND))
    (blocks-overdue (- stacks-block-height (get next-payment-block loan)))
  )
    (asserts! (is-admin) ERR-UNAUTHORIZED-ACCESS)
    (asserts! (is-eq (get status loan) "active") ERR-LOAN-NOT-ACTIVE)
    (asserts! (> blocks-overdue liquidation-threshold-blocks) ERR-UNAUTHORIZED-ACCESS)
    (map-set loan-registry loan-id
      (merge loan { status: "defaulted" })
    )
    (try! (as-contract (stx-transfer? (get collateral-amount loan) tx-sender contract-admin)))
    (let (
      (profile (get-borrower-profile (get borrower loan)))
    )
      (map-set borrower-profiles (get borrower loan)
        (merge profile {
          active-loans: (- (get active-loans profile) u1),
          credit-score: (if (> (get credit-score profile) default-credit-penalty)
            (- (get credit-score profile) default-credit-penalty)
            min-credit-score)
        })
      )
    )
    (ok true)
  )
)

(define-public (emergency-withdraw (amount uint))
  (begin
    (asserts! (is-admin) ERR-UNAUTHORIZED-ACCESS)
    (asserts! (<= amount max-emergency-withdrawal) ERR-INVALID-PAYMENT-AMOUNT)
    (asserts! (> amount u0) ERR-INVALID-PAYMENT-AMOUNT)
    (try! (as-contract (stx-transfer? amount tx-sender contract-admin)))
    (ok true)
  )
)