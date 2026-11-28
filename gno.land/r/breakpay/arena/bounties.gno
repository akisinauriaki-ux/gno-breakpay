package arena

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/breakpay/core"
)

// CreateBounty creates an Engine 1 deterministic /p/ code bounty locked with
// real ugnot upfront. Supports all three mathematically exact modes:
//   - ModeInvariant (round-trip, conservation, crash-freedom)
//   - ModeDifferential (beat a reference algorithm)
//   - ModeWitness (hard-to-compute, fast O(N) check)
func CreateBounty(
	cur realm,
	title string,
	description string,
	mode core.VerificationMode,
	smokeInputs []string,
	minBond int64,
	challengeBlocks int64,
	livenessBlocks int64,
	commitThreshold int64,
	spec core.SpecCheckFunc,
) uint64 {
	enterGuard()
	defer exitGuard()

	core.ValidateText("title", title, core.MaxTitleBytes)
	core.ValidateText("description", description, 300)
	if !mode.Valid() {
		panic("invalid verification mode")
	}
	if spec == nil {
		panic("spec checker must not be nil")
	}
	if len(smokeInputs) > core.MaxSmokeInputs {
		panic("too many smoke inputs")
	}
	for _, s := range smokeInputs {
		core.ValidateInput(s)
	}
	if minBond <= 0 {
		panic("minBond must be positive")
	}
	if challengeBlocks < core.MinChallengeBlocks {
		panic("challengeBlocks below minimum")
	}
	if livenessBlocks < core.MinLivenessBlocks {
		panic("livenessBlocks below minimum")
	}
	if commitThreshold < 0 {
		panic("commitThreshold must be non-negative")
	}

	prize := claimReceivedUGNOT(cur, 1)

	// Copy smokeInputs defensively so external slice mutations cannot alter spec.
	copiedSmoke := make([]string, len(smokeInputs))
	copy(copiedSmoke, smokeInputs)

	id := uint64(len(bounties) + 1)
	b := &Bounty{
		ID:              id,
		Title:           title,
		Description:     description,
		Mode:            mode,
		Sponsor:         cur.Previous().Address(),
		Prize:           prize,
		MinBond:         minBond,
		ChallengeBlocks: challengeBlocks,
		LivenessBlocks:  livenessBlocks,
		CommitThreshold: commitThreshold,
		SmokeInputs:     copiedSmoke,
		Spec:            spec,
		Status:          BountyOpen,
		CreatedAtHeight: runtime.ChainHeight(),
	}
	bounties = append(bounties, b)

	chain.Emit(
		"BreakPayBountyCreated",
		"bountyID", strconv.FormatUint(id, 10),
		"mode", mode.String(),
		"prize", strconv.FormatInt(prize, 10),
		"minBond", strconv.FormatInt(minBond, 10),
	)
	return id
}

// safeInvokePure executes a pure /p/ function value inside a tightly scoped
// standard Go recover() boundary (NO revive() — 100% compatible with live Onyx
// nodes where ReviveEnabled == false).
func safeInvokePure(fn core.SolverFunc, input string) (out string, panicked bool, panicMsg string) {
	defer func() {
		if r := recover(); r != nil {
			panicked = true
			if s, ok := r.(string); ok {
				panicMsg = s
			} else {
				panicMsg = "non-string panic"
			}
		}
	}()
	out = fn(input)
	return out, false, ""
}

// evaluateCandidate runs Dual-Call Determinism + Panic + Spec verification on
// one input. Running fn(input) twice detects stateful closures that try to
// behave differently across calls.
func evaluateCandidate(fn core.SolverFunc, spec core.SpecCheckFunc, input string) (broken bool, reason string) {
	out1, pan1, msg1 := safeInvokePure(fn, input)
	out2, pan2, msg2 := safeInvokePure(fn, input)
	if pan1 {
		return true, "panic: " + msg1
	}
	if pan2 {
		return true, "panic on repeat call: " + msg2
	}
	if out1 != out2 {
		return true, "non-deterministic closure: out1=" + out1 + " out2=" + out2
	}
	if !spec(input, out1) {
		return true, "spec violation: output=" + out1
	}
	return false, ""
}

// SubmitSolver enters a pure /p/ function into the Glass Cage with a refundable
// security bond (>= bounty.MinBond). Smoke tests run immediately at submission
// time so blatantly broken junk is rejected at the door.
func SubmitSolver(cur realm, bountyID uint64, pkgPath string, fn core.SolverFunc) uint64 {
	enterGuard()
	defer exitGuard()

	b := mustGetBounty(bountyID)
	if b.Status != BountyOpen {
		panic("bounty is not open")
	}
	if len(b.SubIDs) >= core.MaxSubmissionsPerBounty {
		panic("bounty reached max submissions cap")
	}
	core.ValidateText("pkgPath", pkgPath, core.MaxPkgPathBytes)
	if fn == nil {
		panic("solver function must not be nil")
	}

	// Gate 0: run all public smoke inputs before accepting the bond.
	for _, sm := range b.SmokeInputs {
		if broken, reason := evaluateCandidate(fn, b.Spec, sm); broken {
			panic("failed smoke test on input " + sm + ": " + reason)
		}
	}

	bond := claimReceivedUGNOT(cur, b.MinBond)
	now := runtime.ChainHeight()
	subID := uint64(len(submissions) + 1)
	s := &Submission{
		ID:                subID,
		BountyID:          bountyID,
		Owner:             cur.Previous().Address(),
		PkgPath:           pkgPath,
		Fn:                fn,
		Bond:              bond,
		SubmittedAtHeight: now,
		ChallengeEndsAt:   core.SafeAddInt64(now, b.ChallengeBlocks),
		Status:            SubActive,
	}
	submissions = append(submissions, s)
	b.SubIDs = append(b.SubIDs, subID)

	chain.Emit(
		"BreakPaySolverSubmitted",
		"bountyID", strconv.FormatUint(bountyID, 10),
		"subID", strconv.FormatUint(subID, 10),
		"pkgPath", pkgPath,
		"bond", strconv.FormatInt(bond, 10),
	)
	return subID
}

// BreakFast is Path 1 (1-Click Fast Kill) for low-stakes/demo submissions where
// sub.Bond < bounty.CommitThreshold (or CommitThreshold == 0). Executes
// fn(input) live inside recover(), slashes on crash/non-determinism/spec-fail,
// and wires 95% of the spammer's bond directly to the Breaker.
func BreakFast(cur realm, subID uint64, input string) (bool, string) {
	enterGuard()
	defer exitGuard()

	s := mustGetSubmission(subID)
	b := mustGetBounty(s.BountyID)
	if b.CommitThreshold > 0 && s.Bond >= b.CommitThreshold {
		panic("high-bond submission requires 2-step commit-reveal (CommitBreak -> RevealBreak)")
	}
	return executeSlashAttempt(cur, b, s, input)
}

// CommitBreak is Step 1 of anti-front-running Commit-Reveal for high-value
// submissions. commitHash must equal core.ComputeCommitHash(subID, caller, salt, input).
func CommitBreak(cur realm, subID uint64, commitHash string) {
	enterGuard()
	defer exitGuard()

	s := mustGetSubmission(subID)
	b := mustGetBounty(s.BountyID)
	if b.Status != BountyOpen {
		panic("bounty is not open")
	}
	if s.Status != SubActive {
		panic("submission is not active")
	}
	if !core.IsValidHex64(commitHash) {
		panic("commitHash must be 64-char lowercase hex sha256")
	}
	key := commitKey(subID, cur.Previous().Address())
	commits[key] = &CommitRecord{
		Hash:         commitHash,
		CommitHeight: runtime.ChainHeight(),
		Used:         false,
	}
	chain.Emit(
		"BreakPayCommitRecorded",
		"subID", strconv.FormatUint(subID, 10),
		"breaker", string(cur.Previous().Address()),
	)
}

// RevealBreak is Step 2 of anti-front-running Commit-Reveal. Must be called in
// a strictly later block than CommitBreak so mempool observers cannot steal
// the counter-example input.
func RevealBreak(cur realm, subID uint64, salt string, input string) (bool, string) {
	enterGuard()
	defer exitGuard()

	s := mustGetSubmission(subID)
	b := mustGetBounty(s.BountyID)
	caller := cur.Previous().Address()
	key := commitKey(subID, caller)
	rec, exists := commits[key]
	if !exists {
		panic("no commit found for caller")
	}
	if rec.Used {
		panic("commit already used")
	}
	if runtime.ChainHeight() <= rec.CommitHeight {
		panic("reveal must occur at least 1 block after commit")
	}
	if !core.VerifyCommitHash(rec.Hash, subID, caller, salt, input) {
		panic("commit hash mismatch")
	}
	rec.Used = true
	return executeSlashAttempt(cur, b, s, input)
}

func executeSlashAttempt(cur realm, b *Bounty, s *Submission, input string) (bool, string) {
	if b.Status != BountyOpen {
		panic("bounty is not open")
	}
	if s.Status != SubActive {
		panic("submission is not active")
	}
	core.ValidateInput(input)

	broken, reason := evaluateCandidate(s.Fn, b.Spec, input)
	if !broken {
		return false, "survived"
	}
	slashSubmission(cur, s, cur.Previous().Address(), input, reason)
	return true, reason
}

// slashSubmission applies strict Checks-Effects-Interactions slashing:
// 95% goes to breaker; 5% stays in protocolFees (making self-breaking negative EV
// and ensuring sponsors NEVER profit from slashed bonds).
func slashSubmission(cur realm, s *Submission, breaker address, input string, reason string) {
	bond := s.Bond
	reward, fee := core.SplitSlashBond(bond)

	s.Status = SubSlashed
	s.Bond = 0
	s.Breaker = breaker
	s.BreakInput = input
	s.BreakReason = reason
	s.BreakerReward = reward

	protocolFees = core.SafeAddInt64(protocolFees, fee)
	totalSlashed = core.SafeAddInt64(totalSlashed, bond)
	totalPaidOut = core.SafeAddInt64(totalPaidOut, reward)

	releaseUGNOT(cur, breaker, reward)
	chain.Emit(
		"BreakPaySolverSlashed",
		"bountyID", strconv.FormatUint(s.BountyID, 10),
		"subID", strconv.FormatUint(s.ID, 10),
		"breaker", string(breaker),
		"reward", strconv.FormatInt(reward, 10),
		"reason", reason,
	)
}

// ChallengeLiveness is Path 2 (Trustless Gas-Bomb / Cross-Realm Abort Kill).
// If a malicious solver hides `for {}` (causing Out-Of-Gas on BreakFast) or an
// unrecoverable cross-realm abort, the Challenger cheaply stores `input` here
// with a 10% anti-griefing bond and starts a K-block termination countdown.
func ChallengeLiveness(cur realm, subID uint64, input string) uint64 {
	enterGuard()
	defer exitGuard()

	s := mustGetSubmission(subID)
	b := mustGetBounty(s.BountyID)
	if b.Status != BountyOpen {
		panic("bounty is not open")
	}
	if s.Status != SubActive {
		panic("submission is not active")
	}
	if s.OpenChallenges >= core.MaxOpenChallengesPerSub {
		panic("submission reached max concurrent liveness challenges")
	}
	core.ValidateInput(input)

	needBond := core.LivenessChallengerBond(s.Bond)
	chBond := claimReceivedUGNOT(cur, needBond)

	now := runtime.ChainHeight()
	cid := uint64(len(challenges) + 1)
	ch := &LivenessChallenge{
		ID:             cid,
		SubID:          subID,
		Challenger:     cur.Previous().Address(),
		ChallengerBond: chBond,
		Input:          input,
		CreatedHeight:  now,
		DeadlineHeight: core.SafeAddInt64(now, b.LivenessBlocks),
		Status:         LivenessOpen,
	}
	challenges = append(challenges, ch)
	s.OpenChallenges++

	chain.Emit(
		"BreakPayLivenessChallenged",
		"challengeID", strconv.FormatUint(cid, 10),
		"subID", strconv.FormatUint(subID, 10),
		"deadlineHeight", strconv.FormatInt(ch.DeadlineHeight, 10),
	)
	return cid
}

// ProveTermination lets the solver (or anyone) resolve an open LivenessChallenge
// by executing sub.Fn(ch.Input) on-chain before the deadline.
//   - If the solver finishes cleanly AND passes determinism + spec -> challenge
//     fails and the solver collects the false challenger's anti-griefing bond.
//   - If the solver panics/fails spec -> solver is slashed immediately and the
//     challenger gets their bond back PLUS 95% of the solver's bond.
//   - If the solver has `for {}` -> this tx exceeds block MaxGas (impossible to
//     execute), guaranteeing automatic slashing via ClaimLivenessDefault!
func ProveTermination(cur realm, challengeID uint64) (survived bool, note string) {
	enterGuard()
	defer exitGuard()

	ch := mustGetChallenge(challengeID)
	if ch.Status != LivenessOpen {
		panic("challenge is not open")
	}
	s := mustGetSubmission(ch.SubID)
	b := mustGetBounty(s.BountyID)

	// If submission was already slashed by someone else, simply refund challenger.
	if s.Status != SubActive {
		ch.Status = LivenessSlashedInvalid
		ch.Note = "submission already inactive; challenger refunded"
		if s.OpenChallenges > 0 {
			s.OpenChallenges--
		}
		refund := ch.ChallengerBond
		ch.ChallengerBond = 0
		releaseUGNOT(cur, ch.Challenger, refund)
		return false, ch.Note
	}
	if runtime.ChainHeight() >= ch.DeadlineHeight {
		panic("liveness deadline already passed")
	}

	broken, reason := evaluateCandidate(s.Fn, b.Spec, ch.Input)
	s.OpenChallenges--
	chBond := ch.ChallengerBond
	ch.ChallengerBond = 0

	if !broken {
		ch.Status = LivenessProvenAlive
		ch.Note = "proven terminating and valid"
		releaseUGNOT(cur, s.Owner, chBond)
		return true, ch.Note
	}

	ch.Status = LivenessSlashedInvalid
	ch.Note = "failed during termination proof: " + reason
	releaseUGNOT(cur, ch.Challenger, chBond)
	slashSubmission(cur, s, ch.Challenger, ch.Input, ch.Note)
	return false, ch.Note
}

// ClaimLivenessDefault automatically slashes a gas-bomb or unrecoverable-abort
// solver once the liveness countdown expires without a termination proof.
func ClaimLivenessDefault(cur realm, challengeID uint64) {
	enterGuard()
	defer exitGuard()

	ch := mustGetChallenge(challengeID)
	if ch.Status != LivenessOpen {
		panic("challenge is not open")
	}
	if runtime.ChainHeight() < ch.DeadlineHeight {
		panic("liveness deadline not yet reached")
	}
	s := mustGetSubmission(ch.SubID)
	if s.OpenChallenges > 0 {
		s.OpenChallenges--
	}

	chBond := ch.ChallengerBond
	ch.ChallengerBond = 0

	if s.Status != SubActive {
		ch.Status = LivenessSlashedDefault
		ch.Note = "submission already inactive; challenger refunded"
		releaseUGNOT(cur, ch.Challenger, chBond)
		return
	}

	ch.Status = LivenessSlashedDefault
	ch.Note = "failed to prove termination before deadline (gas-bomb/abort default)"
	releaseUGNOT(cur, ch.Challenger, chBond)
	slashSubmission(cur, s, ch.Challenger, ch.Input, ch.Note)
}

// SettleBounty awards the prize + 100% refundable bond to the earliest clean
// unbroken submission whose challenge window has elapsed with zero open
// liveness challenges.
func SettleBounty(cur realm, bountyID uint64) (uint64, address) {
	enterGuard()
	defer exitGuard()

	b := mustGetBounty(bountyID)
	if b.Status != BountyOpen {
		panic("bounty is not open")
	}
	now := runtime.ChainHeight()

	var winner *Submission
	for _, sid := range b.SubIDs {
		s := submissions[sid-1]
		if s.Status == SubActive && s.OpenChallenges == 0 && now >= s.ChallengeEndsAt {
			winner = s
			break
		}
	}
	if winner == nil {
		panic("no eligible unbroken submission ready for settlement")
	}

	// Checks-Effects-Interactions: mark settled BEFORE coin transfer.
	payout := core.SafeAddInt64(b.Prize, winner.Bond)
	b.Status = BountySettled
	b.Prize = 0
	b.WinnerSubID = winner.ID
	b.WinnerAddr = winner.Owner

	winner.Status = SubWon
	winner.Bond = 0
	totalPaidOut = core.SafeAddInt64(totalPaidOut, payout)

	releaseUGNOT(cur, winner.Owner, payout)
	chain.Emit(
		"BreakPayBountySettled",
		"bountyID", strconv.FormatUint(bountyID, 10),
		"winnerSubID", strconv.FormatUint(winner.ID, 10),
		"winner", string(winner.Owner),
		"payout", strconv.FormatInt(payout, 10),
	)
	return winner.ID, winner.Owner
}

// RefundCleanSubmission refunds 100% of the refundable deposit to any honest
// builder whose submission remained unbroken when the bounty was settled to an
// earlier winner (or cancelled). Losing the race NEVER loses your deposit.
func RefundCleanSubmission(cur realm, subID uint64) int64 {
	enterGuard()
	defer exitGuard()

	s := mustGetSubmission(subID)
	b := mustGetBounty(s.BountyID)
	if s.Status != SubActive {
		panic("submission is not eligible for clean refund")
	}
	if b.Status == BountyOpen {
		panic("bounty is still open")
	}
	if s.OpenChallenges > 0 {
		panic("submission has open liveness challenges")
	}

	refund := s.Bond
	s.Bond = 0
	s.Status = SubRefunded
	releaseUGNOT(cur, s.Owner, refund)

	chain.Emit(
		"BreakPayCleanRefund",
		"subID", strconv.FormatUint(subID, 10),
		"owner", string(s.Owner),
		"refund", strconv.FormatInt(refund, 10),
	)
	return refund
}

// CancelBounty lets a sponsor reclaim an Engine 1 bounty prize ONLY if zero
// active submissions remain (every submission was either never filed or already
// proven broken and slashed). Prevents funds from being trapped while guaranteeing
// sponsors can never cancel out from under an honest active builder.
func CancelBounty(cur realm, bountyID uint64) int64 {
	enterGuard()
	defer exitGuard()

	b := mustGetBounty(bountyID)
	if b.Status != BountyOpen {
		panic("bounty is not open")
	}
	if cur.Previous().Address() != b.Sponsor {
		panic("only sponsor may cancel bounty")
	}
	for _, sid := range b.SubIDs {
		s := submissions[sid-1]
		if s.Status == SubActive || s.OpenChallenges > 0 {
			panic("cannot cancel bounty while active submissions or challenges exist")
		}
	}

	refund := b.Prize
	b.Prize = 0
	b.Status = BountyCancelled
	releaseUGNOT(cur, b.Sponsor, refund)
	chain.Emit(
		"BreakPayBountyCancelled",
		"bountyID", strconv.FormatUint(bountyID, 10),
		"refund", strconv.FormatInt(refund, 10),
	)
	return refund
}

// Read-only value-copy accessors (zero mutable pointer escape across realm boundaries).
func GetBounty(bountyID uint64) (Bounty, bool) {
	if bountyID == 0 || bountyID > uint64(len(bounties)) {
		return Bounty{}, false
	}
	cp := *bounties[bountyID-1]
	cp.Spec = nil
	smoke := make([]string, len(cp.SmokeInputs))
	copy(smoke, cp.SmokeInputs)
	cp.SmokeInputs = smoke
	subsCopy := make([]uint64, len(cp.SubIDs))
	copy(subsCopy, cp.SubIDs)
	cp.SubIDs = subsCopy
	return cp, true
}

func GetSubmission(subID uint64) (Submission, bool) {
	if subID == 0 || subID > uint64(len(submissions)) {
		return Submission{}, false
	}
	cp := *submissions[subID-1]
	cp.Fn = nil
	return cp, true
}

func GetChallenge(challengeID uint64) (LivenessChallenge, bool) {
	if challengeID == 0 || challengeID > uint64(len(challenges)) {
		return LivenessChallenge{}, false
	}
	return *challenges[challengeID-1], true
}

func BountyCount() int     { return len(bounties) }
func SubmissionCount() int { return len(submissions) }
func ProtocolFees() int64  { return protocolFees }
func TotalPaidOut() int64  { return totalPaidOut }
func TotalSlashed() int64  { return totalSlashed }

func mustGetBounty(id uint64) *Bounty {
	if id == 0 || id > uint64(len(bounties)) {
		panic("bounty not found")
	}
	return bounties[id-1]
}

func mustGetSubmission(id uint64) *Submission {
	if id == 0 || id > uint64(len(submissions)) {
		panic("submission not found")
	}
	return submissions[id-1]
}

func mustGetChallenge(id uint64) *LivenessChallenge {
	if id == 0 || id > uint64(len(challenges)) {
		panic("challenge not found")
	}
	return challenges[id-1]
}

func commitKey(subID uint64, breaker address) string {
	return strconv.FormatUint(subID, 10) + ":" + string(breaker)
}
