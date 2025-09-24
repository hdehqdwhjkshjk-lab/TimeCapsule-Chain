;; time-locked-storage-vault
;; Smart contract with cryptographic time locks ensuring content remains sealed until specified future dates
;; This contract provides secure, time-based access controls for digital content storage

;; Error constants
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-VAULT-NOT-FOUND (err u101))
(define-constant ERR-VAULT-STILL-LOCKED (err u102))
(define-constant ERR-VAULT-ALREADY-EXISTS (err u103))
(define-constant ERR-INVALID-UNLOCK-TIME (err u104))
(define-constant ERR-VAULT-ALREADY-UNLOCKED (err u105))
(define-constant ERR-INSUFFICIENT-BALANCE (err u106))
(define-constant ERR-INVALID-BENEFICIARY (err u107))

;; Data structures
(define-map vaults
  { vault-id: uint }
  {
    owner: principal,
    content-hash: (buff 32),
    unlock-height: uint,
    unlock-time: uint,
    beneficiary: (optional principal),
    is-unlocked: bool,
    creation-time: uint,
    deposit-amount: uint,
    metadata: (string-utf8 256)
  }
)

(define-map vault-contents
  { vault-id: uint }
  { encrypted-content: (buff 2048) }
)

(define-map user-vaults
  { owner: principal }
  { vault-count: uint, vault-list: (list 100 uint) }
)

(define-map beneficiary-vaults
  { beneficiary: principal }
  { vault-list: (list 50 uint) }
)

;; Contract data
(define-data-var next-vault-id uint u1)
(define-data-var total-vaults uint u0)
(define-data-var contract-owner principal tx-sender)
(define-data-var minimum-deposit uint u1000000) ;; 1 STX minimum
(define-data-var service-fee-percentage uint u100) ;; 1% service fee

;; Private helper functions
(define-private (is-contract-owner)
  (is-eq tx-sender (var-get contract-owner))
)

(define-private (calculate-service-fee (amount uint))
  (/ (* amount (var-get service-fee-percentage)) u10000)
)

(define-private (add-vault-to-user-list (owner principal) (vault-id uint))
  (let (
    (current-data (match (map-get? user-vaults { owner: owner })
      some-data some-data
      { vault-count: u0, vault-list: (list) }
    ))
  )
    (map-set user-vaults
      { owner: owner }
      {
        vault-count: (+ (get vault-count current-data) u1),
        vault-list: (unwrap! (as-max-len? 
          (append (get vault-list current-data) vault-id) 
          u100) 
          false
        )
      }
    )
    true
  )
)

(define-private (add-vault-to-beneficiary-list (beneficiary principal) (vault-id uint))
  (let (
    (current-data (match (map-get? beneficiary-vaults { beneficiary: beneficiary })
      some-data some-data
      { vault-list: (list) }
    ))
  )
    (map-set beneficiary-vaults
      { beneficiary: beneficiary }
      {
        vault-list: (unwrap! (as-max-len? 
          (append (get vault-list current-data) vault-id) 
          u50) 
          false
        )
      }
    )
    true
  )
)

(define-private (is-time-lock-expired (unlock-time uint) (unlock-height uint))
  (or 
    (>= stacks-block-height unlock-height)
    (>= (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))) unlock-time)
  )
)

;; Public functions

;; Create a new time-locked vault
(define-public (create-vault 
    (content-hash (buff 32))
    (encrypted-content (buff 2048))
    (unlock-height uint)
    (unlock-time uint)
    (beneficiary (optional principal))
    (metadata (string-utf8 256))
  )
  (let (
    (vault-id (var-get next-vault-id))
    (creation-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (deposit-amount (stx-get-balance tx-sender))
  )
    ;; Validate inputs
    (asserts! (>= unlock-height (+ stacks-block-height u144)) ERR-INVALID-UNLOCK-TIME) ;; At least 1 day
    (asserts! (>= unlock-time (+ creation-time u86400)) ERR-INVALID-UNLOCK-TIME) ;; At least 1 day
    (asserts! (>= deposit-amount (var-get minimum-deposit)) ERR-INSUFFICIENT-BALANCE)
    
    ;; Transfer deposit with service fee
    (let ((service-fee (calculate-service-fee deposit-amount)))
      (try! (stx-transfer? service-fee tx-sender (var-get contract-owner)))
      (try! (stx-transfer? (- deposit-amount service-fee) tx-sender (as-contract tx-sender)))
    )
    
    ;; Create vault record
    (map-set vaults
      { vault-id: vault-id }
      {
        owner: tx-sender,
        content-hash: content-hash,
        unlock-height: unlock-height,
        unlock-time: unlock-time,
        beneficiary: beneficiary,
        is-unlocked: false,
        creation-time: creation-time,
        deposit-amount: deposit-amount,
        metadata: metadata
      }
    )
    
    ;; Store encrypted content
    (map-set vault-contents
      { vault-id: vault-id }
      { encrypted-content: encrypted-content }
    )
    
    ;; Update user vault list
    (add-vault-to-user-list tx-sender vault-id)
    
    ;; Update beneficiary vault list if specified
    (match beneficiary
      some-beneficiary (add-vault-to-beneficiary-list some-beneficiary vault-id)
      true
    )
    
    ;; Update counters
    (var-set next-vault-id (+ vault-id u1))
    (var-set total-vaults (+ (var-get total-vaults) u1))
    
    (ok vault-id)
  )
)

;; Unlock and retrieve vault content
(define-public (unlock-vault (vault-id uint))
  (let (
    (vault-data (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
    (vault-content (unwrap! (map-get? vault-contents { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
  )
    ;; Check authorization - either owner or beneficiary after unlock time
    (asserts! (or 
      (is-eq tx-sender (get owner vault-data))
      (and 
        (is-some (get beneficiary vault-data))
        (is-eq tx-sender (unwrap-panic (get beneficiary vault-data)))
        (is-time-lock-expired (get unlock-time vault-data) (get unlock-height vault-data))
      )
    ) ERR-UNAUTHORIZED)
    
    ;; Check if vault is still locked
    (asserts! (not (get is-unlocked vault-data)) ERR-VAULT-ALREADY-UNLOCKED)
    
    ;; Check if time lock has expired
    (asserts! (is-time-lock-expired (get unlock-time vault-data) (get unlock-height vault-data)) ERR-VAULT-STILL-LOCKED)
    
    ;; Mark vault as unlocked
    (map-set vaults
      { vault-id: vault-id }
      (merge vault-data { is-unlocked: true })
    )
    
    ;; Return deposit to owner (minus service fees already deducted)
    (let ((return-amount (- (get deposit-amount vault-data) (calculate-service-fee (get deposit-amount vault-data)))))
      (try! (as-contract (stx-transfer? return-amount tx-sender (get owner vault-data))))
    )
    
    (ok (get encrypted-content vault-content))
  )
)

;; Emergency unlock by owner (with penalty)
(define-public (emergency-unlock (vault-id uint))
  (let (
    (vault-data (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
    (vault-content (unwrap! (map-get? vault-contents { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
  )
    ;; Only vault owner can emergency unlock
    (asserts! (is-eq tx-sender (get owner vault-data)) ERR-UNAUTHORIZED)
    (asserts! (not (get is-unlocked vault-data)) ERR-VAULT-ALREADY-UNLOCKED)
    
    ;; Mark vault as unlocked
    (map-set vaults
      { vault-id: vault-id }
      (merge vault-data { is-unlocked: true })
    )
    
    ;; Apply 50% penalty for emergency unlock
    (let ((penalty-amount (/ (get deposit-amount vault-data) u2)))
      (try! (as-contract (stx-transfer? penalty-amount tx-sender (var-get contract-owner))))
    )
    
    (ok (get encrypted-content vault-content))
  )
)

;; Read-only functions

(define-read-only (get-vault-info (vault-id uint))
  (map-get? vaults { vault-id: vault-id })
)

(define-read-only (get-user-vaults (user principal))
  (map-get? user-vaults { owner: user })
)

(define-read-only (get-beneficiary-vaults (beneficiary principal))
  (map-get? beneficiary-vaults { beneficiary: beneficiary })
)

(define-read-only (get-total-vaults)
  (var-get total-vaults)
)

(define-read-only (get-next-vault-id)
  (var-get next-vault-id)
)

(define-read-only (is-vault-unlockable (vault-id uint))
  (match (map-get? vaults { vault-id: vault-id })
    vault-data (and 
      (not (get is-unlocked vault-data))
      (is-time-lock-expired (get unlock-time vault-data) (get unlock-height vault-data))
    )
    false
  )
)

(define-read-only (get-contract-stats)
  {
    total-vaults: (var-get total-vaults),
    next-vault-id: (var-get next-vault-id),
    minimum-deposit: (var-get minimum-deposit),
    service-fee-percentage: (var-get service-fee-percentage)
  }
)

;; Admin functions

(define-public (set-minimum-deposit (new-minimum uint))
  (begin
    (asserts! (is-contract-owner) ERR-UNAUTHORIZED)
    (var-set minimum-deposit new-minimum)
    (ok true)
  )
)

(define-public (set-service-fee (new-fee uint))
  (begin
    (asserts! (is-contract-owner) ERR-UNAUTHORIZED)
    (asserts! (<= new-fee u1000) ERR-UNAUTHORIZED) ;; Max 10% fee
    (var-set service-fee-percentage new-fee)
    (ok true)
  )
)
