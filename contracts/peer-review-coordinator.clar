;; peer-review-coordinator
;; Coordinate physician peer review, quality concerns, corrective actions, and outcome tracking

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-case-not-found (err u102))
(define-constant err-concern-not-found (err u103))
(define-constant err-action-plan-not-found (err u104))
(define-constant err-invalid-status (err u105))
(define-constant err-already-exists (err u106))
(define-constant err-invalid-severity (err u107))
(define-constant err-reviewer-not-assigned (err u108))
(define-constant err-case-already-closed (err u109))
(define-constant err-invalid-outcome (err u110))

;; Data Variables
(define-data-var case-id-nonce uint u0)
(define-data-var concern-id-nonce uint u0)
(define-data-var action-plan-id-nonce uint u0)
(define-data-var admin-count uint u0)

;; Data Maps

;; Peer review cases
(define-map peer-review-cases
    { case-id: uint }
    {
        physician: principal,
        case-type: (string-ascii 50),
        description: (string-utf8 500),
        status: (string-ascii 20),
        reviewer: (optional principal),
        initiated-by: principal,
        initiated-at: uint,
        closed-at: (optional uint),
        confidential: bool
    }
)

;; Quality concerns
(define-map quality-concerns
    { concern-id: uint }
    {
        case-id: uint,
        physician: principal,
        concern-type: (string-ascii 50),
        severity: (string-ascii 20),
        description: (string-utf8 500),
        reported-by: principal,
        reported-at: uint,
        status: (string-ascii 20),
        resolution-notes: (optional (string-utf8 500))
    }
)

;; Corrective action plans
(define-map corrective-action-plans
    { plan-id: uint }
    {
        concern-id: uint,
        physician: principal,
        action-items: (string-utf8 1000),
        deadline: uint,
        created-by: principal,
        created-at: uint,
        status: (string-ascii 20),
        completion-notes: (optional (string-utf8 500)),
        completed-at: (optional uint)
    }
)

;; Review outcomes
(define-map review-outcomes
    { case-id: uint }
    {
        outcome-type: (string-ascii 50),
        decision: (string-utf8 500),
        action-required: bool,
        recorded-by: principal,
        recorded-at: uint,
        follow-up-date: (optional uint)
    }
)

;; Administrator permissions
(define-map administrators
    { admin: principal }
    { authorized: bool }
)

;; Case access log for audit trail
(define-map case-access-log
    { case-id: uint, accessor: principal, access-time: uint }
    { action: (string-ascii 50) }
)

;; Read-only functions

(define-read-only (get-case (case-id uint))
    (map-get? peer-review-cases { case-id: case-id })
)

(define-read-only (get-concern (concern-id uint))
    (map-get? quality-concerns { concern-id: concern-id })
)

(define-read-only (get-action-plan (plan-id uint))
    (map-get? corrective-action-plans { plan-id: plan-id })
)

(define-read-only (get-outcome (case-id uint))
    (map-get? review-outcomes { case-id: case-id })
)

(define-read-only (is-administrator (user principal))
    (default-to false (get authorized (map-get? administrators { admin: user })))
)

(define-read-only (get-case-count)
    (var-get case-id-nonce)
)

(define-read-only (get-concern-count)
    (var-get concern-id-nonce)
)

(define-read-only (get-action-plan-count)
    (var-get action-plan-id-nonce)
)

(define-read-only (can-access-case (case-id uint) (user principal))
    (let
        (
            (case-data (unwrap! (get-case case-id) false))
        )
        (or
            (is-eq user contract-owner)
            (is-administrator user)
            (is-eq user (get physician case-data))
            (is-eq user (get initiated-by case-data))
            (match (get reviewer case-data) reviewer-principal (is-eq user reviewer-principal) false)
        )
    )
)

;; Public functions

;; Initialize administrator
(define-public (add-administrator (new-admin principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (is-none (map-get? administrators { admin: new-admin })) err-already-exists)
        (map-set administrators { admin: new-admin } { authorized: true })
        (var-set admin-count (+ (var-get admin-count) u1))
        (ok true)
    )
)

(define-public (remove-administrator (admin principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set administrators { admin: admin } { authorized: false })
        (ok true)
    )
)

;; Create new peer review case
(define-public (create-peer-review-case 
    (physician principal)
    (case-type (string-ascii 50))
    (description (string-utf8 500))
    (confidential bool))
    (let
        (
            (new-case-id (+ (var-get case-id-nonce) u1))
        )
        (asserts! (is-administrator tx-sender) err-not-authorized)
        (map-set peer-review-cases
            { case-id: new-case-id }
            {
                physician: physician,
                case-type: case-type,
                description: description,
                status: "open",
                reviewer: none,
                initiated-by: tx-sender,
                initiated-at: burn-block-height,
                closed-at: none,
                confidential: confidential
            }
        )
        (var-set case-id-nonce new-case-id)
        (ok new-case-id)
    )
)

;; Assign reviewer to case
(define-public (assign-reviewer (case-id uint) (reviewer principal))
    (let
        (
            (case-data (unwrap! (get-case case-id) err-case-not-found))
        )
        (asserts! (is-administrator tx-sender) err-not-authorized)
        (asserts! (is-eq (get status case-data) "open") err-case-already-closed)
        (map-set peer-review-cases
            { case-id: case-id }
            (merge case-data { reviewer: (some reviewer), status: "in-review" })
        )
        (ok true)
    )
)

;; Log quality concern
(define-public (log-quality-concern
    (case-id uint)
    (physician principal)
    (concern-type (string-ascii 50))
    (severity (string-ascii 20))
    (description (string-utf8 500)))
    (let
        (
            (new-concern-id (+ (var-get concern-id-nonce) u1))
            (case-data (unwrap! (get-case case-id) err-case-not-found))
        )
        (asserts! (can-access-case case-id tx-sender) err-not-authorized)
        (asserts! (or (is-eq severity "low") (is-eq severity "medium") (is-eq severity "high") (is-eq severity "critical")) err-invalid-severity)
        (map-set quality-concerns
            { concern-id: new-concern-id }
            {
                case-id: case-id,
                physician: physician,
                concern-type: concern-type,
                severity: severity,
                description: description,
                reported-by: tx-sender,
                reported-at: burn-block-height,
                status: "open",
                resolution-notes: none
            }
        )
        (var-set concern-id-nonce new-concern-id)
        (ok new-concern-id)
    )
)

;; Create corrective action plan
(define-public (create-corrective-action-plan
    (concern-id uint)
    (action-items (string-utf8 1000))
    (deadline uint))
    (let
        (
            (new-plan-id (+ (var-get action-plan-id-nonce) u1))
            (concern-data (unwrap! (get-concern concern-id) err-concern-not-found))
        )
        (asserts! (is-administrator tx-sender) err-not-authorized)
        (map-set corrective-action-plans
            { plan-id: new-plan-id }
            {
                concern-id: concern-id,
                physician: (get physician concern-data),
                action-items: action-items,
                deadline: deadline,
                created-by: tx-sender,
                created-at: burn-block-height,
                status: "active",
                completion-notes: none,
                completed-at: none
            }
        )
        (var-set action-plan-id-nonce new-plan-id)
        (ok new-plan-id)
    )
)

;; Update action plan status
(define-public (update-action-plan-status
    (plan-id uint)
    (new-status (string-ascii 20))
    (completion-notes (optional (string-utf8 500))))
    (let
        (
            (plan-data (unwrap! (get-action-plan plan-id) err-action-plan-not-found))
        )
        (asserts! (is-administrator tx-sender) err-not-authorized)
        (asserts! (or (is-eq new-status "active") (is-eq new-status "completed") (is-eq new-status "extended") (is-eq new-status "cancelled")) err-invalid-status)
        (map-set corrective-action-plans
            { plan-id: plan-id }
            (merge plan-data {
                status: new-status,
                completion-notes: completion-notes,
                completed-at: (if (is-eq new-status "completed") (some burn-block-height) none)
            })
        )
        (ok true)
    )
)

;; Record review outcome
(define-public (record-review-outcome
    (case-id uint)
    (outcome-type (string-ascii 50))
    (decision (string-utf8 500))
    (action-required bool)
    (follow-up-date (optional uint)))
    (let
        (
            (case-data (unwrap! (get-case case-id) err-case-not-found))
        )
        (asserts! (can-access-case case-id tx-sender) err-not-authorized)
        (asserts! (is-eq (get status case-data) "in-review") err-invalid-status)
        (map-set review-outcomes
            { case-id: case-id }
            {
                outcome-type: outcome-type,
                decision: decision,
                action-required: action-required,
                recorded-by: tx-sender,
                recorded-at: burn-block-height,
                follow-up-date: follow-up-date
            }
        )
        (ok true)
    )
)

;; Close peer review case
(define-public (close-case (case-id uint))
    (let
        (
            (case-data (unwrap! (get-case case-id) err-case-not-found))
        )
        (asserts! (is-administrator tx-sender) err-not-authorized)
        (asserts! (not (is-eq (get status case-data) "closed")) err-case-already-closed)
        (map-set peer-review-cases
            { case-id: case-id }
            (merge case-data {
                status: "closed",
                closed-at: (some burn-block-height)
            })
        )
        (ok true)
    )
)

;; Resolve quality concern
(define-public (resolve-quality-concern
    (concern-id uint)
    (resolution-notes (string-utf8 500)))
    (let
        (
            (concern-data (unwrap! (get-concern concern-id) err-concern-not-found))
        )
        (asserts! (is-administrator tx-sender) err-not-authorized)
        (map-set quality-concerns
            { concern-id: concern-id }
            (merge concern-data {
                status: "resolved",
                resolution-notes: (some resolution-notes)
            })
        )
        (ok true)
    )
)

;; Log case access for audit trail
(define-public (log-case-access (case-id uint) (action (string-ascii 50)))
    (let
        (
            (case-data (unwrap! (get-case case-id) err-case-not-found))
        )
        (asserts! (can-access-case case-id tx-sender) err-not-authorized)
        (map-set case-access-log
            { case-id: case-id, accessor: tx-sender, access-time: burn-block-height }
            { action: action }
        )
        (ok true)
    )
)

;; Update case status
(define-public (update-case-status (case-id uint) (new-status (string-ascii 20)))
    (let
        (
            (case-data (unwrap! (get-case case-id) err-case-not-found))
        )
        (asserts! (is-administrator tx-sender) err-not-authorized)
        (asserts! (or (is-eq new-status "open") (is-eq new-status "in-review") (is-eq new-status "pending") (is-eq new-status "closed")) err-invalid-status)
        (map-set peer-review-cases
            { case-id: case-id }
            (merge case-data { status: new-status })
        )
        (ok true)
    )
)
