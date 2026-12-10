// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {IGravestone, IRelicRenderer} from "./interfaces/IPetRegistry.sol";

/// @notice Draws a relic as an on-chain SVG: the pet's helmet turned to stone, its epitaph on the visor.
contract RelicRenderer is IRelicRenderer {
    using Strings for uint256;

    function tokenURI(IGravestone.Relic calldata r) external pure returns (string memory) {
        string memory json = string.concat(
            '{"name":"Relic #',
            r.petId.toString(),
            '","description":"',
            _epitaph(r),
            '","image":"data:image/svg+xml;base64,',
            Base64.encode(bytes(svg(r))),
            '","attributes":',
            _attributes(r),
            "}"
        );
        return string.concat("data:application/json;base64,", Base64.encode(bytes(json)));
    }

    function svg(IGravestone.Relic calldata r) public pure returns (string memory) {
        uint256 seed = uint256(keccak256(abi.encode(r.hlAccount, r.petId)));
        uint256 tilt = seed % 14;
        return string.concat(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 600 600" font-family="ui-monospace,Menlo,monospace">',
            '<defs><linearGradient id="s" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#1d2028"/>',
            '<stop offset="1" stop-color="#0d0e12"/></linearGradient><linearGradient id="r" x1="0" y1="0" x2="1" y2="1">',
            '<stop offset="0" stop-color="#8d9099"/><stop offset="1" stop-color="#4b4f58"/></linearGradient></defs>',
            '<rect width="600" height="600" fill="url(#s)"/><path d="M0 470 Q300 440 600 476 V600 H0Z" fill="#17191f"/>',
            _helmet(r, tilt, seed),
            '<text x="300" y="548" fill="#7d8290" font-size="15" text-anchor="middle" letter-spacing="3">PEAK LEVEL ',
            uint256(r.peakLevel).toString(),
            unicode" · RELIC #",
            r.petId.toString(),
            "</text></svg>"
        );
    }

    function _helmet(IGravestone.Relic calldata r, uint256 tilt, uint256 seed) internal pure returns (string memory) {
        return string.concat(
            '<g transform="rotate(-',
            tilt.toString(),
            ' 300 330)"><rect x="140" y="170" width="320" height="300" rx="34" fill="url(#r)"/>',
            '<rect x="140" y="170" width="320" height="300" rx="34" fill="none" stroke="#33363d" stroke-width="6"/>',
            '<rect x="178" y="236" width="244" height="150" rx="12" fill="#121318"/>',
            '<path d="M',
            (190 + seed % 90).toString(),
            ' 170 l18 52 l-26 40 l14 38" stroke="#2b2e35" stroke-width="4" fill="none"/>',
            '<path d="M460 ',
            (300 + (seed >> 8) % 80).toString(),
            ' l-44 10 l-12 30" stroke="#2b2e35" stroke-width="4" fill="none"/>',
            '<text x="300" y="282" fill="#c9d3b0" font-size="34" text-anchor="middle">',
            uint256(r.streakDays).toString(),
            r.streakDays == 1 ? " DAY" : " DAYS",
            '</text><text x="300" y="322" fill="#c9d3b0" font-size="20" text-anchor="middle">',
            _cause(r),
            '</text><text x="300" y="356" fill="#8e977c" font-size="16" text-anchor="middle">',
            _when(r.diedAt),
            "</text></g>"
        );
    }

    function _epitaph(IGravestone.Relic calldata r) internal pure returns (string memory) {
        return string.concat(
            "Lived ",
            uint256(r.streakDays).toString(),
            r.streakDays == 1 ? " day" : " days",
            " on the road. Went down on ",
            _cause(r),
            ", ",
            _when(r.diedAt),
            "."
        );
    }

    function _attributes(IGravestone.Relic calldata r) internal pure returns (string memory) {
        return string.concat(
            '[{"trait_type":"Days","value":',
            uint256(r.streakDays).toString(),
            '},{"trait_type":"Peak level","value":',
            uint256(r.peakLevel).toString(),
            '},{"trait_type":"Market","value":"',
            _coin(r.coin),
            '"},{"trait_type":"Side","value":"',
            r.long ? "long" : "short",
            '"},{"trait_type":"Leverage","value":"',
            _leverage(r.leverageX10),
            '"},{"trait_type":"Liquidation","value":"',
            r.backstop ? "backstop" : "market",
            '"},{"trait_type":"Raised by","value":"',
            r.agent ? "agent" : "hand",
            '"},{"display_type":"date","trait_type":"Born","value":',
            uint256(r.bornAt).toString(),
            '},{"display_type":"date","trait_type":"Died","value":',
            uint256(r.diedAt).toString(),
            "}]"
        );
    }

    function _cause(IGravestone.Relic calldata r) internal pure returns (string memory) {
        return string.concat(_coin(r.coin), r.long ? " long, " : " short, ", _leverage(r.leverageX10));
    }

    function _leverage(uint16 x10) internal pure returns (string memory) {
        uint256 whole = x10 / 10;
        uint256 frac = x10 % 10;
        return
            frac == 0
                ? string.concat(whole.toString(), "x")
                : string.concat(whole.toString(), ".", frac.toString(), "x");
    }

    function _when(uint64 ts) internal pure returns (string memory) {
        uint256 day = ts / 1 days;
        uint256 secs = ts % 1 days;
        string[7] memory names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
        return string.concat(names[(day + 4) % 7], " ", _two(secs / 3600), ":", _two((secs % 3600) / 60), " UTC");
    }

    function _two(uint256 v) internal pure returns (string memory) {
        return v < 10 ? string.concat("0", v.toString()) : v.toString();
    }

    /// @dev Market names are short ASCII (e.g. "ETH", "xyz:NVDA"); anything outside [0-9A-Za-z:_-] is dropped so the
    /// name cannot break the JSON or the SVG.
    function _coin(bytes32 c) internal pure returns (string memory) {
        bytes memory out = new bytes(32);
        uint256 n;
        for (uint256 i; i < 32; ++i) {
            bytes1 b = c[i];
            if (b == 0) break;
            bool ok = (b >= "0" && b <= "9") || (b >= "A" && b <= "Z") || (b >= "a" && b <= "z") || b == ":" || b == "_"
                || b == "-";
            if (ok) out[n++] = b;
        }
        assembly {
            mstore(out, n)
        }
        return string(out);
    }
}
