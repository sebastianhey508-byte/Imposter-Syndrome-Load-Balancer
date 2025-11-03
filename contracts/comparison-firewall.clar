;; comparison-firewall
;; Drops inbound packets from curated highlight reels
;;
;; This contract implements filtering mechanisms to identify and block
;; harmful comparison patterns from social media and other sources.

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-already-exists (err u202))
(define-constant err-invalid-input (err u203))
(define-constant err-unauthorized (err u204))
(define-constant err-source-blocked (err u205))
(define-constant err-threshold-exceeded (err u206))
(define-constant max-sources u500)
(define-constant default-threshold u50)
(define-constant max-threshold u100)
(define-constant cooldown-period u144)

;; Data Variables
(define-data-var source-nonce uint u0)
(define-data-var total-blocked-sources uint u0)
(define-data-var total-comparisons-blocked uint u0)
(define-data-var global-filter-enabled bool true)
(define-data-var default-block-threshold uint default-threshold)
(define-data-var firewall-sensitivity uint u50)

;; Data Maps
(define-map blocked-sources
  { source-id: (string-utf8 100) }
  {
    blocked: bool,
    block-count: uint,
    last-triggered: uint,
    added-by: principal,
    category: (string-utf8 50),
    severity: uint,
    notes: (string-utf8 256)
  }
)

(define-map user-filters
  { user: principal }
  {
    enabled: bool,
    custom-threshold: uint,
    total-blocked: uint,
    last-updated: uint,
    whitelist-count: uint,
    blacklist-count: uint
  }
)

(define-map user-source-whitelist
  { user: principal, source-id: (string-utf8 100) }
  { allowed: bool, added-at: uint }
)

(define-map user-source-blacklist
  { user: principal, source-id: (string-utf8 100) }
  { blocked: bool, added-at: uint, reason: (string-utf8 256) }
)

(define-map comparison-events
  { event-id: uint }
  {
    user: principal,
    source-id: (string-utf8 100),
    timestamp: uint,
    blocked: bool,
    severity-level: uint,
    trigger-type: (string-utf8 50)
  }
)

(define-map firewall-stats
  { user: principal }
  {
    total-checks: uint,
    total-blocks: uint,
    last-check: uint,
    avg-severity: uint,
    streak-days: uint
  }
)

(define-map source-categories
  { category: (string-utf8 50) }
  { count: uint, total-blocks: uint, risk-score: uint }
)

;; Private Functions
(define-private (is-valid-threshold (threshold uint))
  (and (>= threshold u1) (<= threshold max-threshold))
)

(define-private (calculate-severity (base-severity uint) (trigger-count uint))
  (let
    (
      (multiplier (if (> trigger-count u10) u2 u1))
      (calculated (* base-severity multiplier))
    )
    (if (> calculated max-threshold)
      max-threshold
      calculated
    )
  )
)

(define-private (is-in-cooldown (last-trigger uint) (current-block uint))
  (< (- current-block last-trigger) cooldown-period)
)

(define-private (update-source-category-stats (category (string-utf8 50)) (was-blocked bool))
  (let
    (
      (current-stats (default-to { count: u0, total-blocks: u0, risk-score: u0 }
        (map-get? source-categories { category: category })))
      (new-blocks (if was-blocked (+ (get total-blocks current-stats) u1) (get total-blocks current-stats)))
      (new-count (+ (get count current-stats) u1))
      (new-risk-score (if (> new-count u0) (/ (* new-blocks u100) new-count) u0))
    )
    (map-set source-categories
      { category: category }
      {
        count: new-count,
        total-blocks: new-blocks,
        risk-score: new-risk-score
      }
    )
  )
)

;; Read-Only Functions
(define-read-only (is-source-blocked (source-id (string-utf8 100)))
  (let
    (
      (source-data (map-get? blocked-sources { source-id: source-id }))
    )
    (ok (match source-data
      data (get blocked data)
      false
    ))
  )
)

(define-read-only (get-source-info (source-id (string-utf8 100)))
  (ok (map-get? blocked-sources { source-id: source-id }))
)

(define-read-only (get-user-filters (user principal))
  (ok (map-get? user-filters { user: user }))
)

(define-read-only (is-whitelisted (user principal) (source-id (string-utf8 100)))
  (let
    (
      (whitelist-entry (map-get? user-source-whitelist { user: user, source-id: source-id }))
    )
    (ok (match whitelist-entry
      entry (get allowed entry)
      false
    ))
  )
)

(define-read-only (is-blacklisted (user principal) (source-id (string-utf8 100)))
  (let
    (
      (blacklist-entry (map-get? user-source-blacklist { user: user, source-id: source-id }))
    )
    (ok (match blacklist-entry
      entry (get blocked entry)
      false
    ))
  )
)

(define-read-only (get-firewall-stats (user principal))
  (ok (map-get? firewall-stats { user: user }))
)

(define-read-only (get-total-blocked)
  (ok (var-get total-comparisons-blocked))
)

(define-read-only (get-category-stats (category (string-utf8 50)))
  (ok (map-get? source-categories { category: category }))
)

(define-read-only (is-filter-enabled (user principal))
  (let
    (
      (user-filter (map-get? user-filters { user: user }))
    )
    (ok (match user-filter
      filter-data (and (get enabled filter-data) (var-get global-filter-enabled))
      (var-get global-filter-enabled)
    ))
  )
)

(define-read-only (get-comparison-event (event-id uint))
  (ok (map-get? comparison-events { event-id: event-id }))
)

;; Public Functions
(define-public (block-source (source-id (string-utf8 100)) (category (string-utf8 50)) (severity uint) (notes (string-utf8 256)))
  (let
    (
      (existing-source (map-get? blocked-sources { source-id: source-id }))
    )
    (asserts! (is-valid-threshold severity) err-invalid-input)
    (asserts! (> (len source-id) u0) err-invalid-input)
    (asserts! (< (var-get total-blocked-sources) max-sources) err-threshold-exceeded)
    
    (match existing-source
      source-data
      (map-set blocked-sources
        { source-id: source-id }
        (merge source-data
          {
            blocked: true,
            block-count: (+ (get block-count source-data) u1),
            last-triggered: stacks-block-height,
            severity: severity
          }
        )
      )
      (begin
        (map-set blocked-sources
          { source-id: source-id }
          {
            blocked: true,
            block-count: u1,
            last-triggered: stacks-block-height,
            added-by: tx-sender,
            category: category,
            severity: severity,
            notes: notes
          }
        )
        (var-set total-blocked-sources (+ (var-get total-blocked-sources) u1))
      )
    )
    
    (update-source-category-stats category true)
    (ok true)
  )
)

(define-public (unblock-source (source-id (string-utf8 100)))
  (let
    (
      (source-data (unwrap! (map-get? blocked-sources { source-id: source-id }) err-not-found))
    )
    (asserts! (or (is-eq tx-sender contract-owner) (is-eq tx-sender (get added-by source-data))) err-unauthorized)
    (map-set blocked-sources
      { source-id: source-id }
      (merge source-data { blocked: false })
    )
    (ok true)
  )
)

(define-public (add-to-whitelist (source-id (string-utf8 100)))
  (let
    (
      (user-filter (default-to
        { enabled: true, custom-threshold: default-threshold, total-blocked: u0, last-updated: u0, whitelist-count: u0, blacklist-count: u0 }
        (map-get? user-filters { user: tx-sender })
      ))
    )
    (map-set user-source-whitelist
      { user: tx-sender, source-id: source-id }
      { allowed: true, added-at: stacks-block-height }
    )
    
    (map-set user-filters
      { user: tx-sender }
      (merge user-filter { whitelist-count: (+ (get whitelist-count user-filter) u1) })
    )
    (ok true)
  )
)

(define-public (add-to-blacklist (source-id (string-utf8 100)) (reason (string-utf8 256)))
  (let
    (
      (user-filter (default-to
        { enabled: true, custom-threshold: default-threshold, total-blocked: u0, last-updated: u0, whitelist-count: u0, blacklist-count: u0 }
        (map-get? user-filters { user: tx-sender })
      ))
    )
    (map-set user-source-blacklist
      { user: tx-sender, source-id: source-id }
      { blocked: true, added-at: stacks-block-height, reason: reason }
    )
    
    (map-set user-filters
      { user: tx-sender }
      (merge user-filter { blacklist-count: (+ (get blacklist-count user-filter) u1) })
    )
    (ok true)
  )
)

(define-public (check-comparison (source-id (string-utf8 100)) (severity-level uint) (trigger-type (string-utf8 50)))
  (let
    (
      (source-data (map-get? blocked-sources { source-id: source-id }))
      (user-blacklist (map-get? user-source-blacklist { user: tx-sender, source-id: source-id }))
      (user-whitelist (map-get? user-source-whitelist { user: tx-sender, source-id: source-id }))
      (user-filter (map-get? user-filters { user: tx-sender }))
      (event-id (+ (var-get source-nonce) u1))
      (is-blocked (and
        (var-get global-filter-enabled)
        (or
          (is-some user-blacklist)
          (and
            (is-none user-whitelist)
            (match source-data
              data (get blocked data)
              false
            )
          )
        )
      ))
      (current-stats (default-to
        { total-checks: u0, total-blocks: u0, last-check: u0, avg-severity: u0, streak-days: u0 }
        (map-get? firewall-stats { user: tx-sender })
      ))
    )
    (map-set comparison-events
      { event-id: event-id }
      {
        user: tx-sender,
        source-id: source-id,
        timestamp: stacks-block-height,
        blocked: is-blocked,
        severity-level: severity-level,
        trigger-type: trigger-type
      }
    )
    
    (map-set firewall-stats
      { user: tx-sender }
      {
        total-checks: (+ (get total-checks current-stats) u1),
        total-blocks: (if is-blocked (+ (get total-blocks current-stats) u1) (get total-blocks current-stats)),
        last-check: stacks-block-height,
        avg-severity: (/ (+ (* (get avg-severity current-stats) (get total-checks current-stats)) severity-level)
                         (+ (get total-checks current-stats) u1)),
        streak-days: (get streak-days current-stats)
      }
    )
    
    (if is-blocked
      (var-set total-comparisons-blocked (+ (var-get total-comparisons-blocked) u1))
      true
    )
    (var-set source-nonce event-id)
    (ok is-blocked)
  )
)

(define-public (toggle-user-filter)
  (let
    (
      (user-filter (default-to
        { enabled: true, custom-threshold: default-threshold, total-blocked: u0, last-updated: u0, whitelist-count: u0, blacklist-count: u0 }
        (map-get? user-filters { user: tx-sender })
      ))
    )
    (map-set user-filters
      { user: tx-sender }
      (merge user-filter { enabled: (not (get enabled user-filter)), last-updated: stacks-block-height })
    )
    (ok (not (get enabled user-filter)))
  )
)

(define-public (set-custom-threshold (threshold uint))
  (let
    (
      (user-filter (default-to
        { enabled: true, custom-threshold: default-threshold, total-blocked: u0, last-updated: u0, whitelist-count: u0, blacklist-count: u0 }
        (map-get? user-filters { user: tx-sender })
      ))
    )
    (asserts! (is-valid-threshold threshold) err-invalid-input)
    (map-set user-filters
      { user: tx-sender }
      (merge user-filter { custom-threshold: threshold, last-updated: stacks-block-height })
    )
    (ok true)
  )
)

(define-public (toggle-global-filter)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set global-filter-enabled (not (var-get global-filter-enabled)))
    (ok (var-get global-filter-enabled))
  )
)

(define-public (set-firewall-sensitivity (sensitivity uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-valid-threshold sensitivity) err-invalid-input)
    (var-set firewall-sensitivity sensitivity)
    (ok true)
  )
)

;; title: comparison-firewall
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

