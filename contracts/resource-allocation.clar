;; Housing Cooperative Resource Allocation Contract
;; Manages fair allocation of shared spaces and common resources

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u200))
(define-constant err-invalid-resource (err u201))
(define-constant err-resource-unavailable (err u202))
(define-constant err-booking-conflict (err u203))
(define-constant err-invalid-time-slot (err u204))
(define-constant err-resource-not-found (err u205))
(define-constant err-booking-not-found (err u206))
(define-constant err-past-booking (err u207))
(define-constant err-invalid-user (err u208))
(define-constant max-booking-duration u72) ;; 12 hours in blocks (10 min blocks)
(define-constant advance-booking-limit u1008) ;; 7 days in blocks
(define-constant min-booking-duration u6) ;; 1 hour in blocks

;; Data Variables
(define-data-var next-resource-id uint u1)
(define-data-var next-booking-id uint u1)
(define-data-var total-resources uint u0)

;; Data Maps
(define-map resources uint {
  name: (string-ascii 100),
  description: (string-ascii 500),
  resource-type: (string-ascii 50),
  capacity: uint,
  location: (string-ascii 100),
  is-available: bool,
  created-at: uint,
  usage-count: uint,
  maintenance-required: bool
})

(define-map bookings uint {
  resource-id: uint,
  user: principal,
  start-time: uint,
  end-time: uint,
  purpose: (string-ascii 200),
  status: (string-ascii 20),
  created-at: uint,
  checked-in: bool,
  checked-out: bool
})

(define-map resource-usage { resource-id: uint, user: principal } {
  total-bookings: uint,
  total-hours: uint,
  last-booking: uint,
  reliability-score: uint
})

(define-map time-slots { resource-id: uint, start-time: uint } {
  end-time: uint,
  booking-id: (optional uint),
  is-blocked: bool
})

(define-map resource-queue { resource-id: uint, position: uint } {
  user: principal,
  requested-start: uint,
  requested-end: uint,
  priority: uint,
  created-at: uint
})

;; Resource Management Functions
(define-public (create-resource (name (string-ascii 100)) (description (string-ascii 500)) (resource-type (string-ascii 50)) (capacity uint) (location (string-ascii 100)))
  (let ((resource-id (var-get next-resource-id)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    
    (map-set resources resource-id {
      name: name,
      description: description,
      resource-type: resource-type,
      capacity: capacity,
      location: location,
      is-available: true,
      created-at: stacks-block-height,
      usage-count: u0,
      maintenance-required: false
    })
    
    (var-set next-resource-id (+ resource-id u1))
    (var-set total-resources (+ (var-get total-resources) u1))
    
    (ok resource-id)
  )
)

(define-public (update-resource-status (resource-id uint) (is-available bool))
  (let ((resource (unwrap! (map-get? resources resource-id) err-resource-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    
    (map-set resources resource-id (merge resource { is-available: is-available }))
    (ok true)
  )
)

(define-public (set-maintenance-required (resource-id uint) (required bool))
  (let ((resource (unwrap! (map-get? resources resource-id) err-resource-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
    
    (map-set resources resource-id (merge resource { maintenance-required: required }))
    (ok true)
  )
)

;; Booking Functions
(define-public (book-resource (resource-id uint) (start-time uint) (end-time uint) (purpose (string-ascii 200)))
  (let ((resource (unwrap! (map-get? resources resource-id) err-resource-not-found))
        (booking-id (var-get next-booking-id)))
    
    (asserts! (get is-available resource) err-resource-unavailable)
    (asserts! (not (get maintenance-required resource)) err-resource-unavailable)
    (asserts! (> end-time start-time) err-invalid-time-slot)
    (asserts! (>= start-time stacks-block-height) err-past-booking)
    (asserts! (<= (- end-time start-time) max-booking-duration) err-invalid-time-slot)
    (asserts! (>= (- end-time start-time) min-booking-duration) err-invalid-time-slot)
    (asserts! (<= (- start-time stacks-block-height) advance-booking-limit) err-invalid-time-slot)
    
    ;; Check for conflicts
    (asserts! (check-availability resource-id start-time end-time) err-booking-conflict)
    
    (map-set bookings booking-id {
      resource-id: resource-id,
      user: tx-sender,
      start-time: start-time,
      end-time: end-time,
      purpose: purpose,
      status: "confirmed",
      created-at: stacks-block-height,
      checked-in: false,
      checked-out: false
    })
    
    ;; Block the time slot
    (map-set time-slots { resource-id: resource-id, start-time: start-time } {
      end-time: end-time,
      booking-id: (some booking-id),
      is-blocked: false
    })
    
    ;; Update usage statistics
    (update-usage-stats resource-id tx-sender (- end-time start-time))
    
    (var-set next-booking-id (+ booking-id u1))
    (ok booking-id)
  )
)

(define-public (cancel-booking (booking-id uint))
  (let ((booking (unwrap! (map-get? bookings booking-id) err-booking-not-found)))
    (asserts! (is-eq tx-sender (get user booking)) err-unauthorized)
    (asserts! (> (get start-time booking) stacks-block-height) err-past-booking)
    
    (map-set bookings booking-id (merge booking { status: "cancelled" }))
    
    ;; Free up the time slot
    (map-delete time-slots { resource-id: (get resource-id booking), start-time: (get start-time booking) })
    
    (ok true)
  )
)

(define-public (check-in (booking-id uint))
  (let ((booking (unwrap! (map-get? bookings booking-id) err-booking-not-found)))
    (asserts! (is-eq tx-sender (get user booking)) err-unauthorized)
    (asserts! (>= stacks-block-height (get start-time booking)) err-invalid-time-slot)
    (asserts! (<= stacks-block-height (get end-time booking)) err-invalid-time-slot)
    
    (map-set bookings booking-id (merge booking { checked-in: true }))
    (ok true)
  )
)

(define-public (check-out (booking-id uint))
  (let ((booking (unwrap! (map-get? bookings booking-id) err-booking-not-found)))
    (asserts! (is-eq tx-sender (get user booking)) err-unauthorized)
    (asserts! (get checked-in booking) err-unauthorized)
    
    (map-set bookings booking-id (merge booking { checked-out: true }))
    
    ;; Update resource usage count
    (let ((resource (unwrap! (map-get? resources (get resource-id booking)) err-resource-not-found)))
      (map-set resources (get resource-id booking) 
        (merge resource { usage-count: (+ (get usage-count resource) u1) }))
    )
    
    (ok true)
  )
)

;; Queue Management Functions
(define-public (join-queue (resource-id uint) (requested-start uint) (requested-end uint))
  (let ((resource (unwrap! (map-get? resources resource-id) err-resource-not-found))
        (position (get-next-queue-position resource-id)))
    
    (asserts! (> requested-end requested-start) err-invalid-time-slot)
    (asserts! (>= requested-start stacks-block-height) err-past-booking)
    
    (map-set resource-queue { resource-id: resource-id, position: position } {
      user: tx-sender,
      requested-start: requested-start,
      requested-end: requested-end,
      priority: u1,
      created-at: stacks-block-height
    })
    
    (ok position)
  )
)

(define-public (leave-queue (resource-id uint) (position uint))
  (let ((queue-entry (unwrap! (map-get? resource-queue { resource-id: resource-id, position: position }) err-booking-not-found)))
    (asserts! (is-eq tx-sender (get user queue-entry)) err-unauthorized)
    
    (map-delete resource-queue { resource-id: resource-id, position: position })
    (ok true)
  )
)

;; Private Helper Functions
(define-private (check-availability (resource-id uint) (start-time uint) (end-time uint))
  (let ((existing-slot (map-get? time-slots { resource-id: resource-id, start-time: start-time })))
    (match existing-slot
      some-slot false ;; Slot is already booked
      true ;; Slot is available
    )
  )
)

(define-private (update-usage-stats (resource-id uint) (user principal) (duration uint))
  (let ((current-stats (default-to { total-bookings: u0, total-hours: u0, last-booking: u0, reliability-score: u100 }
                                   (map-get? resource-usage { resource-id: resource-id, user: user }))))
    (map-set resource-usage { resource-id: resource-id, user: user }
      (merge current-stats {
        total-bookings: (+ (get total-bookings current-stats) u1),
        total-hours: (+ (get total-hours current-stats) (/ duration u6)), ;; Convert blocks to hours
        last-booking: stacks-block-height
      })
    )
    true
  )
)

(define-private (get-next-queue-position (resource-id uint))
  ;; Simple implementation - in real world, this would scan for the next available position
  u1
)

;; Read-only Functions
(define-read-only (get-resource-info (resource-id uint))
  (map-get? resources resource-id)
)

(define-read-only (get-booking-info (booking-id uint))
  (map-get? bookings booking-id)
)

(define-read-only (get-resource-usage (resource-id uint) (user principal))
  (map-get? resource-usage { resource-id: resource-id, user: user })
)

(define-read-only (get-time-slot (resource-id uint) (start-time uint))
  (map-get? time-slots { resource-id: resource-id, start-time: start-time })
)

(define-read-only (get-queue-entry (resource-id uint) (position uint))
  (map-get? resource-queue { resource-id: resource-id, position: position })
)

(define-read-only (get-total-resources)
  (var-get total-resources)
)

(define-read-only (get-next-booking-id)
  (var-get next-booking-id)
)

(define-read-only (is-resource-available (resource-id uint) (start-time uint) (end-time uint))
  (match (map-get? resources resource-id)
    resource-info (and 
                    (get is-available resource-info)
                    (not (get maintenance-required resource-info))
                    (check-availability resource-id start-time end-time)
                  )
    false
  )
)

(define-read-only (get-user-bookings (user principal))
  ;; Note: In a real implementation, this would need a more efficient way to query
  ;; This is a simplified version
  (ok "Use external indexing for user booking queries")
)

(define-read-only (get-resource-schedule (resource-id uint))
  ;; Note: In a real implementation, this would return the schedule for a resource
  ;; This is a simplified version
  (match (map-get? resources resource-id)
    resource-info (ok resource-info)
    err-resource-not-found
  )
)

