// SPDX-License-Identifier: MIT

// This is considered an Exogenous, Decentralized, Anchored (pegged), Crypto Collateralized low volitility coin

// Layout of Contract:
// version
// imports
// interfaces, libraries, contracts
// errors
// Type declarations
// State variables
// Events
// Modifiers
// Functions

// Layout of Functions:
// constructor
// receive function (if exists)
// fallback function (if exists)
// external
// public
// internal
// private
// view & pure functions

pragma solidity ^0.8.20;

import {ERC20, ERC20Burnable} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";  // this is for the owner of the contract that will be The DSCEngine contract


/*
* @title DecentralizedStableCoin
* @author: Yash Ingle
* Collateral : Exogenous(ETHJ & BTC)
* MInting: Algorithmic (Decentralized)
* Relative Stability: Anchored (pegged) -> $1.00
* This is a contract meant to governed by DSCEngine. This contract is just the ERC20 implementation of our stablecoin system.
*/

abstract contract DecentralizedStableCoin is ERC20Burnable, Ownable {

    error DecentralizedStableCoin__AmountMustBeGreaterThanZero();
    error DecentralizedStableCoin__AmountMustBeGreaterThanBalance();
    error DecentralizedStableCoin__AddressZeroNotAllowed();
    error DecentralizedStableCoin__MintingNotAllowed();


    constructor() ERC20("DecentralizedStableCoin", "DSC"){}

    function burn(uint256 _amount) public override onlyOwner {

        uint256 balance = balanceOf(msg.sender);

        if(_amount <= 0){
            revert DecentralizedStableCoin__AmountMustBeGreaterThanZero();
        }

        if(_amount > balance){
            revert DecentralizedStableCoin__AmountMustBeGreaterThanBalance();
        }

        super.burn(_amount);
    }

    function mint(address _to,uint256  _amount) external onlyOwner returns (bool) {
        if(_to == address(0)){
            revert DecentralizedStableCoin__AddressZeroNotAllowed();
        }

        if(_amount <= 0){
            revert DecentralizedStableCoin__AmountMustBeGreaterThanZero();
        }

        _mint(_to, _amount);
        return true;
    }

}