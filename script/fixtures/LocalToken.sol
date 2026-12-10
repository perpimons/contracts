// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Burnable} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import {ERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";

/// @notice Stand-in for the game token on local chains, used by DeployLocal. Production deployments take the live
/// token's address as GAME_TOKEN and never deploy this contract.
contract LocalToken is ERC20, ERC20Burnable, ERC20Permit {
    error LengthMismatch();

    constructor(address[] memory recipients, uint256[] memory amounts)
        ERC20("Perpimons", "LOCAL")
        ERC20Permit("Perpimons")
    {
        if (recipients.length != amounts.length) revert LengthMismatch();
        for (uint256 i; i < recipients.length; ++i) {
            _mint(recipients[i], amounts[i]);
        }
    }
}
