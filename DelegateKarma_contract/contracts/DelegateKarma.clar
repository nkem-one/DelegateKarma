;; DelegateKarma
;; Quantifies DAO governance participation depth, proposal engagement,
;; and voting consistency per address.
;;
;; Karma is a composite score built from:
;;   - proposals created
;;   - votes cast
;;   - vote streak (consecutive periods with at least one vote)
;;   - delegation activity (delegating or being delegated to)
;;   - participation bonus multiplier (based on consistency rate)

;; ---------------------------------------------------------------------------
;; Constants
;; ---------------------------------------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-OWNER          (err u100))
(define-constant ERR-NOT-AUTHORIZED     (err u101))
(define-constant ERR-ALREADY-VOTED      (err u102))
(define-constant ERR-PROPOSAL-NOT-FOUND (err u103))
(define-constant ERR-PROPOSAL-CLOSED    (err u104))
(define-constant ERR-INVALID-PARAM      (err u105))
(define-constant ERR-SELF-DELEGATE      (err u106))
(define-constant ERR-ALREADY-REGISTERED (err u107))
(define-constant ERR-NOT-REGISTERED     (err u108))
(define-constant ERR-PERIOD-NOT-CLOSED  (err u109))

;; Karma weight constants
(define-constant WEIGHT-PROPOSAL-CREATED  u500)   ;; +500 karma per proposal created
(define-constant WEIGHT-VOTE-CAST         u100)   ;; +100 karma per vote cast
(define-constant WEIGHT-STREAK-BONUS      u50)    ;; +50 karma per period in active streak
(define-constant WEIGHT-DELEGATE-OUT      u25)    ;; +25 karma for delegating voting power
(define-constant WEIGHT-DELEGATE-IN       u75)    ;; +75 karma per unique delegator received
(define-constant WEIGHT-EARLY-VOTE-BONUS  u30)    ;; +30 karma for voting in first 10% of period

;; Period length in blocks (~1 day at 144 blocks/day on Stacks)
(define-constant BLOCKS-PER-PERIOD u144)

;; Maximum streak multiplier cap (10x)
(define-constant MAX-STREAK-MULTIPLIER u10)

;; ---------------------------------------------------------------------------
;; Data Variables
;; ---------------------------------------------------------------------------

(define-data-var proposal-nonce uint u0)
(define-data-var current-period  uint u0)
(define-data-var period-start-block uint u0)
(define-data-var governance-token principal CONTRACT-OWNER)
(define-data-var total-karma-distributed uint u0)

;; List of authorized proposers (governance contracts / admins)
(define-data-var authorized-submitters (list 10 principal) (list))

;; ---------------------------------------------------------------------------
;; Data Maps
;; ---------------------------------------------------------------------------

;; Participant registry
(define-map participants
  principal
  {
    registered-at-block  : uint,
    total-proposals      : uint,
    total-votes          : uint,
    total-karma          : uint,
    current-streak       : uint,
    longest-streak       : uint,
    last-active-period   : uint,
    delegate             : (optional principal),
    delegator-count      : uint,
    periods-participated : uint
  }
)

;; Proposals
(define-map proposals
  uint  ;; proposal-id
  {
    proposer           : principal,
    title              : (string-ascii 128),
    description        : (string-ascii 512),
    start-block        : uint,
    end-block          : uint,
    period             : uint,
    vote-count-for     : uint,
    vote-count-against : uint,
    vote-count-abstain : uint,
    is-open            : bool,
    karma-awarded      : bool
  }
)

;; Vote records: (voter, proposal-id) -> vote details
(define-map votes
  { voter: principal, proposal-id: uint }
  {
    vote-option    : (string-ascii 8),  ;; "for" | "against" | "abstain"
    voted-at-block : uint,
    is-early       : bool,
    karma-earned   : uint
  }
)

;; Per-period participation flags: (principal, period) -> bool
(define-map period-participation
  { participant: principal, period: uint }
  bool
)

;; Delegation map: delegator -> delegatee
(define-map delegations
  principal  ;; delegator
  principal  ;; delegatee
)

;; Karma ledger per period (for analytics)
(define-map period-karma-totals
  uint   ;; period
  uint   ;; total karma awarded in that period
)

;; ---------------------------------------------------------------------------
;; Private helpers
;; ---------------------------------------------------------------------------

;; Compute the current governance period based on block height
(define-private (get-current-period)
  (/ (- stacks-block-height (var-get period-start-block)) BLOCKS-PER-PERIOD)
)

;; Check whether a principal is an authorized submitter
(define-private (is-authorized (caller principal))
  (or
    (is-eq caller CONTRACT-OWNER)
    (is-some (index-of (var-get authorized-submitters) caller))
  )
)

;; Safe addition
(define-private (safe-add (a uint) (b uint))
  (+ a b)
)

;; Clamp a uint to a maximum value
(define-private (clamp-max (val uint) (max-val uint))
  (if (> val max-val) max-val val)
)

;; Determine whether a vote block falls in the early window (first 10% of period)
(define-private (is-early-vote (proposal-start uint) (proposal-end uint) (voted-at uint))
  (let ((window-len (/ (- proposal-end proposal-start) u10)))
    (< voted-at (+ proposal-start window-len))
  )
)

;; Calculate bonus multiplier from streak (1x base + 0.1x per period, capped at 10x)
;; Returns multiplier in basis points (10000 = 1.0x)
(define-private (streak-multiplier (streak uint))
  (let ((raw (+ u10000 (* streak u1000))))
    (* (clamp-max (/ raw u1000) MAX-STREAK-MULTIPLIER) u1000)
  )
)

;; Update streak for a participant entering a new period
(define-private (update-streak (addr principal) (period uint))
  (match (map-get? participants addr)
    participant
      (let (
        (last-period (get last-active-period participant))
        (cur-streak  (get current-streak participant))
        (long-streak (get longest-streak participant))
        (new-streak
          (if (is-eq last-period (- period u1))
            (+ cur-streak u1)
            u1
          )
        )
        (new-longest (if (> new-streak long-streak) new-streak long-streak))
      )
        (map-set participants addr
          (merge participant {
            current-streak    : new-streak,
            longest-streak    : new-longest,
            last-active-period: period
          })
        )
        new-streak
      )
    u0
  )
)

;; Award karma to a participant and update totals
(define-private (award-karma (addr principal) (amount uint) (period uint))
  (match (map-get? participants addr)
    participant
      (let (
        (new-total    (safe-add (get total-karma participant) amount))
        (period-total (default-to u0 (map-get? period-karma-totals period)))
      )
        (map-set participants addr
          (merge participant { total-karma: new-total })
        )
        (map-set period-karma-totals period (safe-add period-total amount))
        (var-set total-karma-distributed (safe-add (var-get total-karma-distributed) amount))
      )
    false
  )
)

;; Mark a period as participated for streak tracking
(define-private (mark-period-participation (addr principal) (period uint))
  (map-set period-participation { participant: addr, period: period } true)
)

;; ---------------------------------------------------------------------------
;; Administrative functions
;; ---------------------------------------------------------------------------

;; Initialize the contract (call once after deployment)
(define-public (initialize (governance-tk principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (var-set governance-token governance-tk)
    (var-set period-start-block stacks-block-height)
    (var-set current-period u0)
    (ok true)
  )
)

;; Add an authorized submitter
(define-public (add-authorized-submitter (submitter principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (let ((current-list (var-get authorized-submitters)))
      (asserts! (is-none (index-of current-list submitter)) ERR-ALREADY-REGISTERED)
      (var-set authorized-submitters
        (unwrap! (as-max-len? (append current-list submitter) u10) ERR-INVALID-PARAM)
      )
      (ok true)
    )
  )
)

;; Advance to the next governance period
(define-public (advance-period)
  (begin
    (asserts! (is-authorized tx-sender) ERR-NOT-AUTHORIZED)
    (let ((expected-new-period (get-current-period)))
      (asserts! (> expected-new-period (var-get current-period)) ERR-PERIOD-NOT-CLOSED)
      (var-set current-period expected-new-period)
      (ok expected-new-period)
    )
  )
)

;; ---------------------------------------------------------------------------
;; Participant registration
;; ---------------------------------------------------------------------------

(define-public (register)
  (let ((addr tx-sender))
    (asserts! (is-none (map-get? participants addr)) ERR-ALREADY-REGISTERED)
    (map-set participants addr {
      registered-at-block  : stacks-block-height,
      total-proposals      : u0,
      total-votes          : u0,
      total-karma          : u0,
      current-streak       : u0,
      longest-streak       : u0,
      last-active-period   : u0,
      delegate             : none,
      delegator-count      : u0,
      periods-participated : u0
    })
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Delegation
;; ---------------------------------------------------------------------------

;; Delegate voting power to another registered participant
(define-public (delegate-to (delegatee principal))
  (let (
    (delegator tx-sender)
    (period    (get-current-period))
  )
    (asserts! (is-some (map-get? participants delegator)) ERR-NOT-REGISTERED)
    (asserts! (is-some (map-get? participants delegatee)) ERR-NOT-REGISTERED)
    (asserts! (not (is-eq delegator delegatee)) ERR-SELF-DELEGATE)

    ;; Remove previous delegation if any
    (match (map-get? delegations delegator)
      old-delegatee
        (match (map-get? participants old-delegatee)
          old-data
            (map-set participants old-delegatee
              (merge old-data {
                delegator-count: (if (> (get delegator-count old-data) u0)
                                    (- (get delegator-count old-data) u1)
                                    u0)
              })
            )
          false
        )
      false
    )

    ;; Record new delegation
    (map-set delegations delegator delegatee)

    ;; Update delegator's record
    (match (map-get? participants delegator)
      del-data
        (map-set participants delegator
          (merge del-data { delegate: (some delegatee) })
        )
      false
    )

    ;; Increment delegatee's delegator-count
    (match (map-get? participants delegatee)
      tee-data
        (map-set participants delegatee
          (merge tee-data {
            delegator-count: (+ (get delegator-count tee-data) u1)
          })
        )
      false
    )

    ;; Award karma for delegating
    (award-karma delegator WEIGHT-DELEGATE-OUT period)
    ;; Award karma to delegatee for receiving a delegation
    (award-karma delegatee WEIGHT-DELEGATE-IN period)

    (ok true)
  )
)

;; Remove an existing delegation
(define-public (undelegate)
  (let ((delegator tx-sender))
    (asserts! (is-some (map-get? participants delegator)) ERR-NOT-REGISTERED)
    (match (map-get? delegations delegator)
      old-delegatee
        (begin
          ;; Decrement delegatee count
          (match (map-get? participants old-delegatee)
            tee-data
              (map-set participants old-delegatee
                (merge tee-data {
                  delegator-count: (if (> (get delegator-count tee-data) u0)
                                      (- (get delegator-count tee-data) u1)
                                      u0)
                })
              )
            false
          )
          ;; Clear delegation
          (map-delete delegations delegator)
          (match (map-get? participants delegator)
            del-data
              (map-set participants delegator
                (merge del-data { delegate: none })
              )
            false
          )
          (ok true)
        )
      ERR-NOT-REGISTERED
    )
  )
)

;; ---------------------------------------------------------------------------
;; Proposal management
;; ---------------------------------------------------------------------------

;; Create a new proposal
(define-public (create-proposal
  (title            (string-ascii 128))
  (description      (string-ascii 512))
  (duration-blocks  uint)
)
  (let (
    (proposer   tx-sender)
    (period     (get-current-period))
    (pid        (+ (var-get proposal-nonce) u1))
    (start-blk  stacks-block-height)
    (end-blk    (+ stacks-block-height duration-blocks))
  )
    (asserts! (is-some (map-get? participants proposer)) ERR-NOT-REGISTERED)
    (asserts! (> duration-blocks u0)    ERR-INVALID-PARAM)
    (asserts! (<= duration-blocks u1440) ERR-INVALID-PARAM) ;; max ~10 days

    (var-set proposal-nonce pid)

    (map-set proposals pid {
      proposer           : proposer,
      title              : title,
      description        : description,
      start-block        : start-blk,
      end-block          : end-blk,
      period             : period,
      vote-count-for     : u0,
      vote-count-against : u0,
      vote-count-abstain : u0,
      is-open            : true,
      karma-awarded      : false
    })

    ;; Update proposer stats
    (match (map-get? participants proposer)
      p-data
        (begin
          (mark-period-participation proposer period)
          (update-streak proposer period)
          (map-set participants proposer
            (merge p-data {
              total-proposals      : (+ (get total-proposals p-data) u1),
              periods-participated : (+ (get periods-participated p-data) u1)
            })
          )
          ;; Award base karma for creating a proposal
          (award-karma proposer WEIGHT-PROPOSAL-CREATED period)
        )
      false
    )

    (ok pid)
  )
)

;; Close a proposal (authorized submitters or proposer only)
(define-public (close-proposal (proposal-id uint))
  (match (map-get? proposals proposal-id)
    prop
      (begin
        (asserts!
          (or (is-authorized tx-sender) (is-eq tx-sender (get proposer prop)))
          ERR-NOT-AUTHORIZED
        )
        (asserts! (get is-open prop) ERR-PROPOSAL-CLOSED)
        (map-set proposals proposal-id (merge prop { is-open: false }))
        (ok true)
      )
    ERR-PROPOSAL-NOT-FOUND
  )
)

;; ---------------------------------------------------------------------------
;; Voting
;; ---------------------------------------------------------------------------

;; Cast a vote on a proposal.
;; vote-option must be "for", "against", or "abstain"
(define-public (cast-vote (proposal-id uint) (vote-option (string-ascii 8)))
  (let (
    (voter  tx-sender)
    (period (get-current-period))
  )
    (asserts! (is-some (map-get? participants voter)) ERR-NOT-REGISTERED)

    (match (map-get? proposals proposal-id)
      prop
        (begin
          (asserts! (get is-open prop) ERR-PROPOSAL-CLOSED)
          (asserts! (<= stacks-block-height (get end-block prop)) ERR-PROPOSAL-CLOSED)
          (asserts!
            (or
              (is-eq vote-option "for")
              (is-eq vote-option "against")
              (is-eq vote-option "abstain")
            )
            ERR-INVALID-PARAM
          )
          (asserts!
            (is-none (map-get? votes { voter: voter, proposal-id: proposal-id }))
            ERR-ALREADY-VOTED
          )

          (let (
            (early            (is-early-vote (get start-block prop) (get end-block prop) stacks-block-height))
            (base-karma       WEIGHT-VOTE-CAST)
            (early-bonus      (if early WEIGHT-EARLY-VOTE-BONUS u0))
            (new-streak       (update-streak voter period))
            (streak-bonus     (* new-streak WEIGHT-STREAK-BONUS))
            (total-vote-karma (+ base-karma (+ early-bonus streak-bonus)))
          )
            ;; Record the vote
            (map-set votes { voter: voter, proposal-id: proposal-id } {
              vote-option    : vote-option,
              voted-at-block : stacks-block-height,
              is-early       : early,
              karma-earned   : total-vote-karma
            })

            ;; Update proposal vote tallies
            (map-set proposals proposal-id
              (if (is-eq vote-option "for")
                (merge prop { vote-count-for: (+ (get vote-count-for prop) u1) })
                (if (is-eq vote-option "against")
                  (merge prop { vote-count-against: (+ (get vote-count-against prop) u1) })
                  (merge prop { vote-count-abstain: (+ (get vote-count-abstain prop) u1) })
                )
              )
            )

            ;; Update participant stats
            (match (map-get? participants voter)
              v-data
                (begin
                  (mark-period-participation voter period)
                  (map-set participants voter
                    (merge v-data {
                      total-votes          : (+ (get total-votes v-data) u1),
                      periods-participated : (+ (get periods-participated v-data) u1)
                    })
                  )
                  (award-karma voter total-vote-karma period)
                )
              false
            )

            (ok total-vote-karma)
          )
        )
      ERR-PROPOSAL-NOT-FOUND
    )
  )
)

;; ---------------------------------------------------------------------------
;; Karma calculation (read-only)
;; ---------------------------------------------------------------------------

;; Compute a participation rate in basis points (0-10000)
;; Defined as: periods-participated / max(current-period, 1) * 10000
(define-read-only (get-participation-rate (addr principal))
  (match (map-get? participants addr)
    p-data
      (let (
        (periods-in    (get periods-participated p-data))
        (total-periods (if (> (get-current-period) u0) (get-current-period) u1))
      )
        (/ (* periods-in u10000) total-periods)
      )
    u0
  )
)

;; Compute the full karma score for an address (snapshot)
(define-read-only (compute-karma-score (addr principal))
  (match (map-get? participants addr)
    p-data
      (let (
        (base-karma         (get total-karma p-data))
        (participation-rate (get-participation-rate addr))
        ;; Participation multiplier: 0.5x to 2.0x based on rate (5000-20000 bp)
        (part-mult          (+ u5000 (/ (* participation-rate u15000) u10000)))
        ;; Apply multiplier: (base-karma * part-mult) / 10000
        (adjusted-karma     (/ (* base-karma part-mult) u10000))
        ;; Streak layer
        (streak-layer       (/ (* (get current-streak p-data) WEIGHT-STREAK-BONUS u100) u10000))
      )
        (+ adjusted-karma streak-layer)
      )
    u0
  )
)

;; ---------------------------------------------------------------------------
;; Read-only getters
;; ---------------------------------------------------------------------------

(define-read-only (get-participant (addr principal))
  (map-get? participants addr)
)

(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals proposal-id)
)

(define-read-only (get-vote (voter principal) (proposal-id uint))
  (map-get? votes { voter: voter, proposal-id: proposal-id })
)

(define-read-only (get-delegation (delegator principal))
  (map-get? delegations delegator)
)

(define-read-only (get-period-participation (addr principal) (period uint))
  (default-to false (map-get? period-participation { participant: addr, period: period }))
)

(define-read-only (get-current-period-info)
  {
    period             : (get-current-period),
    start-block        : (var-get period-start-block),
    current-block      : stacks-block-height,
    blocks-per-period  : BLOCKS-PER-PERIOD,
    blocks-into-period : (mod (- stacks-block-height (var-get period-start-block)) BLOCKS-PER-PERIOD)
  }
)

(define-read-only (get-global-stats)
  {
    total-proposals         : (var-get proposal-nonce),
    total-karma-distributed : (var-get total-karma-distributed),
    current-period          : (get-current-period),
    governance-token        : (var-get governance-token)
  }
)

(define-read-only (get-period-karma (period uint))
  (default-to u0 (map-get? period-karma-totals period))
)

;; Convenience alias - returns karma score for an address
(define-read-only (karma-of (addr principal))
  (compute-karma-score addr)
)

;; Returns all rank metrics for an address in a single tuple
(define-read-only (get-rank-metrics (addr principal))
  (match (map-get? participants addr)
    p-data
      (some {
        addr                  : addr,
        karma-score           : (compute-karma-score addr),
        total-proposals       : (get total-proposals p-data),
        total-votes           : (get total-votes p-data),
        current-streak        : (get current-streak p-data),
        longest-streak        : (get longest-streak p-data),
        participation-rate-bp : (get-participation-rate addr),
        delegator-count       : (get delegator-count p-data),
        has-delegate          : (is-some (get delegate p-data))
      })
    none
  )
)
