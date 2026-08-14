// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {Capability, CapabilityKind} from "./Types.sol";
import {AddressHasNoCode, Unauthorized, UnknownCapability, ZeroAddress, ZeroSelector} from "./Errors.sol";

/// @notice Owner-managed allowlist for all external operations an Executor may invoke.
contract CapabilityRegistry {
    address public immutable owner;

    mapping(uint16 capabilityId => Capability capability) private _capabilities;

    event CapabilityRegistered(
        uint16 indexed id, address indexed adapter, bytes4 indexed selector, CapabilityKind kind
    );
    event CapabilityEnabled(uint16 indexed id, bool enabled);

    constructor(address owner_) {
        if (owner_ == address(0)) revert ZeroAddress();
        owner = owner_;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized(msg.sender);
        _;
    }

    function registerCapability(uint16 id, address adapter, bytes4 selector, CapabilityKind kind) external onlyOwner {
        if (adapter == address(0)) revert ZeroAddress();
        if (adapter.code.length == 0) revert AddressHasNoCode(adapter);
        if (selector == bytes4(0)) revert ZeroSelector();

        _capabilities[id] = Capability({adapter: adapter, selector: selector, kind: kind, enabled: true});
        emit CapabilityRegistered(id, adapter, selector, kind);
    }

    function setCapabilityEnabled(uint16 id, bool enabled) external onlyOwner {
        if (_capabilities[id].adapter == address(0)) revert UnknownCapability(id);
        _capabilities[id].enabled = enabled;
        emit CapabilityEnabled(id, enabled);
    }

    function getCapability(uint16 id) external view returns (Capability memory) {
        return _capabilities[id];
    }
}
