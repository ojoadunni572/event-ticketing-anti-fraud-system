;; ticket-nft
;; SIP-009 compliant NFT implementation for event tickets with anti-fraud mechanisms
;; Each ticket is a unique NFT with embedded event metadata and transfer validation

;; NFT Definition
(define-non-fungible-token event-ticket uint)

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-token-owner (err u101))
(define-constant err-not-found (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-input (err u104))
(define-constant err-unauthorized (err u105))
(define-constant err-event-expired (err u106))
(define-constant err-event-not-started (err u107))
(define-constant err-ticket-used (err u108))
(define-constant err-transfer-blocked (err u109))
(define-constant err-invalid-price (err u110))

(define-constant max-event-name-length u200)
(define-constant max-venue-length u150)
(define-constant max-description-length u500)
(define-constant max-tickets-per-event u50000)
(define-constant ticket-name "Event Ticket")
(define-constant ticket-symbol "ETIX")

;; Data Variables
(define-data-var last-token-id uint u0)
(define-data-var next-event-id uint u1)
(define-data-var contract-paused bool false)
(define-data-var base-token-uri (string-ascii 256) "https://api.eventtickets.com/metadata/")
(define-data-var platform-fee-percentage uint u250) ;; 2.5% platform fee
(define-data-var min-resale-price uint u1000000) ;; 1 STX minimum
(define-data-var max-resale-markup uint u300) ;; 300% markup limit

;; Data Maps
(define-map events
    { event-id: uint }
    {
        name: (string-ascii 200),
        venue: (string-ascii 150),
        description: (string-ascii 500),
        organizer: principal,
        start-time: uint,
        end-time: uint,
        ticket-price: uint,
        max-tickets: uint,
        tickets-sold: uint,
        active: bool,
        transferable: bool,
        created-at: uint
    }
)

(define-map tickets
    { token-id: uint }
    {
        event-id: uint,
        section: (string-ascii 50),
        row: (string-ascii 10),
        seat: (string-ascii 10),
        price-paid: uint,
        purchase-time: uint,
        used: bool,
        last-transfer: uint,
        transfer-count: uint,
        verified: bool
    }
)

(define-map ticket-metadata
    { token-id: uint }
    {
        token-uri: (string-ascii 256),
        attributes: (string-ascii 200),
        image-hash: (buff 32),
        qr-code-hash: (buff 32)
    }
)

(define-map authorized-venues
    { venue: principal }
    {
        name: (string-ascii 150),
        authorized: bool,
        events-hosted: uint,
        commission-rate: uint,
        verification-required: bool
    }
)

(define-map event-organizers
    { organizer: principal }
    {
        name: (string-ascii 100),
        verified: bool,
        events-created: uint,
        total-tickets-sold: uint,
        reputation-score: uint,
        joined-at: uint
    }
)

(define-map resale-listings
    { token-id: uint }
    {
        seller: principal,
        price: uint,
        listed-at: uint,
        expires-at: uint,
        active: bool,
        verified-sale: bool
    }
)

(define-map transfer-approvals
    { token-id: uint }
    {
        approved-to: principal,
        approved-by: principal,
        expires-at: uint,
        transfer-reason: (string-ascii 100)
    }
)

(define-map fraud-reports
    { report-id: uint }
    {
        token-id: uint,
        reporter: principal,
        reason: (string-ascii 200),
        timestamp: uint,
        investigated: bool,
        resolved: bool
    }
)

;; Private Functions

(define-private (is-authorized-venue (venue principal))
    (match (map-get? authorized-venues { venue: venue })
        venue-info (get authorized venue-info)
        false
    )
)

(define-private (is-event-valid (event-id uint))
    (match (map-get? events { event-id: event-id })
        event-data (and 
            (get active event-data)
            (> (get end-time event-data) block-height)
        )
        false
    )
)

(define-private (calculate-platform-fee (price uint))
    (/ (* price (var-get platform-fee-percentage)) u10000)
)

(define-private (validate-ticket-transfer (token-id uint) (from principal) (to principal))
    (let (
        (ticket-data (unwrap! (map-get? tickets { token-id: token-id }) false))
        (event-data (unwrap! (map-get? events { event-id: (get event-id ticket-data) }) false))
    )
        (and
            (not (get used ticket-data))
            (get transferable event-data)
            (> (get start-time event-data) block-height)
            (not (var-get contract-paused))
        )
    )
)

(define-private (update-organizer-stats (organizer principal) (tickets-sold uint))
    (let (
        (current-stats (default-to 
            { name: "", verified: false, events-created: u0, total-tickets-sold: u0, reputation-score: u100, joined-at: block-height }
            (map-get? event-organizers { organizer: organizer })
        ))
    )
        (map-set event-organizers
            { organizer: organizer }
            (merge current-stats {
                total-tickets-sold: (+ (get total-tickets-sold current-stats) tickets-sold),
                reputation-score: (if (< (+ (get reputation-score current-stats) u10) u1000) (+ (get reputation-score current-stats) u10) u1000)
            })
        )
    )
)

(define-private (generate-token-uri (token-id uint))
    (concat (var-get base-token-uri) (uint-to-ascii token-id))
)

(define-private (uint-to-ascii (value uint))
    ;; Simplified conversion - would use proper implementation
    "1"
)

;; SIP-009 Standard Functions

(define-public (transfer (token-id uint) (from principal) (to principal))
    (let (
        (token-owner (unwrap! (nft-get-owner? event-ticket token-id) err-not-found))
    )
        (asserts! (or (is-eq tx-sender from) (is-eq contract-caller from)) err-not-token-owner)
        (asserts! (is-eq from token-owner) err-not-token-owner)
        (asserts! (validate-ticket-transfer token-id from to) err-transfer-blocked)
        
        ;; Update ticket transfer history
        (let (
            (ticket-data (unwrap! (map-get? tickets { token-id: token-id }) err-not-found))
        )
            (map-set tickets
                { token-id: token-id }
                (merge ticket-data {
                    last-transfer: block-height,
                    transfer-count: (+ (get transfer-count ticket-data) u1)
                })
            )
        )
        
        ;; Execute NFT transfer
        (try! (nft-transfer? event-ticket token-id from to))
        
        (print {
            type: "nft-transfer",
            token-id: token-id,
            from: from,
            to: to
        })
        (ok true)
    )
)

(define-read-only (get-owner (token-id uint))
    (ok (nft-get-owner? event-ticket token-id))
)

(define-read-only (get-last-token-id)
    (ok (var-get last-token-id))
)

(define-read-only (get-token-uri (token-id uint))
    (ok (some (generate-token-uri token-id)))
)

;; Extended Functionality

(define-public (create-event
    (name (string-ascii 200))
    (venue (string-ascii 150))
    (description (string-ascii 500))
    (start-time uint)
    (end-time uint)
    (ticket-price uint)
    (max-tickets uint)
    (transferable bool)
)
    (let (
        (event-id (var-get next-event-id))
    )
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (> start-time block-height) err-invalid-input)
        (asserts! (> end-time start-time) err-invalid-input)
        (asserts! (<= (len name) max-event-name-length) err-invalid-input)
        (asserts! (<= max-tickets max-tickets-per-event) err-invalid-input)
        
        (map-set events
            { event-id: event-id }
            {
                name: name,
                venue: venue,
                description: description,
                organizer: tx-sender,
                start-time: start-time,
                end-time: end-time,
                ticket-price: ticket-price,
                max-tickets: max-tickets,
                tickets-sold: u0,
                active: true,
                transferable: transferable,
                created-at: block-height
            }
        )
        
        ;; Update organizer stats
        (let (
            (current-stats (default-to 
                { name: "", verified: false, events-created: u0, total-tickets-sold: u0, reputation-score: u100, joined-at: block-height }
                (map-get? event-organizers { organizer: tx-sender })
            ))
        )
            (map-set event-organizers
                { organizer: tx-sender }
                (merge current-stats {
                    events-created: (+ (get events-created current-stats) u1)
                })
            )
        )
        
        (var-set next-event-id (+ event-id u1))
        
        (print {
            type: "event-created",
            event-id: event-id,
            organizer: tx-sender,
            name: name
        })
        (ok event-id)
    )
)

(define-public (mint-ticket
    (event-id uint)
    (recipient principal)
    (section (string-ascii 50))
    (row (string-ascii 10))
    (seat (string-ascii 10))
)
    (let (
        (event-data (unwrap! (map-get? events { event-id: event-id }) err-not-found))
        (token-id (+ (var-get last-token-id) u1))
    )
        (asserts! (is-event-valid event-id) err-event-expired)
        (asserts! (< (get tickets-sold event-data) (get max-tickets event-data)) err-invalid-input)
        (asserts! (or 
            (is-eq tx-sender (get organizer event-data))
            (is-eq tx-sender contract-owner)
        ) err-unauthorized)
        
        ;; Mint NFT
        (try! (nft-mint? event-ticket token-id recipient))
        
        ;; Store ticket data
        (map-set tickets
            { token-id: token-id }
            {
                event-id: event-id,
                section: section,
                row: row,
                seat: seat,
                price-paid: (get ticket-price event-data),
                purchase-time: block-height,
                used: false,
                last-transfer: block-height,
                transfer-count: u0,
                verified: true
            }
        )
        
        ;; Store metadata
        (map-set ticket-metadata
            { token-id: token-id }
            {
                token-uri: (var-get base-token-uri),
                attributes: (concat (concat "section:" section) (concat ",row:" row)),
                image-hash: 0x0000000000000000000000000000000000000000000000000000000000000000,
                qr-code-hash: 0x0000000000000000000000000000000000000000000000000000000000000000
            }
        )
        
        ;; Update event stats
        (map-set events
            { event-id: event-id }
            (merge event-data {
                tickets-sold: (+ (get tickets-sold event-data) u1)
            })
        )
        
        ;; Update counters
        (var-set last-token-id token-id)
        (update-organizer-stats (get organizer event-data) u1)
        
        (print {
            type: "ticket-minted",
            token-id: token-id,
            event-id: event-id,
            recipient: recipient
        })
        (ok token-id)
    )
)

(define-public (validate-ticket (token-id uint))
    (let (
        (ticket-data (unwrap! (map-get? tickets { token-id: token-id }) err-not-found))
        (event-data (unwrap! (map-get? events { event-id: (get event-id ticket-data) }) err-not-found))
    )
        (asserts! (is-authorized-venue tx-sender) err-unauthorized)
        (asserts! (not (get used ticket-data)) err-ticket-used)
        (asserts! (and 
            (<= (get start-time event-data) block-height)
            (>= (get end-time event-data) block-height)
        ) err-event-expired)
        
        ;; Mark ticket as used
        (map-set tickets
            { token-id: token-id }
            (merge ticket-data { used: true })
        )
        
        (print {
            type: "ticket-validated",
            token-id: token-id,
            validator: tx-sender
        })
        (ok true)
    )
)

(define-public (list-for-resale (token-id uint) (price uint) (expires-in-blocks uint))
    (let (
        (owner (unwrap! (nft-get-owner? event-ticket token-id) err-not-found))
        (ticket-data (unwrap! (map-get? tickets { token-id: token-id }) err-not-found))
        (original-price (get price-paid ticket-data))
    )
        (asserts! (is-eq tx-sender owner) err-not-token-owner)
        (asserts! (not (get used ticket-data)) err-ticket-used)
        (asserts! (>= price (var-get min-resale-price)) err-invalid-price)
        (asserts! (<= price (* original-price (+ u100 (var-get max-resale-markup)) )) err-invalid-price)
        
        (map-set resale-listings
            { token-id: token-id }
            {
                seller: owner,
                price: price,
                listed-at: block-height,
                expires-at: (+ block-height expires-in-blocks),
                active: true,
                verified-sale: false
            }
        )
        
        (print {
            type: "ticket-listed",
            token-id: token-id,
            price: price,
            seller: owner
        })
        (ok true)
    )
)

(define-public (purchase-resale (token-id uint) (max-price uint))
    (let (
        (listing (unwrap! (map-get? resale-listings { token-id: token-id }) err-not-found))
        (current-owner (unwrap! (nft-get-owner? event-ticket token-id) err-not-found))
        (sale-price (get price listing))
        (platform-fee (calculate-platform-fee sale-price))
        (seller-proceeds (- sale-price platform-fee))
    )
        (asserts! (get active listing) err-invalid-input)
        (asserts! (< block-height (get expires-at listing)) err-event-expired)
        (asserts! (<= sale-price max-price) err-invalid-price)
        
        ;; Transfer payment (simplified - would use stx-transfer)
        ;; Transfer NFT
        (try! (nft-transfer? event-ticket token-id current-owner tx-sender))
        
        ;; Update listing status
        (map-set resale-listings
            { token-id: token-id }
            (merge listing { active: false, verified-sale: true })
        )
        
        ;; Update ticket transfer history
        (let (
            (ticket-data (unwrap! (map-get? tickets { token-id: token-id }) err-not-found))
        )
            (map-set tickets
                { token-id: token-id }
                (merge ticket-data {
                    last-transfer: block-height,
                    transfer-count: (+ (get transfer-count ticket-data) u1)
                })
            )
        )
        
        (print {
            type: "resale-completed",
            token-id: token-id,
            buyer: tx-sender,
            seller: current-owner,
            price: sale-price
        })
        (ok true)
    )
)

(define-public (authorize-venue (venue principal) (name (string-ascii 150)) (commission-rate uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set authorized-venues
            { venue: venue }
            {
                name: name,
                authorized: true,
                events-hosted: u0,
                commission-rate: commission-rate,
                verification-required: true
            }
        )
        (ok true)
    )
)

(define-public (pause-contract)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-paused true)
        (ok true)
    )
)

(define-public (resume-contract)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-paused false)
        (ok true)
    )
)

;; Read-only Functions

(define-read-only (get-event-info (event-id uint))
    (map-get? events { event-id: event-id })
)

(define-read-only (get-ticket-info (token-id uint))
    (map-get? tickets { token-id: token-id })
)

(define-read-only (get-ticket-metadata (token-id uint))
    (map-get? ticket-metadata { token-id: token-id })
)

(define-read-only (get-resale-listing (token-id uint))
    (map-get? resale-listings { token-id: token-id })
)

(define-read-only (get-organizer-stats (organizer principal))
    (map-get? event-organizers { organizer: organizer })
)

(define-read-only (is-ticket-valid (token-id uint))
    (match (map-get? tickets { token-id: token-id })
        ticket-data (and
            (get verified ticket-data)
            (not (get used ticket-data))
        )
        false
    )
)

(define-read-only (get-contract-stats)
    {
        total-tickets: (var-get last-token-id),
        total-events: (- (var-get next-event-id) u1),
        contract-paused: (var-get contract-paused)
    }
)
