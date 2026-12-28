// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

// TruthBearEscrow7d V2.1 — Phase 5F/5H per-order deterministic CREATE2 7-day Base USDC escrow.
// V2.1 (2026-12-27, user ruling t3624u): adds buyer-callable cancelDispute() with symmetric DisputeCanceled event.
// Zero admin functions, zero shared pool, zero upgradeability. One vault per order.
// V2 (2026-12-27, user rulings t3605u-t3610u):
//  - Trustless unresponsive self-refund: payer calls challengeLiveness() up to 3 times, each >= PING_INTERVAL
//    (30 minutes) apart. If the server (usageSigner) never answers with respondLiveness(), and the 30-minute
//    grace after the 3rd ping has elapsed (>= 90 minutes unanswered in total), anyone may call
//    claimUnresponsiveRefund(), which pays 100% of the vault to the original payer. No server signature, no human.
//  - Anti-spam: after the server proves liveness, a new challenge round may start only after CHALLENGE_COOLDOWN (6h).
//  - M-1: settleRefund() with refundAmount == 0 is rejected before unlockAt (no early treasury drain).
//  - M-2: release() reverts while disputed or while a liveness challenge is active; an expired 3-strike
//    challenge can no longer be overridden by the server.
//  - Symmetric indexed events on every state change so buyer and seller listeners see the same record.

interface IERC20Min {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
}

contract TruthBearOrderEscrow {
    error StillLocked();
    error AlreadySettled();
    error DisputeActive();
    error LivenessChallengeActive();
    error NotPayer();
    error NotUsageSigner();
    error UnauthorizedCaller();
    error ProofExpired();
    error InvalidSignature();
    error AmountMismatch();
    error ZeroRefundBeforeUnlock();
    error UnlockOutOfRange();
    error TransferFailed();
    error DisputeWindowClosed();
    error AlreadyDisputed();
    error NotDisputed();
    error ZeroAddress();
    error PingTooSoon();
    error MaxPingsReached();
    error ChallengeCooldownActive();
    error ChallengeWindowClosed();
    error NoActiveChallenge();
    error LivenessResponseExpired();
    error RefundNotEarned();

    uint64 public constant PING_INTERVAL = 30 minutes;
    uint8 public constant MAX_MISSED_PINGS = 3;
    uint64 public constant CHALLENGE_COOLDOWN = 6 hours;

    bytes32 private constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 public constant REFUND_TYPEHASH =
        keccak256("RefundProof(bytes32 orderId,address payer,uint256 refundAmount,uint256 usedAmount,uint256 deadline)");
    uint256 private constant HALF_N = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;

    IERC20Min public immutable token;
    address public immutable payer;
    address public immutable treasury;
    address public immutable usageSigner;
    bytes32 public immutable orderId;
    uint64 public immutable unlockAt;
    address public immutable factory;
    bool public disputed;
    bool public settled;
    uint64 public disputedAt;
    uint8 public pingCount;
    uint64 public lastPingAt;
    uint64 public lastRespondedAt;

    // Symmetric notifications: orderId, payer and treasury are indexed on every lifecycle event.
    event EscrowCreated(
        bytes32 indexed orderId, address indexed payer, address indexed treasury, address escrow, address usageSigner, uint64 unlockAt, uint256 timestamp
    );
    event DisputeFlagged(
        bytes32 indexed orderId, address indexed payer, address indexed treasury, uint64 disputedAt, uint64 unlockAt
    );
    event DisputeCanceled(
        bytes32 indexed orderId, address indexed payer, address indexed treasury, uint256 canceledAt
    );
    event LivenessChallenged(
        bytes32 indexed orderId,
        address indexed payer,
        address indexed treasury,
        uint8 pingCount,
        uint64 lastPingAt,
        uint64 nextPingAllowedAt,
        uint64 responseDeadline
    );
    event LivenessResponded(
        bytes32 indexed orderId, address indexed payer, address indexed treasury, address usageSigner, uint256 timestamp, uint64 nextChallengeAllowedAt
    );
    event RefundSettled(
        bytes32 indexed orderId, address indexed payer, address indexed treasury, uint256 refundAmount, uint256 treasuryAmount, uint256 timestamp
    );
    event UnresponsiveRefundClaimed(
        bytes32 indexed orderId, address indexed payer, address indexed treasury, uint256 amount, uint64 lastPingAt, uint256 timestamp
    );
    event Released(
        bytes32 indexed orderId, address indexed payer, address indexed treasury, uint256 amount, uint256 timestamp
    );

    constructor(address token_, address payer_, address treasury_, address usageSigner_, bytes32 orderId_, uint64 unlockAt_) {
        if (token_ == address(0) || payer_ == address(0) || treasury_ == address(0) || usageSigner_ == address(0)) {
            revert ZeroAddress();
        }
        // Lazy CREATE2 deploy happens whenever release/settle/dispute is first called, which for
        // deployAndRelease is normally AFTER unlockAt. A past unlockAt is therefore valid here:
        // release() still enforces block.timestamp >= unlockAt, and unlockAt is bound into the salt.
        if (unlockAt_ == 0 || unlockAt_ > block.timestamp + 30 days) revert UnlockOutOfRange();
        token = IERC20Min(token_);
        payer = payer_;
        treasury = treasury_;
        usageSigner = usageSigner_;
        orderId = orderId_;
        unlockAt = unlockAt_;
        factory = msg.sender;
        emit EscrowCreated(orderId_, payer_, treasury_, address(this), usageSigner_, unlockAt_, block.timestamp);
    }

    // ERC-2771-style: only the deploying factory may append the original caller (last 20 bytes).
    function _caller() private view returns (address) {
        if (msg.sender == factory && msg.data.length >= 20) {
            return address(bytes20(msg.data[msg.data.length - 20:]));
        }
        return msg.sender;
    }

    function domainSeparator() public view returns (bytes32) {
        return keccak256(abi.encode(DOMAIN_TYPEHASH, keccak256("TruthBearEscrow7d"), keccak256("1"), block.chainid, address(this)));
    }

    function refundDigest(uint256 refundAmount, uint256 usedAmount, uint256 deadline) public view returns (bytes32) {
        bytes32 structHash = keccak256(abi.encode(REFUND_TYPEHASH, orderId, payer, refundAmount, usedAmount, deadline));
        return keccak256(abi.encodePacked("\x19\x01", domainSeparator(), structHash));
    }

    /// True once 3 spaced pings are unanswered and the 30-minute grace after the 3rd ping has elapsed.
    function unresponsiveRefundReady() public view returns (bool) {
        return !settled && pingCount == MAX_MISSED_PINGS && block.timestamp >= uint256(lastPingAt) + PING_INTERVAL;
    }

    /// Earliest timestamp at which the payer may send the next challengeLiveness() (0 = now).
    function nextChallengeAllowedAt() external view returns (uint64) {
        if (pingCount > 0) return lastPingAt + PING_INTERVAL;
        if (lastRespondedAt != 0) return lastRespondedAt + CHALLENGE_COOLDOWN;
        return 0;
    }

    /// Payer-only, only before unlockAt and while unsettled. Flags the order; release() is blocked while disputed.
    function openDispute() external {
        if (_caller() != payer) revert NotPayer();
        if (settled) revert AlreadySettled();
        if (block.timestamp >= unlockAt) revert DisputeWindowClosed();
        if (disputed) revert AlreadyDisputed();
        disputed = true;
        disputedAt = uint64(block.timestamp);
        emit DisputeFlagged(orderId, payer, treasury, uint64(block.timestamp), unlockAt);
    }

    /// Alias kept for the "flagDispute" naming used in the product discussion.
    function flagDispute() external {
        if (_caller() != payer) revert NotPayer();
        if (settled) revert AlreadySettled();
        if (block.timestamp >= unlockAt) revert DisputeWindowClosed();
        if (disputed) revert AlreadyDisputed();
        disputed = true;
        disputedAt = uint64(block.timestamp);
        emit DisputeFlagged(orderId, payer, treasury, uint64(block.timestamp), unlockAt);
    }

    /// Payer-only while unsettled and disputed. Clears the dispute flag so release() can proceed after unlockAt.
    /// Does not alter unlockAt, pingCount, or CHALLENGE_COOLDOWN state.
    function cancelDispute() external {
        if (_caller() != payer) revert NotPayer();
        if (settled) revert AlreadySettled();
        if (!disputed) revert NotDisputed();
        disputed = false;
        disputedAt = 0;
        emit DisputeCanceled(orderId, payer, treasury, block.timestamp);
    }

    /// Payer-only liveness ping. Before unlockAt always allowed (subject to spacing/cooldown); after unlockAt only
    /// while the order is disputed or a challenge round is already open, so an undisputed order can still be released.
    function challengeLiveness() external {
        if (_caller() != payer) revert NotPayer();
        if (settled) revert AlreadySettled();
        if (block.timestamp >= unlockAt && !disputed && pingCount == 0) revert ChallengeWindowClosed();
        uint8 count = pingCount;
        if (count >= MAX_MISSED_PINGS) revert MaxPingsReached();
        if (count > 0) {
            if (block.timestamp < uint256(lastPingAt) + PING_INTERVAL) revert PingTooSoon();
        } else if (lastRespondedAt != 0 && block.timestamp < uint256(lastRespondedAt) + CHALLENGE_COOLDOWN) {
            revert ChallengeCooldownActive();
        }
        count += 1;
        pingCount = count;
        lastPingAt = uint64(block.timestamp);
        // responseDeadline: after the 3rd ping, the moment the payer's full refund becomes claimable.
        uint64 responseDeadline = count == MAX_MISSED_PINGS ? uint64(block.timestamp) + PING_INTERVAL : 0;
        emit LivenessChallenged(orderId, payer, treasury, count, uint64(block.timestamp), uint64(block.timestamp) + PING_INTERVAL, responseDeadline);
    }

    /// Server liveness proof. Direct call by usageSigner (cheapest), or relayed through the factory by usageSigner.
    /// After the 3rd ping plus PING_INTERVAL the server can no longer answer: the payer's refund is earned.
    function respondLiveness() external {
        if (_caller() != usageSigner) revert NotUsageSigner();
        if (settled) revert AlreadySettled();
        uint8 count = pingCount;
        if (count == 0) revert NoActiveChallenge();
        if (count == MAX_MISSED_PINGS && block.timestamp >= uint256(lastPingAt) + PING_INTERVAL) revert LivenessResponseExpired();
        pingCount = 0;
        lastPingAt = 0;
        lastRespondedAt = uint64(block.timestamp);
        emit LivenessResponded(orderId, payer, treasury, usageSigner, block.timestamp, uint64(block.timestamp) + CHALLENGE_COOLDOWN);
    }

    /// usageSigner-signed pro-rata settlement. Pays exact refundAmount to payer and sweeps the remaining balance to treasury.
    /// M-1: refundAmount == 0 is rejected before unlockAt. After an expired 3-strike challenge, settlement is rejected.
    function settleRefund(uint256 refundAmount, uint256 usedAmount, uint256 deadline, bytes calldata sig) external {
        address c = _caller();
        // Sandbox Red-Team Fix A-1/A-2: Only payer may invoke settleRefund (with usageSigner's EIP-712 proof).
        // Prevents compromised usageSigner from draining vault early via refundAmount=1 or bypassing openDispute().
        if (c != payer) revert NotPayer();
        if (settled) revert AlreadySettled();
        if (pingCount == MAX_MISSED_PINGS && block.timestamp >= uint256(lastPingAt) + PING_INTERVAL) revert LivenessResponseExpired();
        if (refundAmount == 0 && block.timestamp < unlockAt) revert ZeroRefundBeforeUnlock();
        if (block.timestamp > deadline) revert ProofExpired();
        if (sig.length != 65) revert InvalidSignature();
        bytes32 r = bytes32(sig[0:32]);
        bytes32 s = bytes32(sig[32:64]);
        uint8 v = uint8(sig[64]);
        if (uint256(s) > HALF_N || (v != 27 && v != 28)) revert InvalidSignature();
        address rec = ecrecover(refundDigest(refundAmount, usedAmount, deadline), v, r, s);
        if (rec == address(0) || rec != usageSigner) revert InvalidSignature();
        uint256 bal = token.balanceOf(address(this));
        if (refundAmount > bal || refundAmount + usedAmount > bal) revert AmountMismatch();
        settled = true;
        uint256 treasuryPayout = bal - refundAmount;
        emit RefundSettled(orderId, payer, treasury, refundAmount, treasuryPayout, block.timestamp);
        if (refundAmount > 0) _pay(payer, refundAmount);
        if (treasuryPayout > 0) _pay(treasury, treasuryPayout);
    }

    /// Trustless self-refund: after 3 unanswered spaced pings + 30-minute grace, 100% of the vault goes to payer.
    /// Callable by anyone (e.g. a relayer); the recipient is always the immutable payer.
    function claimUnresponsiveRefund() external {
        if (settled) revert AlreadySettled();
        if (pingCount != MAX_MISSED_PINGS || block.timestamp < uint256(lastPingAt) + PING_INTERVAL) revert RefundNotEarned();
        settled = true;
        uint256 bal = token.balanceOf(address(this));
        emit UnresponsiveRefundClaimed(orderId, payer, treasury, bal, lastPingAt, block.timestamp);
        if (bal > 0) _pay(payer, bal);
    }

    /// Permissionless after unlockAt; pays full balance to treasury.
    /// M-2: blocked while disputed or while a liveness challenge is active.
    function release() external {
        if (settled) revert AlreadySettled();
        if (block.timestamp < unlockAt) revert StillLocked();
        if (disputed) revert DisputeActive();
        if (pingCount > 0) revert LivenessChallengeActive();
        settled = true;
        uint256 bal = token.balanceOf(address(this));
        emit Released(orderId, payer, treasury, bal, block.timestamp);
        if (bal > 0) _pay(treasury, bal);
    }

    function _pay(address to, uint256 amount) private {
        (bool ok, bytes memory ret) = address(token).call(abi.encodeCall(IERC20Min.transfer, (to, amount)));
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TransferFailed();
    }
}

contract TruthBearEscrowFactory {
    error ZeroAddress();

    event EscrowDeployed(bytes32 indexed orderId, address indexed escrow, address indexed payer);

    function escrowSalt(address token, address payer, address treasury, address usageSigner, bytes32 orderId, uint64 unlockAt)
        public pure returns (bytes32)
    {
        return keccak256(abi.encode(token, payer, treasury, usageSigner, orderId, unlockAt));
    }

    function escrowInitCodeHash(address token, address payer, address treasury, address usageSigner, bytes32 orderId, uint64 unlockAt)
        public pure returns (bytes32)
    {
        return keccak256(abi.encodePacked(
            type(TruthBearOrderEscrow).creationCode,
            abi.encode(token, payer, treasury, usageSigner, orderId, unlockAt)
        ));
    }

    /// CREATE2: keccak256(0xff ++ factory ++ salt ++ keccak256(initCode))[12:]
    function computeEscrowAddress(address token, address payer, address treasury, address usageSigner, bytes32 orderId, uint64 unlockAt)
        public view returns (address)
    {
        bytes32 h = keccak256(abi.encodePacked(
            bytes1(0xff),
            address(this),
            escrowSalt(token, payer, treasury, usageSigner, orderId, unlockAt),
            escrowInitCodeHash(token, payer, treasury, usageSigner, orderId, unlockAt)
        ));
        return address(uint160(uint256(h)));
    }

    function _deploy(address token, address payer, address treasury, address usageSigner, bytes32 orderId, uint64 unlockAt)
        private returns (address escrow)
    {
        if (token == address(0) || payer == address(0) || treasury == address(0) || usageSigner == address(0)) revert ZeroAddress();
        escrow = computeEscrowAddress(token, payer, treasury, usageSigner, orderId, unlockAt);
        if (escrow.code.length == 0) {
            address deployed = address(new TruthBearOrderEscrow{salt: escrowSalt(token, payer, treasury, usageSigner, orderId, unlockAt)}(
                token, payer, treasury, usageSigner, orderId, unlockAt
            ));
            require(deployed == escrow, "create2_mismatch");
            emit EscrowDeployed(orderId, escrow, payer);
        }
    }

    function _forward(address escrow, bytes memory data) private {
        (bool ok, bytes memory ret) = escrow.call(abi.encodePacked(data, msg.sender));
        if (!ok) {
            assembly { revert(add(ret, 32), mload(ret)) }
        }
    }

    function deployAndRelease(address token, address payer, address treasury, address usageSigner, bytes32 orderId, uint64 unlockAt)
        external returns (address escrow)
    {
        escrow = _deploy(token, payer, treasury, usageSigner, orderId, unlockAt);
        TruthBearOrderEscrow(escrow).release();
    }

    function deployAndSettleRefund(
        address token, address payer, address treasury, address usageSigner, bytes32 orderId, uint64 unlockAt,
        uint256 refundAmount, uint256 usedAmount, uint256 deadline, bytes calldata sig
    ) external returns (address escrow) {
        escrow = _deploy(token, payer, treasury, usageSigner, orderId, unlockAt);
        _forward(escrow, abi.encodeCall(TruthBearOrderEscrow.settleRefund, (refundAmount, usedAmount, deadline, sig)));
    }

    function deployAndOpenDispute(address token, address payer, address treasury, address usageSigner, bytes32 orderId, uint64 unlockAt)
        external returns (address escrow)
    {
        escrow = _deploy(token, payer, treasury, usageSigner, orderId, unlockAt);
        _forward(escrow, abi.encodeCall(TruthBearOrderEscrow.openDispute, ()));
    }

    /// Lets the payer lazily deploy the vault and send the first liveness ping in one transaction.
    function deployAndChallengeLiveness(address token, address payer, address treasury, address usageSigner, bytes32 orderId, uint64 unlockAt)
        external returns (address escrow)
    {
        escrow = _deploy(token, payer, treasury, usageSigner, orderId, unlockAt);
        _forward(escrow, abi.encodeCall(TruthBearOrderEscrow.challengeLiveness, ()));
    }

    function deployAndRespondLiveness(address token, address payer, address treasury, address usageSigner, bytes32 orderId, uint64 unlockAt)
        external returns (address escrow)
    {
        escrow = _deploy(token, payer, treasury, usageSigner, orderId, unlockAt);
        _forward(escrow, abi.encodeCall(TruthBearOrderEscrow.respondLiveness, ()));
    }

    function deployAndClaimUnresponsiveRefund(address token, address payer, address treasury, address usageSigner, bytes32 orderId, uint64 unlockAt)
        external returns (address escrow)
    {
        escrow = _deploy(token, payer, treasury, usageSigner, orderId, unlockAt);
        TruthBearOrderEscrow(escrow).claimUnresponsiveRefund();
    }
}
