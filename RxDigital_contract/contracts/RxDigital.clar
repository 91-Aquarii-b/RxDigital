;; RxDigital - Synthetic Asset Contract for Digital Therapeutics Sector Exposure
;; A protocol enabling users to gain synthetic exposure to the digital therapeutics
;; sector by minting, trading, and redeeming synthetic tokens backed by collateral.

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-AUTHORIZED          (err u1000))
(define-constant ERR-INVALID-AMOUNT          (err u1001))
(define-constant ERR-INSUFFICIENT-BALANCE    (err u1002))
(define-constant ERR-INSUFFICIENT-COLLATERAL (err u1003))
(define-constant ERR-POSITION-NOT-FOUND      (err u1004))
(define-constant ERR-BELOW-MIN-RATIO         (err u1005))
(define-constant ERR-ORACLE-STALE            (err u1006))
(define-constant ERR-PAUSED                  (err u1007))
(define-constant ERR-ALREADY-INITIALIZED     (err u1008))
(define-constant ERR-LIQUIDATION-NOT-ALLOWED (err u1009))
(define-constant ERR-ZERO-PRICE              (err u1010))
(define-constant ERR-INVALID-RATIO           (err u1011))
(define-constant ERR-TRANSFER-FAILED         (err u1012))
(define-constant ERR-COOLDOWN-ACTIVE         (err u1013))

;; Collateral ratio thresholds (in basis points, 10000 = 100%)
;; Minimum collateral ratio to mint: 150%
(define-constant MIN-COLLATERAL-RATIO u15000)
;; Liquidation threshold: 120%
(define-constant LIQUIDATION-RATIO u12000)
;; Liquidation bonus for liquidators: 10%
(define-constant LIQUIDATION-BONUS u1000)
;; Protocol fee on minting and redemption: 0.3%
(define-constant PROTOCOL-FEE-BPS u30)
;; Basis points denominator
(define-constant BPS-DENOMINATOR u10000)
;; Max oracle staleness: ~1 hour in blocks (assuming ~10 min blocks)
(define-constant MAX-ORACLE-AGE u6)
;; Cooldown blocks between large operations
(define-constant COOLDOWN-BLOCKS u2)
;; Precision multiplier (8 decimal places)
(define-constant PRECISION u100000000)

;; ============================================================
;; DATA VARS
;; ============================================================

;; Whether the contract has been initialized
(define-data-var initialized bool false)

;; Whether the contract is paused (emergency stop)
(define-data-var paused bool false)

;; The synthetic token price in micro-STX per unit (set by oracle)
(define-data-var rxdt-price uint u0)

;; Block height at which the price was last updated
(define-data-var price-last-updated uint u0)

;; Total synthetic tokens (rxDT) minted
(define-data-var total-supply uint u0)

;; Total collateral (in micro-STX) locked in the protocol
(define-data-var total-collateral uint u0)

;; Accumulated protocol fees (in micro-STX)
(define-data-var protocol-fees uint u0)

;; Address authorized to update the oracle price
(define-data-var oracle-address principal CONTRACT-OWNER)

;; Address of the fee recipient
(define-data-var fee-recipient principal CONTRACT-OWNER)

;; Minimum collateral amount to open a position (in micro-STX)
(define-data-var min-collateral uint u1000000)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; Synthetic token balances (rxDT)
(define-map balances principal uint)

;; Allowances for delegated transfers
(define-map allowances
  { owner: principal, spender: principal }
  uint)

;; Collateral positions per user
(define-map positions
  principal
  {
    collateral: uint,   ;; micro-STX locked
    minted: uint,       ;; rxDT tokens minted
    last-action: uint   ;; block height of last action
  })

;; Liquidation history (liquidator -> total liquidated value seized)
(define-map liquidator-stats principal uint)

;; Whitelisted operators allowed to act on behalf of users
(define-map approved-operators
  { owner: principal, operator: principal }
  bool)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (is-owner)
  (is-eq tx-sender CONTRACT-OWNER))

(define-private (is-not-paused)
  (not (var-get paused)))

(define-private (get-balance-of (user principal))
  (default-to u0 (map-get? balances user)))

(define-private (get-allowance-of (owner principal) (spender principal))
  (default-to u0 (map-get? allowances { owner: owner, spender: spender })))

(define-private (get-position-of (user principal))
  (default-to
    { collateral: u0, minted: u0, last-action: u0 }
    (map-get? positions user)))

;; Calculate the collateral ratio in basis points for a position.
;; ratio = (collateral * price * BPS-DENOMINATOR) / (minted * PRECISION)
(define-private (calc-collateral-ratio (collateral uint) (minted uint) (price uint))
  (if (is-eq minted u0)
    u99999999 ;; Effectively infinite ratio if nothing is minted
    (/ (* (* collateral price) BPS-DENOMINATOR) (* minted PRECISION))))

;; Calculate protocol fee amount from a given STX value
(define-private (calc-fee (amount uint))
  (/ (* amount PROTOCOL-FEE-BPS) BPS-DENOMINATOR))

;; Calculate how many rxDT tokens correspond to a given micro-STX amount.
;; tokens = (stx-amount * PRECISION) / price
(define-private (stx-to-rxdt (stx-amount uint) (price uint))
  (if (is-eq price u0)
    u0
    (/ (* stx-amount PRECISION) price)))

;; Calculate how many micro-STX correspond to a given rxDT amount.
;; stx = (rxdt-amount * price) / PRECISION
(define-private (rxdt-to-stx (rxdt-amount uint) (price uint))
  (/ (* rxdt-amount price) PRECISION))

;; Check that oracle price is not stale
(define-private (is-price-fresh)
  (let ((age (- stacks-block-height (var-get price-last-updated))))
    (<= age MAX-ORACLE-AGE)))

;; Mint internal: add rxDT to a user's balance and increase total supply
(define-private (internal-mint (recipient principal) (amount uint))
  (let ((current-balance (get-balance-of recipient)))
    (map-set balances recipient (+ current-balance amount))
    (var-set total-supply (+ (var-get total-supply) amount))
    true))

;; Burn internal: remove rxDT from a user's balance and decrease total supply
(define-private (internal-burn (holder principal) (amount uint))
  (let ((current-balance (get-balance-of holder)))
    (asserts! (>= current-balance amount) false)
    (map-set balances holder (- current-balance amount))
    (var-set total-supply (- (var-get total-supply) amount))
    true))

;; Transfer rxDT internally between two accounts
(define-private (internal-transfer (sender principal) (recipient principal) (amount uint))
  (let ((sender-balance (get-balance-of sender)))
    (asserts! (>= sender-balance amount) false)
    (map-set balances sender (- sender-balance amount))
    (map-set balances recipient (+ (get-balance-of recipient) amount))
    true))

;; ============================================================
;; INITIALIZATION
;; ============================================================

;; Initialize the contract with a starting price.
;; Must be called once by the contract owner before any minting.
(define-public (initialize (starting-price uint))
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get initialized)) ERR-ALREADY-INITIALIZED)
    (asserts! (> starting-price u0) ERR-ZERO-PRICE)
    (var-set rxdt-price starting-price)
    (var-set price-last-updated stacks-block-height)
    (var-set initialized true)
    (ok true)))

;; ============================================================
;; ORACLE FUNCTIONS
;; ============================================================

;; Update the oracle price. Only callable by the designated oracle address.
(define-public (update-price (new-price uint))
  (begin
    (asserts! (is-eq tx-sender (var-get oracle-address)) ERR-NOT-AUTHORIZED)
    (asserts! (> new-price u0) ERR-ZERO-PRICE)
    (var-set rxdt-price new-price)
    (var-set price-last-updated stacks-block-height)
    (ok new-price)))

;; Set the oracle address. Only callable by the contract owner.
(define-public (set-oracle-address (new-oracle principal))
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (var-set oracle-address new-oracle)
    (ok new-oracle)))

;; ============================================================
;; POSITION MANAGEMENT
;; ============================================================

;; Open or add to a collateral position and mint rxDT tokens.
;; collateral-amount: micro-STX to lock as collateral
;; mint-amount:       rxDT tokens to mint (must maintain >= MIN-COLLATERAL-RATIO)
(define-public (mint-rxdt (collateral-amount uint) (mint-amount uint))
  (let (
    (price      (var-get rxdt-price))
    (pos        (get-position-of tx-sender))
    (old-col    (get collateral pos))
    (old-minted (get minted pos))
    (new-col    (+ old-col collateral-amount))
    (new-minted (+ old-minted mint-amount))
    (fee        (calc-fee (rxdt-to-stx mint-amount price)))
    (col-ratio  (calc-collateral-ratio new-col new-minted price))
  )
    (asserts! (is-not-paused) ERR-PAUSED)
    (asserts! (var-get initialized) ERR-ALREADY-INITIALIZED)
    (asserts! (is-price-fresh) ERR-ORACLE-STALE)
    (asserts! (> collateral-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (> mint-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (>= new-col (var-get min-collateral)) ERR-INSUFFICIENT-COLLATERAL)
    (asserts! (>= col-ratio MIN-COLLATERAL-RATIO) ERR-BELOW-MIN-RATIO)

    ;; Enforce cooldown between minting operations
    (asserts!
      (or
        (is-eq (get last-action pos) u0)
        (>= (- stacks-block-height (get last-action pos)) COOLDOWN-BLOCKS))
      ERR-COOLDOWN-ACTIVE)

    ;; Transfer STX collateral from user to this contract
    (try! (stx-transfer? collateral-amount tx-sender (as-contract tx-sender)))

    ;; Accumulate protocol fee (kept in contract, withdrawn via withdraw-fees)
    (var-set protocol-fees (+ (var-get protocol-fees) fee))

    ;; Update total collateral tracker
    (var-set total-collateral (+ (var-get total-collateral) collateral-amount))

    ;; Record updated position
    (map-set positions tx-sender
      {
        collateral:  new-col,
        minted:      new-minted,
        last-action: stacks-block-height
      })

    ;; Mint rxDT tokens to caller
    (internal-mint tx-sender mint-amount)

    (ok { minted: mint-amount, collateral: new-col, ratio: col-ratio })))

;; Add collateral to an existing position without minting new tokens.
;; Useful for improving a position's health ratio.
(define-public (add-collateral (collateral-amount uint))
  (let (
    (pos        (get-position-of tx-sender))
    (old-col    (get collateral pos))
    (old-minted (get minted pos))
    (new-col    (+ old-col collateral-amount))
  )
    (asserts! (is-not-paused) ERR-PAUSED)
    (asserts! (var-get initialized) ERR-ALREADY-INITIALIZED)
    (asserts! (> collateral-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (> old-minted u0) ERR-POSITION-NOT-FOUND)

    ;; Transfer STX collateral to contract
    (try! (stx-transfer? collateral-amount tx-sender (as-contract tx-sender)))

    ;; Update global collateral tracker
    (var-set total-collateral (+ (var-get total-collateral) collateral-amount))

    ;; Update position
    (map-set positions tx-sender
      {
        collateral:  new-col,
        minted:      old-minted,
        last-action: stacks-block-height
      })

    (ok { collateral: new-col, minted: old-minted })))

;; Burn rxDT tokens to reclaim collateral (partial or full redemption).
;; burn-amount:         how many rxDT tokens to burn
;; withdraw-collateral: how much collateral (micro-STX) to withdraw
(define-public (redeem-rxdt (burn-amount uint) (withdraw-collateral uint))
  (let (
    (price      (var-get rxdt-price))
    (pos        (get-position-of tx-sender))
    (old-col    (get collateral pos))
    (old-minted (get minted pos))
    (new-col    (- old-col withdraw-collateral))
    (new-minted (- old-minted burn-amount))
    (fee        (calc-fee withdraw-collateral))
    (net-return (- withdraw-collateral fee))
    (col-ratio  (calc-collateral-ratio new-col new-minted price))
  )
    (asserts! (is-not-paused) ERR-PAUSED)
    (asserts! (var-get initialized) ERR-ALREADY-INITIALIZED)
    (asserts! (is-price-fresh) ERR-ORACLE-STALE)
    (asserts! (> burn-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (> withdraw-collateral u0) ERR-INVALID-AMOUNT)
    (asserts! (>= old-minted burn-amount) ERR-INSUFFICIENT-BALANCE)
    (asserts! (>= old-col withdraw-collateral) ERR-INSUFFICIENT-COLLATERAL)
    (asserts! (>= (get-balance-of tx-sender) burn-amount) ERR-INSUFFICIENT-BALANCE)

    ;; If tokens remain outstanding, the new ratio must still be healthy
    (asserts!
      (or (is-eq new-minted u0) (>= col-ratio MIN-COLLATERAL-RATIO))
      ERR-BELOW-MIN-RATIO)

    ;; Enforce cooldown between redemption operations
    (asserts!
      (>= (- stacks-block-height (get last-action pos)) COOLDOWN-BLOCKS)
      ERR-COOLDOWN-ACTIVE)

    ;; Burn rxDT from caller
    (asserts! (internal-burn tx-sender burn-amount) ERR-INSUFFICIENT-BALANCE)

    ;; Accumulate protocol fee
    (var-set protocol-fees (+ (var-get protocol-fees) fee))

    ;; Update global collateral tracker
    (var-set total-collateral (- (var-get total-collateral) withdraw-collateral))

    ;; Update or close position
    (if (is-eq new-minted u0)
      (map-delete positions tx-sender)
      (map-set positions tx-sender
        {
          collateral:  new-col,
          minted:      new-minted,
          last-action: stacks-block-height
        }))

    ;; Return net STX to caller
    (try! (as-contract (stx-transfer? net-return tx-sender tx-sender)))

    (ok { burned: burn-amount, returned: net-return, fee: fee })))

;; ============================================================
;; LIQUIDATION
;; ============================================================

;; Liquidate an undercollateralized position.
;; target:      the principal whose position to liquidate
;; burn-amount: how many rxDT to burn (liquidator must hold these tokens)
;;
;; The liquidator receives seized collateral plus a bonus as incentive.
(define-public (liquidate (target principal) (burn-amount uint))
  (let (
    (price        (var-get rxdt-price))
    (pos          (get-position-of target))
    (col          (get collateral pos))
    (minted       (get minted pos))
    (col-ratio    (calc-collateral-ratio col minted price))
    ;; Collateral value equivalent to the rxDT being burned
    (col-to-seize (rxdt-to-stx burn-amount price))
    ;; Liquidation bonus reward
    (bonus        (/ (* col-to-seize LIQUIDATION-BONUS) BPS-DENOMINATOR))
    (total-seize  (+ col-to-seize bonus))
    ;; Cap seizure at available collateral
    (capped-seize (if (> total-seize col) col total-seize))
    (fee          (calc-fee capped-seize))
    (net-seize    (- capped-seize fee))
    (new-col      (- col capped-seize))
    (new-minted   (- minted burn-amount))
  )
    (asserts! (is-not-paused) ERR-PAUSED)
    (asserts! (var-get initialized) ERR-ALREADY-INITIALIZED)
    (asserts! (is-price-fresh) ERR-ORACLE-STALE)
    (asserts! (not (is-eq target tx-sender)) ERR-NOT-AUTHORIZED)
    (asserts! (> minted u0) ERR-POSITION-NOT-FOUND)
    (asserts! (> burn-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (<= burn-amount minted) ERR-INVALID-AMOUNT)
    ;; Position must be below liquidation threshold
    (asserts! (< col-ratio LIQUIDATION-RATIO) ERR-LIQUIDATION-NOT-ALLOWED)
    (asserts! (>= (get-balance-of tx-sender) burn-amount) ERR-INSUFFICIENT-BALANCE)

    ;; Burn the liquidator's rxDT tokens
    (asserts! (internal-burn tx-sender burn-amount) ERR-INSUFFICIENT-BALANCE)

    ;; Collect protocol fee from seized collateral
    (var-set protocol-fees (+ (var-get protocol-fees) fee))

    ;; Update global collateral tracker
    (var-set total-collateral (- (var-get total-collateral) capped-seize))

    ;; Update or close the liquidated position
    (if (is-eq new-minted u0)
      (map-delete positions target)
      (map-set positions target
        {
          collateral:  new-col,
          minted:      new-minted,
          last-action: stacks-block-height
        }))

    ;; Track liquidator performance
    (map-set liquidator-stats tx-sender
      (+ (default-to u0 (map-get? liquidator-stats tx-sender)) net-seize))

    ;; Send seized collateral (minus fee) to the liquidator
    (try! (as-contract (stx-transfer? net-seize tx-sender tx-sender)))

    (ok {
      seized:    capped-seize,
      net-seize: net-seize,
      fee:       fee,
      burned:    burn-amount
    })))

;; ============================================================
;; TOKEN TRANSFER FUNCTIONS
;; ============================================================

;; Transfer rxDT tokens to another user
(define-public (transfer (amount uint) (sender principal) (recipient principal))
  (begin
    (asserts! (is-not-paused) ERR-PAUSED)
    (asserts! (is-eq tx-sender sender) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (not (is-eq sender recipient)) ERR-INVALID-AMOUNT)
    (asserts! (internal-transfer sender recipient amount) ERR-INSUFFICIENT-BALANCE)
    (ok true)))

;; Transfer rxDT on behalf of the token owner using an approved allowance
(define-public (transfer-from (amount uint) (owner principal) (recipient principal))
  (let ((allowance (get-allowance-of owner tx-sender)))
    (asserts! (is-not-paused) ERR-PAUSED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (>= allowance amount) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq owner recipient)) ERR-INVALID-AMOUNT)
    (asserts! (internal-transfer owner recipient amount) ERR-INSUFFICIENT-BALANCE)
    (map-set allowances { owner: owner, spender: tx-sender }
      (- allowance amount))
    (ok true)))

;; Approve a spender to transfer up to a given amount of rxDT on your behalf
(define-public (approve (spender principal) (amount uint))
  (begin
    (asserts! (not (is-eq tx-sender spender)) ERR-INVALID-AMOUNT)
    (map-set allowances { owner: tx-sender, spender: spender } amount)
    (ok true)))

;; Revoke all allowance from a spender
(define-public (revoke-approval (spender principal))
  (begin
    (map-set allowances { owner: tx-sender, spender: spender } u0)
    (ok true)))

;; Grant or revoke operator rights to act on the caller's behalf
(define-public (set-operator (operator principal) (approved bool))
  (begin
    (asserts! (not (is-eq tx-sender operator)) ERR-NOT-AUTHORIZED)
    (map-set approved-operators { owner: tx-sender, operator: operator } approved)
    (ok approved)))

;; ============================================================
;; ADMIN FUNCTIONS
;; ============================================================

;; Pause or unpause all user-facing operations (owner only)
(define-public (set-paused (pause bool))
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (var-set paused pause)
    (ok pause)))

;; Update the fee recipient address (owner only)
(define-public (set-fee-recipient (new-recipient principal))
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (var-set fee-recipient new-recipient)
    (ok new-recipient)))

;; Update the minimum collateral required to open a position (owner only)
(define-public (set-min-collateral (amount uint))
  (begin
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (var-set min-collateral amount)
    (ok amount)))

;; Withdraw accumulated protocol fees to the designated fee recipient (owner only)
(define-public (withdraw-fees)
  (let (
    (fees      (var-get protocol-fees))
    (recipient (var-get fee-recipient))
  )
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (asserts! (> fees u0) ERR-INVALID-AMOUNT)
    (var-set protocol-fees u0)
    (try! (as-contract (stx-transfer? fees tx-sender recipient)))
    (ok fees)))

;; Emergency drain: withdraw all STX to a specified address.
;; Only callable by owner when the contract is paused.
;; Intended for critical failure scenarios only.
(define-public (emergency-withdraw (recipient principal))
  (let ((balance (stx-get-balance (as-contract tx-sender))))
    (asserts! (is-owner) ERR-NOT-AUTHORIZED)
    (asserts! (var-get paused) ERR-PAUSED)
    (asserts! (> balance u0) ERR-INVALID-AMOUNT)
    (try! (as-contract (stx-transfer? balance tx-sender recipient)))
    (ok balance)))

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

;; Get rxDT token balance of a user
(define-read-only (get-balance (user principal))
  (ok (get-balance-of user)))

;; Get total supply of rxDT tokens currently in circulation
(define-read-only (get-total-supply)
  (ok (var-get total-supply)))

;; Get the current oracle price (micro-STX per rxDT unit)
(define-read-only (get-price)
  (ok (var-get rxdt-price)))

;; Get the age of the current oracle price in blocks
(define-read-only (get-price-age)
  (ok (- stacks-block-height (var-get price-last-updated))))

;; Check whether the current oracle price is within the freshness window
(define-read-only (check-price-fresh)
  (ok (is-price-fresh)))

;; Get a user's collateral position details
(define-read-only (get-position (user principal))
  (ok (get-position-of user)))

;; Get the current collateral ratio of a user's position (in basis points)
(define-read-only (get-collateral-ratio (user principal))
  (let (
    (pos    (get-position-of user))
    (col    (get collateral pos))
    (minted (get minted pos))
    (price  (var-get rxdt-price))
  )
    (ok (calc-collateral-ratio col minted price))))

;; Check if a given position is currently eligible for liquidation
(define-read-only (is-liquidatable (user principal))
  (let (
    (pos    (get-position-of user))
    (col    (get collateral pos))
    (minted (get minted pos))
    (price  (var-get rxdt-price))
    (ratio  (calc-collateral-ratio col minted price))
  )
    (ok (and (> minted u0) (< ratio LIQUIDATION-RATIO)))))

;; Get total collateral (micro-STX) locked across all positions
(define-read-only (get-total-collateral)
  (ok (var-get total-collateral)))

;; Get accumulated but unwithdrawm protocol fees
(define-read-only (get-protocol-fees)
  (ok (var-get protocol-fees)))

;; Get the spend allowance a spender has over an owner's rxDT tokens
(define-read-only (get-allowance (owner principal) (spender principal))
  (ok (get-allowance-of owner spender)))

;; Check if an operator is approved to act on behalf of an owner
(define-read-only (is-approved-operator (owner principal) (operator principal))
  (ok (default-to false (map-get? approved-operators { owner: owner, operator: operator }))))

;; Get the total collateral value seized by a given liquidator
(define-read-only (get-liquidator-stats (liquidator principal))
  (ok (default-to u0 (map-get? liquidator-stats liquidator))))

;; Get a summary of all protocol configuration parameters
(define-read-only (get-config)
  (ok {
    paused:               (var-get paused),
    initialized:          (var-get initialized),
    min-collateral-ratio: MIN-COLLATERAL-RATIO,
    liquidation-ratio:    LIQUIDATION-RATIO,
    liquidation-bonus:    LIQUIDATION-BONUS,
    protocol-fee-bps:     PROTOCOL-FEE-BPS,
    max-oracle-age:       MAX-ORACLE-AGE,
    min-collateral:       (var-get min-collateral),
    oracle-address:       (var-get oracle-address),
    fee-recipient:        (var-get fee-recipient)
  }))

;; Get a snapshot of current protocol-wide statistics
(define-read-only (get-stats)
  (ok {
    total-supply:     (var-get total-supply),
    total-collateral: (var-get total-collateral),
    protocol-fees:    (var-get protocol-fees),
    current-price:    (var-get rxdt-price),
    price-age-blocks: (- stacks-block-height (var-get price-last-updated))
  }))

;; Estimate the maximum rxDT that can be minted for a given STX collateral amount
;; at exactly the minimum collateral ratio.
;; max-rxdt = (collateral * price * BPS-DENOMINATOR) / (MIN-COLLATERAL-RATIO * PRECISION)
(define-read-only (estimate-mint (collateral-amount uint))
  (let (
    (price        (var-get rxdt-price))
    (max-mintable (/ (* (* collateral-amount price) BPS-DENOMINATOR)
                     (* MIN-COLLATERAL-RATIO PRECISION)))
  )
    (ok { max-mintable: max-mintable, price: price })))

;; Estimate the minimum STX collateral needed to mint a given rxDT amount
;; at exactly the minimum collateral ratio.
;; min-col = (rxdt-amount * price * MIN-COLLATERAL-RATIO) / (BPS-DENOMINATOR * PRECISION)
(define-read-only (estimate-collateral-needed (rxdt-amount uint))
  (let (
    (price   (var-get rxdt-price))
    (min-col (/ (* (* rxdt-amount price) MIN-COLLATERAL-RATIO)
                (* BPS-DENOMINATOR PRECISION)))
  )
    (ok { min-collateral: min-col, price: price })))
