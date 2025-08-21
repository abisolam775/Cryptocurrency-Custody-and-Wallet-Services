;; Cryptocurrency Custody Core Contract
;; Manages wallet creation, asset custody, and basic operations

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-WALLET-NOT-FOUND (err u101))
(define-constant ERR-INSUFFICIENT-BALANCE (err u102))
(define-constant ERR-INVALID-AMOUNT (err u103))
(define-constant ERR-WALLET-INACTIVE (err u104))
(define-constant ERR-INVALID-STATUS (err u105))
(define-constant ERR-WALLET-EXISTS (err u106))

;; Data Variables
(define-data-var next-wallet-id uint u1)
(define-data-var total-custody-value uint u0)
(define-data-var system-fee-rate uint u100) ;; 1% = 100 basis points

;; Data Maps
(define-map wallets
  { wallet-id: uint }
  {
    owner: principal,
    custodian: principal,
    balance: uint,
    status: (string-ascii 20),
    created-at: uint,
    last-activity: uint,
    daily-limit: uint,
    monthly-limit: uint
  }
)

(define-map wallet-permissions
  { wallet-id: uint, user: principal }
  {
    can-view: bool,
    can-deposit: bool,
    can-withdraw: bool,
    can-admin: bool
  }
)

(define-map custody-fees
  { wallet-id: uint }
  {
    total-fees-paid: uint,
    last-fee-payment: uint,
    fee-rate: uint
  }
)

(define-map daily-limits
  { wallet-id: uint, day: uint }
  {
    amount-used: uint,
    transactions-count: uint
  }
)

(define-map monthly-limits
  { wallet-id: uint, month: uint }
  {
    amount-used: uint,
    transactions-count: uint
  }
)

;; Private Functions
(define-private (is-wallet-owner (wallet-id uint) (user principal))
  (match (map-get? wallets { wallet-id: wallet-id })
    wallet-data (is-eq (get owner wallet-data) user)
    false
  )
)

(define-private (is-wallet-custodian (wallet-id uint) (user principal))
  (match (map-get? wallets { wallet-id: wallet-id })
    wallet-data (is-eq (get custodian wallet-data) user)
    false
  )
)

(define-private (has-permission (wallet-id uint) (user principal) (permission (string-ascii 20)))
  (match (map-get? wallet-permissions { wallet-id: wallet-id, user: user })
    perms (if (is-eq permission "view")
            (get can-view perms)
            (if (is-eq permission "deposit")
              (get can-deposit perms)
              (if (is-eq permission "withdraw")
                (get can-withdraw perms)
                (if (is-eq permission "admin")
                  (get can-admin perms)
                  false
                )
              )
            )
          )
    false
  )
)

(define-private (is-wallet-active (wallet-id uint))
  (match (map-get? wallets { wallet-id: wallet-id })
    wallet-data (is-eq (get status wallet-data) "active")
    false
  )
)

(define-private (calculate-fee (amount uint) (fee-rate uint))
  (/ (* amount fee-rate) u10000)
)

(define-private (get-current-day)
  (/ block-height u144) ;; Approximate blocks per day
)

(define-private (get-current-month)
  (/ block-height u4320) ;; Approximate blocks per month
)

(define-private (check-daily-limit (wallet-id uint) (amount uint))
  (let (
    (current-day (get-current-day))
    (wallet-data (unwrap! (map-get? wallets { wallet-id: wallet-id }) false))
    (daily-limit (get daily-limit wallet-data))
    (current-usage (default-to { amount-used: u0, transactions-count: u0 }
                    (map-get? daily-limits { wallet-id: wallet-id, day: current-day })))
  )
    (< (+ (get amount-used current-usage) amount) daily-limit)
  )
)

(define-private (check-monthly-limit (wallet-id uint) (amount uint))
  (let (
    (current-month (get-current-month))
    (wallet-data (unwrap! (map-get? wallets { wallet-id: wallet-id }) false))
    (monthly-limit (get monthly-limit wallet-data))
    (current-usage (default-to { amount-used: u0, transactions-count: u0 }
                    (map-get? monthly-limits { wallet-id: wallet-id, month: current-month })))
  )
    (< (+ (get amount-used current-usage) amount) monthly-limit)
  )
)

(define-private (update-daily-usage (wallet-id uint) (amount uint))
  (let (
    (current-day (get-current-day))
    (current-usage (default-to { amount-used: u0, transactions-count: u0 }
                    (map-get? daily-limits { wallet-id: wallet-id, day: current-day })))
  )
    (map-set daily-limits
      { wallet-id: wallet-id, day: current-day }
      {
        amount-used: (+ (get amount-used current-usage) amount),
        transactions-count: (+ (get transactions-count current-usage) u1)
      }
    )
  )
)

(define-private (update-monthly-usage (wallet-id uint) (amount uint))
  (let (
    (current-month (get-current-month))
    (current-usage (default-to { amount-used: u0, transactions-count: u0 }
                    (map-get? monthly-limits { wallet-id: wallet-id, month: current-month })))
  )
    (map-set monthly-limits
      { wallet-id: wallet-id, month: current-month }
      {
        amount-used: (+ (get amount-used current-usage) amount),
        transactions-count: (+ (get transactions-count current-usage) u1)
      }
    )
  )
)

;; Public Functions

;; Create a new custody wallet
(define-public (create-wallet (initial-deposit uint) (custodian principal) (daily-limit uint) (monthly-limit uint))
  (let (
    (wallet-id (var-get next-wallet-id))
    (fee (calculate-fee initial-deposit (var-get system-fee-rate)))
    (net-deposit (- initial-deposit fee))
  )
    (asserts! (> initial-deposit u0) ERR-INVALID-AMOUNT)
    (asserts! (>= initial-deposit fee) ERR-INSUFFICIENT-BALANCE)
    (asserts! (> daily-limit u0) ERR-INVALID-AMOUNT)
    (asserts! (> monthly-limit u0) ERR-INVALID-AMOUNT)
    (asserts! (<= daily-limit monthly-limit) ERR-INVALID-AMOUNT)

    ;; Transfer initial deposit from sender
    (try! (stx-transfer? initial-deposit tx-sender (as-contract tx-sender)))

    ;; Create wallet record
    (map-set wallets
      { wallet-id: wallet-id }
      {
        owner: tx-sender,
        custodian: custodian,
        balance: net-deposit,
        status: "active",
        created-at: block-height,
        last-activity: block-height,
        daily-limit: daily-limit,
        monthly-limit: monthly-limit
      }
    )

    ;; Set default permissions for owner
    (map-set wallet-permissions
      { wallet-id: wallet-id, user: tx-sender }
      {
        can-view: true,
        can-deposit: true,
        can-withdraw: true,
        can-admin: true
      }
    )

    ;; Set default permissions for custodian
    (map-set wallet-permissions
      { wallet-id: wallet-id, user: custodian }
      {
        can-view: true,
        can-deposit: true,
        can-withdraw: false,
        can-admin: false
      }
    )

    ;; Initialize fee tracking
    (map-set custody-fees
      { wallet-id: wallet-id }
      {
        total-fees-paid: fee,
        last-fee-payment: block-height,
        fee-rate: (var-get system-fee-rate)
      }
    )

    ;; Update system totals
    (var-set total-custody-value (+ (var-get total-custody-value) net-deposit))
    (var-set next-wallet-id (+ wallet-id u1))

    (ok wallet-id)
  )
)

;; Deposit funds to a wallet
(define-public (deposit (wallet-id uint) (amount uint))
  (let (
    (wallet-data (unwrap! (map-get? wallets { wallet-id: wallet-id }) ERR-WALLET-NOT-FOUND))
    (fee (calculate-fee amount (var-get system-fee-rate)))
    (net-deposit (- amount fee))
  )
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (>= amount fee) ERR-INSUFFICIENT-BALANCE)
    (asserts! (is-wallet-active wallet-id) ERR-WALLET-INACTIVE)
    (asserts! (or (is-wallet-owner wallet-id tx-sender)
                  (is-wallet-custodian wallet-id tx-sender)
                  (has-permission wallet-id tx-sender "deposit")) ERR-UNAUTHORIZED)

    ;; Transfer deposit from sender
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))

    ;; Update wallet balance
    (map-set wallets
      { wallet-id: wallet-id }
      (merge wallet-data {
        balance: (+ (get balance wallet-data) net-deposit),
        last-activity: block-height
      })
    )

    ;; Update fee tracking
    (match (map-get? custody-fees { wallet-id: wallet-id })
      fee-data (map-set custody-fees
                 { wallet-id: wallet-id }
                 (merge fee-data {
                   total-fees-paid: (+ (get total-fees-paid fee-data) fee),
                   last-fee-payment: block-height
                 }))
      true
    )

    ;; Update system total
    (var-set total-custody-value (+ (var-get total-custody-value) net-deposit))

    (ok net-deposit)
  )
)

;; Withdraw funds from a wallet
(define-public (withdraw (wallet-id uint) (amount uint) (recipient principal))
  (let (
    (wallet-data (unwrap! (map-get? wallets { wallet-id: wallet-id }) ERR-WALLET-NOT-FOUND))
    (current-balance (get balance wallet-data))
  )
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (<= amount current-balance) ERR-INSUFFICIENT-BALANCE)
    (asserts! (is-wallet-active wallet-id) ERR-WALLET-INACTIVE)
    (asserts! (or (is-wallet-owner wallet-id tx-sender)
                  (has-permission wallet-id tx-sender "withdraw")) ERR-UNAUTHORIZED)
    (asserts! (check-daily-limit wallet-id amount) ERR-INSUFFICIENT-BALANCE)
    (asserts! (check-monthly-limit wallet-id amount) ERR-INSUFFICIENT-BALANCE)

    ;; Update usage limits
    (update-daily-usage wallet-id amount)
    (update-monthly-usage wallet-id amount)

    ;; Transfer funds to recipient
    (try! (as-contract (stx-transfer? amount tx-sender recipient)))

    ;; Update wallet balance
    (map-set wallets
      { wallet-id: wallet-id }
      (merge wallet-data {
        balance: (- current-balance amount),
        last-activity: block-height
      })
    )

    ;; Update system total
    (var-set total-custody-value (- (var-get total-custody-value) amount))

    (ok amount)
  )
)

;; Update wallet status
(define-public (update-wallet-status (wallet-id uint) (new-status (string-ascii 20)))
  (let (
    (wallet-data (unwrap! (map-get? wallets { wallet-id: wallet-id }) ERR-WALLET-NOT-FOUND))
  )
    (asserts! (or (is-wallet-owner wallet-id tx-sender)
                  (is-wallet-custodian wallet-id tx-sender)
                  (has-permission wallet-id tx-sender "admin")) ERR-UNAUTHORIZED)
    (asserts! (or (is-eq new-status "active")
                  (is-eq new-status "suspended")
                  (is-eq new-status "frozen")
                  (is-eq new-status "closed")) ERR-INVALID-STATUS)

    (map-set wallets
      { wallet-id: wallet-id }
      (merge wallet-data {
        status: new-status,
        last-activity: block-height
      })
    )

    (ok true)
  )
)

;; Grant permissions to a user for a wallet
(define-public (grant-permission (wallet-id uint) (user principal) (can-view bool) (can-deposit bool) (can-withdraw bool) (can-admin bool))
  (begin
    (asserts! (or (is-wallet-owner wallet-id tx-sender)
                  (has-permission wallet-id tx-sender "admin")) ERR-UNAUTHORIZED)
    (asserts! (is-some (map-get? wallets { wallet-id: wallet-id })) ERR-WALLET-NOT-FOUND)

    (map-set wallet-permissions
      { wallet-id: wallet-id, user: user }
      {
        can-view: can-view,
        can-deposit: can-deposit,
        can-withdraw: can-withdraw,
        can-admin: can-admin
      }
    )

    (ok true)
  )
)

;; Update wallet limits
(define-public (update-wallet-limits (wallet-id uint) (new-daily-limit uint) (new-monthly-limit uint))
  (let (
    (wallet-data (unwrap! (map-get? wallets { wallet-id: wallet-id }) ERR-WALLET-NOT-FOUND))
  )
    (asserts! (or (is-wallet-owner wallet-id tx-sender)
                  (has-permission wallet-id tx-sender "admin")) ERR-UNAUTHORIZED)
    (asserts! (> new-daily-limit u0) ERR-INVALID-AMOUNT)
    (asserts! (> new-monthly-limit u0) ERR-INVALID-AMOUNT)
    (asserts! (<= new-daily-limit new-monthly-limit) ERR-INVALID-AMOUNT)

    (map-set wallets
      { wallet-id: wallet-id }
      (merge wallet-data {
        daily-limit: new-daily-limit,
        monthly-limit: new-monthly-limit,
        last-activity: block-height
      })
    )

    (ok true)
  )
)

;; Read-only Functions

;; Get wallet information
(define-read-only (get-wallet-info (wallet-id uint))
  (match (map-get? wallets { wallet-id: wallet-id })
    wallet-data (if (or (is-wallet-owner wallet-id tx-sender)
                        (is-wallet-custodian wallet-id tx-sender)
                        (has-permission wallet-id tx-sender "view"))
                  (ok wallet-data)
                  ERR-UNAUTHORIZED)
    ERR-WALLET-NOT-FOUND
  )
)

;; Get wallet balance
(define-read-only (get-wallet-balance (wallet-id uint))
  (match (map-get? wallets { wallet-id: wallet-id })
    wallet-data (if (or (is-wallet-owner wallet-id tx-sender)
                        (is-wallet-custodian wallet-id tx-sender)
                        (has-permission wallet-id tx-sender "view"))
                  (ok (get balance wallet-data))
                  ERR-UNAUTHORIZED)
    ERR-WALLET-NOT-FOUND
  )
)

;; Get user permissions for a wallet
(define-read-only (get-user-permissions (wallet-id uint) (user principal))
  (if (or (is-wallet-owner wallet-id tx-sender)
          (is-wallet-custodian wallet-id tx-sender)
          (has-permission wallet-id tx-sender "admin"))
    (ok (map-get? wallet-permissions { wallet-id: wallet-id, user: user }))
    ERR-UNAUTHORIZED
  )
)

;; Get custody fees for a wallet
(define-read-only (get-custody-fees (wallet-id uint))
  (if (or (is-wallet-owner wallet-id tx-sender)
          (is-wallet-custodian wallet-id tx-sender)
          (has-permission wallet-id tx-sender "view"))
    (ok (map-get? custody-fees { wallet-id: wallet-id }))
    ERR-UNAUTHORIZED
  )
)

;; Get daily usage for a wallet
(define-read-only (get-daily-usage (wallet-id uint))
  (let (
    (current-day (get-current-day))
  )
    (if (or (is-wallet-owner wallet-id tx-sender)
            (is-wallet-custodian wallet-id tx-sender)
            (has-permission wallet-id tx-sender "view"))
      (ok (map-get? daily-limits { wallet-id: wallet-id, day: current-day }))
      ERR-UNAUTHORIZED
    )
  )
)

;; Get monthly usage for a wallet
(define-read-only (get-monthly-usage (wallet-id uint))
  (let (
    (current-month (get-current-month))
  )
    (if (or (is-wallet-owner wallet-id tx-sender)
            (is-wallet-custodian wallet-id tx-sender)
            (has-permission wallet-id tx-sender "view"))
      (ok (map-get? monthly-limits { wallet-id: wallet-id, month: current-month }))
      ERR-UNAUTHORIZED
    )
  )
)

;; Get system statistics (admin only)
(define-read-only (get-system-stats)
  (if (is-eq tx-sender CONTRACT-OWNER)
    (ok {
      total-custody-value: (var-get total-custody-value),
      next-wallet-id: (var-get next-wallet-id),
      system-fee-rate: (var-get system-fee-rate)
    })
    ERR-UNAUTHORIZED
  )
)

;; Admin Functions (Contract Owner Only)

;; Update system fee rate
(define-public (update-system-fee-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (<= new-rate u1000) ERR-INVALID-AMOUNT) ;; Max 10%

    (var-set system-fee-rate new-rate)
    (ok true)
  )
)

;; Emergency wallet freeze (admin only)
(define-public (emergency-freeze-wallet (wallet-id uint))
  (let (
    (wallet-data (unwrap! (map-get? wallets { wallet-id: wallet-id }) ERR-WALLET-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)

    (map-set wallets
      { wallet-id: wallet-id }
      (merge wallet-data {
        status: "frozen",
        last-activity: block-height
      })
    )

    (ok true)
  )
)
