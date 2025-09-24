;; cultural-artifact-registry
;; Decentralized preservation of cultural moments, trends, and societal snapshots for historical research
;; This contract manages categorized artifact storage with community voting and curation mechanisms

;; Error constants
(define-constant ERR-UNAUTHORIZED (err u200))
(define-constant ERR-ARTIFACT-NOT-FOUND (err u201))
(define-constant ERR-ALREADY-VOTED (err u202))
(define-constant ERR-INVALID-CATEGORY (err u203))
(define-constant ERR-INSUFFICIENT-STAKE (err u204))
(define-constant ERR-ARTIFACT-LOCKED (err u205))
(define-constant ERR-INVALID-CURATOR (err u206))
(define-constant ERR-VOTING-PERIOD-ENDED (err u207))
(define-constant ERR-INSUFFICIENT-VOTES (err u208))

;; Category constants
(define-constant CATEGORY-HISTORICAL u1)
(define-constant CATEGORY-CULTURAL u2)
(define-constant CATEGORY-TECHNOLOGICAL u3)
(define-constant CATEGORY-SOCIAL u4)
(define-constant CATEGORY-ARTISTIC u5)
(define-constant CATEGORY-SCIENTIFIC u6)

;; Data structures
(define-map artifacts
  { artifact-id: uint }
  {
    creator: principal,
    title: (string-utf8 128),
    description: (string-utf8 512),
    category: uint,
    content-hash: (buff 32),
    metadata-uri: (string-utf8 256),
    creation-time: uint,
    preservation-period: uint,
    stake-amount: uint,
    is-verified: bool,
    verification-score: uint,
    total-votes: uint,
    positive-votes: uint,
    tags: (list 10 (string-utf8 32))
  }
)

(define-map artifact-content
  { artifact-id: uint }
  { 
    encrypted-data: (buff 4096),
    access-key-hash: (buff 32)
  }
)

(define-map votes
  { artifact-id: uint, voter: principal }
  {
    vote-type: bool, ;; true for positive, false for negative
    vote-weight: uint,
    vote-time: uint,
    comment: (optional (string-utf8 256))
  }
)

(define-map curators
  { curator: principal }
  {
    reputation-score: uint,
    artifacts-curated: uint,
    successful-verifications: uint,
    total-stake: uint,
    is-active: bool
  }
)

(define-map category-stats
  { category: uint }
  {
    total-artifacts: uint,
    verified-artifacts: uint,
    total-stake: uint
  }
)

(define-map user-artifacts
  { creator: principal }
  { artifact-list: (list 50 uint) }
)

(define-map search-index
  { keyword: (string-utf8 32) }
  { artifact-list: (list 100 uint) }
)

;; Contract data
(define-data-var next-artifact-id uint u1)
(define-data-var total-artifacts uint u0)
(define-data-var contract-admin principal tx-sender)
(define-data-var minimum-stake uint u5000000) ;; 5 STX minimum
(define-data-var voting-period uint u1008) ;; 1 week in blocks
(define-data-var verification-threshold uint u10) ;; Minimum votes for verification
(define-data-var curator-min-stake uint u10000000) ;; 10 STX to become curator

;; Private helper functions
(define-private (is-admin)
  (is-eq tx-sender (var-get contract-admin))
)

(define-private (is-valid-category (category uint))
  (and (>= category u1) (<= category u6))
)

(define-private (calculate-verification-score (positive uint) (total uint))
  (if (is-eq total u0)
    u0
    (/ (* positive u100) total)
  )
)

(define-private (add-artifact-to-user-list (creator principal) (artifact-id uint))
  (let (
    (current-list (match (map-get? user-artifacts { creator: creator })
      some-data some-data
      { artifact-list: (list) }
    ))
  )
    (map-set user-artifacts
      { creator: creator }
      {
        artifact-list: (unwrap! (as-max-len? 
          (append (get artifact-list current-list) artifact-id) 
          u50) 
          false
        )
      }
    )
    true
  )
)

(define-private (update-category-stats (category uint) (verified bool) (stake uint))
  (let (
    (current-stats (match (map-get? category-stats { category: category })
      some-stats some-stats
      { total-artifacts: u0, verified-artifacts: u0, total-stake: u0 }
    ))
  )
    (map-set category-stats
      { category: category }
      {
        total-artifacts: (+ (get total-artifacts current-stats) u1),
        verified-artifacts: (+ (get verified-artifacts current-stats) (if verified u1 u0)),
        total-stake: (+ (get total-stake current-stats) stake)
      }
    )
    true
  )
)

(define-private (add-to-search-index (keyword (string-utf8 32)) (artifact-id uint))
  (let (
    (current-list (match (map-get? search-index { keyword: keyword })
      some-list some-list
      { artifact-list: (list) }
    ))
  )
    (map-set search-index
      { keyword: keyword }
      {
        artifact-list: (unwrap! (as-max-len? 
          (append (get artifact-list current-list) artifact-id) 
          u100) 
          false
        )
      }
    )
    true
  )
)

;; Public functions

;; Register as a curator
(define-public (register-curator)
  (let (
    (stake-amount (var-get curator-min-stake))
  )
    (asserts! (>= (stx-get-balance tx-sender) stake-amount) ERR-INSUFFICIENT-STAKE)
    
    ;; Transfer stake
    (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
    
    ;; Register curator
    (map-set curators
      { curator: tx-sender }
      {
        reputation-score: u100, ;; Starting reputation
        artifacts-curated: u0,
        successful-verifications: u0,
        total-stake: stake-amount,
        is-active: true
      }
    )
    
    (ok true)
  )
)

;; Submit cultural artifact
(define-public (submit-artifact
    (title (string-utf8 128))
    (description (string-utf8 512))
    (category uint)
    (content-hash (buff 32))
    (encrypted-data (buff 4096))
    (access-key-hash (buff 32))
    (metadata-uri (string-utf8 256))
    (preservation-period uint)
    (tags (list 10 (string-utf8 32)))
  )
  (let (
    (artifact-id (var-get next-artifact-id))
    (creation-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (stake-amount (var-get minimum-stake))
  )
    ;; Validate inputs
    (asserts! (is-valid-category category) ERR-INVALID-CATEGORY)
    (asserts! (>= (stx-get-balance tx-sender) stake-amount) ERR-INSUFFICIENT-STAKE)
    (asserts! (>= preservation-period u86400) ERR-INVALID-CATEGORY) ;; At least 1 day
    
    ;; Transfer stake
    (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
    
    ;; Create artifact record
    (map-set artifacts
      { artifact-id: artifact-id }
      {
        creator: tx-sender,
        title: title,
        description: description,
        category: category,
        content-hash: content-hash,
        metadata-uri: metadata-uri,
        creation-time: creation-time,
        preservation-period: preservation-period,
        stake-amount: stake-amount,
        is-verified: false,
        verification-score: u0,
        total-votes: u0,
        positive-votes: u0,
        tags: tags
      }
    )
    
    ;; Store encrypted content
    (map-set artifact-content
      { artifact-id: artifact-id }
      {
        encrypted-data: encrypted-data,
        access-key-hash: access-key-hash
      }
    )
    
    ;; Update user artifact list
    (add-artifact-to-user-list tx-sender artifact-id)
    
    ;; Update category stats
    (update-category-stats category false stake-amount)
    
    ;; Add tags to search index
    (map add-to-search-index tags (list artifact-id artifact-id artifact-id artifact-id artifact-id artifact-id artifact-id artifact-id artifact-id artifact-id))
    
    ;; Update counters
    (var-set next-artifact-id (+ artifact-id u1))
    (var-set total-artifacts (+ (var-get total-artifacts) u1))
    
    (ok artifact-id)
  )
)

;; Vote on artifact for community curation
(define-public (vote-on-artifact (artifact-id uint) (vote-positive bool) (comment (optional (string-utf8 256))))
  (let (
    (artifact-data (unwrap! (map-get? artifacts { artifact-id: artifact-id }) ERR-ARTIFACT-NOT-FOUND))
    (curator-data (unwrap! (map-get? curators { curator: tx-sender }) ERR-INVALID-CURATOR))
    (vote-weight (get reputation-score curator-data))
  )
    ;; Check if already voted
    (asserts! (is-none (map-get? votes { artifact-id: artifact-id, voter: tx-sender })) ERR-ALREADY-VOTED)
    
    ;; Check if curator is active
    (asserts! (get is-active curator-data) ERR-INVALID-CURATOR)
    
    ;; Check voting period
    (let ((time-since-creation (- stacks-block-height (/ (get creation-time artifact-data) u600))))
      (asserts! (<= time-since-creation (var-get voting-period)) ERR-VOTING-PERIOD-ENDED)
    )
    
    ;; Record vote
    (map-set votes
      { artifact-id: artifact-id, voter: tx-sender }
      {
        vote-type: vote-positive,
        vote-weight: vote-weight,
        vote-time: (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))),
        comment: comment
      }
    )
    
    ;; Update artifact vote counts
    (let (
      (new-total-votes (+ (get total-votes artifact-data) u1))
      (new-positive-votes (+ (get positive-votes artifact-data) (if vote-positive u1 u0)))
    )
      (map-set artifacts
        { artifact-id: artifact-id }
        (merge artifact-data {
          total-votes: new-total-votes,
          positive-votes: new-positive-votes,
          verification-score: (calculate-verification-score new-positive-votes new-total-votes),
          is-verified: (and 
            (>= new-total-votes (var-get verification-threshold))
            (>= (calculate-verification-score new-positive-votes new-total-votes) u70)
          )
        })
      )
    )
    
    ;; Update curator stats
    (map-set curators
      { curator: tx-sender }
      (merge curator-data {
        artifacts-curated: (+ (get artifacts-curated curator-data) u1)
      })
    )
    
    (ok true)
  )
)

;; Access verified artifact content
(define-public (access-artifact-content (artifact-id uint))
  (let (
    (artifact-data (unwrap! (map-get? artifacts { artifact-id: artifact-id }) ERR-ARTIFACT-NOT-FOUND))
    (content-data (unwrap! (map-get? artifact-content { artifact-id: artifact-id }) ERR-ARTIFACT-NOT-FOUND))
  )
    ;; Check if artifact is verified or if caller is the creator
    (asserts! (or 
      (get is-verified artifact-data)
      (is-eq tx-sender (get creator artifact-data))
    ) ERR-UNAUTHORIZED)
    
    (ok {
      encrypted-data: (get encrypted-data content-data),
      access-key-hash: (get access-key-hash content-data),
      artifact-info: artifact-data
    })
  )
)

;; Read-only functions

(define-read-only (get-artifact-info (artifact-id uint))
  (map-get? artifacts { artifact-id: artifact-id })
)

(define-read-only (get-user-artifacts (creator principal))
  (map-get? user-artifacts { creator: creator })
)

(define-read-only (get-curator-info (curator principal))
  (map-get? curators { curator: curator })
)

(define-read-only (get-category-stats (category uint))
  (map-get? category-stats { category: category })
)

(define-read-only (search-by-keyword (keyword (string-utf8 32)))
  (map-get? search-index { keyword: keyword })
)

(define-read-only (get-vote-info (artifact-id uint) (voter principal))
  (map-get? votes { artifact-id: artifact-id, voter: voter })
)

(define-read-only (get-verified-artifacts-by-category (category uint))
  (let (
    (stats (unwrap! (map-get? category-stats { category: category }) (err u404)))
  )
    (ok (get verified-artifacts stats))
  )
)

(define-read-only (get-contract-stats)
  {
    total-artifacts: (var-get total-artifacts),
    next-artifact-id: (var-get next-artifact-id),
    minimum-stake: (var-get minimum-stake),
    voting-period: (var-get voting-period),
    verification-threshold: (var-get verification-threshold)
  }
)

;; Admin functions

(define-public (set-minimum-stake (new-minimum uint))
  (begin
    (asserts! (is-admin) ERR-UNAUTHORIZED)
    (var-set minimum-stake new-minimum)
    (ok true)
  )
)

(define-public (set-voting-period (new-period uint))
  (begin
    (asserts! (is-admin) ERR-UNAUTHORIZED)
    (var-set voting-period new-period)
    (ok true)
  )
)

(define-public (set-verification-threshold (new-threshold uint))
  (begin
    (asserts! (is-admin) ERR-UNAUTHORIZED)
    (var-set verification-threshold new-threshold)
    (ok true)
  )
)
