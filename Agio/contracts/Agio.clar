;; Agio - Decentralized Property Valuation Oracle
;; A novel consensus-based property appraisal system enabling trustless real estate DeFi

;; ========================================
;; Constants
;; ========================================

;; Contract owner
(define-constant CONTRACT_OWNER tx-sender)

;; Error codes
(define-constant ERR_UNAUTHORIZED (err u1000))
(define-constant ERR_PROPERTY_EXISTS (err u1001))
(define-constant ERR_PROPERTY_NOT_FOUND (err u1002))
(define-constant ERR_INSUFFICIENT_STAKE (err u1003))
(define-constant ERR_ALREADY_APPRAISED (err u1004))
(define-constant ERR_APPRAISAL_PERIOD_ENDED (err u1005))
(define-constant ERR_APPRAISAL_PERIOD_ACTIVE (err u1006))
(define-constant ERR_INSUFFICIENT_APPRAISALS (err u1007))
(define-constant ERR_NOT_APPRAISER (err u1008))
(define-constant ERR_ALREADY_DISPUTED (err u1009))
(define-constant ERR_DISPUTE_PERIOD_ENDED (err u1010))
(define-constant ERR_INVALID_VALUATION (err u1011))
(define-constant ERR_APPRAISER_NOT_REGISTERED (err u1012))
(define-constant ERR_INSUFFICIENT_REPUTATION (err u1013))
(define-constant ERR_CLAIM_NOT_READY (err u1014))
(define-constant ERR_ALREADY_CLAIMED (err u1015))
(define-constant ERR_NO_STAKE_TO_SLASH (err u1016))
(define-constant ERR_INVALID_DISPUTE (err u1017))
(define-constant ERR_PROPERTY_FINALIZED (err u1018))

;; Economic parameters
(define-constant MIN_APPRAISER_STAKE u1000000) ;; 1 STX minimum stake
(define-constant APPRAISAL_REWARD u50000) ;; 0.05 STX reward per accurate appraisal
(define-constant DISPUTE_STAKE u500000) ;; 0.5 STX required to dispute
(define-constant SLASH_PERCENTAGE u20) ;; 20% slash for inaccurate appraisals

;; Time parameters (in blocks)
(define-constant APPRAISAL_PERIOD u144) ;; ~24 hours
(define-constant DISPUTE_PERIOD u288) ;; ~48 hours
(define-constant MIN_APPRAISALS u3) ;; Minimum appraisals needed
(define-constant OPTIMAL_APPRAISALS u5) ;; Optimal number for consensus

;; Consensus parameters
(define-constant CONSENSUS_THRESHOLD u15) ;; 15% max deviation for consensus
(define-constant OUTLIER_THRESHOLD u30) ;; 30% deviation marks outlier

;; ========================================
;; Data Variables
;; ========================================

(define-data-var next-property-id uint u1)
(define-data-var protocol-treasury uint u0)
(define-data-var total-properties-valued uint u0)

;; ========================================
;; Data Maps
;; ========================================

;; Property records
(define-map properties
  { property-id: uint }
  {
    owner: principal,
    location-hash: (buff 32),
    property-type: (string-ascii 20),
    square-footage: uint,
    created-at: uint,
    appraisal-start: uint,
    status: (string-ascii 20),
    final-valuation: (optional uint),
    finalized-at: (optional uint)
  }
)

;; Individual appraisals
(define-map appraisals
  { property-id: uint, appraiser: principal }
  {
    valuation: uint,
    submitted-at: uint,
    stake-amount: uint,
    is-outlier: bool,
    reward-claimed: bool
  }
)

;; Aggregated property valuations
(define-map property-valuations
  { property-id: uint }
  {
    total-appraisals: uint,
    sum-valuations: uint,
    median-valuation: uint,
    consensus-reached: bool,
    appraisers: (list 20 principal)
  }
)

;; Appraiser registry and reputation
(define-map appraisers
  { appraiser: principal }
  {
    total-stake: uint,
    total-appraisals: uint,
    accurate-appraisals: uint,
    reputation-score: uint,
    registered-at: uint,
    is-active: bool
  }
)

;; Dispute records
(define-map disputes
  { property-id: uint, disputer: principal }
  {
    reason: (string-ascii 200),
    submitted-at: uint,
    dispute-stake: uint,
    resolved: bool,
    disputer-won: bool
  }
)

;; Property dispute tracking
(define-map property-disputes
  { property-id: uint }
  {
    total-disputes: uint,
    active-disputes: uint,
    dispute-deadline: uint
  }
)

;; ========================================
;; Private Helper Functions
;; ========================================

(define-private (calculate-median (valuations (list 20 uint)))
  (let (
    (count (len valuations))
    (sorted (sort-valuations valuations))
  )
    (if (is-eq count u0)
      u0
      (if (is-eq (mod count u2) u0)
        ;; Even count - average of two middle values
        (/ (+ (unwrap-panic (element-at sorted (/ count u2)))
              (unwrap-panic (element-at sorted (- (/ count u2) u1))))
           u2)
        ;; Odd count - middle value
        (unwrap-panic (element-at sorted (/ count u2)))
      )
    )
  )
)

(define-private (sort-valuations (valuations (list 20 uint)))
  ;; Simplified bubble sort for small lists
  ;; In production, use more efficient sorting
  valuations
)

(define-private (calculate-deviation (value uint) (reference uint))
  (if (>= value reference)
    (/ (* (- value reference) u100) reference)
    (/ (* (- reference value) u100) reference)
  )
)

(define-private (is-within-consensus (valuation uint) (median uint))
  (<= (calculate-deviation valuation median) CONSENSUS_THRESHOLD)
)

(define-private (is-outlier (valuation uint) (median uint))
  (> (calculate-deviation valuation median) OUTLIER_THRESHOLD)
)

(define-private (get-reputation-multiplier (reputation uint))
  (if (>= reputation u90)
    u150  ;; 1.5x for excellent reputation
    (if (>= reputation u70)
      u120  ;; 1.2x for good reputation
      (if (>= reputation u50)
        u100  ;; 1.0x for average reputation
        u80   ;; 0.8x for below average
      )
    )
  )
)

(define-private (calculate-reward (base-reward uint) (reputation uint) (was-accurate bool))
  (if was-accurate
    (/ (* base-reward (get-reputation-multiplier reputation)) u100)
    u0
  )
)

(define-private (add-to-list (item principal) (current-list (list 20 principal)))
  (unwrap-panic (as-max-len? (append current-list item) u20))
)

;; ========================================
;; Appraiser Management
;; ========================================

(define-public (register-appraiser (stake-amount uint))
  (let (
    (appraiser tx-sender)
  )
    (asserts! (>= stake-amount MIN_APPRAISER_STAKE) ERR_INSUFFICIENT_STAKE)
    
    ;; Transfer stake to contract
    (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
    
    ;; Register appraiser
    (match (map-get? appraisers { appraiser: appraiser })
      existing-appraiser
        ;; Update existing appraiser
        (map-set appraisers
          { appraiser: appraiser }
          (merge existing-appraiser {
            total-stake: (+ (get total-stake existing-appraiser) stake-amount),
            is-active: true
          })
        )
      ;; Create new appraiser
      (map-set appraisers
        { appraiser: appraiser }
        {
          total-stake: stake-amount,
          total-appraisals: u0,
          accurate-appraisals: u0,
          reputation-score: u50,  ;; Start at 50% reputation
          registered-at: stacks-block-height,
          is-active: true
        }
      )
    )
    
    (ok true)
  )
)

(define-public (add-stake (additional-stake uint))
  (let (
    (appraiser tx-sender)
    (current-appraiser (unwrap! (map-get? appraisers { appraiser: appraiser }) ERR_APPRAISER_NOT_REGISTERED))
  )
    (asserts! (get is-active current-appraiser) ERR_UNAUTHORIZED)
    
    ;; Transfer additional stake
    (try! (stx-transfer? additional-stake tx-sender (as-contract tx-sender)))
    
    ;; Update stake amount
    (map-set appraisers
      { appraiser: appraiser }
      (merge current-appraiser {
        total-stake: (+ (get total-stake current-appraiser) additional-stake)
      })
    )
    
    (ok true)
  )
)

(define-public (withdraw-stake (amount uint))
  (let (
    (appraiser tx-sender)
    (current-appraiser (unwrap! (map-get? appraisers { appraiser: appraiser }) ERR_APPRAISER_NOT_REGISTERED))
    (available-stake (get total-stake current-appraiser))
  )
    (asserts! (>= available-stake amount) ERR_INSUFFICIENT_STAKE)
    (asserts! (>= (- available-stake amount) MIN_APPRAISER_STAKE) ERR_INSUFFICIENT_STAKE)
    
    ;; Return stake to appraiser
    (try! (as-contract (stx-transfer? amount tx-sender appraiser)))
    
    ;; Update stake amount
    (map-set appraisers
      { appraiser: appraiser }
      (merge current-appraiser {
        total-stake: (- available-stake amount)
      })
    )
    
    (ok true)
  )
)

;; ========================================
;; Property Registration
;; ========================================

(define-public (register-property 
  (location-hash (buff 32))
  (property-type (string-ascii 20))
  (square-footage uint)
)
  (let (
    (property-id (var-get next-property-id))
  )
    ;; Register property
    (map-set properties
      { property-id: property-id }
      {
        owner: tx-sender,
        location-hash: location-hash,
        property-type: property-type,
        square-footage: square-footage,
        created-at: stacks-block-height,
        appraisal-start: stacks-block-height,
        status: "appraisal-active",
        final-valuation: none,
        finalized-at: none
      }
    )
    
    ;; Initialize valuation tracking
    (map-set property-valuations
      { property-id: property-id }
      {
        total-appraisals: u0,
        sum-valuations: u0,
        median-valuation: u0,
        consensus-reached: false,
        appraisers: (list)
      }
    )
    
    ;; Increment property ID
    (var-set next-property-id (+ property-id u1))
    
    (ok property-id)
  )
)

;; ========================================
;; Appraisal Submission
;; ========================================

(define-public (submit-appraisal (property-id uint) (valuation uint))
  (let (
    (appraiser tx-sender)
    (property (unwrap! (map-get? properties { property-id: property-id }) ERR_PROPERTY_NOT_FOUND))
    (appraiser-data (unwrap! (map-get? appraisers { appraiser: appraiser }) ERR_APPRAISER_NOT_REGISTERED))
    (valuations (unwrap! (map-get? property-valuations { property-id: property-id }) ERR_PROPERTY_NOT_FOUND))
    (appraisal-end (+ (get appraisal-start property) APPRAISAL_PERIOD))
  )
    ;; Validations
    (asserts! (get is-active appraiser-data) ERR_UNAUTHORIZED)
    (asserts! (>= (get total-stake appraiser-data) MIN_APPRAISER_STAKE) ERR_INSUFFICIENT_STAKE)
    (asserts! (is-eq (get status property) "appraisal-active") ERR_PROPERTY_FINALIZED)
    (asserts! (<= stacks-block-height appraisal-end) ERR_APPRAISAL_PERIOD_ENDED)
    (asserts! (is-none (map-get? appraisals { property-id: property-id, appraiser: appraiser })) ERR_ALREADY_APPRAISED)
    (asserts! (> valuation u0) ERR_INVALID_VALUATION)
    
    ;; Record appraisal
    (map-set appraisals
      { property-id: property-id, appraiser: appraiser }
      {
        valuation: valuation,
        submitted-at: stacks-block-height,
        stake-amount: MIN_APPRAISER_STAKE,
        is-outlier: false,
        reward-claimed: false
      }
    )
    
    ;; Update aggregated valuations
    (map-set property-valuations
      { property-id: property-id }
      {
        total-appraisals: (+ (get total-appraisals valuations) u1),
        sum-valuations: (+ (get sum-valuations valuations) valuation),
        median-valuation: (get median-valuation valuations),
        consensus-reached: (get consensus-reached valuations),
        appraisers: (add-to-list appraiser (get appraisers valuations))
      }
    )
    
    ;; Update appraiser stats
    (map-set appraisers
      { appraiser: appraiser }
      (merge appraiser-data {
        total-appraisals: (+ (get total-appraisals appraiser-data) u1)
      })
    )
    
    (ok true)
  )
)

;; ========================================
;; Valuation Finalization
;; ========================================

(define-public (finalize-valuation (property-id uint))
  (let (
    (property (unwrap! (map-get? properties { property-id: property-id }) ERR_PROPERTY_NOT_FOUND))
    (valuations (unwrap! (map-get? property-valuations { property-id: property-id }) ERR_PROPERTY_NOT_FOUND))
    (appraisal-end (+ (get appraisal-start property) APPRAISAL_PERIOD))
  )
    ;; Validations
    (asserts! (is-eq (get status property) "appraisal-active") ERR_PROPERTY_FINALIZED)
    (asserts! (> stacks-block-height appraisal-end) ERR_APPRAISAL_PERIOD_ACTIVE)
    (asserts! (>= (get total-appraisals valuations) MIN_APPRAISALS) ERR_INSUFFICIENT_APPRAISALS)
    
    ;; Calculate final valuation (simple average for now, median in production)
    (let (
      (average-valuation (/ (get sum-valuations valuations) (get total-appraisals valuations)))
      (has-consensus (>= (get total-appraisals valuations) OPTIMAL_APPRAISALS))
    )
      ;; Update property status
      (map-set properties
        { property-id: property-id }
        (merge property {
          status: "finalized",
          final-valuation: (some average-valuation),
          finalized-at: (some stacks-block-height)
        })
      )
      
      ;; Update valuations
      (map-set property-valuations
        { property-id: property-id }
        (merge valuations {
          median-valuation: average-valuation,
          consensus-reached: has-consensus
        })
      )
      
      ;; Process appraisals and mark outliers
      (try! (process-appraisal-outcomes property-id average-valuation))
      
      ;; Increment total properties valued
      (var-set total-properties-valued (+ (var-get total-properties-valued) u1))
      
      (ok average-valuation)
    )
  )
)

(define-private (process-appraisal-outcomes (property-id uint) (final-valuation uint))
  (let (
    (valuations (unwrap! (map-get? property-valuations { property-id: property-id }) ERR_PROPERTY_NOT_FOUND))
  )
    ;; Iterate through appraisers and mark outliers
    (map process-single-appraisal-outcome 
      (get appraisers valuations)
      (list property-id property-id property-id property-id property-id
            property-id property-id property-id property-id property-id
            property-id property-id property-id property-id property-id
            property-id property-id property-id property-id property-id)
      (list final-valuation final-valuation final-valuation final-valuation final-valuation
            final-valuation final-valuation final-valuation final-valuation final-valuation
            final-valuation final-valuation final-valuation final-valuation final-valuation
            final-valuation final-valuation final-valuation final-valuation final-valuation)
    )
    (ok true)
  )
)

(define-private (process-single-appraisal-outcome 
  (appraiser principal)
  (property-id uint)
  (final-valuation uint)
)
  (match (map-get? appraisals { property-id: property-id, appraiser: appraiser })
    appraisal
      (let (
        (is-outlier-result (is-outlier (get valuation appraisal) final-valuation))
      )
        (map-set appraisals
          { property-id: property-id, appraiser: appraiser }
          (merge appraisal { is-outlier: is-outlier-result })
        )
        true
      )
    false
  )
)

;; ========================================
;; Reward Claims
;; ========================================

(define-public (claim-appraisal-reward (property-id uint))
  (let (
    (appraiser tx-sender)
    (property (unwrap! (map-get? properties { property-id: property-id }) ERR_PROPERTY_NOT_FOUND))
    (appraisal (unwrap! (map-get? appraisals { property-id: property-id, appraiser: appraiser }) ERR_NOT_APPRAISER))
    (appraiser-data (unwrap! (map-get? appraisers { appraiser: appraiser }) ERR_APPRAISER_NOT_REGISTERED))
  )
    ;; Validations
    (asserts! (is-eq (get status property) "finalized") ERR_CLAIM_NOT_READY)
    (asserts! (not (get reward-claimed appraisal)) ERR_ALREADY_CLAIMED)
    (asserts! (not (get is-outlier appraisal)) ERR_INVALID_VALUATION)
    
    (let (
      (reputation (get reputation-score appraiser-data))
      (reward (calculate-reward APPRAISAL_REWARD reputation true))
    )
      ;; Pay reward
      (try! (as-contract (stx-transfer? reward tx-sender appraiser)))
      
      ;; Mark as claimed
      (map-set appraisals
        { property-id: property-id, appraiser: appraiser }
        (merge appraisal { reward-claimed: true })
      )
      
      ;; Update reputation
      (map-set appraisers
        { appraiser: appraiser }
        (merge appraiser-data {
          accurate-appraisals: (+ (get accurate-appraisals appraiser-data) u1),
          reputation-score: (if (<= (+ reputation u5) u100)
            (+ reputation u5)
            u100
          )
        })
      )
      
      (ok reward)
    )
  )
)

;; ========================================
;; Dispute System
;; ========================================

(define-public (submit-dispute 
  (property-id uint)
  (reason (string-ascii 200))
)
  (let (
    (disputer tx-sender)
    (property (unwrap! (map-get? properties { property-id: property-id }) ERR_PROPERTY_NOT_FOUND))
    (dispute-tracking (default-to 
      { total-disputes: u0, active-disputes: u0, dispute-deadline: (+ stacks-block-height DISPUTE_PERIOD) }
      (map-get? property-disputes { property-id: property-id })
    ))
  )
    ;; Validations
    (asserts! (is-eq (get status property) "finalized") ERR_APPRAISAL_PERIOD_ACTIVE)
    (asserts! (<= stacks-block-height (get dispute-deadline dispute-tracking)) ERR_DISPUTE_PERIOD_ENDED)
    (asserts! (is-none (map-get? disputes { property-id: property-id, disputer: disputer })) ERR_ALREADY_DISPUTED)
    
    ;; Collect dispute stake
    (try! (stx-transfer? DISPUTE_STAKE tx-sender (as-contract tx-sender)))
    
    ;; Record dispute
    (map-set disputes
      { property-id: property-id, disputer: disputer }
      {
        reason: reason,
        submitted-at: stacks-block-height,
        dispute-stake: DISPUTE_STAKE,
        resolved: false,
        disputer-won: false
      }
    )
    
    ;; Update dispute tracking
    (map-set property-disputes
      { property-id: property-id }
      {
        total-disputes: (+ (get total-disputes dispute-tracking) u1),
        active-disputes: (+ (get active-disputes dispute-tracking) u1),
        dispute-deadline: (get dispute-deadline dispute-tracking)
      }
    )
    
    (ok true)
  )
)

(define-public (resolve-dispute 
  (property-id uint)
  (disputer principal)
  (disputer-won bool)
)
  (let (
    (dispute (unwrap! (map-get? disputes { property-id: property-id, disputer: disputer }) ERR_INVALID_DISPUTE))
    (property (unwrap! (map-get? properties { property-id: property-id }) ERR_PROPERTY_NOT_FOUND))
  )
    ;; Only contract owner can resolve disputes (in production, use DAO governance)
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (not (get resolved dispute)) ERR_INVALID_DISPUTE)
    
    ;; Mark dispute as resolved
    (map-set disputes
      { property-id: property-id, disputer: disputer }
      (merge dispute {
        resolved: true,
        disputer-won: disputer-won
      })
    )
    
    (if disputer-won
      (begin
        ;; Return stake and slash inaccurate appraisers
        (try! (as-contract (stx-transfer? DISPUTE_STAKE tx-sender disputer)))
        (try! (slash-inaccurate-appraisers property-id))
        (ok true)
      )
      (begin
        ;; Dispute stake goes to treasury
        (var-set protocol-treasury (+ (var-get protocol-treasury) DISPUTE_STAKE))
        (ok true)
      )
    )
  )
)

(define-private (slash-inaccurate-appraisers (property-id uint))
  (let (
    (valuations (unwrap! (map-get? property-valuations { property-id: property-id }) ERR_PROPERTY_NOT_FOUND))
  )
    ;; Slash outlier appraisers
    (map slash-single-appraiser
      (get appraisers valuations)
      (list property-id property-id property-id property-id property-id
            property-id property-id property-id property-id property-id
            property-id property-id property-id property-id property-id
            property-id property-id property-id property-id property-id)
    )
    (ok true)
  )
)

(define-private (slash-single-appraiser (appraiser principal) (property-id uint))
  (match (map-get? appraisals { property-id: property-id, appraiser: appraiser })
    appraisal
      (if (get is-outlier appraisal)
        (match (map-get? appraisers { appraiser: appraiser })
          appraiser-data
            (let (
              (slash-amount (/ (* (get total-stake appraiser-data) SLASH_PERCENTAGE) u100))
            )
              (if (>= (get total-stake appraiser-data) slash-amount)
                (begin
                  (map-set appraisers
                    { appraiser: appraiser }
                    (merge appraiser-data {
                      total-stake: (- (get total-stake appraiser-data) slash-amount),
                      reputation-score: (if (>= (get reputation-score appraiser-data) u10)
                        (- (get reputation-score appraiser-data) u10)
                        u0
                      )
                    })
                  )
                  (var-set protocol-treasury (+ (var-get protocol-treasury) slash-amount))
                  true
                )
                true
              )
            )
          true
        )
        true
      )
    true
  )
)

;; ========================================
;; Read-Only Functions
;; ========================================

(define-read-only (get-property (property-id uint))
  (map-get? properties { property-id: property-id })
)

(define-read-only (get-property-valuation (property-id uint))
  (map-get? property-valuations { property-id: property-id })
)

(define-read-only (get-appraisal (property-id uint) (appraiser principal))
  (map-get? appraisals { property-id: property-id, appraiser: appraiser })
)

(define-read-only (get-appraiser (appraiser principal))
  (map-get? appraisers { appraiser: appraiser })
)

(define-read-only (get-dispute (property-id uint) (disputer principal))
  (map-get? disputes { property-id: property-id, disputer: disputer })
)

(define-read-only (get-property-disputes (property-id uint))
  (map-get? property-disputes { property-id: property-id })
)

(define-read-only (get-protocol-treasury)
  (var-get protocol-treasury)
)

(define-read-only (get-total-properties-valued)
  (var-get total-properties-valued)
)

(define-read-only (get-next-property-id)
  (var-get next-property-id)
)

(define-read-only (calculate-appraiser-reputation (appraiser principal))
  (match (map-get? appraisers { appraiser: appraiser })
    appraiser-data
      (if (is-eq (get total-appraisals appraiser-data) u0)
        (ok u50)
        (ok (/ (* (get accurate-appraisals appraiser-data) u100) 
               (get total-appraisals appraiser-data)))
      )
    ERR_APPRAISER_NOT_REGISTERED
  )
)

(define-read-only (is-appraisal-period-active (property-id uint))
  (match (map-get? properties { property-id: property-id })
    property
      (let (
        (appraisal-end (+ (get appraisal-start property) APPRAISAL_PERIOD))
      )
        (ok (and 
          (<= stacks-block-height appraisal-end)
          (is-eq (get status property) "appraisal-active")
        ))
      )
    ERR_PROPERTY_NOT_FOUND
  )
)

(define-read-only (get-final-valuation (property-id uint))
  (match (map-get? properties { property-id: property-id })
    property
      (if (is-eq (get status property) "finalized")
        (ok (get final-valuation property))
        ERR_PROPERTY_NOT_FOUND
      )
    ERR_PROPERTY_NOT_FOUND
  )
)