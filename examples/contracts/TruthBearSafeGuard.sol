// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title TruthBearSafeGuard - Reference Read-Only Safe Guard / ERC-7579 Pre-Execution Hook
/// @notice DISCLAIMER: Unaudited reference example provided as-is for developer integration.
///         Audit thoroughly before deploying to manage live funds.
///         Reads TruthBearBeaconV2 on Base Mainnet (0x0cCf506E0d8782979Ad041765Df0cD20F22B7Ecb)
///         and reverts transactions when the beacon is stale or alertLevel >= vetoLevel.

interface ITruthBearBeaconV2 {
    function latest()
        external
        view
        returns (
            uint8 alertLevel,
            uint8 chainBitmask,
            uint64 updatedAt,
            uint64 seq,
            bytes32 windowHash,
            bytes32 merkleRoot
        );
}

contract TruthBearSafeGuard {
    address public immutable owner;
    ITruthBearBeaconV2 public immutable beacon;
    uint8 public vetoLevel;       // 2 = RED (default), 1 = YELLOW or RED
    uint64 public maxStaleSec;    // e.g. 4200 seconds for hourly beacon
    bool public guardEnabled;

    error NotOwner();
    error BeaconStale(uint256 ageSec, uint64 maxStaleSec);
    error CircuitBreakerTriggered(uint8 alertLevel, uint8 vetoLevel, uint8 chainBitmask);

    event GuardConfigUpdated(uint8 vetoLevel, uint64 maxStaleSec, bool enabled);

    constructor(address _owner, address _beacon, uint8 _vetoLevel, uint64 _maxStaleSec) {
        require(_owner != address(0) && _beacon != address(0), "zero_addr");
        require(_vetoLevel >= 1 && _vetoLevel <= 2, "bad_veto_level");
        owner = _owner;
        beacon = ITruthBearBeaconV2(_beacon);
        vetoLevel = _vetoLevel;
        maxStaleSec = _maxStaleSec;
        guardEnabled = true;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    function setConfig(uint8 _vetoLevel, uint64 _maxStaleSec, bool _enabled) external onlyOwner {
        require(_vetoLevel >= 1 && _vetoLevel <= 2, "bad_veto_level");
        vetoLevel = _vetoLevel;
        maxStaleSec = _maxStaleSec;
        guardEnabled = _enabled;
        emit GuardConfigUpdated(_vetoLevel, _maxStaleSec, _enabled);
    }

    function checkCircuitBreaker() public view {
        if (!guardEnabled) return;
        (uint8 alertLevel, uint8 chainBitmask, uint64 updatedAt, , , ) = beacon.latest();
        if (updatedAt == 0 || updatedAt > block.timestamp) {
            revert BeaconStale(type(uint256).max, maxStaleSec);
        }
        uint256 age = block.timestamp - uint256(updatedAt);
        if (age > maxStaleSec) {
            revert BeaconStale(age, maxStaleSec);
        }
        if (alertLevel >= vetoLevel) {
            revert CircuitBreakerTriggered(alertLevel, vetoLevel, chainBitmask);
        }
    }

    function checkTransaction(
        address, uint256, bytes memory, uint8, uint256, uint256, uint256, address, address payable, bytes memory, address
    ) external view {
        checkCircuitBreaker();
    }

    function checkAfterExecution(bytes32, bool) external pure {}

    function preCheck(address, uint256, bytes calldata) external view returns (bytes memory) {
        checkCircuitBreaker();
        return "";
    }

    function postCheck(bytes calldata) external pure {}
}
