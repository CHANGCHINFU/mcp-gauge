// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title BaseOnchainCircuitBreaker — direct on-chain Truth Bear brake for Base contracts
/// @notice Zero HTTP dependency. Reads TruthBearBeaconV2 and a client-owned
///         TruthBearAgentVault directly on Base Mainnet (chainId 8453).
///
/// TruthBearBeaconV2:          0x0cCf506E0d8782979Ad041765Df0cD20F22B7Ecb
/// TruthBearAgentVaultFactory: 0xAD2e371B2a01EACfaea1fA595C61f9F32c38fB6E
///
/// Beacon latestState():
///   alertLevel  0 = BLUE, 1 = YELLOW, 2 = RED
///   domainMask  bit0..bit7 = C0..C7
///   chainMask   bit0 BTC, bit1 ETH, bit2 SOL, bit3 Base, bit4 ARB, bit5 BSC, bit6 Tron, bit7 Sui
///
/// vault.shouldHalt() reasons:
///   0 ALLOW
///   1 PAUSED
///   2 BEACON_STALE_OR_UNREACHABLE
///   3 SIGNAL_VETO (alertLevel >= vault vetoLevel AND beacon domainMask & vault domainMask != 0)

interface ITruthBearBeaconV2 {
    function latestState()
        external
        view
        returns (
            uint8 alertLevel,
            uint8 domainMask,
            uint8 chainMask,
            uint64 seq,
            uint64 updatedAt,
            bytes32 windowHash
        );
}

interface ITruthBearAgentVault {
    /// @notice Direct on-chain halt view. Reads TruthBearBeaconV2.latestState().
    function shouldHalt()
        external
        view
        returns (bool halt, uint8 reason, uint8 alertLevel, uint8 matchedDomains, uint64 ageSec);
}

contract BaseOnchainCircuitBreaker {
    ITruthBearBeaconV2 public constant BEACON =
        ITruthBearBeaconV2(0x0cCf506E0d8782979Ad041765Df0cD20F22B7Ecb);

    uint8 public constant REASON_OK = 0;
    uint8 public constant REASON_PAUSED = 1;
    uint8 public constant REASON_BEACON_STALE_OR_UNREACHABLE = 2;
    uint8 public constant REASON_SIGNAL_VETO = 3;

    /// @notice The client's TruthBearAgentVault (deployed via TruthBearAgentVaultFactory).
    ITruthBearAgentVault public immutable vault;
    /// @notice Freshness bound used by beaconFresh(), in seconds.
    uint64 public immutable maxStaleSec;

    error CircuitBreakerTripped(uint8 reason);

    constructor(address vault_, uint64 maxStaleSec_) {
        vault = ITruthBearAgentVault(vault_);
        maxStaleSec = maxStaleSec_ == 0 ? 4500 : maxStaleSec_;
    }

    /// @notice Latest beacon snapshot, read straight from Base storage.
    function beaconSnapshot()
        public
        view
        returns (
            uint8 alertLevel,
            uint8 domainMask,
            uint8 chainMask,
            uint64 seq,
            uint64 updatedAt,
            bytes32 windowHash
        )
    {
        return BEACON.latestState();
    }

    /// @notice True when the beacon has published and its age is within maxStaleSec.
    function beaconFresh() public view returns (bool) {
        (, , , , uint64 updatedAt, ) = BEACON.latestState();
        return updatedAt != 0 && block.timestamp >= updatedAt && block.timestamp - updatedAt <= maxStaleSec;
    }

    /// @notice Ask the vault whether the configured stop-loss points say halt.
    function check()
        public
        view
        returns (bool halt, uint8 reason, uint8 alertLevel, uint8 matchedDomains, uint64 ageSec)
    {
        return vault.shouldHalt();
    }

    /// @notice Put this modifier on any function that must respect the brake.
    modifier onlyWhenNotHalted() {
        (bool halt, uint8 reason, , , ) = vault.shouldHalt();
        if (halt) revert CircuitBreakerTripped(reason);
        _;
    }
}
