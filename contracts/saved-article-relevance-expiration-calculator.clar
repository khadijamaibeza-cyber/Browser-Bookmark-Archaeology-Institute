;; title: saved-article-relevance-expiration-calculator
;; version: 1.0.0
;; summary: Determines when bookmarked content transitions from 'useful' to 'archaeological curiosity'
;; description: Calculates relevance expiration dates, tracks reading patterns, and provides content lifecycle analysis

;; traits
;;

;; token definitions
;;

;; constants
(define-constant ERR-UNAUTHORIZED (err u200))
(define-constant ERR-NOT-FOUND (err u201))
(define-constant ERR-INVALID-INPUT (err u202))
(define-constant ERR-ARTICLE-EXISTS (err u203))
(define-constant ERR-ARTICLE-NOT-FOUND (err u204))
(define-constant ERR-INVALID-TIMESTAMP (err u205))
(define-constant ERR-INVALID-CATEGORY (err u206))
(define-constant ERR-CALCULATION-ERROR (err u207))

(define-constant MAX-TITLE-LENGTH u200)
(define-constant MAX-URL-LENGTH u500)
(define-constant MAX-CATEGORY-LENGTH u50)
(define-constant MAX-DESCRIPTION-LENGTH u300)
(define-constant BASE-RELEVANCE-SCORE u100)
(define-constant RELEVANCE-DECAY-THRESHOLD u50)
(define-constant EXPIRATION-MULTIPLIER u86400) ;; Seconds in a day

;; Category-specific decay rates (per day)
(define-constant TECH-ARTICLE-DECAY-RATE u2)
(define-constant NEWS-ARTICLE-DECAY-RATE u10)
(define-constant TUTORIAL-DECAY-RATE u1)
(define-constant RESEARCH-DECAY-RATE u1)
(define-constant ENTERTAINMENT-DECAY-RATE u5)
(define-constant DEFAULT-DECAY-RATE u3)

;; data vars
(define-data-var article-counter uint u0)
(define-data-var total-expired-articles uint u0)
(define-data-var total-relevance-calculations uint u0)
(define-data-var contract-owner principal tx-sender)

;; data maps
(define-map saved-articles
    uint ;; article-id
    {
        title: (string-ascii 200),
        url: (string-ascii 500),
        category: (string-ascii 50),
        owner: principal,
        saved-at: uint,
        last-accessed: uint,
        access-count: uint,
        initial-relevance: uint,
        current-relevance: uint,
        expiration-date: uint,
        is-expired: bool,
        reading-progress: uint, ;; Percentage 0-100
        importance-rating: uint ;; 1-10 scale
    }
)

(define-map article-interactions
    {article-id: uint, interaction-id: uint}
    {
        interaction-type: (string-ascii 30), ;; "viewed", "read", "skipped", "shared"
        timestamp: uint,
        duration: uint, ;; Time spent in seconds
        context: (string-ascii 100)
    }
)

(define-map user-reading-patterns
    principal
    {
        total-articles: uint,
        expired-articles: uint,
        average-reading-time: uint,
        preferred-categories: (string-ascii 200),
        completion-rate: uint,
        last-cleanup: uint
    }
)

(define-map category-statistics
    (string-ascii 50)
    {
        total-articles: uint,
        average-lifespan: uint,
        decay-rate: uint,
        popularity-score: uint,
        expiration-accuracy: uint
    }
)

(define-map relevance-decay-curves
    {article-id: uint, checkpoint: uint}
    {
        timestamp: uint,
        relevance-score: uint,
        access-frequency: uint,
        decay-factor: uint,
        predicted-expiration: uint
    }
)

;; public functions
(define-public (save-article (title (string-ascii 200)) (url (string-ascii 500)) (category (string-ascii 50)) (importance uint))
    (let (
        (article-id (+ (var-get article-counter) u1))
        (current-time (unwrap! (get-stacks-block-info? time (- stacks-block-height u1)) ERR-INVALID-TIMESTAMP))
        (expiration-date (calculate-initial-expiration category importance current-time))
    )
        ;; Input validation
        (asserts! (> (len title) u0) ERR-INVALID-INPUT)
        (asserts! (<= (len title) MAX-TITLE-LENGTH) ERR-INVALID-INPUT)
        (asserts! (> (len url) u0) ERR-INVALID-INPUT)
        (asserts! (<= (len url) MAX-URL-LENGTH) ERR-INVALID-INPUT)
        (asserts! (> (len category) u0) ERR-INVALID-INPUT)
        (asserts! (<= (len category) MAX-CATEGORY-LENGTH) ERR-INVALID-INPUT)
        (asserts! (and (>= importance u1) (<= importance u10)) ERR-INVALID-INPUT)
        
        ;; Create the article
        (map-set saved-articles article-id {
            title: title,
            url: url,
            category: category,
            owner: tx-sender,
            saved-at: current-time,
            last-accessed: current-time,
            access-count: u1,
            initial-relevance: BASE-RELEVANCE-SCORE,
            current-relevance: BASE-RELEVANCE-SCORE,
            expiration-date: expiration-date,
            is-expired: false,
            reading-progress: u0,
            importance-rating: importance
        })
        
        ;; Update counter
        (var-set article-counter article-id)
        
        ;; Record interaction
        (try! (record-interaction article-id u1 "saved" u0 "Article bookmarked"))
        
        ;; Update user patterns
        (update-user-reading-patterns tx-sender)
        
        ;; Update category statistics
        (update-category-stats category)
        
        ;; Initialize decay curve
        (record-decay-checkpoint article-id u1 current-time BASE-RELEVANCE-SCORE)
        
        (ok article-id)
    )
)

(define-public (access-article (article-id uint) (reading-duration uint) (progress-update uint))
    (let (
        (article (unwrap! (map-get? saved-articles article-id) ERR-ARTICLE-NOT-FOUND))
        (current-time (unwrap! (get-stacks-block-info? time (- stacks-block-height u1)) ERR-INVALID-TIMESTAMP))
        (interaction-id (+ (get access-count article) u1))
    )
        ;; Authorization check
        (asserts! (is-eq (get owner article) tx-sender) ERR-UNAUTHORIZED)
        (asserts! (<= progress-update u100) ERR-INVALID-INPUT)
        
        ;; Update article stats
        (map-set saved-articles article-id 
            (merge article {
                last-accessed: current-time,
                access-count: (+ (get access-count article) u1),
                reading-progress: progress-update
            })
        )
        
        ;; Record interaction
        (try! (record-interaction article-id interaction-id "accessed" reading-duration "Article accessed"))
        
        ;; Recalculate relevance based on interaction
        (try! (update-relevance-score article-id))
        
        (ok true)
    )
)

(define-public (calculate-expiration (article-id uint))
    (let (
        (article (unwrap! (map-get? saved-articles article-id) ERR-ARTICLE-NOT-FOUND))
        (current-time (unwrap! (get-stacks-block-info? time (- stacks-block-height u1)) ERR-INVALID-TIMESTAMP))
        (time-since-saved (- current-time (get saved-at article)))
        (time-since-accessed (- current-time (get last-accessed article)))
        (decay-rate (get-category-decay-rate (get category article)))
        (new-relevance (calculate-current-relevance article current-time))
        (is-expired (<= new-relevance RELEVANCE-DECAY-THRESHOLD))
        (predicted-expiration (+ current-time (* (/ new-relevance decay-rate) EXPIRATION-MULTIPLIER)))
    )
        ;; Update article with new calculations
        (map-set saved-articles article-id 
            (merge article {
                current-relevance: new-relevance,
                is-expired: is-expired,
                expiration-date: predicted-expiration
            })
        )
        
        ;; Update global stats if newly expired
        (if (and is-expired (not (get is-expired article)))
            (var-set total-expired-articles (+ (var-get total-expired-articles) u1))
            true
        )
        
        ;; Record decay checkpoint
        (record-decay-checkpoint article-id (get access-count article) current-time new-relevance)
        
        ;; Update calculation counter
        (var-set total-relevance-calculations (+ (var-get total-relevance-calculations) u1))
        
        (ok {
            article-id: article-id,
            current-relevance: new-relevance,
            is-expired: is-expired,
            predicted-expiration: predicted-expiration,
            days-to-expiration: (/ (- predicted-expiration current-time) EXPIRATION-MULTIPLIER),
            decay-rate: decay-rate
        })
    )
)

(define-public (mark-article-read (article-id uint) (reading-time uint))
    (let (
        (article (unwrap! (map-get? saved-articles article-id) ERR-ARTICLE-NOT-FOUND))
        (current-time (unwrap! (get-stacks-block-info? time (- stacks-block-height u1)) ERR-INVALID-TIMESTAMP))
    )
        ;; Authorization check
        (asserts! (is-eq (get owner article) tx-sender) ERR-UNAUTHORIZED)
        
        ;; Update article as completed
        (map-set saved-articles article-id 
            (merge article {
                last-accessed: current-time,
                reading-progress: u100,
                current-relevance: (+ (get current-relevance article) u20) ;; Boost relevance for completed reads
            })
        )
        
        ;; Record completion interaction
        (try! (record-interaction article-id (+ (get access-count article) u1) "completed" reading-time "Article fully read"))
        
        ;; Update user reading patterns
        (update-user-reading-patterns tx-sender)
        
        (ok true)
    )
)

;; read only functions
(define-read-only (get-article-details (article-id uint))
    (map-get? saved-articles article-id)
)

(define-read-only (get-article-lifecycle (article-id uint))
    (let (
        (article (unwrap! (map-get? saved-articles article-id) ERR-ARTICLE-NOT-FOUND))
        (current-time (unwrap! (get-stacks-block-info? time (- stacks-block-height u1)) ERR-INVALID-TIMESTAMP))
        (age-in-days (/ (- current-time (get saved-at article)) EXPIRATION-MULTIPLIER))
        (relevance-decline (- (get initial-relevance article) (get current-relevance article)))
    )
        (ok {
            article-id: article-id,
            age-in-days: age-in-days,
            current-stage: (classify-lifecycle-stage article),
            relevance-decline: relevance-decline,
            predicted-lifespan: (/ (get expiration-date article) EXPIRATION-MULTIPLIER),
            interaction-frequency: (if (> age-in-days u0) (/ (get access-count article) age-in-days) u0)
        })
    )
)

(define-read-only (get-user-reading-stats (user principal))
    (map-get? user-reading-patterns user)
)

(define-read-only (get-category-insights (category (string-ascii 50)))
    (map-get? category-statistics category)
)

(define-read-only (get-relevance-curve (article-id uint))
    (let (
        (article (unwrap! (map-get? saved-articles article-id) ERR-ARTICLE-NOT-FOUND))
    )
        (ok {
            article-id: article-id,
            initial-relevance: (get initial-relevance article),
            current-relevance: (get current-relevance article),
            decline-rate: (calculate-decline-rate article-id),
            time-to-irrelevance: (calculate-time-to-irrelevance article-id)
        })
    )
)

(define-read-only (predict-cleanup-candidates (user principal) (threshold uint))
    (let (
        (user-stats (default-to 
            {total-articles: u0, expired-articles: u0, average-reading-time: u0,
             preferred-categories: "", completion-rate: u0, last-cleanup: u0}
            (map-get? user-reading-patterns user)
        ))
    )
        (ok {
            recommended-cleanup: (> (get expired-articles user-stats) threshold),
            cleanup-priority: (/ (* (get expired-articles user-stats) u100) (get total-articles user-stats)),
            suggested-action: (if (> (get completion-rate user-stats) u80) "selective-cleanup" "comprehensive-review")
        })
    )
)

(define-read-only (get-global-relevance-stats)
    (ok {
        total-articles: (var-get article-counter),
        total-expired: (var-get total-expired-articles),
        expiration-rate: (if (> (var-get article-counter) u0)
                            (/ (* (var-get total-expired-articles) u100) (var-get article-counter))
                            u0),
        total-calculations: (var-get total-relevance-calculations)
    })
)

;; private functions
(define-private (calculate-initial-expiration (category (string-ascii 50)) (importance uint) (created-time uint))
    (let (
        (base-lifespan (* u30 EXPIRATION-MULTIPLIER)) ;; 30 days base
        (importance-modifier (* importance u3 EXPIRATION-MULTIPLIER)) ;; 3 days per importance point
        (category-modifier (get-category-lifespan-modifier category))
    )
        (+ created-time base-lifespan importance-modifier category-modifier)
    )
)

(define-private (get-category-decay-rate (category (string-ascii 50)))
    (if (is-eq category "tech-article") TECH-ARTICLE-DECAY-RATE
        (if (is-eq category "news") NEWS-ARTICLE-DECAY-RATE
            (if (is-eq category "tutorial") TUTORIAL-DECAY-RATE
                (if (is-eq category "research") RESEARCH-DECAY-RATE
                    (if (is-eq category "entertainment") ENTERTAINMENT-DECAY-RATE
                        DEFAULT-DECAY-RATE
                    )
                )
            )
        )
    )
)

(define-private (get-category-lifespan-modifier (category (string-ascii 50)))
    (let (
        (base-modifier (* u7 EXPIRATION-MULTIPLIER)) ;; 7 days base modifier
    )
        (if (is-eq category "research") (* base-modifier u4) ;; Research lasts longer
            (if (is-eq category "tutorial") (* base-modifier u3) ;; Tutorials have good longevity
                (if (is-eq category "news") (/ base-modifier u2) ;; News expires faster
                    base-modifier
                )
            )
        )
    )
)

(define-private (calculate-current-relevance (article {title: (string-ascii 200), url: (string-ascii 500), category: (string-ascii 50), owner: principal, saved-at: uint, last-accessed: uint, access-count: uint, initial-relevance: uint, current-relevance: uint, expiration-date: uint, is-expired: bool, reading-progress: uint, importance-rating: uint}) (current-time uint))
    (let (
        (days-since-saved (/ (- current-time (get saved-at article)) EXPIRATION-MULTIPLIER))
        (days-since-accessed (/ (- current-time (get last-accessed article)) EXPIRATION-MULTIPLIER))
        (decay-rate (get-category-decay-rate (get category article)))
        (access-boost (if (> (* (get access-count article) u2) u30) u30 (* (get access-count article) u2)))
        (progress-boost (* (get reading-progress article) u20 (/ u1 u100)))
        (recency-penalty (* days-since-accessed decay-rate))
        (age-penalty (* days-since-saved u1))
    )
        (let (
            (calculated-relevance (- 
                (+ (get initial-relevance article) access-boost progress-boost)
                (+ recency-penalty age-penalty)
            ))
        )
            (if (> calculated-relevance u0) calculated-relevance u0)
        )
    )
)

(define-private (classify-lifecycle-stage (article {title: (string-ascii 200), url: (string-ascii 500), category: (string-ascii 50), owner: principal, saved-at: uint, last-accessed: uint, access-count: uint, initial-relevance: uint, current-relevance: uint, expiration-date: uint, is-expired: bool, reading-progress: uint, importance-rating: uint}))
    (let (
        (relevance (get current-relevance article))
        (progress (get reading-progress article))
    )
        (if (>= progress u100) "completed"
            (if (>= relevance u80) "highly-relevant"
                (if (>= relevance u60) "moderately-relevant"
                    (if (>= relevance u30) "declining-relevance"
                        "archaeological-curiosity"
                    )
                )
            )
        )
    )
)

(define-private (record-interaction (article-id uint) (interaction-id uint) (interaction-type (string-ascii 30)) (duration uint) (context (string-ascii 100)))
    (let (
        (current-time (unwrap! (get-stacks-block-info? time (- stacks-block-height u1)) ERR-INVALID-TIMESTAMP))
    )
        (map-set article-interactions {article-id: article-id, interaction-id: interaction-id} {
            interaction-type: interaction-type,
            timestamp: current-time,
            duration: duration,
            context: context
        })
        (ok true)
    )
)

(define-private (update-relevance-score (article-id uint))
    (let (
        (article (unwrap! (map-get? saved-articles article-id) ERR-ARTICLE-NOT-FOUND))
        (current-time (unwrap! (get-stacks-block-info? time (- stacks-block-height u1)) ERR-INVALID-TIMESTAMP))
        (new-relevance (calculate-current-relevance article current-time))
    )
        (map-set saved-articles article-id 
            (merge article {current-relevance: new-relevance})
        )
        (ok true)
    )
)

(define-private (record-decay-checkpoint (article-id uint) (checkpoint uint) (timestamp uint) (relevance uint))
    (let (
        (decay-rate (get-category-decay-rate "default")) ;; Get default decay rate
    )
        (map-set relevance-decay-curves {article-id: article-id, checkpoint: checkpoint} {
            timestamp: timestamp,
            relevance-score: relevance,
            access-frequency: checkpoint,
            decay-factor: decay-rate,
            predicted-expiration: (+ timestamp (* (/ relevance decay-rate) EXPIRATION-MULTIPLIER))
        })
        true
    )
)

(define-private (update-user-reading-patterns (user principal))
    (let (
        (current-patterns (default-to 
            {total-articles: u0, expired-articles: u0, average-reading-time: u0,
             preferred-categories: "", completion-rate: u0, last-cleanup: u0}
            (map-get? user-reading-patterns user)
        ))
        (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    )
        (map-set user-reading-patterns user 
            (merge current-patterns {
                total-articles: (+ (get total-articles current-patterns) u1),
                last-cleanup: current-time
            })
        )
        true
    )
)

(define-private (update-category-stats (category (string-ascii 50)))
    (let (
        (current-stats (default-to 
            {total-articles: u0, average-lifespan: u0, decay-rate: (get-category-decay-rate category),
             popularity-score: u0, expiration-accuracy: u0}
            (map-get? category-statistics category)
        ))
    )
        (map-set category-statistics category 
            (merge current-stats {
                total-articles: (+ (get total-articles current-stats) u1),
                popularity-score: (+ (get popularity-score current-stats) u1)
            })
        )
        true
    )
)

(define-private (calculate-decline-rate (article-id uint))
    ;; Simplified implementation - would calculate based on historical data points
    (get-category-decay-rate "default")
)

(define-private (calculate-time-to-irrelevance (article-id uint))
    ;; Simplified implementation - would use current relevance and decay rate
    u30 ;; Default 30 days
)
