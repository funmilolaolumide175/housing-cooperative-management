;; Housing Cooperative Membership Governance Contract
;; Manages democratic membership and voting processes

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u100))
(define-constant err-already-member (err u101))
(define-constant err-not-member (err u102))
(define-constant err-invalid-proposal (err u103))
(define-constant err-already-voted (err u104))
(define-constant err-proposal-expired (err u105))
(define-constant err-proposal-not-active (err u106))
(define-constant err-insufficient-quorum (err u107))
(define-constant voting-period u144) ;; 24 hours in blocks (10 min blocks)
(define-constant quorum-threshold u60) ;; 60% participation required

;; Data Variables
(define-data-var next-member-id uint u1)
(define-data-var next-proposal-id uint u1)
(define-data-var total-members uint u0)

;; Data Maps
(define-map members principal {
  id: uint,
  joined-at: uint,
  voting-power: uint,
  is-active: bool,
  reputation-score: uint
})

(define-map member-votes { proposal-id: uint, member: principal } {
  vote: bool,
  voted-at: uint,
  voting-power: uint
})

(define-map proposals uint {
  title: (string-ascii 100),
  description: (string-ascii 500),
  proposer: principal,
  created-at: uint,
  voting-ends-at: uint,
  votes-for: uint,
  votes-against: uint,
  total-votes: uint,
  is-executed: bool,
  is-active: bool,
  proposal-type: (string-ascii 50)
})

(define-map proposal-actions uint {
  action-type: (string-ascii 50),
  target-member: (optional principal),
  new-value: (optional uint)
})

;; Member Management Functions
(define-public (register-member (new-member principal))
  (let ((member-id (var-get next-member-id)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    (asserts! (is-none (map-get? members new-member)) err-already-member)
    
    (map-set members new-member {
      id: member-id,
      joined-at: stacks-block-height,
      voting-power: u1,
      is-active: true,
      reputation-score: u100
    })
    
    (var-set next-member-id (+ member-id u1))
    (var-set total-members (+ (var-get total-members) u1))
    
    (ok member-id)
  )
)

(define-public (activate-member (member principal))
  (let ((member-info (unwrap! (map-get? members member) err-not-member)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    
    (map-set members member (merge member-info { is-active: true }))
    (ok true)
  )
)

(define-public (deactivate-member (member principal))
  (let ((member-info (unwrap! (map-get? members member) err-not-member)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    
    (map-set members member (merge member-info { is-active: false }))
    (ok true)
  )
)

;; Proposal Functions
(define-public (create-proposal (title (string-ascii 100)) (description (string-ascii 500)) (proposal-type (string-ascii 50)))
  (let ((proposal-id (var-get next-proposal-id))
        (member-info (unwrap! (map-get? members tx-sender) err-not-member)))
    
    (asserts! (get is-active member-info) err-unauthorized)
    
    (map-set proposals proposal-id {
      title: title,
      description: description,
      proposer: tx-sender,
      created-at: stacks-block-height,
      voting-ends-at: (+ stacks-block-height voting-period),
      votes-for: u0,
      votes-against: u0,
      total-votes: u0,
      is-executed: false,
      is-active: true,
      proposal-type: proposal-type
    })
    
    (var-set next-proposal-id (+ proposal-id u1))
    (ok proposal-id)
  )
)

(define-public (cast-vote (proposal-id uint) (vote bool))
  (let ((proposal (unwrap! (map-get? proposals proposal-id) err-invalid-proposal))
        (member-info (unwrap! (map-get? members tx-sender) err-not-member))
        (vote-key { proposal-id: proposal-id, member: tx-sender }))
    
    (asserts! (get is-active member-info) err-unauthorized)
    (asserts! (get is-active proposal) err-proposal-not-active)
    (asserts! (<= stacks-block-height (get voting-ends-at proposal)) err-proposal-expired)
    (asserts! (is-none (map-get? member-votes vote-key)) err-already-voted)
    
    (let ((voting-power (get voting-power member-info)))
      (map-set member-votes vote-key {
        vote: vote,
        voted-at: stacks-block-height,
        voting-power: voting-power
      })
      
      (map-set proposals proposal-id
        (merge proposal {
          votes-for: (if vote (+ (get votes-for proposal) voting-power) (get votes-for proposal)),
          votes-against: (if vote (get votes-against proposal) (+ (get votes-against proposal) voting-power)),
          total-votes: (+ (get total-votes proposal) voting-power)
        })
      )
    )
    
    (ok true)
  )
)

(define-public (execute-proposal (proposal-id uint))
  (let ((proposal (unwrap! (map-get? proposals proposal-id) err-invalid-proposal)))
    
    (asserts! (get is-active proposal) err-proposal-not-active)
    (asserts! (> stacks-block-height (get voting-ends-at proposal)) err-proposal-expired)
    (asserts! (not (get is-executed proposal)) err-invalid-proposal)
    
    ;; Check if quorum is met
    (let ((participation-rate (* (/ (get total-votes proposal) (var-get total-members)) u100)))
      (asserts! (>= participation-rate quorum-threshold) err-insufficient-quorum)
      
      ;; Check if proposal passed (more votes for than against)
      (let ((proposal-passed (> (get votes-for proposal) (get votes-against proposal))))
        (map-set proposals proposal-id
          (merge proposal {
            is-executed: true,
            is-active: false
          })
        )
        
        (if proposal-passed
          (execute-proposal-action proposal-id)
          (ok false)
        )
      )
    )
  )
)

(define-private (execute-proposal-action (proposal-id uint))
  (let ((action (map-get? proposal-actions proposal-id)))
    (match action
      some-action (begin
        ;; Execute the specific action based on action-type
        (ok true)
      )
      (ok true) ;; No action to execute
    )
  )
)

;; Utility Functions
(define-public (update-reputation (member principal) (new-score uint))
  (let ((member-info (unwrap! (map-get? members member) err-not-member)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    
    (map-set members member (merge member-info { reputation-score: new-score }))
    (ok true)
  )
)

(define-public (increase-voting-power (member principal))
  (let ((member-info (unwrap! (map-get? members member) err-not-member)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    
    (let ((current-power (get voting-power member-info)))
      (map-set members member (merge member-info { voting-power: (+ current-power u1) }))
      (ok (+ current-power u1))
    )
  )
)

;; Read-only Functions
(define-read-only (get-member-info (member principal))
  (map-get? members member)
)

(define-read-only (get-proposal-info (proposal-id uint))
  (map-get? proposals proposal-id)
)

(define-read-only (get-vote-info (proposal-id uint) (member principal))
  (map-get? member-votes { proposal-id: proposal-id, member: member })
)

(define-read-only (get-total-members)
  (var-get total-members)
)

(define-read-only (get-next-proposal-id)
  (var-get next-proposal-id)
)

(define-read-only (is-member (address principal))
  (is-some (map-get? members address))
)

(define-read-only (is-active-member (address principal))
  (match (map-get? members address)
    member-info (get is-active member-info)
    false
  )
)

(define-read-only (can-vote (address principal) (proposal-id uint))
  (let ((member-info (map-get? members address))
        (proposal (map-get? proposals proposal-id)))
    (match member-info
      member-data
        (match proposal
          proposal-data
            (and 
              (get is-active member-data)
              (get is-active proposal-data)
              (<= stacks-block-height (get voting-ends-at proposal-data))
              (is-none (map-get? member-votes { proposal-id: proposal-id, member: address }))
            )
          false
        )
      false
    )
  )
)

