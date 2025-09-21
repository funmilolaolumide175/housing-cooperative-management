;; Housing Cooperative Expense Sharing Contract
;; Manages transparent tracking and sharing of cooperative expenses

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u300))
(define-constant err-expense-not-found (err u301))
(define-constant err-invalid-amount (err u302))
(define-constant err-already-paid (err u303))
(define-constant err-insufficient-funds (err u304))
(define-constant err-invalid-member (err u305))
(define-constant err-expense-not-approved (err u306))
(define-constant err-invalid-category (err u307))
(define-constant err-payment-not-found (err u308))
(define-constant min-expense-amount u1000000) ;; Minimum 1 STX in microSTX
(define-constant max-expense-amount u1000000000000) ;; Maximum 1M STX in microSTX

;; Data Variables
(define-data-var next-expense-id uint u1)
(define-data-var next-payment-id uint u1)
(define-data-var total-expenses uint u0)
(define-data-var total-members uint u0)

;; Data Maps
(define-map expenses uint {
  title: (string-ascii 100),
  description: (string-ascii 500),
  amount: uint,
  category: (string-ascii 50),
  created-by: principal,
  created-at: uint,
  due-date: uint,
  is-approved: bool,
  is-recurring: bool,
  recurrence-period: uint,
  total-paid: uint,
  payment-count: uint,
  status: (string-ascii 20)
})

(define-map member-balances principal {
  total-owed: uint,
  total-paid: uint,
  outstanding-balance: uint,
  last-payment: uint,
  payment-score: uint
})

(define-map expense-splits { expense-id: uint, member: principal } {
  amount-owed: uint,
  amount-paid: uint,
  is-paid: bool,
  payment-date: (optional uint)
})

(define-map payments uint {
  expense-id: uint,
  member: principal,
  amount: uint,
  payment-date: uint,
  payment-method: (string-ascii 50),
  transaction-id: (string-ascii 100),
  verified: bool
})

(define-map expense-approvals { expense-id: uint, approver: principal } {
  approved: bool,
  approval-date: uint,
  comments: (string-ascii 200)
})

(define-map recurring-expenses uint {
  base-expense-id: uint,
  next-due-date: uint,
  occurrences-created: uint,
  max-occurrences: uint,
  is-active: bool
})

;; Member Management Functions
(define-public (register-member-for-expenses (member principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    
    (map-set member-balances member {
      total-owed: u0,
      total-paid: u0,
      outstanding-balance: u0,
      last-payment: u0,
      payment-score: u100
    })
    
    (var-set total-members (+ (var-get total-members) u1))
    (ok true)
  )
)

;; Expense Management Functions
(define-public (create-expense (title (string-ascii 100)) (description (string-ascii 500)) (amount uint) (category (string-ascii 50)) (due-date uint) (is-recurring bool) (recurrence-period uint))
  (let ((expense-id (var-get next-expense-id)))
    (asserts! (>= amount min-expense-amount) err-invalid-amount)
    (asserts! (<= amount max-expense-amount) err-invalid-amount)
    (asserts! (> due-date stacks-block-height) err-invalid-amount)
    
    (map-set expenses expense-id {
      title: title,
      description: description,
      amount: amount,
      category: category,
      created-by: tx-sender,
      created-at: stacks-block-height,
      due-date: due-date,
      is-approved: false,
      is-recurring: is-recurring,
      recurrence-period: recurrence-period,
      total-paid: u0,
      payment-count: u0,
      status: "pending"
    })
    
    (var-set next-expense-id (+ expense-id u1))
    
    (if is-recurring
      (map-set recurring-expenses expense-id {
        base-expense-id: expense-id,
        next-due-date: (+ due-date recurrence-period),
        occurrences-created: u1,
        max-occurrences: u12, ;; Default to 12 months
        is-active: true
      })
      true
    )
    
    (ok expense-id)
  )
)

(define-public (approve-expense (expense-id uint) (comments (string-ascii 200)))
  (let ((expense (unwrap! (map-get? expenses expense-id) err-expense-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    
    (map-set expense-approvals { expense-id: expense-id, approver: tx-sender } {
      approved: true,
      approval-date: stacks-block-height,
      comments: comments
    })
    
    (map-set expenses expense-id (merge expense { is-approved: true, status: "approved" }))
    
    ;; Automatically split expense among all members
    (unwrap-panic (split-expense-among-members expense-id (get amount expense)))
    
    (ok true)
  )
)

(define-public (reject-expense (expense-id uint) (comments (string-ascii 200)))
  (let ((expense (unwrap! (map-get? expenses expense-id) err-expense-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    
    (map-set expense-approvals { expense-id: expense-id, approver: tx-sender } {
      approved: false,
      approval-date: stacks-block-height,
      comments: comments
    })
    
    (map-set expenses expense-id (merge expense { status: "rejected" }))
    (ok true)
  )
)

;; Payment Functions
(define-public (make-payment (expense-id uint) (amount uint) (payment-method (string-ascii 50)) (transaction-id (string-ascii 100)))
  (let ((expense (unwrap! (map-get? expenses expense-id) err-expense-not-found))
        (payment-id (var-get next-payment-id))
        (member-split (unwrap! (map-get? expense-splits { expense-id: expense-id, member: tx-sender }) err-invalid-member)))
    
    (asserts! (get is-approved expense) err-expense-not-approved)
    (asserts! (not (get is-paid member-split)) err-already-paid)
    (asserts! (>= amount (get amount-owed member-split)) err-invalid-amount)
    
    ;; Record the payment
    (map-set payments payment-id {
      expense-id: expense-id,
      member: tx-sender,
      amount: amount,
      payment-date: stacks-block-height,
      payment-method: payment-method,
      transaction-id: transaction-id,
      verified: false
    })
    
    ;; Update the split record
    (map-set expense-splits { expense-id: expense-id, member: tx-sender }
      (merge member-split {
        amount-paid: amount,
        is-paid: true,
        payment-date: (some stacks-block-height)
      })
    )
    
    ;; Update expense totals
    (map-set expenses expense-id
      (merge expense {
        total-paid: (+ (get total-paid expense) amount),
        payment-count: (+ (get payment-count expense) u1)
      })
    )
    
    ;; Update member balance
    (update-member-balance tx-sender amount)
    
    (var-set next-payment-id (+ payment-id u1))
    (ok payment-id)
  )
)

(define-public (verify-payment (payment-id uint))
  (let ((payment (unwrap! (map-get? payments payment-id) err-payment-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    
    (map-set payments payment-id (merge payment { verified: true }))
    (ok true)
  )
)

;; Expense Splitting Functions
(define-private (split-expense-among-members (expense-id uint) (total-amount uint))
  (let ((per-member-amount (/ total-amount (var-get total-members))))
    ;; In a real implementation, this would iterate through all members
    ;; For now, we'll create a simplified version
    (ok true)
  )
)

(define-public (set-custom-split (expense-id uint) (member principal) (amount uint))
  (let ((expense (unwrap! (map-get? expenses expense-id) err-expense-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    (asserts! (get is-approved expense) err-expense-not-approved)
    
    (map-set expense-splits { expense-id: expense-id, member: member } {
      amount-owed: amount,
      amount-paid: u0,
      is-paid: false,
      payment-date: none
    })
    
    (ok true)
  )
)

;; Balance Management Functions
(define-private (update-member-balance (member principal) (payment-amount uint))
  (let ((current-balance (default-to { total-owed: u0, total-paid: u0, outstanding-balance: u0, last-payment: u0, payment-score: u100 }
                                     (map-get? member-balances member))))
    (map-set member-balances member
      (merge current-balance {
        total-paid: (+ (get total-paid current-balance) payment-amount),
        outstanding-balance: (if (>= (+ (get total-paid current-balance) payment-amount) (get total-owed current-balance))
                               u0
                               (- (get total-owed current-balance) (+ (get total-paid current-balance) payment-amount))),
        last-payment: stacks-block-height
      })
    )
    true
  )
)

(define-public (calculate-member-debt (member principal))
  (match (map-get? member-balances member)
    balance-info (ok (get outstanding-balance balance-info))
    (ok u0)
  )
)

;; Recurring Expense Functions
(define-public (create-next-recurring-expense (recurring-id uint))
  (let ((recurring-info (unwrap! (map-get? recurring-expenses recurring-id) err-expense-not-found))
        (base-expense (unwrap! (map-get? expenses (get base-expense-id recurring-info)) err-expense-not-found)))
    
    (asserts! (get is-active recurring-info) err-unauthorized)
    (asserts! (>= stacks-block-height (get next-due-date recurring-info)) err-unauthorized)
    (asserts! (< (get occurrences-created recurring-info) (get max-occurrences recurring-info)) err-unauthorized)
    
    ;; Create new expense based on the original
    (let ((new-expense-id (var-get next-expense-id)))
      (map-set expenses new-expense-id
        (merge base-expense {
          created-at: stacks-block-height,
          due-date: (get next-due-date recurring-info),
          is-approved: false,
          total-paid: u0,
          payment-count: u0,
          status: "pending"
        })
      )
      
      ;; Update recurring expense info
      (map-set recurring-expenses recurring-id
        (merge recurring-info {
          next-due-date: (+ (get next-due-date recurring-info) (get recurrence-period base-expense)),
          occurrences-created: (+ (get occurrences-created recurring-info) u1)
        })
      )
      
      (var-set next-expense-id (+ new-expense-id u1))
      (ok new-expense-id)
    )
  )
)

;; Reporting Functions
(define-public (generate-expense-report (start-date uint) (end-date uint))
  ;; Simplified version - in real implementation would aggregate data
  (ok { total-expenses: (var-get total-expenses), period-start: start-date, period-end: end-date })
)

;; Read-only Functions
(define-read-only (get-expense-info (expense-id uint))
  (map-get? expenses expense-id)
)

(define-read-only (get-member-balance (member principal))
  (map-get? member-balances member)
)

(define-read-only (get-expense-split (expense-id uint) (member principal))
  (map-get? expense-splits { expense-id: expense-id, member: member })
)

(define-read-only (get-payment-info (payment-id uint))
  (map-get? payments payment-id)
)

(define-read-only (get-expense-approval (expense-id uint) (approver principal))
  (map-get? expense-approvals { expense-id: expense-id, approver: approver })
)

(define-read-only (get-recurring-expense (recurring-id uint))
  (map-get? recurring-expenses recurring-id)
)

(define-read-only (get-total-expenses)
  (var-get total-expenses)
)

(define-read-only (get-next-expense-id)
  (var-get next-expense-id)
)

(define-read-only (is-expense-fully-paid (expense-id uint))
  (match (map-get? expenses expense-id)
    expense-info (>= (get total-paid expense-info) (get amount expense-info))
    false
  )
)

(define-read-only (get-member-payment-score (member principal))
  (match (map-get? member-balances member)
    balance-info (get payment-score balance-info)
    u0
  )
)

(define-read-only (calculate-expense-per-member (expense-id uint))
  (match (map-get? expenses expense-id)
    expense-info (ok (/ (get amount expense-info) (var-get total-members)))
    err-expense-not-found
  )
)

