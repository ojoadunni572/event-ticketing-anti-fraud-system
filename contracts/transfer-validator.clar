;; transfer-validator
;; Advanced transfer validation system for event ticket NFTs with anti-fraud mechanisms
;; Validates transfers, enforces pricing rules, and prevents unauthorized ticket operations

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-input (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-transfer-blocked (err u105))
(define-constant err-price-violation (err u106))
(define-constant err-time-restriction (err u107))
(define-constant err-fraud-detected (err u108))
(define-constant err-quota-exceeded (err u109))
(define-constant err-blacklisted (err u110))

(define-constant max-transfers-per-ticket u10)
(define-constant max-transfers-per-user-daily u50)
(define-constant min-transfer-gap u144) ;; 1 day minimum between transfers
(define-constant fraud-detection-threshold u75)
(define-constant max-price-markup-percentage u500) ;; 500% markup limit
(define-constant cooldown-period u1008) ;; 1 week cooldown for flagged users

;; Data Variables
(define-data-var validation-enabled bool true)
(define-data-var strict-mode bool false)
(define-data-var next-validation-id uint u1)
(define-data-var total-transfers-validated uint u0)
(define-data-var fraud-cases-detected uint u0)
(define-data-var emergency-stop bool false)

;; Data Maps
(define-map transfer-validations
    { validation-id: uint }
    {
        token-id: uint,
        from: principal,
        to: principal,
        validation-time: uint,
        validator: principal,
        approved: bool,
        fraud-score: uint,
        rejection-reason: (string-ascii 200),
        override-reason: (optional (string-ascii 500))
    }
)

(define-map transfer-rules
    { rule-id: uint }
    {
        name: (string-ascii 100),
        description: (string-ascii 500),
        active: bool,
        priority: uint,
        rule-type: (string-ascii 50),
        parameters: (string-ascii 1000),
        violations-count: uint
    }
)

(define-map user-transfer-history
    { user: principal }
    {
        total-transfers: uint,
        daily-transfers: uint,
        last-transfer-date: uint,
        suspicious-activity-count: uint,
        fraud-flags: uint,
        reputation-score: uint,
        restricted-until: uint
    }
)

(define-map token-transfer-tracking
    { token-id: uint }
    {
        transfer-count: uint,
        last-transfer-time: uint,
        original-price: uint,
        current-market-price: uint,
        rapid-transfers: uint,
        fraud-flags: uint,
        restricted: bool
    }
)

(define-map price-validation-rules
    { event-type: (string-ascii 50) }
    {
        min-price: uint,
        max-markup: uint,
        dynamic-pricing: bool,
        market-rate-factor: uint,
        premium-event: bool
    }
)

(define-map authorized-validators
    { validator: principal }
    {
        name: (string-ascii 100),
        authorized: bool,
        validations-performed: uint,
        accuracy-score: uint,
        specialization: (string-ascii 100),
        active-since: uint
    }
)

(define-map fraud-patterns
    { pattern-id: uint }
    {
        pattern-name: (string-ascii 100),
        description: (string-ascii 500),
        detection-algorithm: (string-ascii 1000),
        severity-level: uint,
        active: bool,
        matches-found: uint,
        false-positives: uint
    }
)

(define-map blacklisted-addresses
    { address: principal }
    {
        blacklisted-at: uint,
        reason: (string-ascii 200),
        severity: uint,
        expires-at: (optional uint),
        appeal-status: (string-ascii 50)
    }
)

(define-map transfer-fees
    { fee-tier: uint }
    {
        min-amount: uint,
        max-amount: uint,
        fee-percentage: uint,
        flat-fee: uint,
        premium-service: bool
    }
)

(define-map validation-overrides
    { override-id: uint }
    {
        validation-id: uint,
        overrider: principal,
        original-decision: bool,
        new-decision: bool,
        reason: (string-ascii 500),
        timestamp: uint,
        escalated: bool
    }
)

;; Private Functions

(define-private (is-authorized-validator (validator principal))
    (match (map-get? authorized-validators { validator: validator })
        validator-info (get authorized validator-info)
        false
    )
)

(define-private (is-blacklisted (address principal))
    (match (map-get? blacklisted-addresses { address: address })
        blacklist-info (match (get expires-at blacklist-info)
            expiry (< block-height expiry)
            true
        )
        false
    )
)

(define-private (calculate-fraud-score (token-id uint) (from principal) (to principal) (price uint))
    (let (
        (user-history (default-to 
            { total-transfers: u0, daily-transfers: u0, last-transfer-date: u0, suspicious-activity-count: u0, fraud-flags: u0, reputation-score: u100, restricted-until: u0 }
            (map-get? user-transfer-history { user: from })
        ))
        (token-tracking (default-to 
            { transfer-count: u0, last-transfer-time: u0, original-price: u0, current-market-price: u0, rapid-transfers: u0, fraud-flags: u0, restricted: false }
            (map-get? token-transfer-tracking { token-id: token-id })
        ))
        (time-since-last-transfer (- block-height (get last-transfer-time token-tracking)))
        (daily-activity (get daily-transfers user-history))
    )
        (let (
            (rapid-transfer-score (if (< time-since-last-transfer min-transfer-gap) u30 u0))
            (high-activity-score (if (> daily-activity max-transfers-per-user-daily) u25 u0))
            (price-manipulation-score (if (> price (* (get original-price token-tracking) u5)) u20 u0))
            (reputation-score (if (< (get reputation-score user-history) u50) u15 u0))
            (blacklist-score (if (is-blacklisted from) u50 u0))
        )
            (+ rapid-transfer-score high-activity-score price-manipulation-score reputation-score blacklist-score)
        )
    )
)

(define-private (validate-price (token-id uint) (price uint) (event-type (string-ascii 50)))
    (let (
        (price-rules (default-to 
            { min-price: u100000, max-markup: u300, dynamic-pricing: false, market-rate-factor: u100, premium-event: false }
            (map-get? price-validation-rules { event-type: event-type })
        ))
        (token-tracking (default-to 
            { transfer-count: u0, last-transfer-time: u0, original-price: u0, current-market-price: u0, rapid-transfers: u0, fraud-flags: u0, restricted: false }
            (map-get? token-transfer-tracking { token-id: token-id })
        ))
    )
        (and
            (>= price (get min-price price-rules))
            (<= price (* (get original-price token-tracking) (+ u100 (get max-markup price-rules))))
            (not (get restricted token-tracking))
        )
    )
)

(define-private (update-user-transfer-stats (user principal) (is-suspicious bool))
    (let (
        (current-stats (default-to 
            { total-transfers: u0, daily-transfers: u0, last-transfer-date: u0, suspicious-activity-count: u0, fraud-flags: u0, reputation-score: u100, restricted-until: u0 }
            (map-get? user-transfer-history { user: user })
        ))
        (current-date (/ block-height u144)) ;; Approximate daily blocks
        (is-same-day (is-eq current-date (get last-transfer-date current-stats)))
        (new-daily-count (if is-same-day (+ (get daily-transfers current-stats) u1) u1))
        (fraud-increment (if is-suspicious u1 u0))
    )
        (map-set user-transfer-history
            { user: user }
            (merge current-stats {
                total-transfers: (+ (get total-transfers current-stats) u1),
                daily-transfers: new-daily-count,
                last-transfer-date: current-date,
                suspicious-activity-count: (+ (get suspicious-activity-count current-stats) fraud-increment),
                fraud-flags: (+ (get fraud-flags current-stats) fraud-increment),
                reputation-score: (if is-suspicious 
                    (if (> (get reputation-score current-stats) u10) (- (get reputation-score current-stats) u10) u0)
                    (if (< (+ (get reputation-score current-stats) u1) u1000) (+ (get reputation-score current-stats) u1) u1000)
                )
            })
        )
    )
)

(define-private (update-token-tracking (token-id uint) (price uint) (is-suspicious bool))
    (let (
        (current-tracking (default-to 
            { transfer-count: u0, last-transfer-time: u0, original-price: price, current-market-price: u0, rapid-transfers: u0, fraud-flags: u0, restricted: false }
            (map-get? token-transfer-tracking { token-id: token-id })
        ))
        (time-gap (- block-height (get last-transfer-time current-tracking)))
        (is-rapid (< time-gap min-transfer-gap))
        (fraud-increment (if is-suspicious u1 u0))
    )
        (map-set token-transfer-tracking
            { token-id: token-id }
            (merge current-tracking {
                transfer-count: (+ (get transfer-count current-tracking) u1),
                last-transfer-time: block-height,
                current-market-price: price,
                rapid-transfers: (if is-rapid (+ (get rapid-transfers current-tracking) u1) (get rapid-transfers current-tracking)),
                fraud-flags: (+ (get fraud-flags current-tracking) fraud-increment),
                restricted: (> (+ (get fraud-flags current-tracking) fraud-increment) u3)
            })
        )
    )
)

(define-private (check-transfer-quota (user principal))
    (let (
        (user-stats (default-to 
            { total-transfers: u0, daily-transfers: u0, last-transfer-date: u0, suspicious-activity-count: u0, fraud-flags: u0, reputation-score: u100, restricted-until: u0 }
            (map-get? user-transfer-history { user: user })
        ))
    )
        (and
            (< (get daily-transfers user-stats) max-transfers-per-user-daily)
            (< block-height (get restricted-until user-stats))
        )
    )
)

(define-private (detect-fraud-patterns (token-id uint) (from principal) (to principal) (price uint))
    (let (
        (fraud-score (calculate-fraud-score token-id from to price))
        (is-circular-trading (is-eq from to))
        (is-price-manipulation (> price (* u10 u1000000))) ;; Extremely high price
        (is-rapid-succession (< (get-last-transfer-time token-id) min-transfer-gap))
    )
        (or
            (> fraud-score fraud-detection-threshold)
            is-circular-trading
            is-price-manipulation
            is-rapid-succession
        )
    )
)

(define-private (get-last-transfer-time (token-id uint))
    (match (map-get? token-transfer-tracking { token-id: token-id })
        tracking-data (get last-transfer-time tracking-data)
        u0
    )
)

;; Public Functions

(define-public (validate-transfer
    (token-id uint)
    (from principal)
    (to principal)
    (price uint)
    (event-type (string-ascii 50))
)
    (let (
        (validation-id (var-get next-validation-id))
        (fraud-score (calculate-fraud-score token-id from to price))
        (is-fraud (detect-fraud-patterns token-id from to price))
        (is-price-valid (validate-price token-id price event-type))
        (has-quota (check-transfer-quota from))
        (is-approved (and
            (not is-fraud)
            is-price-valid
            has-quota
            (not (is-blacklisted from))
            (not (is-blacklisted to))
        ))
    )
        (asserts! (var-get validation-enabled) err-unauthorized)
        (asserts! (or (is-authorized-validator tx-sender) (is-eq tx-sender contract-owner)) err-unauthorized)
        
        ;; Record validation
        (map-set transfer-validations
            { validation-id: validation-id }
            {
                token-id: token-id,
                from: from,
                to: to,
                validation-time: block-height,
                validator: tx-sender,
                approved: is-approved,
                fraud-score: fraud-score,
                rejection-reason: (if is-approved "" "Transfer validation failed"),
                override-reason: none
            }
        )
        
        ;; Update statistics
        (update-user-transfer-stats from is-fraud)
        (update-user-transfer-stats to false)
        (update-token-tracking token-id price is-fraud)
        
        ;; Update counters
        (var-set next-validation-id (+ validation-id u1))
        (var-set total-transfers-validated (+ (var-get total-transfers-validated) u1))
        (if is-fraud (var-set fraud-cases-detected (+ (var-get fraud-cases-detected) u1)) false)
        
        ;; Update validator stats
        (let (
            (validator-stats (default-to 
                { name: "", authorized: true, validations-performed: u0, accuracy-score: u100, specialization: "", active-since: block-height }
                (map-get? authorized-validators { validator: tx-sender })
            ))
        )
            (map-set authorized-validators
                { validator: tx-sender }
                (merge validator-stats {
                    validations-performed: (+ (get validations-performed validator-stats) u1)
                })
            )
        )
        
        (print {
            type: "transfer-validated",
            validation-id: validation-id,
            token-id: token-id,
            approved: is-approved,
            fraud-score: fraud-score
        })
        
        (if is-approved
            (ok validation-id)
            err-transfer-blocked
        )
    )
)

(define-public (override-validation
    (validation-id uint)
    (new-decision bool)
    (reason (string-ascii 500))
)
    (let (
        (validation-data (unwrap! (map-get? transfer-validations { validation-id: validation-id }) err-not-found))
        (override-id (var-get next-validation-id))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (not (is-eq (get approved validation-data) new-decision)) err-invalid-input)
        
        ;; Record override
        (map-set validation-overrides
            { override-id: override-id }
            {
                validation-id: validation-id,
                overrider: tx-sender,
                original-decision: (get approved validation-data),
                new-decision: new-decision,
                reason: reason,
                timestamp: block-height,
                escalated: false
            }
        )
        
        ;; Update validation record
        (map-set transfer-validations
            { validation-id: validation-id }
            (merge validation-data {
                approved: new-decision,
                override-reason: (some reason)
            })
        )
        
        (print {
            type: "validation-overridden",
            validation-id: validation-id,
            override-id: override-id,
            new-decision: new-decision
        })
        (ok override-id)
    )
)

(define-public (add-transfer-rule
    (name (string-ascii 100))
    (description (string-ascii 500))
    (rule-type (string-ascii 50))
    (parameters (string-ascii 1000))
    (priority uint)
)
    (let (
        (rule-id (var-get next-validation-id))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (map-set transfer-rules
            { rule-id: rule-id }
            {
                name: name,
                description: description,
                active: true,
                priority: priority,
                rule-type: rule-type,
                parameters: parameters,
                violations-count: u0
            }
        )
        
        (var-set next-validation-id (+ rule-id u1))
        (ok rule-id)
    )
)

(define-public (blacklist-address
    (address principal)
    (reason (string-ascii 200))
    (severity uint)
    (duration-blocks (optional uint))
)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= severity u10) err-invalid-input)
        
        (map-set blacklisted-addresses
            { address: address }
            {
                blacklisted-at: block-height,
                reason: reason,
                severity: severity,
                expires-at: (match duration-blocks
                    blocks (some (+ block-height blocks))
                    none
                ),
                appeal-status: "pending"
            }
        )
        
        (print {
            type: "address-blacklisted",
            address: address,
            reason: reason,
            severity: severity
        })
        (ok true)
    )
)

(define-public (authorize-validator
    (validator principal)
    (name (string-ascii 100))
    (specialization (string-ascii 100))
)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (map-set authorized-validators
            { validator: validator }
            {
                name: name,
                authorized: true,
                validations-performed: u0,
                accuracy-score: u100,
                specialization: specialization,
                active-since: block-height
            }
        )
        (ok true)
    )
)


(define-public (toggle-strict-mode)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set strict-mode (not (var-get strict-mode)))
        (ok (var-get strict-mode))
    )
)

;; Read-only Functions

(define-read-only (get-validation-result (validation-id uint))
    (map-get? transfer-validations { validation-id: validation-id })
)

(define-read-only (get-user-transfer-history (user principal))
    (map-get? user-transfer-history { user: user })
)

(define-read-only (get-token-tracking (token-id uint))
    (map-get? token-transfer-tracking { token-id: token-id })
)

(define-read-only (get-transfer-rule (rule-id uint))
    (map-get? transfer-rules { rule-id: rule-id })
)

(define-read-only (is-address-blacklisted (address principal))
    (is-blacklisted address)
)

(define-read-only (get-validator-stats (validator principal))
    (map-get? authorized-validators { validator: validator })
)

(define-read-only (get-validation-stats)
    {
        total-validations: (var-get total-transfers-validated),
        fraud-cases: (var-get fraud-cases-detected),
        validation-enabled: (var-get validation-enabled),
        strict-mode: (var-get strict-mode)
    }
)

(define-read-only (calculate-transfer-fraud-score (token-id uint) (from principal) (to principal) (price uint))
    (calculate-fraud-score token-id from to price)
)

(define-read-only (is-transfer-allowed (token-id uint) (from principal) (to principal) (price uint))
    (and
        (not (is-blacklisted from))
        (not (is-blacklisted to))
        (check-transfer-quota from)
        (< (calculate-fraud-score token-id from to price) fraud-detection-threshold)
    )
)
