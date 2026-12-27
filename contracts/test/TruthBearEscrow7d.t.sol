// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../src/TruthBearEscrow7d.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address msgSender) external;
    function expectRevert(bytes4 selector) external;
}

contract MockUSDC {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "insufficient");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract TruthBearEscrow7dTest {
    Vm constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    MockUSDC usdc;
    TruthBearEscrowFactory factory;

    address constant PAYER = address(0x1111);
    address constant TREASURY = address(0x2222);
    address constant SIGNER = address(0x3333);
    uint256 constant AMOUNT = 99_000_000; // $99 USDC (6 decimals)

    function setUp() public {
        vm.warp(1_766_800_000);
        usdc = new MockUSDC();
        factory = new TruthBearEscrowFactory();
    }

    function _deployFunded(bytes32 orderId) internal returns (TruthBearOrderEscrow escrow, uint64 unlockAt) {
        unlockAt = uint64(block.timestamp + 7 days);
        address predicted = factory.computeEscrowAddress(address(usdc), PAYER, TREASURY, SIGNER, orderId, unlockAt);
        usdc.mint(predicted, AMOUNT);
        escrow = new TruthBearOrderEscrow(address(usdc), PAYER, TREASURY, SIGNER, orderId, unlockAt);
        // Transfer directly to standalone escrow for direct tests
        usdc.mint(address(escrow), AMOUNT);
    }

    function test_EscrowLocksFor7DaysAndReleasesAfterUnlock() public {
        (TruthBearOrderEscrow escrow, uint64 unlockAt) = _deployFunded(keccak256("order-lock"));
        vm.expectRevert(TruthBearOrderEscrow.StillLocked.selector);
        escrow.release();

        vm.warp(uint256(unlockAt));
        escrow.release();
        require(usdc.balanceOf(TREASURY) == AMOUNT, "treasury did not receive funds");
        require(usdc.balanceOf(address(escrow)) == 0, "escrow not empty");
    }

    function test_DisputeFreezesReleaseAndBuyerCanCancelDispute() public {
        (TruthBearOrderEscrow escrow, uint64 unlockAt) = _deployFunded(keccak256("order-dispute"));
        vm.prank(PAYER);
        escrow.openDispute();

        // Even well past unlockAt (e.g. +30 days), release() stays frozen indefinitely while disputed
        vm.warp(uint256(unlockAt) + 30 days);
        vm.expectRevert(TruthBearOrderEscrow.DisputeActive.selector);
        escrow.release();

        // Buyer cancels dispute -> release() succeeds
        vm.prank(PAYER);
        escrow.cancelDispute();
        escrow.release();
        require(usdc.balanceOf(TREASURY) == AMOUNT, "treasury should receive after cancelDispute");
    }

    function test_ThreeStrikeLivenessChallengeAllowsUnresponsiveSelfRefund() public {
        (TruthBearOrderEscrow escrow, ) = _deployFunded(keccak256("order-liveness"));

        // Strike 1
        vm.prank(PAYER);
        escrow.challengeLiveness();

        // Too soon before 30 min PING_INTERVAL
        vm.warp(block.timestamp + 10 minutes);
        vm.prank(PAYER);
        vm.expectRevert(TruthBearOrderEscrow.PingTooSoon.selector);
        escrow.challengeLiveness();

        // Strike 2 at +30m
        vm.warp(block.timestamp + 20 minutes);
        vm.prank(PAYER);
        escrow.challengeLiveness();

        // Strike 3 at +60m
        vm.warp(block.timestamp + 30 minutes);
        vm.prank(PAYER);
        escrow.challengeLiveness();

        // Still inside 30m final grace -> not ready yet
        require(!escrow.unresponsiveRefundReady(), "should not be ready before final grace");

        // After +30m grace (>= 90m unanswered) -> anyone can claim 100% refund to PAYER
        vm.warp(block.timestamp + 30 minutes);
        require(escrow.unresponsiveRefundReady(), "should be ready after 90m unanswered");
        escrow.claimUnresponsiveRefund();
        require(usdc.balanceOf(PAYER) == AMOUNT, "payer should receive 100% refund");
    }

    function test_LivenessResponseEnforces6HourCooldown() public {
        (TruthBearOrderEscrow escrow, ) = _deployFunded(keccak256("order-cooldown"));

        vm.prank(PAYER);
        escrow.challengeLiveness();

        vm.warp(block.timestamp + 5 minutes);
        vm.prank(SIGNER);
        escrow.respondLiveness();

        // Immediate re-challenge must revert with ChallengeCooldownActive
        vm.warp(block.timestamp + 1 hours);
        vm.prank(PAYER);
        vm.expectRevert(TruthBearOrderEscrow.ChallengeCooldownActive.selector);
        escrow.challengeLiveness();

        // After 6h cooldown, new challenge succeeds
        vm.warp(block.timestamp + 5 hours);
        vm.prank(PAYER);
        escrow.challengeLiveness();
    }

    function testFuzz_DeterministicCreate2AddressMatchesDeployed(bytes32 orderId) public {
        uint64 unlockAt = uint64(block.timestamp + 7 days);
        address predicted = factory.computeEscrowAddress(address(usdc), PAYER, TREASURY, SIGNER, orderId, unlockAt);
        usdc.mint(predicted, AMOUNT);
        vm.warp(uint256(unlockAt));
        factory.deployAndRelease(address(usdc), PAYER, TREASURY, SIGNER, orderId, unlockAt);
        require(usdc.balanceOf(TREASURY) == AMOUNT, "create2 deployAndRelease mismatch");
    }

    function testFuzz_ZeroRefundBeforeUnlockReverts(uint256 usedAmt) public {
        (TruthBearOrderEscrow escrow, ) = _deployFunded(keccak256("order-m1"));
        uint256 boundedUsed = usedAmt % (AMOUNT + 1);
        vm.prank(PAYER);
        vm.expectRevert(TruthBearOrderEscrow.ZeroRefundBeforeUnlock.selector);
        escrow.settleRefund(0, boundedUsed, block.timestamp + 1 hours, hex"");
    }
}
