// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../src/TruthBearEscrow7d.sol";

interface VmAdv {
    function warp(uint256 newTimestamp) external;
    function chainId(uint256 newChainId) external;
    function prank(address msgSender) external;
    function startPrank(address msgSender) external;
    function stopPrank() external;
    function expectRevert(bytes4 selector) external;
    function sign(uint256 privateKey, bytes32 digest) external pure returns (uint8 v, bytes32 r, bytes32 s);
    function addr(uint256 privateKey) external pure returns (address);
}

contract BlacklistableMockUSDC {
    mapping(address => uint256) public balanceOf;
    mapping(address => bool) public isBlacklisted;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function setBlacklisted(address who, bool val) external {
        isBlacklisted[who] = val;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(!isBlacklisted[msg.sender] && !isBlacklisted[to], "USDC: blacklisted");
        require(balanceOf[msg.sender] >= amount, "USDC: insufficient");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract ReentrantERC20 {
    mapping(address => uint256) public balanceOf;
    address public targetEscrow;
    uint8 public mode; // 1 = release, 2 = claimUnresponsiveRefund, 3 = settleRefund
    bool public reentered;
    bool public reenterReverted;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function arm(address escrow_, uint8 mode_) external {
        targetEscrow = escrow_;
        mode = mode_;
        reentered = false;
        reenterReverted = false;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "insufficient");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        if (!reentered && targetEscrow != address(0)) {
            reentered = true;
            if (mode == 1) {
                (bool ok, ) = targetEscrow.call(abi.encodeCall(TruthBearOrderEscrow.release, ()));
                reenterReverted = !ok;
            } else if (mode == 2) {
                (bool ok, ) = targetEscrow.call(abi.encodeCall(TruthBearOrderEscrow.claimUnresponsiveRefund, ()));
                reenterReverted = !ok;
            }
        }
        return true;
    }
}

contract RedTeamAdversarialTest {
    VmAdv constant vm = VmAdv(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 constant SECP256K1_N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    uint256 constant SIGNER_PK = 0xA11CE;
    uint256 constant ATTACKER_PK = 0xBAD01;
    uint256 constant PAYER_PK = 0xB0B01;

    address SIGNER;
    address ATTACKER;
    address PAYER;
    address constant TREASURY = address(0x2222);
    uint256 constant AMOUNT = 99_000_000; // $99 USDC

    BlacklistableMockUSDC usdc;
    TruthBearEscrowFactory factory;

    function setUp() public {
        vm.warp(1_766_800_000);
        vm.chainId(8453);
        SIGNER = vm.addr(SIGNER_PK);
        ATTACKER = vm.addr(ATTACKER_PK);
        PAYER = vm.addr(PAYER_PK);
        usdc = new BlacklistableMockUSDC();
        factory = new TruthBearEscrowFactory();
    }

    function _signRefund(
        uint256 pk,
        TruthBearOrderEscrow escrow,
        uint256 refundAmount,
        uint256 usedAmount,
        uint256 deadline
    ) internal view returns (bytes memory) {
        bytes32 digest = escrow.refundDigest(refundAmount, usedAmount, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        return abi.encodePacked(r, s, v);
    }

    function _deployViaFactory(bytes32 orderId) internal returns (TruthBearOrderEscrow escrow, uint64 unlockAt) {
        unlockAt = uint64(block.timestamp + 7 days);
        address predicted = factory.computeEscrowAddress(address(usdc), PAYER, TREASURY, SIGNER, orderId, unlockAt);
        usdc.mint(predicted, AMOUNT);
        // Trigger lazy deploy with challengeLiveness or direct constructor? Use standalone + factory tests
        escrow = new TruthBearOrderEscrow(address(usdc), PAYER, TREASURY, SIGNER, orderId, unlockAt);
        usdc.mint(address(escrow), AMOUNT);
    }

    // ==================== 1. SWC-121 / EIP-712 Replay & Malleability ====================

    function test_A1_ReplayAcrossEscrowInstancesReverts() public {
        (TruthBearOrderEscrow e1, ) = _deployViaFactory(keccak256("order-1"));
        (TruthBearOrderEscrow e2, ) = _deployViaFactory(keccak256("order-2"));
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sigForE1 = _signRefund(SIGNER_PK, e1, 50_000_000, 49_000_000, deadline);

        vm.prank(PAYER);
        vm.expectRevert(TruthBearOrderEscrow.InvalidSignature.selector);
        e2.settleRefund(50_000_000, 49_000_000, deadline, sigForE1);
    }

    function test_A1_ReplayAcrossChainIdReverts() public {
        (TruthBearOrderEscrow e1, ) = _deployViaFactory(keccak256("order-chain"));
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sigBaseMainnet = _signRefund(SIGNER_PK, e1, 50_000_000, 49_000_000, deadline);

        vm.chainId(84532); // Base Sepolia
        vm.prank(PAYER);
        vm.expectRevert(TruthBearOrderEscrow.InvalidSignature.selector);
        e1.settleRefund(50_000_000, 49_000_000, deadline, sigBaseMainnet);
    }

    function test_A1_ReplaySameEscrowAfterSettlementReverts() public {
        (TruthBearOrderEscrow e1, ) = _deployViaFactory(keccak256("order-replay-same"));
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _signRefund(SIGNER_PK, e1, 50_000_000, 49_000_000, deadline);

        vm.prank(PAYER);
        e1.settleRefund(50_000_000, 49_000_000, deadline, sig);

        vm.prank(PAYER);
        vm.expectRevert(TruthBearOrderEscrow.AlreadySettled.selector);
        e1.settleRefund(50_000_000, 49_000_000, deadline, sig);
    }

    function test_A1_SignatureMalleabilityHighSReverts() public {
        (TruthBearOrderEscrow e1, ) = _deployViaFactory(keccak256("order-malleable"));
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 digest = e1.refundDigest(50_000_000, 49_000_000, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNER_PK, digest);

        // Malleate s -> N - s, flip v
        bytes32 malS = bytes32(SECP256K1_N - uint256(s));
        uint8 malV = v == 27 ? 28 : 27;
        bytes memory malSig = abi.encodePacked(r, malS, malV);

        vm.prank(PAYER);
        vm.expectRevert(TruthBearOrderEscrow.InvalidSignature.selector);
        e1.settleRefund(50_000_000, 49_000_000, deadline, malSig);
    }

    function test_A1_ForgedSignerAndInvalidLengthRevert() public {
        (TruthBearOrderEscrow e1, ) = _deployViaFactory(keccak256("order-forged"));
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory forged = _signRefund(ATTACKER_PK, e1, 99_000_000, 0, deadline);

        vm.prank(PAYER);
        vm.expectRevert(TruthBearOrderEscrow.InvalidSignature.selector);
        e1.settleRefund(99_000_000, 0, deadline, forged);

        vm.prank(PAYER);
        vm.expectRevert(TruthBearOrderEscrow.InvalidSignature.selector);
        e1.settleRefund(99_000_000, 0, deadline, hex"1234");
    }

    function test_A1_ZeroAddressConstructorReverts() public {
        uint64 unlockAt = uint64(block.timestamp + 7 days);
        vm.expectRevert(TruthBearOrderEscrow.ZeroAddress.selector);
        new TruthBearOrderEscrow(address(usdc), PAYER, TREASURY, address(0), keccak256("z"), unlockAt);
    }

    // ==================== 2. SWC-107 / Reentrancy & USDC Blacklist ====================

    function test_A2_ReentrantTokenBlockedByCEI() public {
        ReentrantERC20 badTok = new ReentrantERC20();
        uint64 unlockAt = uint64(block.timestamp + 7 days);
        TruthBearOrderEscrow e = new TruthBearOrderEscrow(address(badTok), PAYER, TREASURY, SIGNER, keccak256("reent"), unlockAt);
        badTok.mint(address(e), AMOUNT);
        badTok.arm(address(e), 1);

        vm.warp(uint256(unlockAt));
        e.release();
        require(badTok.reentered(), "callback did not trigger");
        require(badTok.reenterReverted(), "reentrant release MUST revert");
        require(badTok.balanceOf(TREASURY) == AMOUNT, "treasury payout mismatch");
    }

    function test_A2_USDCBlacklistBlocksSettleRefundWhenTreasuryBlacklisted() public {
        (TruthBearOrderEscrow e1, ) = _deployViaFactory(keccak256("order-bl-treasury"));
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _signRefund(SIGNER_PK, e1, 50_000_000, 49_000_000, deadline);

        usdc.setBlacklisted(TREASURY, true);
        vm.prank(PAYER);
        vm.expectRevert(TruthBearOrderEscrow.TransferFailed.selector);
        e1.settleRefund(50_000_000, 49_000_000, deadline, sig);
    }

    function test_A2_PreFundingDustDoesNotBreakCreate2() public {
        bytes32 orderId = keccak256("order-dust");
        uint64 unlockAt = uint64(block.timestamp + 7 days);
        address predicted = factory.computeEscrowAddress(address(usdc), PAYER, TREASURY, SIGNER, orderId, unlockAt);

        // Attacker sends 1 wei dust before buyer pays and before deploy
        usdc.mint(predicted, 1);
        // Buyer sends $99
        usdc.mint(predicted, AMOUNT);

        vm.warp(uint256(unlockAt));
        address deployed = factory.deployAndRelease(address(usdc), PAYER, TREASURY, SIGNER, orderId, unlockAt);
        require(deployed == predicted, "CREATE2 address mismatch");
        require(usdc.balanceOf(TREASURY) == AMOUNT + 1, "should sweep full balance including dust");
    }

    // ==================== 3. CREATE2 Front-Running & Salt Collision ====================

    function test_A3_Create2FrontRunDifferentParamsCannotHijackAddress() public {
        bytes32 orderId = keccak256("order-frontrun");
        uint64 unlockAt = uint64(block.timestamp + 7 days);
        address buyerEscrow = factory.computeEscrowAddress(address(usdc), PAYER, TREASURY, SIGNER, orderId, unlockAt);
        address attackerEscrow = factory.computeEscrowAddress(address(usdc), PAYER, ATTACKER, SIGNER, orderId, unlockAt);

        require(buyerEscrow != attackerEscrow, "salt/initcode must isolate treasury");

        usdc.mint(buyerEscrow, AMOUNT);
        vm.warp(uint256(unlockAt));
        // Attacker deploys their version — gets 0 USDC
        factory.deployAndRelease(address(usdc), PAYER, ATTACKER, SIGNER, orderId, unlockAt);
        require(usdc.balanceOf(ATTACKER) == 0, "attacker must get 0");
        require(usdc.balanceOf(buyerEscrow) == AMOUNT, "buyer escrow must be untouched");
    }

    function test_A3_Create2FrontRunExactParamsDoesNotDoSBuyer() public {
        bytes32 orderId = keccak256("order-frontrun-same");
        uint64 unlockAt = uint64(block.timestamp + 7 days);
        address buyerEscrow = factory.computeEscrowAddress(address(usdc), PAYER, TREASURY, SIGNER, orderId, unlockAt);
        usdc.mint(buyerEscrow, AMOUNT);

        // Attacker pre-deploys the exact escrow directly via factory.deployAndOpenDispute? That reverts NotPayer.
        // Attacker calls new TruthBearOrderEscrow? Different deployer = different address.
        // Even if escrow is already deployed by payer's challengeLiveness, subsequent factory calls succeed:
        vm.prank(PAYER);
        factory.deployAndChallengeLiveness(address(usdc), PAYER, TREASURY, SIGNER, orderId, unlockAt);
        vm.prank(PAYER);
        factory.deployAndOpenDispute(address(usdc), PAYER, TREASURY, SIGNER, orderId, unlockAt);
        require(TruthBearOrderEscrow(buyerEscrow).disputed(), "dispute should succeed on already-deployed escrow");
    }

    // ==================== 4. CRITICAL/HIGH FINDING PROOFS: Early Drain & Dispute Bypass ====================

    // PROVES FINDING A-1: Currently, usageSigner can call settleRefund(refundAmount=1, usedAmount=0)
    // on Day 0 BEFORE unlockAt, bypassing M-1 (ZeroRefundBeforeUnlock) and draining 99.999999% to treasury
    // WITHOUT payer consent!
    function test_A4_PATCHED_UsageSignerBlockedFromEarlyDrainBeforeUnlock() public {
        (TruthBearOrderEscrow e1, ) = _deployViaFactory(keccak256("order-1wei-drain"));
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _signRefund(SIGNER_PK, e1, 1, 0, deadline);

        // Day 0 — usageSigner MUST be rejected with NotPayer()
        vm.prank(SIGNER);
        vm.expectRevert(TruthBearOrderEscrow.NotPayer.selector);
        e1.settleRefund(1, 0, deadline, sig);
        require(usdc.balanceOf(TREASURY) == 0, "treasury must receive 0 before unlock");
        require(usdc.balanceOf(address(e1)) == AMOUNT, "vault balance must stay intact");
    }

    // PROVES FINDING A-2: Even AFTER payer calls openDispute(), usageSigner can unilaterally call
    // settleRefund(1, 0) and drain 99.999999% to treasury, completely defeating the dispute freeze!
    function test_A4_PATCHED_UsageSignerBlockedFromBypassingActiveDispute() public {
        (TruthBearOrderEscrow e1, ) = _deployViaFactory(keccak256("order-dispute-bypass"));
        vm.prank(PAYER);
        e1.openDispute();
        require(e1.disputed(), "dispute active");

        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _signRefund(SIGNER_PK, e1, 1, 0, deadline);

        vm.prank(SIGNER);
        vm.expectRevert(TruthBearOrderEscrow.NotPayer.selector);
        e1.settleRefund(1, 0, deadline, sig);
        require(usdc.balanceOf(TREASURY) == 0, "dispute freeze must hold");
        require(usdc.balanceOf(address(e1)) == AMOUNT, "vault balance must stay intact");
    }

    // ==================== 4b. Liveness & Boundary State Machine ====================

    function test_A4_UnauthorizedRespondLivenessAndExpiredResponseRevert() public {
        (TruthBearOrderEscrow e1, ) = _deployViaFactory(keccak256("order-liveness-auth"));

        vm.prank(PAYER);
        e1.challengeLiveness();

        vm.prank(ATTACKER);
        vm.expectRevert(TruthBearOrderEscrow.NotUsageSigner.selector);
        e1.respondLiveness();

        // Complete 3 pings + 30m grace
        vm.warp(block.timestamp + 30 minutes);
        vm.prank(PAYER);
        e1.challengeLiveness();
        vm.warp(block.timestamp + 30 minutes);
        vm.prank(PAYER);
        e1.challengeLiveness();
        vm.warp(block.timestamp + 30 minutes);

        // Server cannot override after 90m unanswered
        vm.prank(SIGNER);
        vm.expectRevert(TruthBearOrderEscrow.LivenessResponseExpired.selector);
        e1.respondLiveness();
    }

    function test_A4_TimestampBoundaries() public {
        (TruthBearOrderEscrow e1, uint64 unlockAt) = _deployViaFactory(keccak256("order-bounds"));

        vm.warp(uint256(unlockAt) - 1);
        vm.expectRevert(TruthBearOrderEscrow.StillLocked.selector);
        e1.release();

        vm.warp(uint256(unlockAt));
        // openDispute at exact unlockAt must revert DisputeWindowClosed
        vm.prank(PAYER);
        vm.expectRevert(TruthBearOrderEscrow.DisputeWindowClosed.selector);
        e1.openDispute();

        e1.release();
        require(usdc.balanceOf(TREASURY) == AMOUNT, "exact unlockAt release failed");
    }

    // ==================== 5. Economic / Rounding / Edge Cases ====================

    function test_A5_AmountMismatchAndUnlockOutOfRangeRevert() public {
        (TruthBearOrderEscrow e1, ) = _deployViaFactory(keccak256("order-econ"));
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sigOver = _signRefund(SIGNER_PK, e1, AMOUNT + 1, 0, deadline);

        vm.prank(PAYER);
        vm.expectRevert(TruthBearOrderEscrow.AmountMismatch.selector);
        e1.settleRefund(AMOUNT + 1, 0, deadline, sigOver);

        vm.expectRevert(TruthBearOrderEscrow.UnlockOutOfRange.selector);
        new TruthBearOrderEscrow(address(usdc), PAYER, TREASURY, SIGNER, keccak256("bad-unlock"), uint64(block.timestamp + 31 days));
    }
}
